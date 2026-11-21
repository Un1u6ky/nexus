//! Streaming file transfer helpers. The session driver lives in `nexus-core`.

use std::fs::File;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};

use sha2::{Digest, Sha256};
use thiserror::Error;

pub const CHUNK: usize = 64 * 1024;
pub const MAX_FILES: u32 = 100_000;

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

pub struct OutgoingItem {
    pub relative: String,
    pub path: PathBuf,
    pub directory: bool,
}

pub fn collect_tree(path: &Path) -> Result<Vec<OutgoingItem>, TransferError> {
    let meta = std::fs::symlink_metadata(path).map_err(|e| TransferError::Io(e.to_string()))?;
    if meta.file_type().is_symlink() {
        return Err(TransferError::BadName);
    }
    if meta.is_file() {
        let name = path.file_name().and_then(|s| s.to_str()).unwrap_or("file");
        return Ok(vec![OutgoingItem {
            relative: name.to_string(),
            path: path.to_path_buf(),
            directory: false,
        }]);
    }
    if !meta.is_dir() {
        return Err(TransferError::BadName);
    }
    let root = path.file_name().and_then(|s| s.to_str()).filter(|s| !s.is_empty()).unwrap_or("folder");
    let mut items = Vec::new();
    walk_dir(path, root, &mut items)?;
    if items.len() > MAX_FILES as usize {
        return Err(TransferError::Io("too many files".into()));
    }
    Ok(items)
}

fn walk_dir(dir: &Path, relative: &str, items: &mut Vec<OutgoingItem>) -> Result<(), TransferError> {
    items.push(OutgoingItem {
        relative: relative.to_string(),
        path: dir.to_path_buf(),
        directory: true,
    });
    let mut children: Vec<_> = std::fs::read_dir(dir).map_err(|e| TransferError::Io(e.to_string()))?.collect();
    children.sort_by_key(|entry| entry.as_ref().ok().map(|e| e.file_name()));
    for entry in children {
        let entry = entry.map_err(|e| TransferError::Io(e.to_string()))?;
        let file_type = entry.file_type().map_err(|e| TransferError::Io(e.to_string()))?;
        if file_type.is_symlink() {
            continue;
        }
        let name = entry.file_name();
        let name = name.to_str().ok_or(TransferError::BadName)?;
        if name.contains('\0') || name == "." || name == ".." {
            return Err(TransferError::BadName);
        }
        let child = format!("{relative}/{name}");
        if file_type.is_dir() {
            walk_dir(&entry.path(), &child, items)?;
        } else if file_type.is_file() {
            items.push(OutgoingItem {
                relative: child,
                path: entry.path(),
                directory: false,
            });
        }
    }
    Ok(())
}

pub fn bundle_hash(parts: &[String]) -> String {
    if parts.len() == 1 {
        return parts[0].clone();
    }
    let mut hasher = Sha256::new();
    for part in parts {
        hasher.update(part.as_bytes());
        hasher.update(b"\n");
    }
    hex::encode(hasher.finalize())
}

pub fn sanitize_relative(name: &str, directory: &Path) -> Result<PathBuf, TransferError> {
    if name.is_empty() || name.len() > 1024 || name.chars().any(|c| c.is_control() || c == '\0') {
        return Err(TransferError::BadName);
    }
    let mut dest = directory.to_path_buf();
    let mut parts = 0u32;
    for raw in name.split(['/', '\\']) {
        if raw.is_empty() || raw == "." {
            continue;
        }
        if raw == ".." {
            return Err(TransferError::BadName);
        }
        let stem = Path::new(raw).file_stem().and_then(|s| s.to_str()).unwrap_or("");
        let reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "LPT1", "LPT2"];
        if reserved.iter().any(|r| stem.eq_ignore_ascii_case(r)) {
            return Err(TransferError::BadName);
        }
        dest.push(raw);
        parts += 1;
    }
    if parts == 0 {
        return Err(TransferError::BadName);
    }
    Ok(dest)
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

/// `path`, or the first `name (n).ext` that is free. After 10 000 taken names there is no free one.
pub fn unique_path(path: PathBuf) -> Result<PathBuf, TransferError> {
    if !path.exists() {
        return Ok(path);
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
            return Ok(candidate);
        }
    }
    Err(TransferError::Io("every name for this file is taken".into()))
}

/// Moves a finished file from `partial` to `dest`, or to the first free `name (n).ext`, and never over a file
/// that is already there: two transfers of one name at once, or a file saved between the check and the move,
/// used to be replaced. A hard link claims the name only if it is free; a file system without hard links
/// (FAT, some phone storage) checks the name and then renames.
pub fn place_file(partial: &Path, dest: &Path) -> Result<PathBuf, TransferError> {
    for _ in 0..16 {
        let target = unique_path(dest.to_path_buf())?;
        match std::fs::hard_link(partial, &target) {
            Ok(()) => {
                let _ = std::fs::remove_file(partial);
                return Ok(target);
            }
            Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(_) => {
                if target.exists() {
                    continue;
                }
                std::fs::rename(partial, &target).map_err(|e| TransferError::Io(e.to_string()))?;
                return Ok(target);
            }
        }
    }
    Err(TransferError::Io("every name for this file is taken".into()))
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
        // On disk before it is shown as received: a power cut otherwise could leave an empty "finished" file.
        self.file.sync_all().map_err(|e| TransferError::Io(e.to_string()))?;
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
        assert!(sanitize_relative("../secret", dir).is_err());
        assert!(sanitize_relative("Album/../secret", dir).is_err());
        assert_eq!(sanitize_relative("Album/a.txt", dir).unwrap(), dir.join("Album").join("a.txt"));
    }

    #[test]
    fn a_finished_file_never_replaces_one_already_there() {
        let dir = std::env::temp_dir().join(format!("nexus-place-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let dest = dir.join("photo.jpg");
        std::fs::write(&dest, b"first").unwrap();
        let partial = dir.join(".t.0.nexuspart");
        std::fs::write(&partial, b"second").unwrap();
        let placed = place_file(&partial, &dest).unwrap();
        assert_eq!(placed, dir.join("photo (2).jpg"));
        assert_eq!(std::fs::read(&dest).unwrap(), b"first");
        assert_eq!(std::fs::read(&placed).unwrap(), b"second");
        assert!(!partial.exists());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn streaming_hash_matches_buffer() {
        let dir = std::env::temp_dir().join(format!("nexus-hash-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("a.bin");
        let bytes = vec![1u8, 2, 3, 4, 5];
        std::fs::write(&path, &bytes).unwrap();
        let (_n, hex) = hash_file(&path).unwrap();
        assert_eq!(hex, sha256_hex(&bytes));
        let _ = std::fs::remove_dir_all(dir);
    }
}
