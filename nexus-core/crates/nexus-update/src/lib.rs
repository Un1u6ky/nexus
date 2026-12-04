//! Update from Settings › About. The app downloads `latest.json` and `latest.json.sig` from the latest GitHub
//! release only after the person presses Check for updates. This crate checks that the list is signed by the
//! Nexus release key, that its version is newer, picks the file for this kind of install, and checks the
//! downloaded file's size and SHA-256 against the signed list. Downloading, installing, and restarting stay on
//! each platform: Rust has no HTTP client here.
//!
//! The release key is Ed25519 and is kept offline by the maintainer. Only its public half is in this file.
//! A compromised GitHub account can hide an update but cannot hand out another build.

use std::fs::File;
use std::io::Read;
use std::path::Path;

use base64::Engine;
use ring::signature::{UnparsedPublicKey, ED25519};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// Where the app finds the newest list. A plain download, not the GitHub API, so there is no rate limit.
pub const MANIFEST_URL: &str = "https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json";
/// The signature next to it: the base64 Ed25519 signature of the exact bytes of `latest.json`.
pub const SIGNATURE_URL: &str = "https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json.sig";
const DOWNLOAD_BASE: &str = "https://github.com/Un1u6ky/nexus/releases/download";
const RELEASE_BASE: &str = "https://github.com/Un1u6ky/nexus/releases/tag";

/// Public halves of the release keys this build trusts, base64 of the 32 raw bytes. A new key arrives in an
/// update signed by the old one: the release that rotates adds the new key here and is itself signed with the
/// old key; the release after it is signed with the new key, and the old one can then be dropped.
pub const RELEASE_KEYS: &[&str] = &["MXYkAdus3wUDPoCyi9cTU1U+bwryXtsZQYFkGiflo2A="];

/// The largest list the apps read. A real one is a few kilobytes.
pub const MANIFEST_LIMIT: usize = 256 * 1024;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum UpdateError {
    #[error("The update list is not signed by the Nexus release key.")]
    BadSignature,
    #[error("The update list could not be read.")]
    BadManifest,
    #[error("The downloaded file does not match the signed update list.")]
    FileMismatch,
    #[error("The downloaded file could not be read.")]
    Io,
}

/// One file of the release, as signed in `latest.json`.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ReleaseFile {
    pub name: String,
    /// `macos-dmg`, `macos-dmg-intel`, `windows-setup`, `windows-portable`, `linux-appimage`, `linux-deb`, `linux-rpm`,
    /// `linux-pacman`, `android-apk`, `ios-ipa`.
    pub kind: String,
    pub size: u64,
    /// Lowercase hex.
    pub sha256: String,
}

/// `latest.json`. Unknown fields are ignored, so a later format can add some.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Manifest {
    pub format: u32,
    pub version: String,
    #[serde(default)]
    pub date: String,
    /// Release notes, plain text.
    #[serde(default)]
    pub notes: String,
    /// The oldest version that may update straight to this one. Older ones are told to install by hand.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub min_version: Option<String>,
    pub files: Vec<ReleaseFile>,
}

/// What the app shows after Check for updates. Serialized to JSON for the C ABI.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct Offer {
    /// The list's version is newer than this app.
    pub available: bool,
    pub version: String,
    pub date: String,
    pub notes: String,
    /// The release page, for "install by hand" and for iPhone.
    pub release_url: String,
    /// Newer, but this app cannot install it itself: no file of its kind, or `min_version` is above it.
    pub manual: bool,
    /// The file to download, when `available` and not `manual`.
    pub file: Option<OfferFile>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct OfferFile {
    pub name: String,
    pub size: u64,
    pub sha256: String,
    pub url: String,
}

/// Dotted numbers, "1.0" or "1.0.2". Anything else is refused.
pub fn parse_version(text: &str) -> Option<Vec<u64>> {
    let text = text.trim();
    if text.is_empty() || text.len() > 32 {
        return None;
    }
    text.split('.')
        .map(|part| {
            if part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()) {
                None
            } else {
                part.parse().ok()
            }
        })
        .collect()
}

/// `a` compared with `b`, with missing parts as zero: "1.0" equals "1.0.0".
pub fn compare_versions(a: &[u64], b: &[u64]) -> std::cmp::Ordering {
    let len = a.len().max(b.len());
    for i in 0..len {
        let x = a.get(i).copied().unwrap_or(0);
        let y = b.get(i).copied().unwrap_or(0);
        if x != y {
            return x.cmp(&y);
        }
    }
    std::cmp::Ordering::Equal
}

