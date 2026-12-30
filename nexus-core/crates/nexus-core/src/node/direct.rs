//! BLE admission for a trusted pair with a Wi-Fi group owner. Each GATT value fits
//! the minimum ATT payload. Neither the pair key nor the Wi-Fi password goes on air.
use super::{
    material_of, session, Command, ConnectionQuality, NexusError, NexusNode, PeerInfo, PoisonError, TlsTransport, Uuid,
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
const IDLE: Duration = Duration::from_secs(120);

/// Outgoing actions only. Incoming requests still need the platform's consent
/// and the authenticated exchange. Values are part of the C ABI.
#[repr(i32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Route {
    Unavailable = 0,
    Lan = 1,
    Apple = 2,
    Host = 3,
    Join = 4,
    JoinWindows = 5,
    Connected = 6,
}

fn route(local: &str, remote: &str, trust: &str, lan: bool, nearby: bool) -> Route {
    use Route::*;
    if trust == "blocked" {
        return Unavailable;
    }
    if lan {
        return Lan;
    }
    let first_contact = matches!((local, remote), ("windows", "macos") | ("macos", "windows"));
    if !nearby || !(trust == "trusted" || (trust == "unknown" && first_contact)) {
        return Unavailable;
    }
    match (local, remote) {
        ("macos" | "ios", "macos" | "ios") => Apple,
        ("windows", "macos" | "ios" | "linux" | "windows" | "android") => Host,
        ("android", "android" | "macos" | "ios" | "linux") => Host,
        ("linux", "macos" | "ios" | "linux") => Host,
        ("macos" | "ios" | "linux" | "android", "windows") => JoinWindows,
        ("macos" | "ios" | "linux", "android") | ("macos" | "ios", "linux") => Join,
        _ => Unavailable,
    }
}

/// Both platforms can run either half of the same Wi-Fi handshake. Only the
/// initiator may delegate hosting. A reverse request must never bounce back.
fn wifi_role(
    plan: Route,
    local: &str,
    remote: &str,
    can_host: bool,
    prefer_join: bool,
    requested: bool,
) -> Route {
    use Route::*;
    if !matches!(plan, Host | Join) || !matches!(local, "android" | "linux") {
        return plan;
    }
    let reversible = matches!(remote, "android" | "linux");
    if requested {
        return if can_host && (plan == Host || reversible) {
            Host
        } else {
            Unavailable
        };
    }
    // A secondary Android client is attractive between two phones. Do not
    // make a Linux PC leave its network just because Android can join twice.
    if reversible && (!can_host || (local == remote && prefer_join)) {
        Join
    } else if !can_host && plan == Host {
        Unavailable
    } else {
        plan
    }
}

pub(super) struct Active {
    last_used: Instant,
    peer: Uuid,
    local: Ipv4Addr,
    network: u64,
    remote: Ipv4Addr,
    port: u16,
    tx: mpsc::UnboundedSender<Command>,
}

type Packet = [u8; 17];

impl super::Inner {
    pub(super) fn accepts_direct_socket(&self, socket: &tokio::net::TcpStream) -> bool {
        let (Ok(local), Ok(remote)) = (socket.local_addr(), socket.peer_addr()) else {
            return false;
        };
        if local.ip().is_loopback() && remote.ip().is_loopback() {
            return true;
        }
        self.active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .as_ref()
            .is_some_and(|a| !a.tx.is_closed() && local.ip() == a.local && remote.ip() == a.remote)
    }

    // A LAN handshake may have started before Direct became active. Publish under
    // the same lock order as direct_open_at, so neither end can replace Direct.
    pub(super) fn publish_link(
        &self,
        peer: Uuid,
        tx: mpsc::UnboundedSender<Command>,
    ) -> mpsc::UnboundedSender<Command> {
        let active = self.active_direct.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(link) = active.as_ref().filter(|a| a.peer == peer && !a.tx.is_closed()) {
            return link.tx.clone();
        }
        self.links.lock().unwrap_or_else(PoisonError::into_inner).insert(peer, tx.clone());
        tx
    }

