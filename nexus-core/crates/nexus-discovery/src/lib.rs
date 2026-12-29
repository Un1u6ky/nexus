//! Device discovery over mDNS and UDP probes. Platform apps handle BLE scanning.
// Wire bodies and C calls carry many plain fields, and each platform branch under `cfg` ends in its own `return`.
#![allow(clippy::too_many_arguments, clippy::needless_return)]

use std::collections::BTreeMap;
use std::io::ErrorKind;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};
#[cfg(any(test, not(target_os = "ios")))]
use std::path::PathBuf;
#[cfg(any(test, not(target_os = "ios")))]
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use thiserror::Error;
use uuid::Uuid;

pub const SERVICE_TYPE: &str = "_nexus._tcp.local.";
const OVERLAY_PORT: u16 = 47622;

#[derive(Debug, Error)]
pub enum DiscoveryError {
    #[error("{0}")]
    Io(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoveredPeer {
    pub device_id: Uuid,
    pub name: String,
    pub platform: String,
    pub host: String,
    pub port: u16,
    pub endpoints: Vec<String>,
    pub fingerprint: String,
    pub capabilities: Vec<String>,
    pub source: DiscoverySource,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DiscoverySource {
    LocalNetwork,
    Bluetooth,
    Direct,
}

pub trait DiscoveryProvider {
    fn name(&self) -> &'static str;
    fn start(&mut self) -> Result<(), DiscoveryError>;
    fn stop(&mut self) -> Result<(), DiscoveryError>;
    fn poll(&mut self) -> Result<Vec<DiscoveredPeer>, DiscoveryError>;
}

struct Advertisement {
    instance: String,
    port: u16,
    txt: Vec<(String, String)>,
    host: String,
}

struct PinnedProbe {
    // Only Mac, iOS, and Windows pin a probe to a NIC and compare names.
    #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
    name: String,
    addr: Ipv4Addr,
    mask: Ipv4Addr,
    socket: UdpSocket,
}

pub struct LocalNetworkDiscovery {
    daemon: Option<mdns_sd::ServiceDaemon>,
    browse: Option<mdns_sd::Receiver<mdns_sd::ServiceEvent>>,
    seen: BTreeMap<Uuid, DiscoveredPeer>,
    names: BTreeMap<String, Uuid>,
    ad: Option<Advertisement>,
    probe: Option<UdpSocket>,
    lan_probe: Vec<PinnedProbe>,
    probed_at: Option<Instant>,
    mesh_candidates: Vec<Ipv4Addr>,
    /// Peers learned from a direct probe. An mDNS removal must not forget them:
    /// an exit node drops multicast while the Tailscale address still answers.
    fresh_probe: BTreeMap<Uuid, Instant>,
    tailscale: Arc<Mutex<Vec<Ipv4Addr>>>,
    tailscale_busy: Arc<AtomicBool>,
    /// When the Tailscale peers were last asked for, and this device's addresses then.
    tailscale_at: Option<Instant>,
    tailscale_net: String,
    replies: ReplyBudget,
}

/// The Tailscale peer list is asked for this often, and whenever this device's addresses change. It used to be
/// a new `tailscale status` process every second, which kept a laptop's processor awake in the background.
const TAILSCALE_EVERY: Duration = Duration::from_secs(45);

fn tailscale_due(last: Option<Instant>, now: Instant, net_before: &str, net_now: &str) -> bool {
    last.is_none_or(|at| now.saturating_duration_since(at) >= TAILSCALE_EVERY) || net_before != net_now
}

/// Probe answers one address gets per second, and all addresses together. A device asks once a second from
/// each of its sockets; the cap keeps the probe port from answering a flood, or a forged sender, at full rate.
const PROBE_REPLIES_PER_SOURCE: u32 = 4;
const PROBE_REPLIES_PER_SECOND: u32 = 64;

#[derive(Default)]
struct ReplyBudget {
    window: Option<Instant>,
    total: u32,
    per_source: std::collections::HashMap<Ipv4Addr, u32>,
}

impl ReplyBudget {
    fn allow(&mut self, source: Ipv4Addr, now: Instant) -> bool {
        if self.window.is_none_or(|at| now.saturating_duration_since(at) >= Duration::from_secs(1)) {
            self.window = Some(now);
            self.total = 0;
            self.per_source.clear();
        }
        let count = self.per_source.entry(source).or_insert(0);
        if *count >= PROBE_REPLIES_PER_SOURCE || self.total >= PROBE_REPLIES_PER_SECOND {
            return false;
        }
        *count += 1;
        self.total += 1;
        true
    }
}

/// Whether a probe from `source` is answered or remembered at all. Only a home or office network, a mesh such as
/// Tailscale, a cable between two computers, or this computer: the answer carries the name and the addresses,
/// and a computer with a public address would otherwise give them to anyone on the internet.
fn probe_source_allowed(source: Ipv4Addr) -> bool {
    source.is_private() || overlay_id(source).is_some() || source.is_link_local() || source.is_loopback()
}

/// The most addresses kept for one device. A repeated rotating id could otherwise add address after address.
const MAX_ENDPOINTS: usize = 8;

impl LocalNetworkDiscovery {
    pub fn new() -> Self {
        Self {
            daemon: None,
            browse: None,
            seen: BTreeMap::new(),
            names: BTreeMap::new(),
            ad: None,
            probe: None,
            lan_probe: Vec::new(),
            probed_at: None,
            mesh_candidates: Vec::new(),
            fresh_probe: BTreeMap::new(),
            tailscale: Arc::new(Mutex::new(Vec::new())),
            tailscale_busy: Arc::new(AtomicBool::new(false)),
            tailscale_at: None,
            tailscale_net: String::new(),
            replies: ReplyBudget::default(),
        }
    }

    pub fn advertise(
        &mut self,
        instance: &str,
        port: u16,
        txt: &[(&str, &str)],
    ) -> Result<(), DiscoveryError> {
        self.ad = Some(Advertisement {
            instance: instance.to_string(),
            port,
            txt: txt.iter().map(|(key, value)| ((*key).to_string(), (*value).to_string())).collect(),
            host: String::new(),
        });
        self.refresh_advertisement()
    }

    /// Announce under a new rotating id: the instance name, its host name, and the `id` TXT value change.
    /// The old record is withdrawn, so a listener cannot tie the two together by timing alone.
    pub fn reannounce(&mut self, id: &str) -> Result<(), DiscoveryError> {
        let Some(ad) = &mut self.ad else {
            return Ok(());
        };
        if ad.instance == id {
            return Ok(());
        }
        let old = format!("{}.{SERVICE_TYPE}", ad.instance);
        ad.instance = id.to_string();
        for (key, value) in ad.txt.iter_mut() {
            if key == "id" {
                *value = id.to_string();
            }
        }
        ad.host.clear();
        #[cfg(not(target_os = "ios"))]
        if let Some(daemon) = &self.daemon {
            let _ = daemon.unregister(&old);
        }
        #[cfg(target_os = "ios")]
        let _ = old;
        self.refresh_advertisement()
    }

    /// Keep accepting on the bound port, but tell the network a different one.
    /// iOS accepts LAN peers on a system listener and forwards them locally.
    pub fn set_service_port(&mut self, port: u16) -> Result<(), DiscoveryError> {
        let changed = match &mut self.ad {
            Some(ad) if ad.port != port => {
                ad.port = port;
                ad.host.clear();
                true
            }
            _ => false,
        };
        if changed {
            self.refresh_advertisement()
        } else {
            Ok(())
        }
    }

    /// Publish Wi-Fi, Ethernet, and mesh networks such as Tailscale or Hamachi.
    /// Each address is announced on the interface that owns it. Cellular,
    /// corporate tunnels, bridges and link-local addresses stay out: the
    /// other computer has no route to them.
    fn refresh_advertisement(&mut self) -> Result<(), DiscoveryError> {
        let Some(ad) = &self.ad else {
            return Ok(());
        };
        let hosts = lan_ipv4s();
        if hosts.is_empty() {
            return Ok(());
        }
        let host = hosts.join(",");
        if host == ad.host {
            return Ok(());
        }
        let instance = ad.instance.clone();
        let port = ad.port;
        let txt = ad.txt.clone();
        // iOS announces through the system mDNS daemon on Wi-Fi. The in-process
        // socket follows the exit node and advertises a port iOS then refuses.
        #[cfg(not(target_os = "ios"))]
        {
            let pairs: Vec<(&str, &str)> = txt.iter().map(|(key, value)| (key.as_str(), value.as_str())).collect();
            let info = mdns_sd::ServiceInfo::new(SERVICE_TYPE, &instance, &format!("{instance}.local."), &host, port, &pairs[..])
                .map_err(|e| DiscoveryError::Io(e.to_string()))?;
            let Some(daemon) = &self.daemon else {
                return Err(DiscoveryError::Io("discovery is not started".into()));
            };
            daemon.register(info).map_err(|e| DiscoveryError::Io(e.to_string()))?;
        }
        #[cfg(target_os = "ios")]
        {
            let _ = (instance, port, txt);
        }
        if let Some(ad) = &mut self.ad {
            ad.host = host;
        }
        Ok(())
    }

    /// Answers the probes that arrived and sends this device's own, without listing peers.
    /// The core calls it on its own: a phone in the background has no window asking for the list,
    /// and a peer that hears no answer for a few seconds shows this device as offline.
    pub fn tick(&mut self) {
        self.exchange_probe();
    }

    /// When this peer last answered a probe (or was resolved by mDNS). The device list uses this
    /// time instead of the poll time, so a cached entry does not stay on LAN after the peer is gone.
    pub fn last_heard(&self, id: &Uuid) -> Option<Instant> {
        self.fresh_probe.get(id).copied()
    }

    fn exchange_probe(&mut self) {
        let mut incoming = Vec::new();
        let mut dead = self.probe.is_none();
        if let Some(socket) = self.probe.as_ref() {
            if drain_probe(socket, &mut incoming) {
                dead = true;
            }
        }
        let mut lan_dead = false;
        for probe in &self.lan_probe {
            if drain_probe(&probe.socket, &mut incoming) {
                lan_dead = true;
            }
        }
        for (packet, from) in incoming {
            self.handle_probe(&packet, from);
        }
        if dead || lan_dead {
            self.rebind_udp();
        }
        let due = self.probed_at.map(|at| at.elapsed() >= Duration::from_secs(1)).unwrap_or(true);
        if !due {
            return;
        }
        let now = Instant::now();
        self.probed_at = Some(now);
        let net = announced_addresses();
        if tailscale_due(self.tailscale_at, now, &self.tailscale_net, &net) {
            self.tailscale_at = Some(now);
            self.tailscale_net = net;
            self.kick_tailscale();
        }
        let peers = self.tailscale.lock().unwrap_or_else(PoisonError::into_inner).clone();
        self.refresh_lan_probes();
        let query = self.ad.as_ref().and_then(probe_query_from_ad).unwrap_or_else(|| probe_query().to_vec());
        let known = self.known_addresses();
        for dest in probe_destinations(&peers, &known) {
            self.send_via(&query, dest);
        }
    }

    /// BLE can suggest a mesh address even when the OS hides the local VPN interface.
    /// Only incoming network traffic can add a peer to `seen` or refresh `fresh_probe`.
    pub fn set_mesh_candidates(&mut self, addresses: impl Iterator<Item = Ipv4Addr>) {
        self.mesh_candidates.clear();
        self.mesh_candidates.extend(addresses.filter(|ip| overlay_id(*ip).is_some()).take(64));
    }

    fn known_addresses(&self) -> Vec<Ipv4Addr> {
        let mut ips = self.mesh_candidates.clone();
        for peer in self.seen.values() {
            if let Ok(ip) = peer.host.parse::<Ipv4Addr>() {
                ips.push(ip);
            }
            for endpoint in &peer.endpoints {
                if let Ok(ip) = endpoint.parse::<Ipv4Addr>() {
                    ips.push(ip);
                }
            }
        }
        ips
    }

    fn send_via(&self, packet: &[u8], dest: SocketAddr) {
        if let IpAddr::V4(ip) = dest.ip() {
            if let Some(probe) = self.lan_probe.iter().find(|item| same_masked(ip, item.addr, item.mask)) {
                if probe.socket.send_to(packet, dest).is_ok() {
                    return;
                }
            }
        }
        if let Some(socket) = &self.probe {
            let _ = socket.send_to(packet, dest);
        }
    }

    fn rebind_udp(&mut self) {
        self.probe = None;
        self.lan_probe.clear();
        if let Ok(socket) = UdpSocket::bind(("0.0.0.0", OVERLAY_PORT)) {
            let _ = socket.set_nonblocking(true);
            let _ = socket.set_read_timeout(Some(Duration::from_millis(0)));
            let _ = socket.set_broadcast(true);
            self.probe = Some(socket);
        }
        self.refresh_lan_probes();
    }

    fn refresh_lan_probes(&mut self) {
        // Linux has no per-NIC pin here. Mac, iOS, and Windows each keep a
        // socket on Ethernet and on Wi-Fi, so a probe for one subnet does not
        // leave through the other — or through an exit node.
        #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "windows")))]
        {
            self.lan_probe.clear();
        }
        #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
        {
            let wanted = physical_lan();
            let same = self.lan_probe.len() == wanted.len()
                && self.lan_probe.iter().zip(wanted.iter()).all(|(have, want)| have.name == want.name && have.addr == want.addr && have.mask == want.mask);
            if same {
                return;
            }
            self.lan_probe = wanted
                .into_iter()
                .filter_map(|nic| {
                    bind_pinned_udp(&nic.name, nic.addr, nic.index).map(|socket| PinnedProbe {
                        name: nic.name,
                        addr: nic.addr,
                        mask: nic.mask,
                        socket,
                    })
                })
                .collect();
        }
    }

    fn handle_probe(&mut self, packet: &[u8], from: SocketAddr) {
        let IpAddr::V4(source) = from.ip() else {
            return;
        };
        if !probe_source_allowed(source) {
            return;
        }
        if probe_is_query(packet) {
            // The sender's identity rides in the query, so the side that cannot
            // list Tailscale peers (the phone) still learns who knocked. A bare six-byte query gets no answer:
            // the answer is many times its size, and every Nexus that announces itself sends the long form.
            let Some(query) = decode_probe_kind(packet, 1) else {
                return;
            };
            self.remember_probe(query, from);
            if !self.replies.allow(source, Instant::now()) {
                return;
            }
            let Some(reply) = self.ad.as_ref().and_then(probe_reply) else {
                return;
            };
            self.send_via(&reply, from);
            return;
        }
        let Some(reply) = decode_probe_kind(packet, 2) else {
            return;
        };
        self.remember_probe(reply, from);
    }

    fn remember_probe(&mut self, reply: ProbeReply, from: SocketAddr) {
        if self.own_id() == Some(reply.id) {
            return;
        }
        let IpAddr::V4(source) = from.ip() else {
            return;
        };
        self.fresh_probe.insert(reply.id, Instant::now());
        let announced: Vec<String> = reply.addresses.split(',').map(str::trim).filter(|item| !item.is_empty()).map(str::to_string).collect();
        let mut endpoints = vec![source.to_string()];
        endpoints.extend(announced.iter().cloned());
        if let Some(existing) = self.seen.get_mut(&reply.id) {
            // A device already known adds the sender's address only when its own packet lists it: a copy of its
            // packet sent from another address is not that device. The connection check stops such an address
            // before anything is sent; this keeps it from being tried at all.
            if !announced.is_empty() && !announced.iter().any(|item| *item == source.to_string()) {
                endpoints.remove(0);
            }
            for endpoint in endpoints {
                if existing.endpoints.len() >= MAX_ENDPOINTS {
                    break;
                }
                if !existing.endpoints.iter().any(|item| item == &endpoint) {
                    existing.endpoints.push(endpoint);
                }
            }
            if reply.port != 0 {
                existing.port = reply.port;
            }
            if existing.name.is_empty() {
                existing.name = reply.name;
            }
            if existing.platform.is_empty() {
                existing.platform = reply.platform;
            }
            if existing.fingerprint.is_empty() {
                existing.fingerprint = reply.fingerprint;
            }
            if existing.capabilities.is_empty() {
                existing.capabilities = reply.caps.split(',').filter(|item| !item.is_empty()).map(|item| item.to_string()).collect();
            }
            order_peer(existing);
            return;
        }
        endpoints.truncate(MAX_ENDPOINTS);
        let ranked = order_list(&endpoints);
        let host = ranked.first().cloned().unwrap_or_else(|| endpoints.first().cloned().unwrap_or_default());
        let endpoints = if ranked.is_empty() { endpoints } else { ranked };
        self.seen.insert(
            reply.id,
            DiscoveredPeer {
                device_id: reply.id,
                name: reply.name,
                platform: reply.platform,
                host,
                port: reply.port,
                endpoints,
                fingerprint: reply.fingerprint,
                capabilities: reply.caps.split(',').filter(|item| !item.is_empty()).map(|item| item.to_string()).collect(),
                source: DiscoverySource::LocalNetwork,
            },
        );
    }

    fn own_id(&self) -> Option<Uuid> {
        let ad = self.ad.as_ref()?;
        let id = txt_value(ad, "id")?;
        Uuid::parse_str(&id).ok()
    }

    fn kick_tailscale(&self) {
        if self.tailscale_busy.swap(true, Ordering::AcqRel) {
            return;
        }
        let cache = Arc::clone(&self.tailscale);
        let busy = Arc::clone(&self.tailscale_busy);
        std::thread::spawn(move || {
            let peers = tailscale_peers();
            *cache.lock().unwrap_or_else(PoisonError::into_inner) = peers;
            busy.store(false, Ordering::Release);
        });
    }

    /// Suspend closes the process sockets and leaves the `UdpSocket` values
    /// behind. Bind them again, and open a fresh browse so the next poll is
    /// not reading a dead descriptor.
    pub fn restart_sockets(&mut self) {
        self.rebind_udp();
        if let Some(daemon) = self.daemon.take() {
            let _ = daemon.shutdown();
        }
        self.browse = None;
        if let Ok(daemon) = mdns_sd::ServiceDaemon::new() {
            if let Ok(browse) = daemon.browse(SERVICE_TYPE) {
                self.daemon = Some(daemon);
                self.browse = Some(browse);
            }
        }
        let _ = self.refresh_advertisement();
        self.probed_at = None;
        self.tailscale_at = None;
    }
}

impl Default for LocalNetworkDiscovery {
    fn default() -> Self {
        Self::new()
    }
}

impl DiscoveryProvider for LocalNetworkDiscovery {
    fn name(&self) -> &'static str {
        "local-network"
    }

    fn start(&mut self) -> Result<(), DiscoveryError> {
        let daemon = mdns_sd::ServiceDaemon::new().map_err(|e| DiscoveryError::Io(e.to_string()))?;
        let browse = daemon.browse(SERVICE_TYPE).map_err(|e| DiscoveryError::Io(e.to_string()))?;
        self.daemon = Some(daemon);
        self.browse = Some(browse);
        if let Ok(socket) = UdpSocket::bind(("0.0.0.0", OVERLAY_PORT)) {
            let _ = socket.set_nonblocking(true);
            let _ = socket.set_read_timeout(Some(Duration::from_millis(0)));
            let _ = socket.set_broadcast(true);
            self.probe = Some(socket);
        }
        Ok(())
    }

    fn stop(&mut self) -> Result<(), DiscoveryError> {
        if let Some(daemon) = self.daemon.take() {
            let _ = daemon.shutdown();
        }
        self.browse = None;
        self.probe = None;
        self.lan_probe.clear();
        Ok(())
    }

    fn poll(&mut self) -> Result<Vec<DiscoveredPeer>, DiscoveryError> {
        let _ = self.refresh_advertisement();
        let mut events = Vec::new();
        if let Some(browse) = &self.browse {
            while let Ok(event) = browse.try_recv() {
                events.push(event);
            }
        }
        for event in events {
            match event {
                mdns_sd::ServiceEvent::ServiceResolved(info) => {
                    if let Some(mut peer) = peer_from_info(&info) {
                        self.names.insert(info.get_fullname().to_string(), peer.device_id);
                        if let Some(existing) = self.seen.get(&peer.device_id) {
                            for endpoint in &existing.endpoints {
                                if peer.endpoints.len() >= MAX_ENDPOINTS {
                                    break;
                                }
                                if !peer.endpoints.iter().any(|item| item == endpoint) {
                                    peer.endpoints.push(endpoint.clone());
                                }
                            }
                        }
                        order_peer(&mut peer);
                        let id = peer.device_id;
                        self.seen.insert(id, peer);
                        // The resolve is not a heartbeat. A later one must not keep a
                        // peer that has stopped answering probes.
                        self.fresh_probe.entry(id).or_insert_with(Instant::now);
                    }
                }
                mdns_sd::ServiceEvent::ServiceRemoved(_, fullname) => {
                    if let Some(id) = self.names.remove(&fullname) {
                        let probed = self.fresh_probe.get(&id).is_some_and(|at| at.elapsed() < Duration::from_secs(6));
                        if !probed {
                            self.seen.remove(&id);
                        }
                    }
                }
                _ => {}
            }
        }
        self.exchange_probe();
        const HEARD_FOR: Duration = Duration::from_secs(6);
        self.seen.retain(|id, _| self.fresh_probe.get(id).is_some_and(|at| at.elapsed() < HEARD_FOR));
        self.fresh_probe.retain(|_, at| at.elapsed() < HEARD_FOR);
        Ok(self.seen.values().cloned().collect())
    }
}

fn peer_from_info(info: &mdns_sd::ResolvedService) -> Option<DiscoveredPeer> {
    let props = info.get_properties();
    let id = props.get("id")?.val_str();
    let device_id = Uuid::parse_str(id).ok()?;
    let name = props.get("name").map(|p| p.val_str().to_string()).unwrap_or_else(|| info.get_fullname().to_string());
    let platform = props.get("platform").map(|p| p.val_str().to_string()).unwrap_or_default();
    let fingerprint = props.get("fp").map(|p| p.val_str().to_string()).unwrap_or_default();
    let caps = props
        .get("caps")
        .map(|p| p.val_str().split(',').filter(|s| !s.is_empty()).map(|s| s.to_string()).collect())
        .unwrap_or_default();
    let endpoints = rank_addresses(info.get_addresses().iter().map(|address| address.to_ip_addr()));
    let host = endpoints.first().cloned().unwrap_or_default();
    Some(DiscoveredPeer {
        device_id,
        name,
        platform,
        host,
        endpoints,
        fingerprint,
        port: info.get_port(),
        capabilities: caps,
        source: DiscoverySource::LocalNetwork,
    })
}

/// A mesh address worth probing: one on a mesh this device is on, or a Tailscale address.
/// Tailscale on a phone hides its own interface, so the phone cannot see that it is on the mesh. Hamachi,
/// Radmin VPN, and the others have no such phone client: an address of theirs on a device that is not on
/// that mesh is not a route, and a phone away from home used to show the PC as on the LAN through it.
pub fn reachable_mesh_host(host: &str) -> bool {
    reachable_mesh_host_from(host, &local_ipv4s())
}

/// `reachable_mesh_host` against the given addresses of this device, so a caller (and a test) decides
/// which adapters count instead of the machine it runs on.
pub fn reachable_mesh_host_from(host: &str, mine: &[Ipv4Addr]) -> bool {
    let Ok(addr) = host.parse::<Ipv4Addr>() else {
        return false;
    };
    overlay_id(addr).is_some() && reachable_overlay(addr, mine, mine.iter().any(|ip| overlay_id(*ip).is_some()))
}

pub fn rank_addresses(addresses: impl IntoIterator<Item = IpAddr>) -> Vec<String> {
    rank_with(addresses, &local_ipv4s())
}

/// `rank_addresses` against the given addresses of this device.
pub fn rank_addresses_from(addresses: impl IntoIterator<Item = IpAddr>, mine: &[Ipv4Addr]) -> Vec<String> {
    rank_with(addresses, mine)
}

/// This device's IPv4 addresses that it would announce: the LAN and the mesh adapters.
pub fn local_ipv4s() -> Vec<Ipv4Addr> {
    lan_ipv4s().iter().filter_map(|host| host.parse().ok()).collect()
}

fn rank_with(addresses: impl IntoIterator<Item = IpAddr>, mine: &[Ipv4Addr]) -> Vec<String> {
    let mut ips: Vec<IpAddr> = addresses.into_iter().filter(|ip| !ip.is_unspecified()).collect();
    ips.sort_by_key(|ip| address_rank(*ip, mine));
    ips.dedup();
    let private_v4 = ips.iter().any(|ip| matches!(ip, IpAddr::V4(v4) if usable_lan(*v4)));
    if private_v4 {
        ips.retain(|ip| matches!(ip, IpAddr::V4(v4) if usable_lan(*v4)));
    } else if ips.iter().any(|ip| !ip.is_loopback()) {
        ips.retain(|ip| !ip.is_loopback());
    }
    let lan_hit = ips.iter().any(|ip| matches!(ip, IpAddr::V4(v4) if on_lan(*v4, mine)));
    let sees_overlay = mine.iter().any(|ip| overlay_id(*ip).is_some());
    if lan_hit {
        // Same Wi-Fi stays first. The mesh address stays behind it: an exit
        // node can refuse the LAN address, and the next try still has a route.
        ips.retain(|ip| match ip {
            IpAddr::V4(v4) => on_lan(*v4, mine) || reachable_overlay(*v4, mine, sees_overlay),
            IpAddr::V6(_) => false,
        });
    } else if sees_overlay {
        // A shared mesh means the other home LAN has no route. A different
        // mesh does not either.
        ips.retain(|ip| matches!(ip, IpAddr::V4(v4) if on_overlay(*v4, mine)));
    } else {
        // No mesh here: a mesh address is a route only if it is Tailscale hidden on this phone.
        ips.retain(|ip| !matches!(ip, IpAddr::V4(v4) if overlay_id(*v4).is_some() && !reachable_overlay(*v4, mine, false)));
    }
    ips.into_iter().map(|ip| ip.to_string()).collect()
}

fn reachable_overlay(addr: Ipv4Addr, mine: &[Ipv4Addr], sees_overlay: bool) -> bool {
    let Some(kind) = overlay_id(addr) else {
        return false;
    };
    if mine.iter().any(|local| overlay_id(*local) == Some(kind)) {
        return true;
    }
    // Only Tailscale hides its interface on a phone; another mesh this device is not on has no route here.
    !sees_overlay && kind == TAILSCALE
}

/// The address a probe actually arrived from has to stay ahead of a LAN
/// address on another subnet. iOS often hides the Tailscale interface, and
/// "allow local network access" then sends 192.168.x.x out Wi-Fi.
fn order_list(endpoints: &[String]) -> Vec<String> {
    rank_addresses(endpoints.iter().filter_map(|item| item.parse().ok()))
}

fn order_peer(peer: &mut DiscoveredPeer) {
    let ranked = order_list(&peer.endpoints);
    if ranked.is_empty() {
        return;
    }
    peer.host = ranked[0].clone();
    peer.endpoints = ranked;
}

fn address_rank(ip: IpAddr, mine: &[Ipv4Addr]) -> u8 {
    match ip {
        IpAddr::V4(v4) if v4.is_loopback() => 90,
        IpAddr::V4(v4) if v4.is_link_local() => 70,
        IpAddr::V4(v4) if on_lan(v4, mine) => 0,
        IpAddr::V4(v4) if on_overlay(v4, mine) => 5,
        // iOS Network Extension hides utun, so the phone never lists its own
        // 100.64 address. The peer's mesh address is still the route that
        // crosses 192.168.2 and 192.168.1 when local-network access is on.
        IpAddr::V4(v4) if overlay_id(v4) == Some(TAILSCALE) && mine.iter().all(|local| overlay_id(*local).is_none()) => 8,
        IpAddr::V4(v4) if v4.is_private() || overlay_id(v4).is_some() => 15,
        IpAddr::V4(_) => 30,
        IpAddr::V6(v6) if v6.is_loopback() => 95,
        IpAddr::V6(v6) if (v6.segments()[0] & 0xffc0) == 0xfe80 => 80,
        IpAddr::V6(_) => 40,
    }
}

fn on_lan(addr: Ipv4Addr, locals: &[Ipv4Addr]) -> bool {
    if overlay_id(addr).is_some() {
        return false;
    }
    locals.iter().any(|local| overlay_id(*local).is_none() && same_subnet(addr, *local))
}

fn on_overlay(addr: Ipv4Addr, locals: &[Ipv4Addr]) -> bool {
    let Some(kind) = overlay_id(addr) else {
        return false;
    };
    locals.iter().any(|local| overlay_id(*local) == Some(kind))
}

fn same_subnet(left: Ipv4Addr, right: Ipv4Addr) -> bool {
    let left = u32::from(left);
    let right = u32::from(right);
    (left & 0xffff_ff00) == (right & 0xffff_ff00)
}

/// Wi-Fi, Ethernet, and mesh adapters whose address another device on that
/// network can reach. Cellular, corporate VPN tunnels, USB bridges and
/// link-local addresses stay out.
/// The network interfaces, listed at most once every two seconds. Listing them is slow on a phone, tens of
/// milliseconds with all of iOS's tunnels, and one discovery tick asked four times. That once-a-second burst of work
/// held the phone's camera frames back.
fn interfaces() -> std::io::Result<Vec<if_addrs::Interface>> {
    static CACHE: Mutex<Option<(Instant, Vec<if_addrs::Interface>)>> = Mutex::new(None);
    let mut slot = CACHE.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    if let Some((at, list)) = slot.as_ref() {
        if at.elapsed() < Duration::from_secs(2) {
            return Ok(list.clone());
        }
    }
    let list = if_addrs::get_if_addrs()?;
    *slot = Some((Instant::now(), list.clone()));
    Ok(list)
}

/// The addresses this device would announce, joined. A change means it moved to another network.
pub fn announced_addresses() -> String {
    lan_ipv4s().join(",")
}

fn lan_ipv4s() -> Vec<String> {
    let Ok(list) = interfaces() else {
        return Vec::new();
    };
    let mut primary = Vec::new();
    let mut extra = Vec::new();
    for iface in list {
        if iface.is_loopback() {
            continue;
        }
        let IpAddr::V4(addr) = iface.ip() else {
            continue;
        };
        if !publish_address(&iface.name, addr) {
            continue;
        }
        if iface.name == "en0" {
            primary.push(addr.to_string());
        } else {
            extra.push(addr.to_string());
        }
    }
    primary.sort();
    primary.dedup();
    extra.sort();
    extra.dedup();
    primary.append(&mut extra);
    primary
}

fn usable_lan(addr: Ipv4Addr) -> bool {
    routable(addr) && (addr.is_private() || overlay_id(addr).is_some())
}

/// Ranges that virtual LAN software owns outright. Ordinary private addresses
/// are not in this list: a home router and a corporate VPN use those too.
const TAILSCALE: u8 = 1;

fn overlay_id(addr: Ipv4Addr) -> Option<u8> {
    let [a, b, _, _] = addr.octets();
    if a == 100 && (64..128).contains(&b) {
        return Some(TAILSCALE);
    }
    match a {
        25 => Some(2),
        26 => Some(3),
        7 => Some(4),
        9 => Some(5),
        _ => None,
    }
}

fn fake_ip(addr: Ipv4Addr) -> bool {
    let [a, b, _, _] = addr.octets();
    a == 198 && (b == 18 || b == 19)
}

fn routable(addr: Ipv4Addr) -> bool {
    !addr.is_loopback()
        && !addr.is_link_local()
        && !addr.is_unspecified()
        && !addr.is_multicast()
        && !addr.is_broadcast()
        && !fake_ip(addr)
}

fn publish_address(name: &str, addr: Ipv4Addr) -> bool {
    if !routable(addr) || junk_interface(name) {
        return false;
    }
    if mesh_name(name) {
        return true;
    }
    if overlay_id(addr).is_some() && (anonymous_tunnel(name) || nordlynx(name) || ordinary_nic(name)) {
        return true;
    }
    if anonymous_tunnel(name) || exit_vpn(name) {
        return false;
    }
    ordinary_nic(name) && addr.is_private()
}

fn junk_interface(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    if name == "lo" || (name.starts_with("lo") && name.chars().nth(2).is_some_and(|c| c.is_ascii_digit())) {
        return true;
    }
    if name == "ap" || (name.starts_with("ap") && name.chars().nth(2).is_some_and(|c| c.is_ascii_digit())) {
        return true;
    }
    const SKIP: &[&str] = &["awdl", "llw", "ipsec", "pdp_ip", "bridge", "gif", "stf", "vmnet", "anpi", "pktap"];
    if SKIP.iter().any(|prefix| name.starts_with(prefix)) {
        return true;
    }
    const JUNK: &[&str] = &["docker", "hyper-v", "wsl", "vethernet", "vbox", "vmware"];
    JUNK.iter().any(|needle| name.contains(needle))
}

fn mesh_name(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    const MESH: &[&str] = &[
        "tailscale", "headscale", "zerotier", "wireguard", "netbird", "hamachi", "radmin", "teamviewer", "easytier",
        "netmaker", "nebula", "tinc", "n2n", "freelan",
    ];
    if MESH.iter().any(|needle| name.contains(needle)) {
        return true;
    }
    let rest = name.strip_prefix("wg").unwrap_or("");
    if name.starts_with("wg") && rest.chars().all(|c| c.is_ascii_digit()) {
        return true;
    }
    let rest = name.strip_prefix("zt").unwrap_or("");
    name.starts_with("zt") && !rest.is_empty() && rest.chars().all(|c| c.is_ascii_hexdigit())
}

fn anonymous_tunnel(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    name.contains("utun") || name.contains("wintun") || name.contains("tun") || name.contains("tap")
}

fn nordlynx(name: &str) -> bool {
    name.to_ascii_lowercase().contains("nordlynx")
}

fn exit_vpn(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    nordlynx(&name) || name.contains("cloudflare") || name.contains("twingate") || name.contains("warp")
}

fn ordinary_nic(name: &str) -> bool {
    !junk_interface(name) && !anonymous_tunnel(name) && !mesh_name(name) && !exit_vpn(name)
}

#[cfg(any(test, not(target_os = "ios")))]
fn endpoint_ipv4(text: &str) -> Option<Ipv4Addr> {
    let text = text.trim();
    if text.is_empty() || text.starts_with('[') {
        return None;
    }
    let ip = text.split(':').next()?.parse().ok()?;
    routable(ip).then_some(ip)
}

fn probe_query() -> [u8; 6] {
    *b"NXOV\x01\x01"
}

fn probe_is_query(packet: &[u8]) -> bool {
    packet.len() >= 6 && packet.starts_with(b"NXOV") && packet[4] == 1 && packet[5] == 1
}

struct ProbeReply {
    id: Uuid,
    port: u16,
    name: String,
    platform: String,
    fingerprint: String,
    caps: String,
    addresses: String,
}

fn probe_reply(ad: &Advertisement) -> Option<Vec<u8>> {
    encode_probe_ad(ad, 2)
}

fn probe_query_from_ad(ad: &Advertisement) -> Option<Vec<u8>> {
    encode_probe_ad(ad, 1)
}

fn encode_probe_ad(ad: &Advertisement, kind: u8) -> Option<Vec<u8>> {
    let id = Uuid::parse_str(&txt_value(ad, "id")?).ok()?;
    Some(encode_probe_packet(
        kind,
        id,
        ad.port,
        &txt_value(ad, "name").unwrap_or_else(|| ad.instance.clone()),
        &txt_value(ad, "platform").unwrap_or_default(),
        &txt_value(ad, "fp").unwrap_or_default(),
        &txt_value(ad, "caps").unwrap_or_default(),
        &lan_ipv4s().join(","),
    ))
}

#[cfg(test)]
fn encode_probe_reply(id: Uuid, port: u16, name: &str, platform: &str, fingerprint: &str, caps: &str, addresses: &str) -> Vec<u8> {
    encode_probe_packet(2, id, port, name, platform, fingerprint, caps, addresses)
}

fn encode_probe_packet(kind: u8, id: Uuid, port: u16, name: &str, platform: &str, fingerprint: &str, caps: &str, addresses: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(80);
    out.extend_from_slice(b"NXOV");
    out.push(1);
    out.push(kind);
    out.extend_from_slice(id.as_bytes());
    out.extend_from_slice(&port.to_be_bytes());
    for field in [name, platform, fingerprint, caps, addresses] {
        let bytes = field.as_bytes();
        let len = bytes.len().min(255);
        out.push(len as u8);
        out.extend_from_slice(&bytes[..len]);
    }
    out
}

#[cfg(test)]
fn decode_probe_reply(packet: &[u8]) -> Option<ProbeReply> {
    decode_probe_kind(packet, 2)
}

fn decode_probe_kind(packet: &[u8], kind: u8) -> Option<ProbeReply> {
    if packet.len() < 24 || !packet.starts_with(b"NXOV") || packet[4] != 1 || packet[5] != kind {
        return None;
    }
    let id = Uuid::from_bytes(packet[6..22].try_into().ok()?);
    let port = u16::from_be_bytes(packet[22..24].try_into().ok()?);
    let mut rest = &packet[24..];
    let name = take_probe_string(&mut rest)?;
    let platform = take_probe_string(&mut rest)?;
    let fingerprint = take_probe_string(&mut rest)?;
    let caps = take_probe_string(&mut rest)?;
    let addresses = take_probe_string(&mut rest).unwrap_or_default();
    if port == 0 {
        return None;
    }
    Some(ProbeReply {
        id,
        port,
        name,
        platform,
        fingerprint,
        caps,
        addresses,
    })
}

/// The readers of bytes anyone on the network can send before any trust, for `fuzz/`.
#[cfg(feature = "fuzz")]
pub mod fuzz {
    /// A presence probe packet (query or reply), as `handle_probe` reads it.
    pub fn probe(packet: &[u8]) {
        let _ = super::probe_is_query(packet);
        for kind in [1, 2, packet.get(5).copied().unwrap_or(0)] {
            if let Some(reply) = super::decode_probe_kind(packet, kind) {
                assert_ne!(reply.port, 0);
            }
        }
    }

    /// An mDNS `_nexus._tcp` record with these TXT entries, as the browser reads it.
    pub fn service(info: &mdns_sd::ServiceInfo) {
        if let Some(peer) = super::peer_from_info(&info.clone().as_resolved_service()) {
            assert!(peer.capabilities.iter().all(|cap| !cap.is_empty() && !cap.contains(',')));
        }
    }
}

fn take_probe_string(rest: &mut &[u8]) -> Option<String> {
    let len = *rest.first()? as usize;
    *rest = &rest[1..];
    if rest.len() < len {
        return None;
    }
    let text = String::from_utf8(rest[..len].to_vec()).ok()?;
    *rest = &rest[len..];
    Some(text)
}

fn txt_value(ad: &Advertisement, key: &str) -> Option<String> {
    ad.txt.iter().find(|(name, _)| name == key).map(|(_, value)| value.clone())
}

fn probe_destinations(peers: &[Ipv4Addr], extra: &[Ipv4Addr]) -> Vec<SocketAddr> {
    let mine = lan_ipv4s();
    let mut dest = Vec::new();
    for ip in peers.iter().chain(extra) {
        if mine.iter().any(|own| own == &ip.to_string()) {
            continue;
        }
        dest.push(SocketAddr::new(IpAddr::V4(*ip), OVERLAY_PORT));
    }
    for ip in mesh_broadcasts() {
        dest.push(SocketAddr::new(IpAddr::V4(ip), OVERLAY_PORT));
    }
    for ip in lan_broadcasts() {
        dest.push(SocketAddr::new(IpAddr::V4(ip), OVERLAY_PORT));
    }
    dest.sort_by_key(|addr| addr.to_string());
    dest.dedup();
    dest
}

fn lan_broadcasts() -> Vec<Ipv4Addr> {
    let Ok(list) = interfaces() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for iface in list {
        let if_addrs::IfAddr::V4(addr) = iface.addr else {
            continue;
        };
        if !ordinary_nic(&iface.name) || overlay_id(addr.ip).is_some() || !addr.ip.is_private() {
            continue;
        }
        if let Some(broadcast) = broadcast_of(addr.ip, addr.netmask) {
            out.push(broadcast);
        }
    }
    out.sort();
    out.dedup();
    out
}

fn broadcast_of(addr: Ipv4Addr, mask: Ipv4Addr) -> Option<Ipv4Addr> {
    let mask = u32::from(mask);
    if mask == 0 || mask == u32::MAX {
        return None;
    }
    let broadcast = Ipv4Addr::from(u32::from(addr) | !mask);
    if broadcast == addr || broadcast.is_unspecified() || broadcast.is_broadcast() {
        return None;
    }
    Some(broadcast)
}

fn same_masked(left: Ipv4Addr, right: Ipv4Addr, mask: Ipv4Addr) -> bool {
    let mask = u32::from(mask);
    mask != 0 && (u32::from(left) & mask) == (u32::from(right) & mask)
}

/// `true` when the descriptor itself is dead. A refused or unreachable reply
/// still leaves the socket usable.
fn drain_probe(socket: &UdpSocket, incoming: &mut Vec<(Vec<u8>, SocketAddr)>) -> bool {
    let mut buf = [0u8; 512];
    for _ in 0..32 {
        match socket.recv_from(&mut buf) {
            Ok((len, from)) => incoming.push((buf[..len].to_vec(), from)),
            Err(err) if err.kind() == ErrorKind::WouldBlock || err.kind() == ErrorKind::TimedOut || err.kind() == ErrorKind::Interrupted => {
                return false
            }
            Err(err) if udp_socket_dead(&err) => return true,
            Err(_) => return false,
        }
    }
    false
}

fn udp_socket_dead(err: &std::io::Error) -> bool {
    matches!(err.raw_os_error(), Some(9 | 19 | 49 | 50 | 57))
}

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
struct LanNic {
    name: String,
    addr: Ipv4Addr,
    mask: Ipv4Addr,
    index: Option<u32>,
}

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
fn physical_lan() -> Vec<LanNic> {
    let Ok(list) = interfaces() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for iface in list {
        let if_addrs::IfAddr::V4(addr) = iface.addr else {
            continue;
        };
        if !probe_nic(&iface.name) || overlay_id(addr.ip).is_some() || !addr.ip.is_private() {
            continue;
        }
        out.push(LanNic {
            name: iface.name,
            addr: addr.ip,
            mask: addr.netmask,
            index: iface.index,
        });
    }
    out.sort_by(|left, right| left.name.cmp(&right.name).then(left.addr.cmp(&right.addr)));
    out.dedup_by(|left, right| left.name == right.name && left.addr == right.addr);
    out
}

/// Wi-Fi and Ethernet. A tunnel, a virtual switch, or a mesh adapter is not a
/// place to send the LAN probe.
#[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
fn probe_nic(name: &str) -> bool {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        let rest = name.strip_prefix("en").unwrap_or("");
        return !rest.is_empty() && rest.chars().all(|c| c.is_ascii_digit());
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    {
        ordinary_nic(name)
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn bind_pinned_udp(name: &str, addr: Ipv4Addr, _index: Option<u32>) -> Option<UdpSocket> {
    use std::os::fd::AsRawFd;

    let socket = UdpSocket::bind((addr, 0)).ok()?;
    let _ = socket.set_broadcast(true);
    socket.set_nonblocking(true).ok()?;
    let Ok(c_name) = std::ffi::CString::new(name) else {
        return Some(socket);
    };
    let index = unsafe { libc::if_nametoindex(c_name.as_ptr()) };
    if index == 0 {
        return Some(socket);
    }
    let index = index as libc::c_int;
    let _ = unsafe {
        libc::setsockopt(
            socket.as_raw_fd(),
            libc::IPPROTO_IP,
            libc::IP_BOUND_IF,
            &index as *const libc::c_int as *const libc::c_void,
            std::mem::size_of::<libc::c_int>() as libc::socklen_t,
        )
    };
    Some(socket)
}

/// Bind the probe to this adapter's own address and force unicast out of it.
/// An exit node otherwise takes the packet that was meant for Wi-Fi.
#[cfg(windows)]
fn bind_pinned_udp(_name: &str, addr: Ipv4Addr, index: Option<u32>) -> Option<UdpSocket> {
    use std::os::windows::io::AsRawSocket;

    let socket = UdpSocket::bind((addr, 0)).ok()?;
    let _ = socket.set_broadcast(true);
    socket.set_nonblocking(true).ok()?;
    let Some(index) = index else {
        return Some(socket);
    };
    const IPPROTO_IP: i32 = 0;
    const IP_UNICAST_IF: i32 = 31;
    let value = index.to_be();
    let _ = unsafe {
        setsockopt(
            socket.as_raw_socket(),
            IPPROTO_IP,
            IP_UNICAST_IF,
            &value as *const u32 as *const u8,
            std::mem::size_of::<u32>() as i32,
        )
    };
    Some(socket)
}

#[cfg(windows)]
#[link(name = "ws2_32")]
extern "system" {
    fn setsockopt(s: std::os::windows::raw::SOCKET, level: i32, optname: i32, optval: *const u8, optlen: i32) -> i32;
}

fn mesh_broadcasts() -> Vec<Ipv4Addr> {
    let Ok(list) = interfaces() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for iface in list {
        let if_addrs::IfAddr::V4(addr) = iface.addr else {
            continue;
        };
        if !publish_address(&iface.name, addr.ip) || ordinary_nic(&iface.name) {
            continue;
        }
        let mask = u32::from(addr.netmask);
        if mask == 0 || mask == u32::MAX {
            continue;
        }
        let broadcast = addr.broadcast.unwrap_or_else(|| Ipv4Addr::from(u32::from(addr.ip) | !mask));
        if broadcast == addr.ip || broadcast.is_unspecified() || broadcast.is_broadcast() {
            continue;
        }
        out.push(broadcast);
    }
    out.sort();
    out.dedup();
    out
}

fn tailscale_peers() -> Vec<Ipv4Addr> {
    // iOS cannot launch the Tailscale command. The phone still answers probes.
    #[cfg(not(target_os = "ios"))]
    for bin in tailscale_bins() {
        let Ok(output) = tailscale_output(&bin) else {
            continue;
        };
        if output.status.success() && !output.stdout.is_empty() {
            return peers_from_status(&output.stdout);
        }
    }
    Vec::new()
}

#[cfg(any(test, not(target_os = "ios")))]
fn tailscale_output(bin: &std::path::Path) -> std::io::Result<std::process::Output> {
    let mut command = Command::new(bin);
    command.args(["status", "--json"]);
    // The Mac app has no TERM. The Tailscale CLI then exits without peers.
    command.env("TERM", "dumb");
    // tailscale.exe is a console program. Without this flag Windows opens a
    // command window for the status check and closes it as soon as it exits.
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    command.output()
}

#[cfg(any(test, not(target_os = "ios")))]
fn tailscale_bins() -> Vec<PathBuf> {
    #[cfg_attr(not(any(target_os = "macos", target_os = "windows")), allow(unused_mut))]
    let mut bins = vec![PathBuf::from("tailscale")];
    #[cfg(target_os = "macos")]
    {
        bins.push(PathBuf::from("/Applications/Tailscale.app/Contents/MacOS/Tailscale"));
        bins.push(PathBuf::from("/usr/local/bin/tailscale"));
        bins.push(PathBuf::from("/opt/homebrew/bin/tailscale"));
    }
    #[cfg(target_os = "windows")]
    {
        bins.push(PathBuf::from(r"C:\Program Files\Tailscale\tailscale.exe"));
    }
    bins
}

#[cfg(any(test, not(target_os = "ios")))]
fn peers_from_status(json: &[u8]) -> Vec<Ipv4Addr> {
    let Ok(value) = serde_json::from_slice::<serde_json::Value>(json) else {
        return Vec::new();
    };
    let Some(peers) = value.get("Peer").and_then(|peer| peer.as_object()) else {
        return Vec::new();
    };
    let mut ips = Vec::new();
    for peer in peers.values() {
        if peer.get("Online").and_then(|online| online.as_bool()) != Some(true) {
            continue;
        }
        if let Some(addresses) = peer.get("TailscaleIPs").and_then(|ips| ips.as_array()) {
            for address in addresses {
                if let Some(text) = address.as_str() {
                    if let Some(ip) = endpoint_ipv4(text) {
                        ips.push(ip);
                    }
                }
            }
        }
        // CurAddr is the direct path Tailscale is using. On one Wi-Fi it is
        // the peer's 192.168.x address, which is the path an iPhone can accept.
        if let Some(text) = peer.get("CurAddr").and_then(|addr| addr.as_str()) {
            if let Some(ip) = endpoint_ipv4(text) {
                ips.push(ip);
            }
        }
        if let Some(addresses) = peer.get("Endpoints").and_then(|ips| ips.as_array()) {
            for address in addresses {
                if let Some(text) = address.as_str() {
                    if let Some(ip) = endpoint_ipv4(text) {
                        ips.push(ip);
                    }
                }
            }
        }
    }
    ips.sort();
    ips.dedup();
    ips
}

/// Merges observations by device id. A later LAN observation replaces a BLE-only one.
pub fn merge(into: &mut BTreeMap<Uuid, DiscoveredPeer>, peers: Vec<DiscoveredPeer>) {
    for peer in peers {
        into.insert(peer.device_id, peer);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn windows_keeps_ethernet_and_wifi_for_probes() {
        assert!(probe_nic("Ethernet"));
        assert!(probe_nic("Wi-Fi"));
        assert!(probe_nic("WLAN"));
        assert!(!probe_nic("Tailscale"));
        assert!(!probe_nic("vEthernet (WSL)"));
    }

    #[test]
    fn wifi_broadcast_stays_on_that_subnet() {
        let addr: Ipv4Addr = "192.168.1.173".parse().unwrap();
        let mask: Ipv4Addr = "255.255.255.0".parse().unwrap();
        assert_eq!(broadcast_of(addr, mask), Some("192.168.1.255".parse().unwrap()));
        assert!(same_masked("192.168.1.20".parse().unwrap(), addr, mask));
        assert!(!same_masked("100.70.0.12".parse().unwrap(), addr, mask));
    }

    #[test]
    fn merge_keeps_one_record_per_device() {
        let id = Uuid::nil();
        let mut map = BTreeMap::new();
        merge(
            &mut map,
            vec![DiscoveredPeer {
                device_id: id,
                name: "a".into(),
                platform: String::new(),
                host: "1".into(),
                port: 1,
                endpoints: vec!["1".into()],
                fingerprint: String::new(),
                capabilities: vec![],
                source: DiscoverySource::Bluetooth,
            }],
        );
        merge(
            &mut map,
            vec![DiscoveredPeer {
                device_id: id,
                name: "b".into(),
                platform: "macos".into(),
                host: "2".into(),
                port: 2,
                endpoints: vec!["2".into()],
                fingerprint: "aa".into(),
                capabilities: vec!["file-transfer".into()],
                source: DiscoverySource::LocalNetwork,
            }],
        );
        assert_eq!(map.len(), 1);
        assert_eq!(map[&id].name, "b");
    }

    #[test]
    fn same_subnet_outranks_other_addresses() {
        let mine = "192.168.2.36".parse().unwrap();
        let lan: IpAddr = "192.168.2.52".parse().unwrap();
        let other: IpAddr = "10.1.1.1".parse().unwrap();
        let v6: IpAddr = "2001:db8::1".parse().unwrap();
        let locals = [mine];
        assert!(address_rank(lan, &locals) < address_rank(other, &locals));
        assert!(address_rank(other, &locals) < address_rank(v6, &locals));
        let ranked = rank_with([v6, other, lan, "127.0.0.1".parse().unwrap()], &locals);
        assert_eq!(ranked, vec!["192.168.2.52".to_string()]);
    }

    #[test]
    fn either_local_subnet_is_kept() {
        let mine = ["192.168.2.38".parse().unwrap(), "192.168.1.171".parse().unwrap()];
        let wifi: IpAddr = "192.168.1.20".parse().unwrap();
        let ethernet: IpAddr = "192.168.2.20".parse().unwrap();
        let vpn: IpAddr = "10.0.85.2".parse().unwrap();
        let mut ranked = rank_with([vpn, ethernet, wifi], &mine);
        ranked.sort();
        assert_eq!(ranked, vec!["192.168.1.20".to_string(), "192.168.2.20".to_string()]);
    }

    #[test]
    fn other_private_addresses_stay_when_nothing_is_on_this_subnet() {
        let mine = "192.168.2.36".parse().unwrap();
        let other: IpAddr = "10.1.1.1".parse().unwrap();
        let v6: IpAddr = "2001:db8::1".parse().unwrap();
        let ranked = rank_with([v6, other, "169.254.1.1".parse().unwrap()], &[mine]);
        assert_eq!(ranked, vec!["10.1.1.1".to_string()]);
    }

    #[test]
    fn ipv6_remains_when_it_is_the_only_address() {
        let v6: IpAddr = "2001:db8::1".parse().unwrap();
        let ranked = rank_with([v6], &[]);
        assert_eq!(ranked, vec!["2001:db8::1".to_string()]);
    }

    #[test]
    fn virtual_interfaces_keep_mesh_ranges_only() {
        let lan = "192.168.1.20".parse().unwrap();
        assert!(publish_address("en0", lan));
        assert!(publish_address("en1", lan));
        assert!(publish_address("Ethernet", lan));
        assert!(publish_address("Local Area Connection", lan));
        assert!(publish_address("Wi-Fi", lan));
        assert!(publish_address("enp3s0", lan));
        assert!(!publish_address("lo0", "127.0.0.1".parse().unwrap()));
        assert!(!publish_address("awdl0", lan));
        assert!(!publish_address("pdp_ip0", lan));
        assert!(!publish_address("bridge100", lan));
        assert!(!publish_address("ap1", lan));
        assert!(!publish_address("llw0", lan));
        assert!(!publish_address("MantaRay Tun", "10.8.0.5".parse().unwrap()));
        assert!(!publish_address("vEthernet (Default Switch)", lan));
        assert!(!publish_address("docker0", "172.17.0.1".parse().unwrap()));
        assert!(!publish_address("utun0", "10.8.0.5".parse().unwrap()));
        assert!(!publish_address("utun3", "198.18.0.8".parse().unwrap()));
        assert!(publish_address("utun0", "100.64.1.2".parse().unwrap()));
        assert!(publish_address("utun3", "25.1.2.3".parse().unwrap()));
        assert!(publish_address("utun3", "26.4.5.6".parse().unwrap()));
        assert!(publish_address("utun3", "7.1.2.3".parse().unwrap()));
        assert!(publish_address("utun3", "9.1.2.3".parse().unwrap()));
        assert!(publish_address("Tailscale", "100.70.0.13".parse().unwrap()));
        assert!(publish_address("Hamachi", "25.0.0.4".parse().unwrap()));
        assert!(publish_address("ZeroTier One", "10.147.17.2".parse().unwrap()));
        assert!(publish_address("Radmin VPN", "26.0.0.8".parse().unwrap()));
        assert!(publish_address("wg0", "10.7.0.2".parse().unwrap()));
        assert!(!publish_address("NordLynx", "10.1.1.1".parse().unwrap()));
        assert!(publish_address("NordLynx", "100.64.8.8".parse().unwrap()));
        assert!(!publish_address("CloudflareWARP", "100.96.0.2".parse().unwrap()));
    }

    #[test]
    fn a_mesh_this_device_is_not_on_is_no_route() {
        // A phone away from home: its Wi-Fi only, and the PC reports a Radmin VPN and a Hamachi address.
        let phone = ["192.168.0.12".parse().unwrap()];
        assert!(rank_with(["26.17.73.153".parse().unwrap()], &phone).is_empty());
        assert!(rank_with(["25.8.8.8".parse().unwrap()], &phone).is_empty());
        // Tailscale on a phone hides its interface, so its address is still a route.
        assert_eq!(rank_with(["100.70.0.11".parse().unwrap()], &phone), vec!["100.70.0.11".to_string()]);
        // On the same Wi-Fi the Radmin address does not ride along behind the LAN one.
        let home = ["192.168.1.10".parse().unwrap()];
        assert_eq!(
            rank_with(["192.168.1.20".parse().unwrap(), "26.17.73.153".parse().unwrap()], &home),
            vec!["192.168.1.20".to_string()]
        );
        // A computer on Radmin VPN itself still reaches another Radmin computer.
        let radmin = ["192.168.1.10".parse().unwrap(), "26.0.0.8".parse().unwrap()];
        assert_eq!(rank_with(["26.17.73.153".parse().unwrap()], &radmin), vec!["26.17.73.153".to_string()]);
    }

    #[test]
    fn shared_overlay_drops_the_other_lan_and_keeps_wifi_first() {
        let mine = ["192.168.1.10".parse().unwrap(), "100.64.1.5".parse().unwrap()];
        let wifi: IpAddr = "192.168.1.20".parse().unwrap();
        let remote_wifi: IpAddr = "192.168.50.20".parse().unwrap();
        let tailscale: IpAddr = "100.70.0.13".parse().unwrap();
        let hamachi: IpAddr = "25.8.8.8".parse().unwrap();
        assert!(address_rank(wifi, &mine) < address_rank(tailscale, &mine));
        let both = rank_with([tailscale, wifi], &mine);
        assert_eq!(both, vec!["192.168.1.20".to_string(), "100.70.0.13".to_string()]);
        assert_eq!(rank_with([remote_wifi, tailscale, hamachi], &mine), vec!["100.70.0.13".to_string()]);
        let hamachi_only = ["25.1.1.2".parse().unwrap(), "192.168.1.5".parse().unwrap()];
        assert_eq!(
            rank_with(["192.168.9.9".parse().unwrap(), "25.8.8.8".parse().unwrap()], &hamachi_only),
            vec!["25.8.8.8".to_string()]
        );
        assert!(rank_with(["25.8.8.8".parse().unwrap()], &["100.64.1.5".parse().unwrap()]).is_empty());
    }

    #[test]
    fn same_wifi_stays_ahead_of_the_exit_node_path() {
        let phone = ["192.168.1.173".parse().unwrap()];
        let mac_lan: IpAddr = "192.168.1.140".parse().unwrap();
        let tailscale: IpAddr = "100.70.0.12".parse().unwrap();
        assert_eq!(
            rank_with([tailscale, mac_lan], &phone),
            vec!["192.168.1.140".to_string(), "100.70.0.12".to_string()]
        );
        let mac = ["192.168.1.140".parse().unwrap(), "100.64.1.5".parse().unwrap()];
        assert_eq!(
            rank_with([tailscale, "192.168.1.173".parse().unwrap()], &mac),
            vec!["192.168.1.173".to_string(), "100.70.0.12".to_string()]
        );
    }

    #[test]
    fn hidden_mesh_outranks_a_lan_on_another_subnet() {
        let phone = ["192.168.2.37".parse().unwrap()];
        let mac_lan: IpAddr = "192.168.1.140".parse().unwrap();
        let tailscale: IpAddr = "100.70.0.13".parse().unwrap();
        let ranked = rank_with([mac_lan, tailscale], &phone);
        assert_eq!(ranked, vec!["100.70.0.13".to_string(), "192.168.1.140".to_string()]);
    }

    #[test]
    fn a_mesh_candidate_is_only_a_probe_target_until_network_contact() {
        let mut discovery = LocalNetworkDiscovery::new();
        let id = Uuid::new_v4();
        let ip = Ipv4Addr::new(100, 70, 0, 11);
        discovery.set_mesh_candidates([ip, Ipv4Addr::new(192, 168, 1, 2)].into_iter());
        assert_eq!(discovery.known_addresses(), vec![ip]);
        assert!(discovery.seen.is_empty() && discovery.last_heard(&id).is_none());
        discovery.set_mesh_candidates(std::iter::empty());
        assert!(discovery.known_addresses().is_empty());
        discovery.set_mesh_candidates(std::iter::once(ip));
        let reply = encode_probe_reply(id, 54321, "Mac", "macos", "", "", &ip.to_string());
        discovery.handle_probe(&reply, SocketAddr::from((ip, OVERLAY_PORT)));
        assert!(discovery.last_heard(&id).is_some());
        assert_eq!(discovery.seen[&id].port, 54321);
    }

    #[test]
    fn probe_reply_round_trips() {
        let id = Uuid::nil();
        let packet = encode_probe_reply(id, 4312, "Mac", "macos", "abcd", "file-transfer", "100.70.0.13,192.168.1.140");
        assert!(probe_is_query(&probe_query()));
        assert!(!probe_is_query(&packet));
        let reply = decode_probe_reply(&packet).expect("reply");
        assert_eq!(reply.id, id);
        assert_eq!(reply.port, 4312);
        assert_eq!(reply.name, "Mac");
        assert_eq!(reply.platform, "macos");
        assert_eq!(reply.fingerprint, "abcd");
        assert_eq!(reply.caps, "file-transfer");
        assert_eq!(reply.addresses, "100.70.0.13,192.168.1.140");
        let query = encode_probe_packet(1, id, 4312, "Mac", "macos", "abcd", "file-transfer", "100.70.0.11");
        assert!(probe_is_query(&query));
        let heard = decode_probe_kind(&query, 1).expect("query");
        assert_eq!(heard.port, 4312);
        assert_eq!(heard.addresses, "100.70.0.11");
        assert!(decode_probe_kind(&probe_query(), 1).is_none());
        let legacy = encode_probe_reply(id, 4312, "Mac", "macos", "abcd", "file-transfer", "");
        let without_addresses = &legacy[..legacy.len() - 1];
        assert_eq!(decode_probe_reply(without_addresses).expect("legacy").addresses, "");
    }

    #[test]
    fn probe_answers_are_rate_limited_per_sender() {
        let mut budget = ReplyBudget::default();
        let now = Instant::now();
        let one: Ipv4Addr = "192.168.1.20".parse().unwrap();
        let answered = (0..1000).filter(|_| budget.allow(one, now)).count();
        assert_eq!(answered, PROBE_REPLIES_PER_SOURCE as usize, "1000 queries from one address in a second");
        let many = (0..1000u32).filter(|index| budget.allow(Ipv4Addr::from(0x0a00_0000 + index), now)).count();
        assert!(many + answered <= PROBE_REPLIES_PER_SECOND as usize);
        assert!(budget.allow(one, now + Duration::from_secs(1)), "the next second answers again");
    }

    #[test]
    fn only_local_and_mesh_senders_are_answered() {
        assert!(probe_source_allowed("192.168.1.20".parse().unwrap()));
        assert!(probe_source_allowed("10.0.0.4".parse().unwrap()));
        assert!(probe_source_allowed("100.70.0.13".parse().unwrap()), "Tailscale");
        assert!(probe_source_allowed("169.254.10.1".parse().unwrap()), "a cable between two computers");
        assert!(!probe_source_allowed("8.8.8.8".parse().unwrap()));
        assert!(!probe_source_allowed("203.0.113.9".parse().unwrap()));
        let mut discovery = LocalNetworkDiscovery::new();
        let id = Uuid::new_v4();
        let packet = encode_probe_reply(id, 4312, "Mac", "macos", "", "file-transfer", "192.168.1.140");
        discovery.handle_probe(&packet, "8.8.8.8:47622".parse().unwrap());
        assert!(discovery.seen.is_empty(), "an answer from the internet is not a device nearby");
    }

    #[test]
    fn a_copied_announcement_from_another_address_adds_no_address() {
        let mut discovery = LocalNetworkDiscovery::new();
        let id = Uuid::new_v4();
        let packet = encode_probe_reply(id, 4312, "Mac", "macos", "", "file-transfer", "192.168.1.140");
        discovery.handle_probe(&packet, "192.168.1.140:47622".parse().unwrap());
        assert!(discovery.seen.contains_key(&id));
        // Someone else on the network sends the same packet from its own address.
        discovery.handle_probe(&packet, "192.168.1.66:47622".parse().unwrap());
        assert!(!discovery.seen[&id].endpoints.iter().any(|host| host == "192.168.1.66"));
        for index in 0..50u32 {
            let forged = encode_probe_reply(id, 4312, "Mac", "macos", "", "file-transfer", &format!("10.0.{index}.1"));
            discovery.handle_probe(&forged, SocketAddr::new(Ipv4Addr::new(10, 0, index as u8, 1).into(), 47622));
        }
        assert!(discovery.seen[&id].endpoints.len() <= MAX_ENDPOINTS);
    }

    #[test]
    fn tailscale_is_asked_now_and_then_and_when_the_network_changes() {
        let start = Instant::now();
        assert!(tailscale_due(None, start, "", "192.168.1.5"));
        let asked = (1..=10).filter(|second| tailscale_due(Some(start), start + Duration::from_secs(*second), "192.168.1.5", "192.168.1.5")).count();
        assert_eq!(asked, 0, "not again within ten seconds");
        assert!(tailscale_due(Some(start), start + Duration::from_secs(2), "192.168.1.5", "192.168.1.5,100.70.0.2"), "a new address");
        assert!(tailscale_due(Some(start), start + TAILSCALE_EVERY, "192.168.1.5", "192.168.1.5"));
    }

    #[test]
    fn tailscale_status_lists_online_ipv4_peers() {
        let json = br#"{
            "Self": {"TailscaleIPs": ["100.64.0.1"]},
            "Peer": {
                "a": {"Online": true, "TailscaleIPs": ["100.70.0.13", "fd7a:115c:a1e0::1"], "CurAddr": "192.168.1.173:41641", "Endpoints": ["[fd7a:115c:a1e0::1]:41641"]},
                "b": {"Online": false, "TailscaleIPs": ["100.64.9.9"], "CurAddr": "10.1.1.1:41641"}
            }
        }"#;
        assert_eq!(
            peers_from_status(json),
            vec!["100.70.0.13".parse::<Ipv4Addr>().unwrap(), "192.168.1.173".parse::<Ipv4Addr>().unwrap()]
        );
    }
}

