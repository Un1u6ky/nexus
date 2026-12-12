//! NXS1 transport over TCP with mutual TLS 1.3.
// Wire bodies and C calls carry many plain fields, and each platform branch under `cfg` ends in its own `return`.
#![allow(clippy::needless_return)]

mod tls;

pub use tls::{fingerprint, TlsLink, TlsMaterial, TlsTransport, STALLED_WRITE, WRITE_TIMEOUT};

use std::time::Duration;

use nexus_protocol::{Frame, ProtocolError};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum TransportError {
    #[error("timeout")]
    Timeout,
    #[error("{0}")]
    Protocol(#[from] ProtocolError),
    #[error("{0}")]
    Io(String),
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