    pub(super) fn touch_direct(&self, peer: Uuid) {
        // Event callbacks may run under session locks. A concurrent poll or
        // teardown must not block delivery of progress to the application.
        if let Ok(mut active) = self.active_direct.try_lock() {
            if let Some(a) = active.as_mut().filter(|a| a.peer == peer) {
                a.last_used = Instant::now();
            }
        }
    }
}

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

    /// Re-read discovery on a user action: LAN may have arrived since the UI refresh.
    pub fn direct_plan(&self, peer: Uuid) -> i32 {
        self.direct_plan_wifi(peer, true, false, false)
    }

    pub fn direct_plan_wifi(
        &self,
        peer: Uuid,
        can_host: bool,
        prefer_join: bool,
        requested: bool,
    ) -> i32 {
        let info = self
            .discover()
            .ok()
            .and_then(|list| list.into_iter().find(|p| p.device_id == peer));
        self.plan_wifi_from(peer, info.as_ref(), can_host, prefer_join, requested)
    }

    fn plan_wifi_from(
        &self,
        peer: Uuid,
        info: Option<&PeerInfo>,
        can_host: bool,
        prefer_join: bool,
        requested: bool,
    ) -> i32 {
        let local = self.inner.identity.platform.as_str();
        if let Some(info) = info {
            if info.lan && !info.host.is_empty() && info.port != 0 {
                return route(
                    local,
                    &info.platform,
                    &self.trust_label(peer, &info.fingerprint),
                    true,
                    info.bluetooth,
                ) as i32;
            }
        }
        if self.direct_active(peer) {
            return Route::Connected as i32;
        }
        let Some(info) = info else {
            return Route::Unavailable as i32;
        };
        let plan = route(
            local,
            &info.platform,
            &self.trust_label(peer, &info.fingerprint),
            false,
            info.bluetooth,
        );
        wifi_role(
            plan,
            local,
            &info.platform,
            can_host,
            prefer_join,
            requested,
        ) as i32
    }

    /// Route, open connections and measured quality for one device. Never includes Wi-Fi credentials.
    pub fn quality(&self, peer: Uuid) -> ConnectionQuality {
        let info = self
            .discover()
            .ok()
            .and_then(|list| list.into_iter().find(|p| p.device_id == peer));
        let route = self.plan_wifi_from(peer, info.as_ref(), true, false, false);
        // The Apple proxy still uses the LAN send/connect path internally.
        let apple_proxy = self.inner.direct_only && route == Route::Lan as i32;
        let session = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .is_some_and(|tx| !tx.is_closed());
        let rtt_ms = if session {
            self.inner
                .ping_rtt
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .get(&peer)
                .copied()
                .unwrap_or(-1)
        } else {
            -1
        };
        let stats = self
            .inner
            .resume_stats
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .copied()
            .unwrap_or_default();
        ConnectionQuality {
            route: if apple_proxy { Route::Apple as i32 } else { route },
            direct: apple_proxy || self.direct_active(peer),
            lan: !apple_proxy && info.as_ref().is_some_and(|item| item.lan),
            bluetooth: info.as_ref().is_some_and(|item| item.bluetooth),
            online: info.is_some(),
            session,
            rtt_ms,
            resumes: stats.resumes,
            resume_failures: stats.resume_failures,
        }
    }

    /// Connects the session if needed, sends a ping and records the round-trip. Blocks; call off the UI thread.
    pub fn measure_quality(&self, peer: Uuid) -> Result<ConnectionQuality, NexusError> {
        let live = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .is_some_and(|tx| !tx.is_closed());
        if !live {
            self.connect_device(peer)?;
        }
        self.ping(peer)?;
        Ok(self.quality(peer))
    }

    /// The owner of a temporary Wi-Fi reservation polls this even when the
    /// device list is hidden. Background presence traffic does not renew it.
    pub fn direct_poll(&self, peer: Uuid, busy: bool) -> bool {
        if !self.direct_active(peer) {
            return false;
        }
        let busy = busy
            || self.media_busy()
            || self
                .inner
                .stream
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .is_some()
            || !self
                .inner
                .file_wait
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .is_empty();
        let mut active = self
            .inner
            .active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let Some(a) = active.as_mut().filter(|a| a.peer == peer) else {
            return false;
        };
        if busy {
            a.last_used = Instant::now();
        } else if a.last_used.elapsed() >= IDLE {
            let _ = a.tx.send(Command::Close);
            return false;
        }
        true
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
            // A fresh LAN sighting after the direct network was set up wins for
            // new actions. Existing direct streams still use the open session.
            let lan = info.lan && !info.host.is_empty() && info.port != 0;
            if !lan {
                info.host = a.remote.to_string();
                info.endpoints = vec![info.host.clone()];
                info.port = a.port;
                info.lan = false;
            }
        }
    }

    pub(super) fn direct_source(&self, dest: SocketAddr) -> Option<(Ipv4Addr, u64)> {
        let active = self
            .inner
            .active_direct
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        active
            .as_ref()
            .filter(|a| a.remote == dest.ip() && a.port == dest.port())
            .map(|a| (a.local, a.network))
    }

    /// Consume the one-shot BLE grant. Only the group owner listens, on the
    /// group's own address. The client binds to the address supplied by Wi-Fi.
    pub fn direct_open(
        &self,
        id: Uuid,
        local: Ipv4Addr,
        host: Ipv4Addr,
    ) -> Result<Uuid, NexusError> {
        self.direct_open_at(id, local, host, DIRECT_PORT, 0)
    }

    #[cfg(target_os = "android")]
    pub fn direct_open_network(
        &self,
        id: Uuid,
        local: Ipv4Addr,
        host: Ipv4Addr,
        network: u64,
    ) -> Result<Uuid, NexusError> {
        self.direct_open_at(id, local, host, DIRECT_PORT, network)
    }

    fn direct_open_at(
        &self,
        id: Uuid,
        local: Ipv4Addr,
        host: Ipv4Addr,
        port: u16,
        network: u64,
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
                    let (link, fp) = tls.connect_bound(local, addr, network).await.map_err(io)?;
                    (link, fp, host)
                };
                let verified = session::direct_handshake(
                    &mut link,
                    fp,
                    &shared,
                    !server,
                    session::DirectTarget::Wifi(peer),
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
                    last_used: Instant::now(),
                    peer,
                    local,
                    network,
                    remote,
                    port,
                    tx: tx.clone(),
                });
            }
            inner
                .ping_rtt
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .remove(&peer);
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
                    drop(links);
                    drop(active);
                    inner
                        .ping_rtt
                        .lock()
                        .unwrap_or_else(PoisonError::into_inner)
                        .remove(&peer);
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
        node_with_direct_only(false)
    }

    fn node_with_direct_only(direct_only: bool) -> NexusNode {
        let dir = std::env::temp_dir().join(format!("nexus-direct-{}", Uuid::new_v4()));
        if direct_only {
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join("direct-only"), []).unwrap();
        }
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
            Self::with_direct_only(false)
        }

        fn with_direct_only(direct_only: bool) -> Self {
            let host = node_with_direct_only(direct_only);
            let client = node_with_direct_only(direct_only);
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
    fn direct_policy_prefers_lan_and_only_pairs_supported_platforms() {
        use Route::*;
        for local in ["macos", "ios", "windows", "linux", "android"] {
            for remote in ["macos", "ios", "windows", "linux", "android"] {
                let plan = |trust, lan, nearby| route(local, remote, trust, lan, nearby);
                assert_eq!(plan("trusted", true, true), Lan);
                assert_eq!(plan("blocked", true, true), Unavailable);
                assert_eq!(plan("trusted", false, false), Unavailable);
                assert_eq!(
                    plan("unknown", false, true) != Unavailable,
                    matches!((local, remote), ("windows", "macos") | ("macos", "windows"))
                );
                let reverse = route(remote, local, "trusted", false, true);
                match plan("trusted", false, true) {
                    Apple => assert_eq!(reverse, Apple),
                    Join | JoinWindows => assert_eq!(reverse, Host),
                    Host if local == remote => assert_eq!(reverse, Host),
                    Host => assert!(matches!(reverse, Join | JoinWindows)),
                    _ => panic!("{local} to {remote}"),
                }
            }
        }
        assert_eq!(route("macos", "web", "trusted", false, true), Unavailable);
    }

    #[test]
    fn reverse_host_requests_are_bounded_and_preserve_admission() {
        use Route::*;
        for local in ["android", "linux"] {
            for remote in ["android", "linux"] {
                let plan = route(local, remote, "trusted", false, true);
                let other = route(remote, local, "trusted", false, true);
                assert_eq!(wifi_role(plan, local, remote, false, false, false), Join);
                assert_eq!(
                    wifi_role(plan, local, remote, true, true, false),
                    if local == remote { Join } else { plan }
                );
                assert_eq!(wifi_role(other, remote, local, true, true, true), Host);
                assert_eq!(
                    wifi_role(other, remote, local, false, true, true),
                    Unavailable
                );
                for fixed in [Unavailable, Lan, Connected] {
                    assert_eq!(wifi_role(fixed, local, remote, true, true, true), fixed);
                }
            }
            assert_eq!(
                wifi_role(Host, local, "ios", false, true, false),
                Unavailable
            );
            assert_eq!(wifi_role(Host, local, "macos", true, true, false), Host);
            assert_eq!(
                wifi_role(JoinWindows, local, "windows", false, true, false),
                JoinWindows
            );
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

    fn radio_exchange(a: &NexusNode, b: &NexusNode, first_contact: bool) -> Result<(), NexusError> {
        let outgoing = a.direct_pair_begin(b.presence_id(), true)?;
        let incoming = b.direct_pair_begin(a.presence_id(), false)?;
        pump_radio(a, b, outgoing, incoming, first_contact)
    }

    fn pump_radio(a: &NexusNode, b: &NexusNode, outgoing: Uuid, incoming: Uuid, first_contact: bool) -> Result<(), NexusError> {
        use crate::NexusEvent;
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
                let mut output = [0; 19];
                let (n, done) = node.direct_pair_io(id, &pending, &mut output)?;
                assert!(n <= 19);
                ids[i] = done;
                pending = output[..n].to_vec();
                for event in node.events() {
                    if let NexusEvent::PairingRequested {
                        device_id, code, ..
                    } = event
                    {
                        assert!(first_contact, "presence recovery must never ask to pair");
                        if codes[i].is_none() {
                            codes[i] = Some(code);
                            node.decide_pairing(device_id, true).unwrap();
                        }
                    }
                }
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        assert_eq!(codes[0].is_some(), first_contact);
        assert_eq!(codes[0], codes[1]);
        assert_eq!(
            ids,
            [Some(b.identity().device_id), Some(a.identity().device_id)]
        );
        assert_eq!(a.resolve_presence(b.presence_id()), b.identity().device_id);
        assert_eq!(b.resolve_presence(a.presence_id()), a.identity().device_id);
        assert!(!a.direct_busy() && !b.direct_busy());
        Ok(())
    }

    #[test]
    fn first_contact_over_ble_compares_one_code_and_never_needs_a_lan() {
        let pair = Pair { host: node(), client: node() };
        radio_exchange(&pair.host, &pair.client, true).unwrap();
        pair.challenge();
    }

    #[test]
    fn ble_recovers_a_missed_rotation_without_pairing_or_a_lan() {
        let pair = Pair::new();
        let (a, b) = (&pair.host, &pair.client);
        let others = Pair::new();
        let c = &others.host;
        trust(a, c);
        trust(c, a);
        radio_exchange(b, a, false).unwrap();
        radio_exchange(c, a, false).unwrap();
        a.remove_trust(c.identity().device_id).unwrap();
        let seen = a.presence_id();
        assert_eq!(b.resolve_presence(seen), seen);
        assert_eq!(a.resolve_presence(b.presence_id()), b.identity().device_id);
        b.note_nearby(seen, "nearby", "macos", "");
        radio_exchange(b, a, false).unwrap();
        let saved = crate::TrustStore::load(&b.inner.trust_path).unwrap();
        assert_eq!(saved.resolve_presence(seen.as_bytes()), Some(a.identity().device_id));
        let peers = b.discover().unwrap();
        assert!(peers.iter().any(|p| p.device_id == a.identity().device_id && p.bluetooth));
        assert!(!peers.iter().any(|p| p.device_id == seen));
        assert_eq!(a.direct_pair_begin(c.presence_id(), false), Err(NexusError::Rejected));
        assert_eq!(c.resolve_presence(seen), seen);
        pair.challenge();
    }

    fn scheduled(a: &NexusNode) -> Option<Uuid> {
        a.presence_refresh_candidate().or_else(|| a.refresh_candidate_at(Instant::now() + Duration::from_secs(4)))
    }

    #[test]
    fn auto_refresh_recovers_offline_peer_and_stops_probing() {
        let pair = Pair::new();
        let (a, b) = (&pair.host, &pair.client);
        radio_exchange(a, b, false).unwrap();
        b.rotate_presence_key().unwrap();
        let seen = b.presence_id();
        let info = b.identity();
        a.note_nearby(seen, &info.device_name, &info.platform, "");
        assert_eq!(scheduled(a), Some(seen));
        assert_eq!(a.presence_refresh_candidate(), None);
        let outgoing = a.direct_refresh_begin(seen, true).unwrap();
        let incoming = b.direct_refresh_begin(a.presence_id(), false).unwrap();
        pump_radio(a, b, outgoing, incoming, false).unwrap();
        assert_eq!(a.resolve_presence(seen), info.device_id);
        assert_eq!(a.direct_refresh_begin(seen, true), Err(NexusError::Rejected));
        let saved = crate::TrustStore::load(&a.inner.trust_path).unwrap();
        assert_eq!(saved.resolve_presence(seen.as_bytes()), Some(info.device_id));
        pair.challenge();
    }

    #[test]
    fn automatic_probes_stagger_and_recover_when_both_keys_changed() {
        let pair = Pair::new();
        let (a, b) = (&pair.host, &pair.client);
        radio_exchange(a, b, false).unwrap();
        a.rotate_presence_key().unwrap();
        b.rotate_presence_key().unwrap();
        let (first, second) = if a.presence_id() < b.presence_id() { (a, b) } else { (b, a) };
        for (local, other) in [(first, second), (second, first)] {
            local.note_nearby(other.presence_id(), "", &other.identity().platform, "");
        }
        assert_eq!(second.presence_refresh_candidate(), None);
        assert_eq!(first.presence_refresh_candidate(), Some(second.presence_id()));
        let outgoing = first.direct_refresh_begin(second.presence_id(), true).unwrap();
        let incoming = second.direct_refresh_begin(first.presence_id(), false).unwrap();
        pump_radio(first, second, outgoing, incoming, false).unwrap();
        for (local, other) in [(first, second), (second, first)] {
            let now = Instant::now() + Duration::from_secs(70);
            local.note_observed_at(other.presence_id(), "", &other.identity().platform, "", "", 0, super::super::SightSource::Bluetooth, now);
            assert_eq!(local.refresh_candidate_at(now), None);
            assert_eq!(local.refresh_candidate_at(now + Duration::from_secs(4)), None);
        }
    }

    #[test]
    fn automatic_probe_obeys_cooldown_and_removal() {
        let pair = Pair::new();
        let (a, b) = (&pair.host, &pair.client);
        let info = b.identity();
        let seen = b.presence_id();
        a.note_nearby(seen, &info.device_name, &info.platform, "");
        assert_eq!(scheduled(a), Some(seen));
        assert_eq!(a.refresh_candidate_at(Instant::now() + Duration::from_secs(20)), None);
        a.remove_trust(info.device_id).unwrap();
        let outgoing = a.direct_refresh_begin(seen, true).unwrap();
        let incoming = b.direct_refresh_begin(a.presence_id(), false).unwrap();
        assert!(pump_radio(a, b, outgoing, incoming, false).is_err());
        assert_eq!(b.resolve_presence(a.presence_id()), a.presence_id());
    }

    #[test]
    fn auto_refresh_rejects_a_namesake_and_never_falls_back_to_pairing() {
        let pair = Pair::new();
        let other = Pair::new();
        let (a, stranger) = (&pair.host, &other.host);
        let seen = stranger.presence_id();
        let info = pair.client.identity();
        a.note_nearby(seen, &info.device_name, &info.platform, "");
        assert_eq!(scheduled(a), Some(seen));
        let outgoing = a.direct_refresh_begin(seen, true).unwrap();
        let incoming = stranger.direct_refresh_begin(a.presence_id(), false).unwrap();
        assert!(pump_radio(a, stranger, outgoing, incoming, false).is_err());
        assert_eq!(a.resolve_presence(seen), seen);
        assert_eq!(stranger.resolve_presence(a.presence_id()), a.presence_id());
        assert_eq!(a.trust_label(stranger.identity().device_id, ""), "unknown");
    }

    #[test]
    fn ble_refresh_handles_two_rotations_and_rejects_asymmetric_trust() {
        let pair = Pair::new();
        let (a, b) = (&pair.host, &pair.client);
        radio_exchange(a, b, false).unwrap();
        a.rotate_presence_key().unwrap();
        b.rotate_presence_key().unwrap();
        radio_exchange(a, b, false).unwrap();
        a.block(b.identity().device_id).unwrap();
        assert_eq!(a.direct_pair_begin(b.presence_id(), false), Err(NexusError::Rejected));

        for client_trusted in [true, false] {
            let one = Pair { host: node(), client: node() };
            if client_trusted {
                trust(&one.client, &one.host);
            } else {
                trust(&one.host, &one.client);
            }
            assert!(radio_exchange(&one.client, &one.host, false).is_err());
            assert_eq!(one.host.resolve_presence(one.client.presence_id()), one.client.presence_id());
            assert_eq!(one.client.resolve_presence(one.host.presence_id()), one.host.presence_id());
        }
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
            let listener = scope.spawn(|| pair.host.direct_open_at(h, ip, ip, 0, 0));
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

    #[test]
    fn a_lan_route_takes_new_transfers_while_the_direct_link_stays_open() {
        transfer_with_lan_sighting(false);
    }

    #[test]
    fn direct_only_keeps_new_transfers_on_direct_despite_lan_sightings() {
        transfer_with_lan_sighting(true);
    }

    fn transfer_with_lan_sighting(direct_only: bool) {
        use crate::{Capability, SightSource};
        let pair = Pair::with_direct_only(direct_only);
        let (h, c, proof) = pair.challenge();
        let answer = pair.client.direct_step(c, &proof).unwrap();
        let ready = pair.host.direct_step(h, &answer).unwrap();
        pair.client.direct_step(c, &ready).unwrap();
        for (node, id) in [(&pair.host, h), (&pair.client, c)] {
            node.direct_credentials(id).unwrap();
            node.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
            node.start().unwrap();
        }
        let ip = Ipv4Addr::LOCALHOST;
        let port = std::net::TcpListener::bind((ip, 0))
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        std::thread::scope(|s| {
            let accept = s.spawn(|| pair.host.direct_open_at(h, ip, ip, port, 0));
            std::thread::sleep(Duration::from_millis(50));
            pair.client.direct_open_at(c, ip, ip, port, 0).unwrap();
            accept.join().unwrap().unwrap();
        });

        let peer = pair.client.identity();
        let lan_port = pair.client.listening_port();
        assert_ne!(lan_port, 0);
        let lan_host = if direct_only { "192.0.2.1" } else { "127.0.0.1" };
        pair.host.note_observed(
            peer.device_id,
            &peer.device_name,
            &peer.platform,
            &peer.public_key_fingerprint,
            lan_host,
            lan_port,
            SightSource::Lan,
        );
        assert!(pair.host.direct_active(peer.device_id));
        let found = pair.host.discover().unwrap();
        let listed = found
            .iter()
            .find(|item| item.device_id == peer.device_id)
            .expect("device is still listed");
        let route = if direct_only { Route::Connected } else { Route::Lan };
        assert_eq!(listed.lan, !direct_only);
        assert_eq!(pair.host.direct_plan(peer.device_id), route as i32);
        if direct_only {
            assert!(pair.host.lan_endpoints(peer.device_id).is_none());
            assert!(matches!(pair.host.connect(lan_host, lan_port), Err(NexusError::InvalidArgument(_))));
        } else {
            assert_eq!(listed.host, lan_host);
            assert_eq!(listed.port, lan_port);
        }

        let file = pair.host.inner.config.data_dir.join("lan-after-direct.txt");
        std::fs::write(&file, b"transfer with both routes present").unwrap();
        pair.host.send_file(peer.device_id, &file).unwrap();
        assert_eq!(
            std::fs::read(pair.client.inner.config.save_dir.join("lan-after-direct.txt")).unwrap(),
            b"transfer with both routes present"
        );
        assert!(
            pair.host.direct_active(peer.device_id),
            "the existing direct session stays open"
        );
        pair.host.ping(peer.device_id).unwrap();
        let sender = pair.host.identity().device_id;
        assert!(pair.client.direct_active(sender), "a received file must not replace Direct");
        pair.client.ping(sender).unwrap();
        // Simulate a background LAN connection racing with the Direct handshake.
        pair.host.connect("127.0.0.1", lan_port).unwrap();
        assert!(pair.host.direct_active(peer.device_id));
        pair.host.ping(peer.device_id).unwrap();
        pair.client.ping(sender).unwrap();
        let quality = pair.host.quality(peer.device_id);
        assert!(quality.direct && quality.session && quality.online);
        assert_eq!(quality.lan, !direct_only);
        assert_eq!(quality.route, route as i32);
        assert!(quality.rtt_ms >= 0);
        assert_eq!((quality.resumes, quality.resume_failures), (0, 0));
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
            let accept = s.spawn(|| {
                // In saved mode the phone may already have an address before the listener binds.
                if saved {
                    std::thread::sleep(Duration::from_millis(200));
                }
                pair.host.direct_open_at(h, ip, ip, port, 0)
            });
            if !saved {
                std::thread::sleep(Duration::from_millis(80));
            }
            pair.client.direct_open_at(c, ip, ip, port, 0).unwrap();
            accept.join().unwrap().unwrap();
        });
        for (a, b) in [(&pair.host, &pair.client), (&pair.client, &pair.host)] {
            let peer = b.identity().device_id;
            assert!(a.direct_active(peer));
            assert_eq!(a.connect_device(peer).unwrap(), peer);
            a.ping(peer).unwrap();
            let quality = a.quality(peer);
            assert!(quality.direct && quality.session && quality.online && !quality.lan);
            assert_eq!(quality.route, Route::Connected as i32);
            assert!(quality.rtt_ms >= 0);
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
        let peer = pair.client.identity().device_id;
        assert_eq!(pair.host.direct_plan(peer), Route::Connected as i32);
        let age = || {
            pair.host
                .inner
                .active_direct
                .lock()
                .unwrap()
                .as_mut()
                .unwrap()
                .last_used -= IDLE;
        };
        age();
        pair.host.send_clipboard(peer, "last activity").unwrap();
        assert!(pair.host.direct_poll(peer, false));
        age();
        assert!(pair.host.direct_poll(peer, true));
        assert!(pair.host.direct_poll(peer, false));
        age();
        assert!(!pair.host.direct_poll(peer, false));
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
