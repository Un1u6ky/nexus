//! Streaming file transfer helpers. The session driver lives in `nexus-core`.

use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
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

#[derive(Clone)]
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

/// The path inside `directory` where a received file or folder named `name` goes. `name` uses `/` or `\\` between
/// folders. A part is cleaned for this system (`clean_part`), and the result always stays inside `directory`.
pub fn sanitize_relative(name: &str, directory: &Path) -> Result<PathBuf, TransferError> {
    sanitize_relative_for(name, directory, cfg!(windows))
}

fn sanitize_relative_for(name: &str, directory: &Path, windows: bool) -> Result<PathBuf, TransferError> {
    if name.is_empty() || name.len() > 1024 || name.chars().any(|c| c.is_control() || c == '\0') {
        return Err(TransferError::BadName);
    }
    let mut dest = directory.to_path_buf();
    let mut parts = 0u32;
    for raw in name.split(['/', '\\']) {
        let Some(part) = clean_part(raw, windows)? else {
            continue;
        };
        // One plain name, nothing else: a drive (`C:`), a root, or `\\?\` would replace the whole path on push.
        let mut components = Path::new(&part).components();
        if !matches!((components.next(), components.next()), (Some(Component::Normal(_)), None)) {
            return Err(TransferError::BadName);
        }
        dest.push(&part);
        parts += 1;
    }
    if parts == 0 || !dest.starts_with(directory) {
        return Err(TransferError::BadName);
    }
    Ok(dest)
}

