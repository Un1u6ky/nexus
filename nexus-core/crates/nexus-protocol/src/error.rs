use thiserror::Error;

#[derive(Debug, Error, PartialEq, Eq)]
pub enum ProtocolError {
    #[error("bad magic")]
    BadMagic,
    #[error("unsupported protocol version")]
    BadVersion,
    #[error("payload exceeds the limit")]
    TooLarge,
    #[error("truncated frame")]
    Truncated,
    #[error("unknown message type {0}")]
    UnknownType(u16),
    #[error("malformed payload")]
    Malformed,
    #[error("signature rejected")]
    BadSignature,
    #[error("{0}")]
    Message(String),
}