fn safe_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 128
        && !name.starts_with('.')
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b"._+-".contains(&b))
}

fn decode_signature(sig: &[u8]) -> Option<Vec<u8>> {
    if sig.len() == 64 {
        return Some(sig.to_vec());
    }
    let text = std::str::from_utf8(sig).ok()?.trim();
    let raw = base64::engine::general_purpose::STANDARD.decode(text).ok()?;
    (raw.len() == 64).then_some(raw)
}

fn verify_with(keys: &[&str], json: &[u8], sig: &[u8]) -> Result<Manifest, UpdateError> {
    if json.len() > MANIFEST_LIMIT {
        return Err(UpdateError::BadManifest);
    }
    let sig = decode_signature(sig).ok_or(UpdateError::BadSignature)?;
    let signed = keys.iter().any(|key| {
        base64::engine::general_purpose::STANDARD
            .decode(key)
            .ok()
            .filter(|raw| raw.len() == 32)
            .is_some_and(|raw| UnparsedPublicKey::new(&ED25519, raw).verify(json, &sig).is_ok())
    });
    if !signed {
        return Err(UpdateError::BadSignature);
    }
    let manifest: Manifest = serde_json::from_slice(json).map_err(|_| UpdateError::BadManifest)?;
    if manifest.format != 1 || parse_version(&manifest.version).is_none() {
        return Err(UpdateError::BadManifest);
    }
    if let Some(min) = &manifest.min_version {
        parse_version(min).ok_or(UpdateError::BadManifest)?;
    }
    for file in &manifest.files {
        let hex_ok = file.sha256.len() == 64 && file.sha256.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
        if !safe_name(&file.name) || !hex_ok {
            return Err(UpdateError::BadManifest);
        }
    }
    Ok(manifest)
}

/// Checks the signature with the keys built into this app and reads the list.
pub fn verify_manifest(json: &[u8], sig: &[u8]) -> Result<Manifest, UpdateError> {
    verify_with(RELEASE_KEYS, json, sig)
}

fn offer_from(manifest: Manifest, current: &str, kind: &str) -> Result<Offer, UpdateError> {
    let current = parse_version(current).ok_or(UpdateError::BadManifest)?;
    let latest = parse_version(&manifest.version).ok_or(UpdateError::BadManifest)?;
    let available = compare_versions(&latest, &current).is_gt();
    let too_old = manifest
        .min_version
        .as_deref()
        .and_then(parse_version)
        .is_some_and(|min| compare_versions(&current, &min).is_lt());
    let file = manifest.files.iter().find(|file| file.kind == kind).map(|file| OfferFile {
        name: file.name.clone(),
        size: file.size,
        sha256: file.sha256.clone(),
        url: format!("{DOWNLOAD_BASE}/v{}/{}", manifest.version, file.name),
    });
    let manual = available && (too_old || file.is_none());
    Ok(Offer {
        available,
        release_url: format!("{RELEASE_BASE}/v{}", manifest.version),
        version: manifest.version,
        date: manifest.date,
        notes: manifest.notes,
        manual,
        file: if available && !manual { file } else { None },
    })
}

/// Verifies the list and says whether `current` can update to it with a file of `kind`.
/// An older or equal version in the list is never offered: no going back.
pub fn check(json: &[u8], sig: &[u8], current: &str, kind: &str) -> Result<Offer, UpdateError> {
    offer_from(verify_manifest(json, sig)?, current, kind)
}

/// SHA-256 of a file, lowercase hex, and its size.
pub fn hash_file(path: &Path) -> Result<(String, u64), UpdateError> {
    let mut file = File::open(path).map_err(|_| UpdateError::Io)?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1 << 16];
    let mut size = 0u64;
    loop {
        let n = file.read(&mut buf).map_err(|_| UpdateError::Io)?;
        if n == 0 {
            break;
        }
        size += n as u64;
        hasher.update(&buf[..n]);
    }
    Ok((hex::encode(hasher.finalize()), size))
}

fn verify_file_with(manifest: &Manifest, name: &str, path: &Path) -> Result<(), UpdateError> {
    let entry = manifest.files.iter().find(|file| file.name == name).ok_or(UpdateError::FileMismatch)?;
    let size = std::fs::metadata(path).map_err(|_| UpdateError::Io)?.len();
    if size != entry.size {
        return Err(UpdateError::FileMismatch);
    }
    let (sha, size) = hash_file(path)?;
    if size != entry.size || sha != entry.sha256 {
        return Err(UpdateError::FileMismatch);
    }
    Ok(())
}

