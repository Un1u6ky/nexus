//! Discovery providers. BLE is a platform concern: this crate only defines the slot and returns Unsupported.

use std::collections::BTreeMap;
use std::net::{IpAddr, Ipv4Addr, UdpSocket};

use thiserror::Error;
use uuid::Uuid;

pub const SERVICE_TYPE: &str = "_nexus._tcp.local.";

#[derive(Debug, Error)]
pub enum DiscoveryError {
    #[error("not implemented")]
    NotImplemented,
    #[error("unsupported")]
    Unsupported,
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
    pub relay_port: u16,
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

/// Platform Bluetooth stacks implement this later. The Rust core does not pretend to scan.
pub struct BluetoothDiscovery;

impl DiscoveryProvider for BluetoothDiscovery {
    fn name(&self) -> &'static str {
        "bluetooth"
    }
    fn start(&mut self) -> Result<(), DiscoveryError> {
        Err(DiscoveryError::Unsupported)
    }
    fn stop(&mut self) -> Result<(), DiscoveryError> {
        Ok(())
    }
    fn poll(&mut self) -> Result<Vec<DiscoveredPeer>, DiscoveryError> {
        Err(DiscoveryError::Unsupported)
    }
}

struct Advertisement {
    instance: String,
    port: u16,
    txt: Vec<(String, String)>,
    host: String,
}

pub struct LocalNetworkDiscovery {
    daemon: Option<mdns_sd::ServiceDaemon>,
    browse: Option<mdns_sd::Receiver<mdns_sd::ServiceEvent>>,
    seen: BTreeMap<Uuid, DiscoveredPeer>,
    names: BTreeMap<String, Uuid>,
    ad: Option<Advertisement>,
}

