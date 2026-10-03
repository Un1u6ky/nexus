//! Discovery providers. BLE is a platform concern: this crate only defines the slot and returns Unsupported.

use std::collections::BTreeMap;
use std::net::UdpSocket;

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
    let host = info
        .get_addresses()
        .iter()
        .next()
        .map(|a| a.to_string())
        .unwrap_or_else(|| "127.0.0.1".into());
    Some(DiscoveredPeer {
        device_id,
        name,
        platform,
        host,
        fingerprint,
        port: info.get_port(),
        capabilities: caps,
        source: DiscoverySource::LocalNetwork,
    })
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
                fingerprint: "aa".into(),
                capabilities: vec!["file-transfer".into()],
                source: DiscoverySource::LocalNetwork,
            }],
        );
        assert_eq!(map.len(), 1);
        assert_eq!(map[&id].name, "b");
    }
}