/// One part of a received name, made safe for this system. `None` skips an empty part or `.`; `..` is refused.
/// On Windows a name from a Mac or a phone may hold what Windows reads as something else: `C:` names a drive and
/// replaced the whole save path, `a.txt:x` writes into a hidden stream of `a.txt`, `COM3` opens a port, and a
/// trailing dot or space is dropped, so `name.` lands on `name`. Those characters become `_`, the trailing dots
/// and spaces go, and a device name gets a `_` in front. Elsewhere such names are ordinary and stay as they are.
pub fn clean_part(raw: &str, windows: bool) -> Result<Option<String>, TransferError> {
    if raw.is_empty() || raw == "." {
        return Ok(None);
    }
    if raw == ".." {
        return Err(TransferError::BadName);
    }
    if !windows {
        return Ok(Some(raw.to_string()));
    }
    let mut part: String = raw.chars().map(|c| if matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*') { '_' } else { c }).collect();
    while part.ends_with('.') || part.ends_with(' ') {
        part.pop();
    }
    if part.is_empty() {
        part.push('_');
    }
    if windows_device(&part) {
        part.insert(0, '_');
    }
    Ok(Some(part))
}

/// Whether Windows opens a device for this name: `CON`, `PRN`, `AUX`, `NUL`, `CONIN$`, `CONOUT$`, `COM0`–`COM9`,
/// `LPT0`–`LPT9` (with the superscript digits too), with or without an extension.
fn windows_device(part: &str) -> bool {
    let stem = part.split('.').next().unwrap_or(part).trim_end_matches(' ').to_ascii_uppercase();
    if matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$") {
        return true;
    }
    let (Some(prefix), Some(last)) = (stem.get(..3), stem.chars().nth(3)) else {
        return false;
    };
    stem.chars().count() == 4 && matches!(prefix, "COM" | "LPT") && (last.is_ascii_digit() || matches!(last, '\u{b9}' | '\u{b2}' | '\u{b3}'))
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
    if windows_device(name) {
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

    /// Continues a partial file, hashing the bytes already on disk so the
    /// finished hash still covers the whole file. The caller's writing must
    /// continue at `written`.
    pub fn resume(path: &Path, expected: u64, written: u64) -> Result<Self, TransferError> {
        if written > expected {
            return Err(TransferError::Io("partial file is longer than expected".into()));
        }
        let mut file = OpenOptions::new()
            .read(true)
            .write(true)
            .open(path)
            .map_err(|e| TransferError::Io(e.to_string()))?;
        let mut hasher = Sha256::new();
        let mut buf = [0u8; CHUNK];
        let mut left = written;
        while left > 0 {
            let want = usize::try_from(left.min(CHUNK as u64)).unwrap_or(CHUNK);
            let n = file.read(&mut buf[..want]).map_err(|e| TransferError::Io(e.to_string()))?;
            if n == 0 {
                return Err(TransferError::Io("partial file is shorter than expected".into()));
            }
            hasher.update(&buf[..n]);
            left -= n as u64;
        }
        file.seek(SeekFrom::Start(written)).map_err(|e| TransferError::Io(e.to_string()))?;
        Ok(Self {
            file,
            hasher,
            written,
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
        assert!(sanitize_filename("COM3.txt", dir).is_err());
        assert!(sanitize_filename("ok.txt", dir).is_ok());
        assert!(sanitize_relative("../secret", dir).is_err());
        assert!(sanitize_relative("Album/../secret", dir).is_err());
        assert_eq!(sanitize_relative("Album/a.txt", dir).unwrap(), dir.join("Album").join("a.txt"));
    }

    #[test]
    fn names_windows_reads_as_something_else_are_cleaned_for_windows() {
        let clean = |raw: &str| clean_part(raw, true).unwrap().unwrap();
        assert_eq!(clean("C:"), "C_", "a drive");
        assert_eq!(clean("C:evil.exe"), "C_evil.exe");
        assert_eq!(clean("a.txt:hidden"), "a.txt_hidden", "an NTFS stream");
        assert_eq!(clean("what?.txt"), "what_.txt");
        assert_eq!(clean("name."), "name", "a trailing dot");
        assert_eq!(clean("name . "), "name");
        assert_eq!(clean("..."), "_");
        for device in ["COM3", "com9.txt", "LPT3", "LPT9.log", "CONIN$", "conout$", "NUL", "aux.tar.gz", "COM\u{b9}"] {
            assert!(clean(device).starts_with('_'), "{device} opens a device");
        }
        for plain in ["COM10", "Console.txt", "LPT", "report.pdf", "Фото 😀.jpg"] {
            assert_eq!(clean(plain), plain);
        }
        assert!(clean_part("..", true).is_err());
        assert_eq!(clean_part("a:b", false).unwrap().as_deref(), Some("a:b"), "a Mac keeps its own names");
    }

    #[test]
    fn a_windows_path_in_a_name_stays_inside_the_folder() {
        let dir = Path::new("/tmp/nexus-in");
        for name in ["C:x", "C:/Windows/x", "\\\\?\\C:\\x", "\\\\.\\pipe\\x", "a:b", "x.", "COM3", "Album/COM3/a.txt"] {
            let path = sanitize_relative_for(name, dir, true).unwrap();
            assert!(path.starts_with(dir), "{name} -> {}", path.display());
            assert!(!path.to_string_lossy()[dir.as_os_str().len()..].contains(':'), "{name} -> {}", path.display());
        }
        assert!(sanitize_relative_for("../x", dir, true).is_err());
        assert!(sanitize_relative_for("a/../../x", dir, false).is_err());
    }

    /// On Windows itself: `C:` used to replace the whole save path.
    #[cfg(windows)]
    #[test]
    fn a_drive_name_on_windows_lands_in_the_save_folder() {
        let dir = std::env::temp_dir().join("nexus-in");
        for name in ["C:test.txt", "C:\\Windows\\x.txt", "\\\\?\\C:\\x.txt", "a.txt:stream", "COM3", "name."] {
            let path = sanitize_relative(name, &dir).unwrap();
            assert!(path.starts_with(&dir), "{name} -> {}", path.display());
            assert_eq!(path.components().filter(|c| matches!(c, Component::Prefix(_))).count(), dir.components().filter(|c| matches!(c, Component::Prefix(_))).count());
        }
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
    fn a_resumed_writer_hashes_the_prefix_and_finishes_the_file() {
        let dir = std::env::temp_dir().join(format!("nexus-resume-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("a.bin");
        let bytes = b"first part, then the rest";
        std::fs::write(&path, &bytes[..11]).unwrap();
        let mut writer = ChunkWriter::resume(&path, bytes.len() as u64, 11).unwrap();
        writer.write(11, &bytes[11..]).unwrap();
        let hash = writer.finish(&sha256_hex(bytes)).unwrap();
        assert_eq!(hash, sha256_hex(bytes));
        assert_eq!(std::fs::read(&path).unwrap(), bytes);
        assert!(ChunkWriter::resume(&path, 5, 11).is_err());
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
