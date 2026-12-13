//! First contact uses the ordinary NXS1 pairing flow over a bounded GATT pipe.
//! The platform pumps opaque TLS records. It never makes a trust decision.
use super::{material_of, session, NexusError, NexusNode, PoisonError, TlsTransport, Uuid};
use std::pin::Pin;
use std::task::{Context, Poll, Waker};
use std::time::{Duration, Instant};
use tokio::io::{AsyncRead, AsyncWrite, DuplexStream, ReadBuf};
use tokio::sync::oneshot;

pub(super) struct Pairing {
    pub(super) id: Uuid,
    until: Instant,
    pipe: DuplexStream,
    result: oneshot::Receiver<Result<Uuid, NexusError>>,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Pairing {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl NexusNode {
    pub fn direct_pair_begin(&self, seen: Uuid, outgoing: bool) -> Result<Uuid, NexusError> {
        let mut slot = self
            .inner
            .radio
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let local = self.presence_id();
        if seen.is_nil()
            || seen == local
            || self.resolve_presence(seen) != seen
            || self
                .inner
                .trust
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .stored(seen)
                != crate::TrustDecision::Unknown
            || slot.as_ref().is_some_and(|p| p.until > Instant::now())
        {
            return Err(NexusError::Rejected);
        }
        let mut context = b"NXS-DIRECT-PAIR-v1".to_vec();
        let (first, second) = if outgoing {
            (local, seen)
        } else {
            (seen, local)
        };
        context.extend_from_slice(first.as_bytes());
        context.extend_from_slice(second.as_bytes());
        let (pipe, radio) = tokio::io::duplex(8192);
        let (tx, result) = oneshot::channel();
        let mut shared = self.inner.shared();
        std::sync::Arc::get_mut(&mut shared)
            .unwrap()
            .auto_accept_pairing = false;
        let limit = nexus_transport::PAIR_TIMEOUT + Duration::from_secs(30);
        let task = self.runtime.spawn(async move {
            let exchange = async {
                let tls = TlsTransport::new(material_of(&shared.identity));
                let (mut link, fp) = tls
                    .pair_over_radio(radio, outgoing)
                    .await
                    .map_err(|_| NexusError::Rejected)?;
                let peer =
                    session::direct_handshake(&mut link, fp, &shared, outgoing, None, &context)
                        .await?;
                Ok(peer.info.device_id)
            };
            let _ = tx.send(
                tokio::time::timeout(limit, exchange)
                    .await
                    .unwrap_or(Err(NexusError::Timeout)),
            );
        });
        let id = Uuid::new_v4();
        *slot = Some(Pairing {
            id,
            until: Instant::now() + limit,
            pipe,
            result,
            task,
        });
        Ok(id)
    }

    /// One non-blocking step. Drain the last TLS records before reporting success.
    pub fn direct_pair_io(
        &self,
        id: Uuid,
        input: &[u8],
        output: &mut [u8],
    ) -> Result<(usize, Option<Uuid>), NexusError> {
        let mut slot = self
            .inner
            .radio
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let mut pair = slot.take_if(|p| p.id == id).ok_or(NexusError::Cancelled)?;
        if Instant::now() >= pair.until {
            return Err(NexusError::Timeout);
        }
        if input.len() > 512 || output.is_empty() || output.len() > 512 {
            return Err(NexusError::Rejected);
        }
        let mut cx = Context::from_waker(Waker::noop());
        let mut pipe = Pin::new(&mut pair.pipe);
        if !input.is_empty()
            && !matches!(pipe.as_mut().poll_write(&mut cx, input), Poll::Ready(Ok(n)) if n == input.len())
        {
            return Err(NexusError::Rejected);
        }
        let mut buffer = ReadBuf::new(output);
        match pipe.poll_read(&mut cx, &mut buffer) {
            Poll::Ready(Err(_)) => return Err(NexusError::Rejected),
            Poll::Ready(Ok(())) if buffer.filled().is_empty() => match pair.result.try_recv() {
                Ok(result) => return result.map(|id| (0, Some(id))),
                Err(oneshot::error::TryRecvError::Closed) => return Err(NexusError::Cancelled),
                Err(oneshot::error::TryRecvError::Empty) => {}
            },
            _ => {}
        }
        *slot = Some(pair);
        Ok((buffer.filled().len(), None))
    }
}