/// Checks the list's signature again, then that the file at `path` is the release file `name` in it.
/// The Linux root helper calls this itself and does not trust the app.
pub fn verify_file(json: &[u8], sig: &[u8], name: &str, path: &Path) -> Result<(), UpdateError> {
    verify_file_with(&verify_manifest(json, sig)?, name, path)
}

/// The kind of release file from its name, as `sign-release.sh` writes it. `None` for files the apps never
/// install, such as `SHA256SUMS` and the license lists.
pub fn kind_of(name: &str) -> Option<&'static str> {
    let kind = if name.ends_with(".pkg.tar.zst") {
        "linux-pacman"
    } else if name.ends_with("-Intel.dmg") {
        "macos-dmg-intel"
    } else if name.ends_with("-Intel.pkg") {
        "macos-pkg-intel"
    } else if name.ends_with(".dmg") {
        "macos-dmg"
    } else if name.ends_with(".pkg") {
        "macos-pkg"
    } else if name.ends_with("-Setup.exe") {
        "windows-setup"
    } else if name.ends_with("-Portable.exe") {
        "windows-portable"
    } else if name.ends_with(".AppImage") {
        "linux-appimage"
    } else if name.ends_with(".deb") {
        "linux-deb"
    } else if name.ends_with(".rpm") {
        "linux-rpm"
    } else if name.ends_with(".apk") {
        "android-apk"
    } else if name.ends_with(".ipa") {
        "ios-ipa"
    } else {
        return None;
    };
    Some(kind)
}

#[cfg(feature = "sign")]
pub mod sign {
    //! Release side: the key pair and `latest.json`. Used by `nexus release-keygen` and `nexus release-sign`.
    use super::*;
    use ring::rand::SystemRandom;
    use ring::signature::{Ed25519KeyPair, KeyPair};

    /// A new key pair: the PKCS#8 document to keep offline, and the base64 public half for `RELEASE_KEYS`.
    pub fn keygen() -> Result<(Vec<u8>, String), String> {
        let pkcs8 = Ed25519KeyPair::generate_pkcs8(&SystemRandom::new()).map_err(|_| "key generation failed")?;
        let public = public_key(pkcs8.as_ref())?;
        Ok((pkcs8.as_ref().to_vec(), public))
    }

    pub fn public_key(pkcs8: &[u8]) -> Result<String, String> {
        let pair = Ed25519KeyPair::from_pkcs8(pkcs8).map_err(|_| "not an Ed25519 PKCS#8 key")?;
        Ok(base64::engine::general_purpose::STANDARD.encode(pair.public_key().as_ref()))
    }

    /// Base64 signature of `bytes`.
    pub fn sign(pkcs8: &[u8], bytes: &[u8]) -> Result<String, String> {
        let pair = Ed25519KeyPair::from_pkcs8(pkcs8).map_err(|_| "not an Ed25519 PKCS#8 key")?;
        Ok(base64::engine::general_purpose::STANDARD.encode(pair.sign(bytes).as_ref()))
    }

