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

pub struct LocalNetworkDiscovery {
    daemon: Option<mdns_sd::ServiceDaemon>,
    browse: Option<mdns_sd::Receiver<mdns_sd::ServiceEvent>>,
    seen: BTreeMap<Uuid, DiscoveredPeer>,
    names: BTreeMap<String, Uuid>,
}

impl LocalNetworkDiscovery {
    pub fn new() -> Self {
        Self {
            daemon: None,
            browse: None,
            seen: BTreeMap::new(),
            names: BTreeMap::new(),
        }
    }

    pub fn advertise(
        &self,
        instance: &str,
        port: u16,
        txt: &[(&str, &str)],
    ) -> Result<(), DiscoveryError> {
        let Some(daemon) = &self.daemon else {
            return Err(DiscoveryError::Io("discovery is not started".into()));
        };
        let host = local_ipv4();
        let info = mdns_sd::ServiceInfo::new(SERVICE_TYPE, instance, &format!("{instance}.local."), &host, port, txt)
            .map_err(|e| DiscoveryError::Io(e.to_string()))?
            .enable_addr_auto();
        daemon.register(info).map_err(|e| DiscoveryError::Io(e.to_string()))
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
pub fn rank_addresses(addresses: impl IntoIterator<Item = IpAddr>) -> Vec<String> {
    let mine = local_ipv4().parse::<Ipv4Addr>().ok().filter(|ip| !ip.is_loopback());
    rank_with(addresses, mine)
}

fn rank_with(addresses: impl IntoIterator<Item = IpAddr>, mine: Option<Ipv4Addr>) -> Vec<String> {
    let mut ips: Vec<IpAddr> = addresses.into_iter().filter(|ip| !ip.is_unspecified()).collect();
    ips.sort_by_key(|ip| address_rank(*ip, mine));
    ips.dedup();
    if ips.iter().any(|ip| !ip.is_loopback()) {
        ips.retain(|ip| !ip.is_loopback());
    }
    ips.into_iter().map(|ip| ip.to_string()).collect()
}

fn address_rank(ip: IpAddr, mine: Option<Ipv4Addr>) -> u8 {
    match ip {
        IpAddr::V4(v4) if v4.is_loopback() => 90,
        IpAddr::V4(v4) if v4.is_link_local() => 70,
        IpAddr::V4(v4) if mine.is_some_and(|local| same_subnet(v4, local)) => 0,
        IpAddr::V4(v4) if v4.is_private() => 15,
        IpAddr::V4(_) => 30,
        IpAddr::V6(v6) if v6.is_loopback() => 95,
        IpAddr::V6(v6) if (v6.segments()[0] & 0xffc0) == 0xfe80 => 80,
        IpAddr::V6(_) => 40,
    }
}

fn same_subnet(left: Ipv4Addr, right: Ipv4Addr) -> bool {
    let left = u32::from(left);
    let right = u32::from(right);
    (left & 0xffff_ff00) == (right & 0xffff_ff00)
}

pub fn local_ipv4() -> String {
    let socket = match UdpSocket::bind("0.0.0.0:0") {
        Ok(socket) => socket,
        Err(_) => return "127.0.0.1".into(),
    };
    if socket.connect("8.8.8.8:80").is_err() {
        return "127.0.0.1".into();
    }
    socket.local_addr().map(|a| a.ip().to_string()).unwrap_or_else(|_| "127.0.0.1".into())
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
        assert!(address_rank(lan, Some(mine)) < address_rank(other, Some(mine)));
        assert!(address_rank(other, Some(mine)) < address_rank(v6, Some(mine)));
        let ranked = rank_with([v6, other, lan, "127.0.0.1".parse().unwrap()], Some(mine));
        assert_eq!(ranked.first().map(String::as_str), Some("192.168.2.52"));
        assert!(!ranked.iter().any(|host| host == "127.0.0.1"));
    }
}
