//! Transports. TCP with mutual TLS 1.3 is implemented. Bluetooth, P2P and relay
//! share the trait and return Unsupported.

mod tls;

pub use tls::{fingerprint, TlsLink, TlsMaterial, TlsTransport};

use std::net::SocketAddr;
use std::time::Duration;

use nexus_protocol::{Frame, ProtocolError};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum TransportError {
    #[error("not implemented")]
    NotImplemented,
    #[error("unsupported")]
    Unsupported,
    #[error("timeout")]
    Timeout,
    #[error("{0}")]
    Protocol(#[from] ProtocolError),
    #[error("{0}")]
    Io(String),
}

pub trait Transport {
    fn name(&self) -> &'static str;
    fn listen(&mut self, addr: SocketAddr) -> Result<u16, TransportError>;
    fn connect(&mut self, addr: SocketAddr) -> Result<(), TransportError>;
    fn close(&mut self) -> Result<(), TransportError>;
}

pub struct BluetoothTransport;
pub struct P2pTransport;
pub struct RelayTransport;

impl Transport for BluetoothTransport {
    fn name(&self) -> &'static str {
        "bluetooth"
    }
    fn listen(&mut self, _: SocketAddr) -> Result<u16, TransportError> {
        Err(TransportError::Unsupported)
    }
    fn connect(&mut self, _: SocketAddr) -> Result<(), TransportError> {
        Err(TransportError::Unsupported)
    }
    fn close(&mut self) -> Result<(), TransportError> {
        Ok(())
    }
}

impl Transport for P2pTransport {
    fn name(&self) -> &'static str {
        "p2p"
    }
    fn listen(&mut self, _: SocketAddr) -> Result<u16, TransportError> {
        Err(TransportError::Unsupported)
    }
    fn connect(&mut self, _: SocketAddr) -> Result<(), TransportError> {
        Err(TransportError::Unsupported)
    }
    fn close(&mut self) -> Result<(), TransportError> {
        Ok(())
    }
}

impl Transport for RelayTransport {
    fn name(&self) -> &'static str {
        "relay"
    }
    fn listen(&mut self, _: SocketAddr) -> Result<u16, TransportError> {
        Err(TransportError::Unsupported)
    }
    fn connect(&mut self, _: SocketAddr) -> Result<(), TransportError> {
        Err(TransportError::Unsupported)
    }
    fn close(&mut self) -> Result<(), TransportError> {
        Ok(())
    }
}

pub const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
pub const PAIR_TIMEOUT: Duration = Duration::from_secs(120);
pub const STALL_TIMEOUT: Duration = Duration::from_secs(30);

pub async fn read_frame(link: &mut TlsLink) -> Result<Frame, TransportError> {
    match tokio::time::timeout(STALL_TIMEOUT, link.read_frame()).await {
        Ok(result) => result,
        Err(_) => Err(TransportError::Timeout),
    }
}

pub async fn write_frame(link: &mut TlsLink, frame: Frame) -> Result<(), TransportError> {
    link.write_frame(frame).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::SocketAddr;

    #[test]
    fn unused_transports_are_unsupported() {
        let addr: SocketAddr = "127.0.0.1:0".parse().unwrap();
        assert!(matches!(BluetoothTransport.listen(addr), Err(TransportError::Unsupported)));
        assert!(matches!(P2pTransport.connect(addr), Err(TransportError::Unsupported)));
        assert!(matches!(RelayTransport.listen(addr), Err(TransportError::Unsupported)));
    }
}