impl LocalNetworkDiscovery {
    pub fn new() -> Self {
        Self {
            daemon: None,
            browse: None,
            seen: BTreeMap::new(),
            names: BTreeMap::new(),
            ad: None,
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

    /// Publish every Wi-Fi and Ethernet address. Each one is announced only
    /// on the interface that owns it, so a computer with both is visible on
    /// both. The default route alone hides the machine from the other LAN.
    /// Cellular, tunnels, bridges and link-local addresses stay out: the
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
        let pairs: Vec<(&str, &str)> = txt.iter().map(|(key, value)| (key.as_str(), value.as_str())).collect();
        let info = mdns_sd::ServiceInfo::new(SERVICE_TYPE, &instance, &format!("{instance}.local."), &host, port, &pairs[..])
            .map_err(|e| DiscoveryError::Io(e.to_string()))?;
        let Some(daemon) = &self.daemon else {
            return Err(DiscoveryError::Io("discovery is not started".into()));
        };
        daemon.register(info).map_err(|e| DiscoveryError::Io(e.to_string()))?;
        if let Some(ad) = &mut self.ad {
            ad.host = host;
        }
        Ok(())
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
        Ok(())
    }

    fn stop(&mut self) -> Result<(), DiscoveryError> {
        if let Some(daemon) = self.daemon.take() {
            let _ = daemon.shutdown();
        }
        self.browse = None;
        Ok(())
    }

    fn poll(&mut self) -> Result<Vec<DiscoveredPeer>, DiscoveryError> {
        let _ = self.refresh_advertisement();
        let Some(browse) = &self.browse else {
            return Ok(Vec::new());
        };
        while let Ok(event) = browse.try_recv() {
            match event {
                mdns_sd::ServiceEvent::ServiceResolved(info) => {
                    if let Some(peer) = peer_from_info(&info) {
                        self.names.insert(info.get_fullname().to_string(), peer.device_id);
                        self.seen.insert(peer.device_id, peer);
                    }
                }
                mdns_sd::ServiceEvent::ServiceRemoved(_, fullname) => {
                    if let Some(id) = self.names.remove(&fullname) {
                        self.seen.remove(&id);
                    }
                }
                _ => {}
            }
        }
        Ok(self.seen.values().cloned().collect())
    }
}

fn peer_from_info(info: &mdns_sd::ServiceInfo) -> Option<DiscoveredPeer> {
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
    let endpoints = rank_addresses(info.get_addresses().iter().copied());
    let host = endpoints.first().cloned().unwrap_or_default();
    let relay_port = props.get("rport").and_then(|p| p.val_str().parse().ok()).unwrap_or(0);
    Some(DiscoveredPeer {
        device_id,
        name,
        platform,
        host,
        endpoints,
        relay_port,
        fingerprint,
        port: info.get_port(),
        capabilities: caps,
        source: DiscoverySource::LocalNetwork,
    })
}

/// Prefer an IPv4 address on the same subnet as this computer. A HashSet of
/// mDNS addresses is unordered, so the first one is often an unreachable IPv6.
/// When a same-subnet address exists, the others are dropped: connecting to
/// cellular, a bridge, or IPv6 and then reporting that last failure is what
/// surfaces as "No route to host (os error 65)".
pub fn rank_addresses(addresses: impl IntoIterator<Item = IpAddr>) -> Vec<String> {
    let mine: Vec<Ipv4Addr> = lan_ipv4s().iter().filter_map(|host| host.parse().ok()).collect();
    rank_with(addresses, &mine)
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
    let same = ips.iter().any(|ip| matches!(ip, IpAddr::V4(v4) if on_subnet(*v4, mine)));
    if same {
        ips.retain(|ip| matches!(ip, IpAddr::V4(v4) if on_subnet(*v4, mine)));
    }
    ips.into_iter().map(|ip| ip.to_string()).collect()
}

fn address_rank(ip: IpAddr, mine: &[Ipv4Addr]) -> u8 {
    match ip {
        IpAddr::V4(v4) if v4.is_loopback() => 90,
        IpAddr::V4(v4) if v4.is_link_local() => 70,
        IpAddr::V4(v4) if on_subnet(v4, mine) => 0,
        IpAddr::V4(v4) if v4.is_private() => 15,
        IpAddr::V4(_) => 30,
        IpAddr::V6(v6) if v6.is_loopback() => 95,
        IpAddr::V6(v6) if (v6.segments()[0] & 0xffc0) == 0xfe80 => 80,
        IpAddr::V6(_) => 40,
    }
}

fn on_subnet(addr: Ipv4Addr, locals: &[Ipv4Addr]) -> bool {
    locals.iter().any(|local| same_subnet(addr, *local))
}

fn same_subnet(left: Ipv4Addr, right: Ipv4Addr) -> bool {
    let left = u32::from(left);
    let right = u32::from(right);
    (left & 0xffff_ff00) == (right & 0xffff_ff00)
}

pub fn local_ipv4() -> String {
    let interfaces = lan_ipv4s();
    let route = default_route_ipv4();
    if interfaces.iter().any(|ip| ip == &route) {
        return route;
    }
    interfaces.into_iter().next().unwrap_or(route)
}

/// Wi-Fi and Ethernet only. Cellular, VPN tunnels, USB bridges and link-local
/// addresses are reachable from this machine and unreachable from the peer.
fn lan_ipv4s() -> Vec<String> {
    let Ok(list) = if_addrs::get_if_addrs() else {
        return Vec::new();
    };
    let mut primary = Vec::new();
    let mut extra = Vec::new();
    for iface in list {
        if iface.is_loopback() || !lan_interface(&iface.name) {
            continue;
        }
        let IpAddr::V4(addr) = iface.ip() else {
            continue;
        };
        if !usable_lan(addr) {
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

fn default_route_ipv4() -> String {
    let socket = match UdpSocket::bind("0.0.0.0:0") {
        Ok(socket) => socket,
        Err(_) => return "127.0.0.1".into(),
    };
    if socket.connect("8.8.8.8:80").is_err() {
        return "127.0.0.1".into();
    }
    socket.local_addr().map(|addr| addr.ip().to_string()).unwrap_or_else(|_| "127.0.0.1".into())
}

fn usable_lan(addr: Ipv4Addr) -> bool {
    addr.is_private() && !addr.is_loopback() && !addr.is_link_local() && !addr.is_unspecified()
}

fn lan_interface(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    if name == "lo" || (name.starts_with("lo") && name.chars().nth(2).is_some_and(|c| c.is_ascii_digit())) {
        return false;
    }
    if name == "ap" || (name.starts_with("ap") && name.chars().nth(2).is_some_and(|c| c.is_ascii_digit())) {
        return false;
    }
    const SKIP: &[&str] = &["awdl", "llw", "utun", "ipsec", "pdp_ip", "bridge", "gif", "stf", "vmnet", "anpi", "pktap"];
    if SKIP.iter().any(|prefix| name.starts_with(prefix)) {
        return false;
    }
    const TUNNEL: &[&str] = &[
        "tun",
        "tap",
        "vpn",
        "tailscale",
        "wintun",
        "zerotier",
        "wireguard",
        "nordlynx",
        "hamachi",
        "vethernet",
        "hyper-v",
        "wsl",
        "docker",
        "vbox",
        "vmware",
    ];
    !TUNNEL.iter().any(|needle| name.contains(needle))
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

    #[test]
    fn bluetooth_provider_is_unsupported() {
        let mut ble = BluetoothDiscovery;
        assert!(matches!(ble.start(), Err(DiscoveryError::Unsupported)));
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
                relay_port: 0,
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
                relay_port: 0,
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
    fn virtual_interfaces_are_not_advertised() {
        assert!(lan_interface("en0"));
        assert!(lan_interface("en1"));
        assert!(lan_interface("Ethernet"));
        assert!(lan_interface("Local Area Connection"));
        assert!(lan_interface("Wi-Fi"));
        assert!(!lan_interface("lo0"));
        assert!(!lan_interface("awdl0"));
        assert!(!lan_interface("utun0"));
        assert!(!lan_interface("pdp_ip0"));
        assert!(!lan_interface("bridge100"));
        assert!(!lan_interface("ap1"));
        assert!(!lan_interface("llw0"));
        assert!(!lan_interface("MantaRay Tun"));
        assert!(!lan_interface("Tailscale"));
        assert!(!lan_interface("vEthernet (Default Switch)"));
        assert!(!lan_interface("Radmin VPN"));
    }
}
