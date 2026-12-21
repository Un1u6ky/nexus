//! BLE admission for a trusted pair with a Wi-Fi group owner. Each GATT value fits
//! the minimum ATT payload. Neither the pair key nor the Wi-Fi password goes on air.
use super::{
    material_of, session, Command, NexusError, NexusNode, PeerInfo, PoisonError, TlsTransport, Uuid,
};
use hmac::{Hmac, KeyInit, Mac};
use nexus_protocol::random_bytes;
use sha2::Sha256;
use std::net::{Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::mpsc;
use zeroize::Zeroizing;

const LIFETIME: Duration = Duration::from_secs(30);
const SETTINGS_WAIT: Duration = Duration::from_secs(85);
const SAVED_REPLY: u8 = 0x82;
const OFFER: u8 = 1;
const REPLY: u8 = 2;
const HOST_PROOF: u8 = 3;
const CLIENT_PROOF: u8 = 4;
const READY: u8 = 5;
const DONE: u8 = 0;
const ISSUED: u8 = 6;
const DIRECT_PORT: u16 = 47629;

pub(super) struct Active {
    peer: Uuid,
    local: Ipv4Addr,
    remote: Ipv4Addr,
    port: u16,
    tx: mpsc::UnboundedSender<Command>,
}

type Packet = [u8; 17];

pub(super) struct Attempt {
    id: Uuid,
    peer: Uuid,
    revision: u64,
    started: Instant,
    host: Uuid,
    client: Uuid,
    host_nonce: [u8; 16],
    client_nonce: [u8; 16],
    expected: u8,
    saved: bool,
    opening: Option<tokio::sync::oneshot::Sender<()>>,
}

fn packet(kind: u8, bytes: &[u8]) -> Packet {
    let mut result = [kind; 17];
    result[1..].copy_from_slice(&bytes[..16]);
    result
}

impl Attempt {
    fn lifetime(&self) -> Duration {
        if self.saved && self.expected == ISSUED {
            SETTINGS_WAIT
        } else {
            LIFETIME
        }
    }

    fn mac(&self, key: &[u8; 32], purpose: &[u8]) -> Hmac<Sha256> {
        let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("HMAC key");
        // Authenticate the mode as well as both identities. Only the Wi-Fi
        // profile can repeat. Proofs and TLS always bind both fresh nonces.
        if self.saved {
            mac.update(b"NXS-DIRECT-SAVED-v1");
        } else {
            mac.update(b"NXS-DIRECT-AP-v1");
        }
        mac.update(self.host.as_bytes());
        mac.update(self.client.as_bytes());
        if !(self.saved && (purpose == b"ssid" || purpose == b"password")) {
            mac.update(&self.host_nonce);
            mac.update(&self.client_nonce);
        }
        mac.update(purpose);
        mac
    }

    fn advance(&mut self, key: &[u8; 32], input: &[u8]) -> Result<Packet, NexusError> {
        let saved_reply = self.expected == REPLY && input.first() == Some(&SAVED_REPLY);
        if input.len() != 17
            || (!saved_reply && input[0] != self.expected)
            || matches!(self.expected, DONE | ISSUED)
        {
            return Err(NexusError::Rejected);
        }
        match self.expected {
            OFFER => self.host_nonce.copy_from_slice(&input[1..]),
            REPLY => {
                self.saved = saved_reply;
                self.client_nonce.copy_from_slice(&input[1..]);
            }
            kind => self
                .mac(key, &[kind])
                .verify_truncated_left(&input[1..])
                .map_err(|_| NexusError::Rejected)?,
        }
        let next = self.expected + 1;
        self.expected = if next >= READY { DONE } else { next + 1 };
        Ok(match next {
            REPLY => packet(
                if self.saved { SAVED_REPLY } else { REPLY },
                &self.client_nonce,
            ),
            HOST_PROOF | CLIENT_PROOF | READY => {
                packet(next, &self.mac(key, &[next]).finalize().into_bytes())
            }
            _ => [0; 17],
        })
    }
}

impl NexusNode {
    /// Both ends select their trusted peer locally. The client waits for the host's first read.
    pub fn direct_begin(&self, peer: Uuid, host: bool) -> Result<(Uuid, Packet), NexusError> {
        self.begin_group(peer, host, false)
    }

    pub fn direct_begin_saved_client(&self, peer: Uuid) -> Result<(Uuid, Packet), NexusError> {
        self.begin_group(peer, false, true)
    }

    fn begin_group(
        &self,
        peer: Uuid,
        host: bool,
        saved: bool,
    ) -> Result<(Uuid, Packet), NexusError> {
        let mut slot = self
            .inner
            .direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if self.direct_busy()
            || slot
                .as_ref()
                .is_some_and(|a| a.started.elapsed() < a.lifetime())
        {
            return Err(NexusError::Rejected);
        }
        let local = self.inner.identity.device_id;
        let trust = self
            .inner
            .trust
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if peer == local || trust.trusted_key(peer).is_none() {
            return Err(NexusError::Rejected);
        }
        let id = Uuid::new_v4();
        let nonce = random_bytes();
        *slot = Some(Attempt {
            id,
            peer,
            revision: trust.revision(peer),
            started: Instant::now(),
            host: if host { local } else { peer },
            client: if host { peer } else { local },
            host_nonce: if host { nonce } else { [0; 16] },
            client_nonce: if host { [0; 16] } else { nonce },
            saved,
            opening: None,
            expected: if host { REPLY } else { OFFER },
        });
        Ok((id, if host { packet(OFFER, &nonce) } else { [0; 17] }))
    }

    // Take the slot before checking the packet. An error consumes this attempt,
    // but a late callback from an earlier attempt cannot cancel its successor.
    fn direct_with<T>(
        &self,
        id: Uuid,
        keep: bool,
        step: impl FnOnce(&mut Attempt, &[u8; 32]) -> Result<T, NexusError>,
    ) -> Result<T, NexusError> {
        let mut slot = self
            .inner
            .direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let mut a = slot.take_if(|a| a.id == id).ok_or(NexusError::Cancelled)?;
        if a.started.elapsed() >= a.lifetime() {
            return Err(NexusError::Timeout);
        }
        let trust = self
            .inner
            .trust
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if trust.revision(a.peer) != a.revision {
            return Err(NexusError::Rejected);
        }
        let public = trust.trusted_key(a.peer).ok_or(NexusError::Rejected)?;
        let key = Zeroizing::new(self.inner.identity.agree(&public)?);
        let result = step(&mut a, &key)?;
        if keep {
            *slot = Some(a);
        }
        Ok(result)
    }

    pub fn direct_step(&self, id: Uuid, input: &[u8]) -> Result<Packet, NexusError> {
        self.direct_with(id, true, |a, key| a.advance(key, input))
    }

    /// Only for the local Wi-Fi API. Never include either value in diagnostics.
    pub fn direct_credentials(&self, id: Uuid) -> Result<(String, Zeroizing<String>), NexusError> {
        self.direct_with(id, true, |a, key| {
            if a.expected != DONE {
                return Err(NexusError::Rejected);
            }
            a.expected = ISSUED;
            a.started = Instant::now();
            let name = a.mac(key, b"ssid").finalize().into_bytes();
            let pass = Zeroizing::new(<[u8; 32]>::from(
                a.mac(key, b"password").finalize().into_bytes(),
            ));
            Ok((
                format!("DIRECT-{}-Nexus", hex::encode(&name[..6])),
                Zeroizing::new(hex::encode(&pass[..16])),
            ))
        })
    }

    pub fn direct_busy(&self) -> bool {
        self.inner
            .active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .is_some()
    }

    pub fn direct_active(&self, peer: Uuid) -> bool {
        let active = self
            .inner
            .active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        active.as_ref().is_some_and(|a| {
            a.peer == peer
                && !a.tx.is_closed()
                && self
                    .inner
                    .links
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .get(&peer)
                    .is_some_and(|tx| a.tx.same_channel(tx))
        })
    }

    pub fn direct_close(&self, peer: Uuid) {
        if let Some(active) = self
            .inner
            .active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .as_ref()
            .filter(|a| a.peer == peer)
        {
            let _ = active.tx.send(Command::Close);
        }
    }

    pub(super) fn apply_direct_route(&self, found: &mut [PeerInfo]) {
        let active = self
            .inner
            .active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let Some(a) = active.as_ref().filter(|a| !a.tx.is_closed()) else {
            return;
        };
        if let Some(info) = found.iter_mut().find(|info| info.device_id == a.peer) {
            info.host = a.remote.to_string();
            info.endpoints = vec![info.host.clone()];
            info.port = a.port;
            info.lan = false;
        }
    }

    pub(super) fn direct_source(&self, dest: SocketAddr) -> Option<Ipv4Addr> {
        let active = self
            .inner
            .active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        active
            .as_ref()
            .filter(|a| a.remote == dest.ip() && a.port == dest.port())
            .map(|a| a.local)
    }

    /// Consume the one-shot BLE grant. Only the group owner listens, on the
    /// group's own address. The client binds to the address supplied by Wi-Fi.
    pub fn direct_open(
        &self,
        id: Uuid,
        local: Ipv4Addr,
        host: Ipv4Addr,
    ) -> Result<Uuid, NexusError> {
        self.direct_open_at(id, local, host, DIRECT_PORT)
    }

    fn direct_open_at(
        &self,
        id: Uuid,
        local: Ipv4Addr,
        host: Ipv4Addr,
        port: u16,
    ) -> Result<Uuid, NexusError> {
        // Keep the attempt cancellable during DHCP and the authenticated TCP open.
        // Cancelling the slot drops its sender and wakes the pending listener.
        let (signal, cancelled) = tokio::sync::oneshot::channel();
        let (peer, server, binding, saved) = self.direct_with(id, true, |a, key| {
            if a.expected != ISSUED || a.opening.is_some() {
                return Err(NexusError::Rejected);
            }
            a.opening = Some(signal);
            let secret = Zeroizing::new(<[u8; 32]>::from(
                a.mac(key, b"wifi-tls").finalize().into_bytes(),
            ));
            Ok((
                a.peer,
                a.host == self.inner.identity.device_id,
                secret,
                a.saved,
            ))
        })?;
        let valid = |ip: Ipv4Addr| ip.is_private() || (cfg!(test) && ip.is_loopback());
        if !valid(local)
            || !valid(host)
            || (server && local != host)
            || (!server && local == host && !cfg!(test))
        {
            self.direct_cancel(id);
            return Err(NexusError::Rejected);
        }
        let inner = Arc::clone(&self.inner);
        let epoch = inner.cancel.load(super::Ordering::Relaxed);
        let result = self.runtime.block_on(async move {
            let shared = inner.shared();
            let mut tls = TlsTransport::new(material_of(&inner.identity));
            let io = |e: nexus_transport::TransportError| NexusError::Io(e.to_string());
            let connect = async {
                let addr = SocketAddr::new(host.into(), port);
                let (mut link, fp, remote) = if server {
                    tls.bind(addr).await.map_err(io)?;
                    let socket = tls.accept_tcp().await.map_err(io)?;
                    let Ok(SocketAddr::V4(remote)) = socket.peer_addr() else {
                        return Err(NexusError::Rejected);
                    };
                    if !valid(*remote.ip()) {
                        return Err(NexusError::Rejected);
                    }
                    let (link, fp) = tls.accept_stream(socket).await.map_err(io)?;
                    (link, fp, *remote.ip())
                } else {
                    let (link, fp) = tls.connect_bound(local, addr).await.map_err(io)?;
                    (link, fp, host)
                };
                let verified = session::direct_handshake(
                    &mut link,
                    fp,
                    &shared,
                    !server,
                    Some(peer),
                    &binding[..],
                )
                .await?;
                // The normal listener stays available for separate media connections.
                let listening = inner.service_port.load(super::Ordering::Relaxed);
                link.write_frame(nexus_protocol::Frame {
                    version: nexus_protocol::VERSION,
                    message_type: 0x000F,
                    flags: 0,
                    payload: listening.to_be_bytes().to_vec(),
                })
                .await
                .map_err(io)?;
                let frame = link.read_frame().await.map_err(io)?;
                if frame.message_type != 0x000F || frame.flags != 0 || frame.payload.len() != 2 {
                    return Err(NexusError::Rejected);
                }
                let remote_port = u16::from_be_bytes([frame.payload[0], frame.payload[1]]);
                Ok((link, verified, remote, remote_port))
            };
            let timeout = if server && saved { SETTINGS_WAIT } else { LIFETIME };
            let (link, verified, remote, port) = tokio::select! {
                biased;
                _ = cancelled => return Err(NexusError::Cancelled),
                opened = tokio::time::timeout(timeout, connect) => opened.map_err(|_| NexusError::Timeout)??,
            };
            let (tx, rx) = mpsc::unbounded_channel();
            {
                let mut active = inner
                    .active_direct
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner);
                let trust = inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
                let mut links = inner.links.lock().unwrap_or_else(PoisonError::into_inner);
                if active.is_some()
                    || links.get(&peer).is_some_and(|link| !link.is_closed())
                    || trust.evaluate(peer, &verified.info.fingerprint)
                        != crate::TrustDecision::Trusted
                    || inner.cancel.load(super::Ordering::Relaxed) != epoch
                {
                    return Err(NexusError::Cancelled);
                }
                links.insert(peer, tx.clone());
                *active = Some(Active {
                    peer,
                    local,
                    remote,
                    port,
                    tx: tx.clone(),
                });
            }
            tokio::spawn(async move {
                session::run_direct(link, shared, verified, rx, move || {
                    let mut active = inner
                        .active_direct
                        .lock()
                        .unwrap_or_else(PoisonError::into_inner);
                    let mut links = inner.links.lock().unwrap_or_else(PoisonError::into_inner);
                    if links.get(&peer).is_some_and(|other| tx.same_channel(other)) {
                        links.remove(&peer);
                    }
                    active.take_if(|a| a.peer == peer);
                })
                .await;
            });
            Ok(peer)
        });
        self.direct_cancel(id);
        result
    }

    pub fn direct_cancel(&self, id: Uuid) {
        self.inner
            .radio
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take_if(|a| a.id == id);
        self.inner
            .direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take_if(|a| a.id == id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{IdentityStore, NodeConfig};

    struct Pair {
        host: NexusNode,
        client: NexusNode,
    }

    fn node() -> NexusNode {
        let dir = std::env::temp_dir().join(format!("nexus-direct-{}", Uuid::new_v4()));
        NexusNode::open(NodeConfig::new(dir, "direct-test")).unwrap()
    }

    fn trust(local: &NexusNode, remote: &NexusNode) {
        let info = remote.identity();
        local.inner.trust.lock().unwrap().trust_key(
            info.device_id,
            info.public_key_fingerprint,
            info.device_name,
            &info.platform,
            Some(&remote.public_key_bytes()),
        );
    }

    impl Pair {
        fn new() -> Self {
            let host = node();
            let client = node();
            trust(&host, &client);
            trust(&client, &host);
            Self { host, client }
        }

        fn challenge(&self) -> (Uuid, Uuid, Packet) {
            self.challenge_mode(false)
        }

        fn challenge_mode(&self, saved: bool) -> (Uuid, Uuid, Packet) {
            let (h, offer) = self
                .host
                .direct_begin(self.client.identity().device_id, true)
                .unwrap();
            let (c, empty) = self
                .client
                .begin_group(self.host.identity().device_id, false, saved)
                .unwrap();
            assert_eq!(empty, [0; 17]);
            let reply = self.client.direct_step(c, &offer).unwrap();
            let proof = self.host.direct_step(h, &reply).unwrap();
            (h, c, proof)
        }
    }

    impl Drop for Pair {
        fn drop(&mut self) {
            for node in [&self.host, &self.client] {
                let dir = &node.inner.config.data_dir;
                let _ = IdentityStore::forget(dir);
                let _ = std::fs::remove_dir_all(dir);
            }
        }
    }

    #[test]
    fn only_mutual_proof_releases_matching_single_use_credentials() {
        let pair = Pair::new();
        let mut previous = None;
        for _ in 0..2 {
            let (h, c, proof) = pair.challenge();
            let answer = pair.client.direct_step(c, &proof).unwrap();
            let ready = pair.host.direct_step(h, &answer).unwrap();
            let (ssid, password) = pair.host.direct_credentials(h).unwrap();
            assert!(pair.host.direct_credentials(h).is_err());
            assert_eq!(pair.client.direct_step(c, &ready).unwrap(), [0; 17]);
            let other = pair.client.direct_credentials(c).unwrap();
            assert!(ssid == other.0 && password == other.1);
            assert!(password.len() == 32 && ssid.len() <= 32);
            assert!(previous.as_ref() != Some(&password));
            previous = Some(password);
            assert!(pair.client.direct_step(c, &ready).is_err());
        }
    }

    #[test]
    fn saved_network_reuses_only_wifi_and_allows_time_in_settings() {
        let pair = Pair::new();
        let mut previous = None;
        for _ in 0..2 {
            let (h, offer) = pair
                .host
                .direct_begin(pair.client.identity().device_id, true)
                .unwrap();
            let (c, _) = pair
                .client
                .direct_begin_saved_client(pair.host.identity().device_id)
                .unwrap();
            let reply = pair.client.direct_step(c, &offer).unwrap();
            let proof = pair.host.direct_step(h, &reply).unwrap();
            let answer = pair.client.direct_step(c, &proof).unwrap();
            let ready = pair.host.direct_step(h, &answer).unwrap();
            pair.client.direct_step(c, &ready).unwrap();
            let wifi = pair.host.direct_credentials(h).unwrap();
            assert!(wifi == pair.client.direct_credentials(c).unwrap());
            pair.client
                .inner
                .direct
                .lock()
                .unwrap()
                .as_mut()
                .unwrap()
                .started -= LIFETIME;
            let binding = pair
                .client
                .direct_with(c, false, |a, k| {
                    Ok(a.mac(k, b"wifi-tls").finalize().into_bytes())
                })
                .unwrap();
            if let Some((old, prev, secret)) = previous {
                assert!(old == wifi && proof != prev && binding != secret);
            }
            previous = Some((wifi, proof, binding));
            pair.host.direct_cancel(h);
        }
    }

    #[test]
    fn saved_mode_cannot_be_downgraded() {
        let pair = Pair::new();
        let (h, offer) = pair
            .host
            .direct_begin(pair.client.identity().device_id, true)
            .unwrap();
        let (c, _) = pair
            .client
            .direct_begin_saved_client(pair.host.identity().device_id)
            .unwrap();
        let mut reply = pair.client.direct_step(c, &offer).unwrap();
        reply[0] = REPLY;
        let proof = pair.host.direct_step(h, &reply).unwrap();
        assert!(pair.client.direct_step(c, &proof).is_err());
    }

    #[test]
    fn one_way_or_tampered_exchange_cannot_start_wifi() {
        let pair = Pair::new();
        let (h, c, mut proof) = pair.challenge();
        assert!(pair.host.direct_credentials(h).is_err());
        proof[6] ^= 1;
        assert!(pair.client.direct_step(c, &proof).is_err());
        assert!(pair.client.direct_credentials(c).is_err());
        let (h, c, proof) = pair.challenge();
        let mut answer = pair.client.direct_step(c, &proof).unwrap();
        answer[16] ^= 1;
        assert!(pair.host.direct_step(h, &answer).is_err());
        assert!(pair.host.direct_credentials(h).is_err());
        assert!(pair.client.direct_credentials(c).is_err());
    }

    #[test]
    fn proofs_do_not_cross_attempts_or_devices() {
        let pair = Pair::new();
        let (old, c, proof) = pair.challenge();
        let answer = pair.client.direct_step(c, &proof).unwrap();
        pair.host.direct_cancel(old);
        pair.client.direct_cancel(c);
        let (h, c, _) = pair.challenge();
        pair.host.direct_cancel(old);
        assert_eq!(pair.host.direct_step(h, &answer), Err(NexusError::Rejected));
        pair.client.direct_cancel(c);

        let other = Pair::new();
        trust(&pair.host, &other.client);
        let (h, offer) = pair
            .host
            .direct_begin(other.client.identity().device_id, true)
            .unwrap();
        let (c, _) = pair
            .client
            .direct_begin(pair.host.identity().device_id, false)
            .unwrap();
        let reply = pair.client.direct_step(c, &offer).unwrap();
        let proof = pair.host.direct_step(h, &reply).unwrap();
        assert_eq!(
            pair.client.direct_step(c, &proof),
            Err(NexusError::Rejected)
        );
    }

    #[test]
    fn expired_or_cancelled_slots_are_released() {
        let pair = Pair::new();
        let peer = pair.client.identity().device_id;
        let (h, _) = pair.host.direct_begin(peer, true).unwrap();
        assert!(pair.host.direct_begin(peer, true).is_err());
        pair.host
            .inner
            .direct
            .lock()
            .unwrap()
            .as_mut()
            .unwrap()
            .started -= LIFETIME;
        assert_eq!(
            pair.host.direct_step(h, &[REPLY; 17]),
            Err(NexusError::Timeout)
        );
        let (h, _) = pair.host.direct_begin(peer, true).unwrap();
        pair.host.cancel();
        assert_eq!(
            pair.host.direct_step(h, &[REPLY; 17]),
            Err(NexusError::Cancelled)
        );
        let (h, _) = pair.host.direct_begin(peer, true).unwrap();
        pair.host.stop();
        assert_eq!(
            pair.host.direct_step(h, &[REPLY; 17]),
            Err(NexusError::Cancelled)
        );
    }

    #[test]
    fn unknown_blocked_and_removed_peers_fail_closed() {
        let pair = Pair::new();
        assert!(pair.host.direct_begin(Uuid::new_v4(), true).is_err());
        let (h, c, proof) = pair.challenge();
        let answer = pair.client.direct_step(c, &proof).unwrap();
        let peer = pair.client.identity().device_id;
        pair.host.block(peer).unwrap();
        assert!(pair.host.direct_step(h, &answer).is_err());
        assert!(pair.host.direct_begin(peer, true).is_err());
        pair.client
            .remove_trust(pair.host.identity().device_id)
            .unwrap();
        assert!(pair.client.direct_step(c, &[READY; 17]).is_err());
    }

    #[test]
    fn packets_have_exact_length_and_order() {
        let pair = Pair::new();
        for invalid in [&[REPLY; 16][..], &[REPLY; 18], &[HOST_PROOF; 17], &[]] {
            let (id, _) = pair
                .host
                .direct_begin(pair.client.identity().device_id, true)
                .unwrap();
            assert_eq!(
                pair.host.direct_step(id, invalid),
                Err(NexusError::Rejected)
            );
            assert_eq!(
                pair.host.direct_step(id, &[REPLY; 17]),
                Err(NexusError::Cancelled)
            );
        }
    }

    #[test]
    fn first_contact_over_ble_compares_one_code_and_never_needs_a_lan() {
        use crate::NexusEvent;
        let pair = Pair {
            host: node(),
            client: node(),
        };
        let a = &pair.host;
        let b = &pair.client;
        let outgoing = a.direct_pair_begin(b.presence_id(), true).unwrap();
        let incoming = b.direct_pair_begin(a.presence_id(), false).unwrap();
        let mut ids = [None, None];
        let mut codes = [None, None];
        let mut pending = vec![];
        let start = Instant::now();
        while ids.contains(&None) {
            assert!(start.elapsed() < Duration::from_secs(5));
            for (i, (node, id)) in [(a, outgoing), (b, incoming)].into_iter().enumerate() {
                if ids[i].is_some() {
                    continue;
                }
                let mut output = [0; 119];
                let (n, done) = node.direct_pair_io(id, &pending, &mut output).unwrap();
                ids[i] = done;
                pending = output[..n].to_vec();
                for event in node.events() {
                    if let NexusEvent::PairingRequested {
                        device_id, code, ..
                    } = event
                    {
                        if codes[i].is_none() {
                            codes[i] = Some(code);
                            node.decide_pairing(device_id, true).unwrap();
                        }
                    }
                }
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(codes[0].is_some() && codes[0] == codes[1]);
        assert_eq!(
            ids,
            [Some(b.identity().device_id), Some(a.identity().device_id)]
        );
        assert_eq!(a.resolve_presence(b.presence_id()), b.identity().device_id);
        assert_eq!(b.resolve_presence(a.presence_id()), a.identity().device_id);
        assert!(!a.direct_busy() && !b.direct_busy());
        pair.challenge();
    }

    #[test]
    fn cancelling_while_waiting_for_settings_releases_the_listener() {
        let pair = Pair::new();
        let (h, c, proof) = pair.challenge_mode(true);
        let response = pair.client.direct_step(c, &proof).unwrap();
        pair.host.direct_step(h, &response).unwrap();
        pair.host.direct_credentials(h).unwrap();
        let ip = Ipv4Addr::LOCALHOST;
        let start = Instant::now();
        std::thread::scope(|scope| {
            let listener = scope.spawn(|| pair.host.direct_open_at(h, ip, ip, 0));
            while !pair
                .host
                .inner
                .direct
                .lock()
                .unwrap()
                .as_ref()
                .is_some_and(|a| a.opening.is_some())
            {
                if listener.is_finished() || start.elapsed() > Duration::from_secs(2) {
                    break;
                }
                std::thread::yield_now();
            }
            pair.host.direct_cancel(h);
            assert!(matches!(
                listener.join().unwrap(),
                Err(NexusError::Cancelled)
            ));
        });
        assert!(start.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn authenticated_route_carries_files_clipboard_and_features_both_ways() {
        verify_transfer(false);
    }

    #[test]
    fn saved_network_carries_authenticated_traffic_after_settings() {
        verify_transfer(true);
    }

    fn verify_transfer(saved: bool) {
        use crate::{Capability, NexusEvent};
        let pair = Pair::new();
        let (h, c, proof) = pair.challenge_mode(saved);
        let answer = pair.client.direct_step(c, &proof).unwrap();
        let ready = pair.host.direct_step(h, &answer).unwrap();
        pair.client.direct_step(c, &ready).unwrap();
        for (node, id) in [(&pair.host, h), (&pair.client, c)] {
            node.direct_credentials(id).unwrap();
            node.set_capabilities(vec![
                Capability::FileTransfer,
                Capability::Clipboard,
                Capability::Handoff,
            ]);
            node.start().unwrap();
        }
        if saved {
            pair.client
                .inner
                .direct
                .lock()
                .unwrap()
                .as_mut()
                .unwrap()
                .started -= Duration::from_secs(70);
        }
        // The iOS Network.framework bridge advertises a different port from the core.
        pair.client.set_service_port(49123).unwrap();
        let ip = Ipv4Addr::LOCALHOST;
        let port = std::net::TcpListener::bind((ip, 0))
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        std::thread::scope(|s| {
            let accept = s.spawn(|| pair.host.direct_open_at(h, ip, ip, port));
            std::thread::sleep(Duration::from_millis(80));
            pair.client.direct_open_at(c, ip, ip, port).unwrap();
            accept.join().unwrap().unwrap();
        });
        for (a, b) in [(&pair.host, &pair.client), (&pair.client, &pair.host)] {
            let peer = b.identity().device_id;
            assert!(a.direct_active(peer));
            assert_eq!(a.connect_device(peer).unwrap(), peer);
            a.ping(peer).unwrap();
            let found = a.discover().unwrap();
            assert!(found
                .iter()
                .any(|p| p.device_id == peer && !p.lan && p.host == "127.0.0.1"));
            if peer == pair.client.identity().device_id {
                assert!(found.iter().any(|p| p.device_id == peer && p.port == 49123));
            }
            let file = a.inner.config.data_dir.join("radio.txt");
            std::fs::write(&file, b"hello direct").unwrap();
            a.send_file(peer, &file).unwrap();
            assert_eq!(
                std::fs::read(b.inner.config.save_dir.join("radio.txt")).unwrap(),
                b"hello direct"
            );
            a.send_clipboard(peer, "nearby").unwrap();
            b.wait_for(
                Duration::from_secs(2),
                |e| matches!(e, NexusEvent::ClipboardReceived { text, .. } if text == "nearby"),
            )
            .unwrap();
            a.send_feature(
                peer,
                r#"{"feature":"handoff","kind":"open","url":"https://example.com/"}"#,
            )
            .unwrap();
            b.wait_for(Duration::from_secs(2), |e| {
                matches!(e, NexusEvent::FeatureReceived { .. })
            })
            .unwrap();
        }
        pair.host.direct_close(pair.client.identity().device_id);
        for (node, peer) in [
            (&pair.host, pair.client.identity().device_id),
            (&pair.client, pair.host.identity().device_id),
        ] {
            node.wait_for(
                Duration::from_secs(2),
                |e| matches!(e, NexusEvent::DeviceLost { device_id } if *device_id == peer),
            )
            .unwrap();
            assert!(!node.direct_busy());
        }
    }
}
