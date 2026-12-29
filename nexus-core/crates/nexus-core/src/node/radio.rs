//! First contact and presence recovery share a bounded NXS1/TLS GATT pipe.
//! The platform pumps opaque TLS records. It never makes a trust decision.
use super::{material_of, session, NexusError, NexusNode, PoisonError, TlsTransport, Uuid};
use hmac::{Hmac, KeyInit, Mac};
use nexus_protocol::random_bytes;
use sha2::Sha256;
use std::collections::HashMap;
use std::pin::Pin;
use std::task::{Context, Poll, Waker};
use std::time::{Duration, Instant};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, DuplexStream, ReadBuf};
use tokio::sync::oneshot;
use zeroize::Zeroizing;

const REFRESH_LIMIT: Duration = Duration::from_secs(30);

#[derive(Default)]
pub(super) struct RefreshProbes {
    next: Option<Instant>,
    deferred: Option<(Uuid, Instant)>,
    selected: Option<(Uuid, Uuid, Instant)>,
    retry: HashMap<(Uuid, Uuid), Instant>,
}

// Prove possession of a saved pair key before either radio starts sending
// certificates. Separate roles, fresh challenges and a private TLS binding.
async fn authenticate(
    pipe: &mut DuplexStream, shared: &session::Shared, selected: Option<Uuid>,
    seen: Uuid, context: &mut Vec<u8>,
) -> Result<session::DirectTarget, NexusError> {
    let outgoing = selected.is_some();
    let mut challenge = [0; 32];
    let fresh: [u8; 16] = random_bytes();
    let (own, other) = challenge.split_at_mut(16);
    let (own, other) = if outgoing { (own, other) } else { (other, own) };
    own.copy_from_slice(&fresh);
    pipe.write_all(own).await.map_err(|_| NexusError::Cancelled)?;
    pipe.read_exact(other).await.map_err(|_| NexusError::Cancelled)?;
    context.extend_from_slice(&challenge);
    let mut proof = [0; 32];
    if !outgoing {
        pipe.read_exact(&mut proof).await.map_err(|_| NexusError::Cancelled)?;
    }
    let candidates = {
        let trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
        let expected = selected.or_else(|| trust.resolve_presence(seen.as_bytes()));
        trust.list().into_iter().filter_map(|record| {
            let id = record.device_id;
            if expected.is_some_and(|peer| peer != id) || trust.hidden(id) {
                return None;
            }
            Some((id, trust.revision(id), trust.trusted_key(id)?))
        }).collect::<Vec<_>>()
    };
    for (peer, revision, public) in candidates {
        let key = Zeroizing::new(shared.identity.agree(&public)?);
        let mac = |role: &[u8]| {
            let mut mac = Hmac::<Sha256>::new_from_slice(&*key).expect("HMAC key");
            mac.update(context);
            mac.update(role);
            mac
        };
        if outgoing {
            pipe.write_all(&mac(b"client").finalize().into_bytes()).await.map_err(|_| NexusError::Cancelled)?;
            pipe.read_exact(&mut proof).await.map_err(|_| NexusError::Cancelled)?;
            mac(b"server").verify_slice(&proof).map_err(|_| NexusError::Rejected)?;
        } else {
            if mac(b"client").verify_slice(&proof).is_err() {
                continue;
            }
            pipe.write_all(&mac(b"server").finalize().into_bytes()).await.map_err(|_| NexusError::Cancelled)?;
        }
        let binding = mac(b"tls").finalize().into_bytes();
        context.extend_from_slice(&binding);
        return Ok(session::DirectTarget::Refresh { seen, peer, revision });
    }
    Err(NexusError::Rejected)
}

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
    /// Called by the normal device-list poll. A name is only a scheduling hint;
    /// it never selects an identity for discovery or changes trust.
    pub fn presence_refresh_candidate(&self) -> Option<Uuid> {
        self.refresh_candidate_at(Instant::now())
    }

    pub(super) fn refresh_candidate_at(&self, now: Instant) -> Option<Uuid> {
        let mut probes = self.inner.refresh_probes.lock().unwrap_or_else(PoisonError::into_inner);
        if probes.next.is_some_and(|at| now < at) || self.direct_busy()
            || self.inner.radio.lock().unwrap_or_else(PoisonError::into_inner).as_ref().is_some_and(|p| p.until > now)
        {
            return None;
        }
        let local = self.presence_id();
        let nearby: Vec<_> = self.inner.nearby.lock().unwrap_or_else(PoisonError::into_inner)
            .iter().filter_map(|(&id, sight)| {
                let info = sight.bluetooth.as_ref()?;
                (now.duration_since(info.seen) < super::BLUETOOTH_FRESH)
                    .then(|| (id, info.name.clone(), info.platform.clone()))
            }).collect();
        let trust = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
        let records: Vec<_> = trust.list().into_iter().filter(|record| {
            !trust.hidden(record.device_id) && trust.trusted_key(record.device_id).is_some()
        }).collect();
        if records.is_empty() {
            return None;
        }
        probes.retry.retain(|_, until| now < *until);
        let mut best = None;
        for (seen, name, platform) in nearby {
            if trust.stored(seen) != crate::TrustDecision::Unknown || trust.hidden_announcement(seen)
                || trust.resolve_presence(seen.as_bytes()).is_some() || trust.blocked_unconfirmed(&name, &platform).is_some()
            {
                continue;
            }
            for record in &records {
                let id = record.device_id;
                let named = !name.is_empty() && name == record.name;
                let short = (name.is_empty() || name == "Nexus") && !platform.is_empty();
                if (!named && !short)
                    || (!platform.is_empty() && !record.platform.is_empty() && !platform.eq_ignore_ascii_case(&record.platform))
                    || probes.retry.contains_key(&(seen, id))
                {
                    continue;
                }
                let rank = (!named, seen, id);
                best = Some(best.map_or(rank, |old| rank.min(old)));
            }
        }
        let (_, seen, id) = best?;
        // When both keys changed, give just one central a head start. The other
        // still tries if the first cannot connect or only one side missed a key.
        if local > seen {
            match probes.deferred {
                Some((target, until)) if target == seen => {
                    if now < until { return None; }
                }
                _ => {
                    probes.deferred = Some((seen, now + Duration::from_secs(3)));
                    return None;
                }
            }
        }
        probes.deferred = None;
        // Stagger retries when both devices missed a rotation and initiate together.
        let jitter = u64::from(random_bytes::<1>()[0] % 17);
        probes.next = Some(now + Duration::from_secs(8));
        probes.retry.insert((seen, id), now + Duration::from_secs(45 + jitter));
        probes.selected = Some((seen, id, now + REFRESH_LIMIT));
        Some(seen)
    }

    pub fn direct_pair_begin(&self, seen: Uuid, outgoing: bool) -> Result<Uuid, NexusError> {
        self.begin_radio(seen, outgoing, false)
    }

    pub fn direct_refresh_begin(&self, seen: Uuid, outgoing: bool) -> Result<Uuid, NexusError> {
        self.begin_radio(seen, outgoing, true)
    }

    fn begin_radio(&self, seen: Uuid, outgoing: bool, refresh: bool) -> Result<Uuid, NexusError> {
        let selected = if refresh && outgoing {
            let mut probes = self.inner.refresh_probes.lock().unwrap_or_else(PoisonError::into_inner);
            let (_, id, _) = probes.selected.take_if(|(target, _, until)| *target == seen && *until > Instant::now())
                .ok_or(NexusError::Rejected)?;
            Some(id)
        } else {
            None
        };
        let mut slot = self
            .inner
            .radio
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let local = self.presence_id();
        let resolved = self.resolve_presence(seen);
        let trust = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
        if seen.is_nil()
            || seen == local
            || resolved == self.inner.identity.device_id
            || trust.stored(seen) != crate::TrustDecision::Unknown
            || trust.hidden_announcement(seen)
            || (resolved != seen && trust.stored(resolved) != crate::TrustDecision::Trusted)
            || slot.as_ref().is_some_and(|p| p.until > Instant::now())
        {
            return Err(NexusError::Rejected);
        }
        drop(trust);
        let mut context = Zeroizing::new(if refresh { b"NXS-BLE-REFRESH-v1".to_vec() } else { b"NXS-DIRECT-PAIR-v1".to_vec() });
        let (first, second) = if outgoing {
            (local, seen)
        } else {
            (seen, local)
        };
        context.extend_from_slice(first.as_bytes());
        context.extend_from_slice(second.as_bytes());
        let (pipe, mut radio) = tokio::io::duplex(8192);
        let (tx, result) = oneshot::channel();
        let mut shared = self.inner.shared();
        std::sync::Arc::get_mut(&mut shared)
            .unwrap()
            .auto_accept_pairing = false;
        let limit = if refresh { REFRESH_LIMIT } else { nexus_transport::PAIR_TIMEOUT + Duration::from_secs(30) };
        let task = self.runtime.spawn(async move {
            let exchange = async {
                let target = if refresh {
                    authenticate(&mut radio, &shared, selected, seen, &mut context).await?
                } else {
                    session::DirectTarget::Radio(seen)
                };
                let tls = TlsTransport::new(material_of(&shared.identity));
                let (mut link, fp) = tls
                    .pair_over_radio(radio, outgoing)
                    .await
                    .map_err(|_| NexusError::Rejected)?;
                let peer =
                    session::direct_handshake(&mut link, fp, &shared, outgoing, target, &context)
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