    /// The list for every installable file in `dir`, sorted by name.
    pub fn manifest_for(dir: &Path, version: &str, date: &str, notes: &str, min_version: Option<&str>) -> Result<Manifest, String> {
        parse_version(version).ok_or("the version must be dotted numbers, such as 1.1")?;
        if let Some(min) = min_version {
            parse_version(min).ok_or("min_version must be dotted numbers")?;
        }
        let mut names: Vec<String> = std::fs::read_dir(dir)
            .map_err(|e| e.to_string())?
            .filter_map(|entry| entry.ok())
            .filter(|entry| entry.file_type().map(|t| t.is_file()).unwrap_or(false))
            .filter_map(|entry| entry.file_name().into_string().ok())
            .filter(|name| kind_of(name).is_some())
            .collect();
        names.sort();
        let mut files = Vec::new();
        for name in names {
            if !safe_name(&name) {
                return Err(format!("{name}: only letters, digits, and . _ + - are allowed in a release file name"));
            }
            let (sha256, size) = hash_file(&dir.join(&name)).map_err(|e| e.to_string())?;
            let kind = kind_of(&name).unwrap_or_default().to_string();
            files.push(ReleaseFile { name, kind, size, sha256 });
        }
        Ok(Manifest {
            format: 1,
            version: version.to_string(),
            date: date.to_string(),
            notes: notes.to_string(),
            min_version: min_version.map(str::to_string),
            files,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ring::rand::SystemRandom;
    use ring::signature::{Ed25519KeyPair, KeyPair};

    struct Key {
        pair: Ed25519KeyPair,
        public: String,
    }

    fn key() -> Key {
        let pkcs8 = Ed25519KeyPair::generate_pkcs8(&SystemRandom::new()).unwrap();
        let pair = Ed25519KeyPair::from_pkcs8(pkcs8.as_ref()).unwrap();
        let public = base64::engine::general_purpose::STANDARD.encode(pair.public_key().as_ref());
        Key { pair, public }
    }

    fn signed(key: &Key, manifest: &Manifest) -> (Vec<u8>, Vec<u8>) {
        let json = serde_json::to_vec(manifest).unwrap();
        let sig = base64::engine::general_purpose::STANDARD.encode(key.pair.sign(&json).as_ref());
        (json, sig.into_bytes())
    }

    fn manifest(version: &str, files: Vec<ReleaseFile>) -> Manifest {
        Manifest {
            format: 1,
            version: version.into(),
            date: "2026-12-10".into(),
            notes: "Fixes.".into(),
            min_version: None,
            files,
        }
    }

    fn file(name: &str, bytes: &[u8]) -> ReleaseFile {
        ReleaseFile {
            name: name.into(),
            kind: kind_of(name).unwrap().into(),
            size: bytes.len() as u64,
            sha256: hex::encode(Sha256::digest(bytes)),
        }
    }

    fn check_with(key: &Key, json: &[u8], sig: &[u8], current: &str, kind: &str) -> Result<Offer, UpdateError> {
        offer_from(verify_with(&[key.public.as_str()], json, sig)?, current, kind)
    }

    #[test]
    fn newer_signed_release_is_offered_with_its_file() {
        let key = key();
        let m = manifest("1.1", vec![file("Nexus-1.1.dmg", b"mac"), file("Nexus-1.1.apk", b"apk")]);
        let (json, sig) = signed(&key, &m);
        let offer = check_with(&key, &json, &sig, "1.0", "android-apk").unwrap();
        assert!(offer.available && !offer.manual);
        let f = offer.file.unwrap();
        assert_eq!(f.name, "Nexus-1.1.apk");
        assert_eq!(f.url, "https://github.com/Un1u6ky/nexus/releases/download/v1.1/Nexus-1.1.apk");
        assert_eq!(offer.release_url, "https://github.com/Un1u6ky/nexus/releases/tag/v1.1");
    }

    #[test]
    fn raw_signature_bytes_are_accepted_too() {
        let key = key();
        let m = manifest("1.1", vec![]);
        let json = serde_json::to_vec(&m).unwrap();
        let raw = key.pair.sign(&json).as_ref().to_vec();
        assert!(verify_with(&[key.public.as_str()], &json, &raw).is_ok());
    }

    #[test]
    fn signature_by_another_key_or_changed_bytes_is_refused() {
        let (key, other) = (key(), key());
        let m = manifest("1.1", vec![file("Nexus-1.1.dmg", b"mac")]);
        let (json, sig) = signed(&other, &m);
        assert_eq!(check_with(&key, &json, &sig, "1.0", "macos-dmg"), Err(UpdateError::BadSignature));

        let (mut json, sig) = signed(&key, &m);
        let at = json.iter().position(|&b| b == b'1').unwrap();
        json[at] = b'9';
        assert_eq!(check_with(&key, &json, &sig, "1.0", "macos-dmg"), Err(UpdateError::BadSignature));
        assert_eq!(check_with(&key, b"{}", b"not base64!", "1.0", "macos-dmg"), Err(UpdateError::BadSignature));
    }

    #[test]
    fn same_or_older_version_is_not_offered() {
        let key = key();
        for (latest, current) in [("1.0", "1.0"), ("1.0", "1.0.0"), ("1.0", "1.1"), ("0.9.9", "1.0")] {
            let (json, sig) = signed(&key, &manifest(latest, vec![file("Nexus-x.dmg", b"m")]));
            let offer = check_with(&key, &json, &sig, current, "macos-dmg").unwrap();
            assert!(!offer.available, "{latest} offered to {current}");
            assert!(offer.file.is_none());
        }
        assert_eq!(compare_versions(&[1, 10], &[1, 9]), std::cmp::Ordering::Greater);
    }

    #[test]
    fn missing_kind_or_min_version_means_install_by_hand() {
        let key = key();
        let (json, sig) = signed(&key, &manifest("1.1", vec![file("Nexus-1.1.dmg", b"m")]));
        let offer = check_with(&key, &json, &sig, "1.0", "linux-rpm").unwrap();
        assert!(offer.available && offer.manual && offer.file.is_none());

        let mut m = manifest("2.0", vec![file("Nexus-2.0.dmg", b"m")]);
        m.min_version = Some("1.5".into());
        let (json, sig) = signed(&key, &m);
        let offer = check_with(&key, &json, &sig, "1.0", "macos-dmg").unwrap();
        assert!(offer.manual && offer.file.is_none());
        let offer = check_with(&key, &json, &sig, "1.5", "macos-dmg").unwrap();
        assert!(!offer.manual && offer.file.is_some());
    }

    #[test]
    fn unsafe_names_and_bad_versions_are_refused() {
        let key = key();
        let mut bad = file("Nexus-1.1.dmg", b"m");
        bad.name = "../Nexus.dmg".into();
        let (json, sig) = signed(&key, &manifest("1.1", vec![bad]));
        assert_eq!(check_with(&key, &json, &sig, "1.0", "macos-dmg"), Err(UpdateError::BadManifest));
        let (json, sig) = signed(&key, &manifest("1.1-beta", vec![]));
        assert_eq!(check_with(&key, &json, &sig, "1.0", "macos-dmg"), Err(UpdateError::BadManifest));
        assert!(parse_version("1..0").is_none());
        assert!(parse_version("v1.0").is_none());
    }

    #[test]
    fn downloaded_file_must_match_size_and_hash() {
        let key = key();
        let dir = std::env::temp_dir().join(format!("nexus-update-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("Nexus-1.1.AppImage");
        std::fs::write(&path, b"good bytes").unwrap();
        let m = manifest("1.1", vec![file("Nexus-1.1.AppImage", b"good bytes")]);
        let (json, sig) = signed(&key, &m);
        let verified = verify_with(&[key.public.as_str()], &json, &sig).unwrap();
        assert!(verify_file_with(&verified, "Nexus-1.1.AppImage", &path).is_ok());

        std::fs::write(&path, b"evil bytes").unwrap();
        assert_eq!(verify_file_with(&verified, "Nexus-1.1.AppImage", &path), Err(UpdateError::FileMismatch));
        std::fs::write(&path, b"good bytes!").unwrap();
        assert_eq!(verify_file_with(&verified, "Nexus-1.1.AppImage", &path), Err(UpdateError::FileMismatch));
        assert_eq!(verify_file_with(&verified, "Other.AppImage", &path), Err(UpdateError::FileMismatch));
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn apple_silicon_and_intel_macs_get_their_own_image() {
        let key = key();
        let m = manifest("1.1", vec![file("Nexus-1.1-Intel.dmg", b"intel"), file("Nexus-1.1.dmg", b"arm")]);
        let (json, sig) = signed(&key, &m);
        assert_eq!(check_with(&key, &json, &sig, "1.0", "macos-dmg").unwrap().file.unwrap().name, "Nexus-1.1.dmg");
        assert_eq!(check_with(&key, &json, &sig, "1.0", "macos-dmg-intel").unwrap().file.unwrap().name, "Nexus-1.1-Intel.dmg");
    }

    #[test]
    fn kinds_follow_release_names() {
        assert_eq!(kind_of("Nexus-1.0.pkg.tar.zst"), Some("linux-pacman"));
        assert_eq!(kind_of("Nexus-1.0.pkg"), Some("macos-pkg"));
        assert_eq!(kind_of("Nexus-1.1.dmg"), Some("macos-dmg"));
        assert_eq!(kind_of("Nexus-1.1-Intel.dmg"), Some("macos-dmg-intel"));
        assert_eq!(kind_of("Nexus-1.1-Intel.pkg"), Some("macos-pkg-intel"));
        assert_eq!(kind_of("Nexus-1.0-Setup.exe"), Some("windows-setup"));
        assert_eq!(kind_of("Nexus-1.0-Portable.exe"), Some("windows-portable"));
        assert_eq!(kind_of("Nexus-1.0-x86_64.AppImage"), Some("linux-appimage"));
        assert_eq!(kind_of("SHA256SUMS"), None);
        assert_eq!(kind_of("THIRD-PARTY-LICENSES-macOS.txt"), None);
    }

    #[test]
    fn built_in_key_is_a_real_key() {
        for key in RELEASE_KEYS {
            let raw = base64::engine::general_purpose::STANDARD.decode(key).expect("release key is base64");
            assert_eq!(raw.len(), 32);
        }
    }
}
