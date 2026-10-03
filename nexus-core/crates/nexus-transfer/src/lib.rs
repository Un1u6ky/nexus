//! Streaming file transfer helpers. The session driver lives in `nexus-core`.

use std::fs::File;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};

use sha2::{Digest, Sha256};
use thiserror::Error;
use uuid::Uuid;

pub const CHUNK: usize = 64 * 1024;
pub const MAX_FILES: u32 = 64;

#[derive(Debug, Error, PartialEq, Eq)]
pub enum TransferError {
    #[error("not implemented")]
    NotImplemented,
    #[error("unsupported")]
    Unsupported,
    #[error("invalid file name")]
    BadName,
    #[error("hash mismatch")]
    HashMismatch,
    #[error("cancelled")]
    Cancelled,
    #[error("{0}")]
    Io(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    Pending,
    Connecting,
    Transferring,
    Completed,
    Cancelled,
    Failed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransferEvent {
    Connect,
    Begin,
    Progress,
    Complete,
    Cancel,
    Fail,
}

impl Phase {
    pub fn apply(self, event: TransferEvent) -> Result<Self, TransferError> {
        use Phase::*;
        use TransferEvent::*;
        let next = match (self, event) {
            (Pending, Connect) => Connecting,
            (Connecting, Begin) => Transferring,
            (Transferring, Progress) => Transferring,
            (Transferring, Complete) => Completed,
            (Pending | Connecting | Transferring, Cancel) => Cancelled,
            (Pending | Connecting | Transferring, Fail) => Failed,
            _ => return Err(TransferError::Unsupported),
        };
        Ok(next)
    }

    pub fn is_terminal(self) -> bool {
        matches!(self, Self::Completed | Self::Cancelled | Self::Failed)
    }
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

pub fn hash_file(path: &Path) -> Result<(u64, String), TransferError> {
    let mut file = File::open(path).map_err(|e| TransferError::Io(e.to_string()))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; CHUNK];
    let mut total = 0u64;
    loop {
        let n = file.read(&mut buf).map_err(|e| TransferError::Io(e.to_string()))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        total += n as u64;
    }
    Ok((total, hex::encode(hasher.finalize())))
}

pub fn sanitize_filename(name: &str, directory: &Path) -> Result<PathBuf, TransferError> {
    if name.is_empty() || name.len() > 255 {
        return Err(TransferError::BadName);
    }
    if name.chars().any(|c| c.is_control() || c == '/' || c == '\\' || c == '\0') {
        return Err(TransferError::BadName);
    }
    let path = Path::new(name);
    if path.components().any(|c| !matches!(c, Component::Normal(_))) {
        return Err(TransferError::BadName);
    }
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("");
    let reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "LPT1", "LPT2"];
    if reserved.iter().any(|r| stem.eq_ignore_ascii_case(r)) {
        return Err(TransferError::BadName);
    }
    let dest = directory.join(path);
    if !dest.starts_with(directory) {
        return Err(TransferError::BadName);
    }
    Ok(dest)
}

pub fn unique_path(path: PathBuf) -> PathBuf {
    if !path.exists() {
        return path;
    }
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("file");
    let ext = path.extension().and_then(|s| s.to_str()).unwrap_or("");
    let parent = path.parent().unwrap_or(Path::new("."));
    for n in 2..10_000 {
        let candidate = if ext.is_empty() {
            parent.join(format!("{stem} ({n})"))
        } else {
            parent.join(format!("{stem} ({n}).{ext}"))
        };
        if !candidate.exists() {
            return candidate;
        }
    }
    path
}

pub fn partial_path(directory: &Path, transfer_id: Uuid, index: u32) -> PathBuf {
    directory.join(format!(".{transfer_id}.{index}.partial"))
}

pub struct ChunkWriter {
    file: File,
    hasher: Sha256,
    pub written: u64,
    expected: u64,
}

impl ChunkWriter {
    pub fn create(path: &Path, expected: u64) -> Result<Self, TransferError> {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).map_err(|e| TransferError::Io(e.to_string()))?;
        }
        Ok(Self {
            file: File::create(path).map_err(|e| TransferError::Io(e.to_string()))?,
            hasher: Sha256::new(),
            written: 0,
            expected,
        })
    }

    pub fn write(&mut self, offset: u64, data: &[u8]) -> Result<(), TransferError> {
        if offset != self.written || self.written + data.len() as u64 > self.expected {
            return Err(TransferError::Io("chunk out of order".into()));
        }
        self.file.write_all(data).map_err(|e| TransferError::Io(e.to_string()))?;
        self.hasher.update(data);
        self.written += data.len() as u64;
        Ok(())
    }

    pub fn finish(self, expected_hex: &str) -> Result<String, TransferError> {
        if self.written != self.expected {
            return Err(TransferError::HashMismatch);
        }
        let hex = hex::encode(self.hasher.finalize());
        if !hex.eq_ignore_ascii_case(expected_hex) {
            return Err(TransferError::HashMismatch);
        }
        Ok(hex)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legal_and_illegal_transitions() {
        let mut phase = Phase::Pending;
        phase = phase.apply(TransferEvent::Connect).unwrap();
        phase = phase.apply(TransferEvent::Begin).unwrap();
        phase = phase.apply(TransferEvent::Progress).unwrap();
        assert!(phase.apply(TransferEvent::Connect).is_err());
        phase = phase.apply(TransferEvent::Cancel).unwrap();
        assert!(phase.apply(TransferEvent::Complete).is_err());
        assert!(Phase::Connecting.apply(TransferEvent::Fail).unwrap().is_terminal());
    }

    #[test]
    fn sanitizer_rejects_traversal_and_reserved() {
        let dir = Path::new("/tmp/nexus-in");
        assert!(sanitize_filename("../../some/file", dir).is_err());
        assert!(sanitize_filename("..\\file", dir).is_err());
        assert!(sanitize_filename("CON", dir).is_err());
        assert!(sanitize_filename("ok.txt", dir).is_ok());
    }

    #[test]
    fn streaming_hash_matches_buffer() {
        let dir = std::env::temp_dir().join(format!("nexus-hash-{}", Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("a.bin");
        let bytes = vec![1u8, 2, 3, 4, 5];
        std::fs::write(&path, &bytes).unwrap();
        let (_n, hex) = hash_file(&path).unwrap();
        assert_eq!(hex, sha256_hex(&bytes));
        let _ = std::fs::remove_dir_all(dir);
    }
}
