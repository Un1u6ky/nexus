use thiserror::Error;

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum NexusError {
    #[error("not implemented")]
    NotImplemented,
    #[error("unsupported")]
    Unsupported,
    #[error("permission required: {feature} needs {permission}")]
    PermissionRequired { feature: String, permission: String },
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("{0}")]
    Io(String),
    #[error("protocol: {0}")]
    Protocol(String),
    #[error("rejected")]
    Rejected,
    #[error("cancelled")]
    Cancelled,
    #[error("timeout")]
    Timeout,
    #[error("hash mismatch")]
    HashMismatch,
}
