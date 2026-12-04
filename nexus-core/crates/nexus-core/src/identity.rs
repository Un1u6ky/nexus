use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::Path;

use base64::Engine;
use nexus_protocol::{fingerprint, public_key_of, PublicKeyBytes, PROTOCOL_VERSION};
use p256::ecdsa::SigningKey;
use p256::pkcs8::DecodePrivateKey;
use rcgen::{CertificateParams, DnType, KeyPair, PKCS_ECDSA_P256_SHA256};
use serde::{Deserialize, Serialize};
use sha2::Digest;
use uuid::Uuid;
use zeroize::{Zeroize, Zeroizing};

use crate::capability::{self, Capability};
use crate::error::NexusError;
use crate::secret::{self, Seal};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum Platform {
    Unknown = 0,
    Macos = 1,
    Windows = 2,
    Linux = 3,
    Ios = 4,
    Android = 5,
}

impl Platform {
    pub fn current() -> Self {
        match std::env::consts::OS {
            "macos" => Self::Macos,
            "windows" => Self::Windows,
            "linux" => Self::Linux,
            "ios" => Self::Ios,
            "android" => Self::Android,
            _ => Self::Unknown,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Unknown => "unknown",
            Self::Macos => "macos",
            Self::Windows => "windows",
            Self::Linux => "linux",
            Self::Ios => "ios",
            Self::Android => "android",
        }
    }

    pub fn parse(value: &str) -> Self {
        match value {
            "macos" => Self::Macos,
            "windows" => Self::Windows,
            "linux" => Self::Linux,
            "ios" => Self::Ios,
            "android" => Self::Android,
            _ => Self::Unknown,
        }
    }
}

pub struct Identity {
    pub device_id: Uuid,
    pub device_name: String,
    pub platform: Platform,
    pub platform_version: String,
    pub protocol_version: u8,
    pub capabilities: Vec<Capability>,
    pub signing: SigningKey,
    pub public_key: PublicKeyBytes,
    pub certificate_der: Vec<u8>,
    pub cert_fingerprint: [u8; 32],
    /// The private key, wiped from memory when the identity goes away. `signing` wipes itself too.
    pub key_pkcs8: Zeroizing<Vec<u8>>,
}

impl Identity {
    pub fn public_key_fingerprint(&self) -> String {
        hex::encode(fingerprint(&self.public_key))
    }

    /// The key trusted devices use to recognize this device's rotating announcement id, in one generation.
    pub fn presence_key(&self, generation: u32) -> [u8; nexus_protocol::PRESENCE_KEY_LEN] {
        let mut secret = self.signing.to_bytes();
        let key = nexus_protocol::presence_key_at(&secret, generation);
        let bytes: &mut [u8] = &mut secret;
        bytes.zeroize();
        key
    }

    /// Shared secret for the screen and pointer UDP channels. The peer key must be the trusted device key.
    pub fn agree(&self, peer: &[u8]) -> Result<[u8; 32], NexusError> {
        let public = p256::PublicKey::from_sec1_bytes(peer).map_err(|_| NexusError::Protocol("bad public key".into()))?;
        let shared = p256::ecdh::diffie_hellman(self.signing.as_nonzero_scalar(), public.as_affine());
        let mut hasher = sha2::Sha256::new();
        hasher.update(shared.raw_secret_bytes());
        hasher.update(b"nexus-udp-v1");
        Ok(hasher.finalize().into())
    }
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdentityFile {
    device_id: Uuid,
    device_name: String,
    platform: String,
    platform_version: String,
    protocol_version: u8,
    public_key: String,
    certificate_der: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_pkcs8: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_protected: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_store: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_sealed: Option<String>,
}

pub struct IdentityStore;

impl IdentityStore {
    pub fn load_or_create(data_dir: &Path, device_name: &str) -> Result<Identity, NexusError> {
        fs::create_dir_all(data_dir).map_err(|e| NexusError::Io(e.to_string()))?;
        let path = data_dir.join("identity.json");
        match path.try_exists() {
            Ok(true) => Self::load(&path),
            Ok(false) => {
                let identity = Self::generate(device_name)?;
                Self::save(&path, &identity)?;
                Ok(identity)
            }
            Err(error) => Err(NexusError::Io(error.to_string())),
        }
    }

    fn generate(device_name: &str) -> Result<Identity, NexusError> {
        let key_pair = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256).map_err(|e| NexusError::Io(e.to_string()))?;
        let pkcs8 = Zeroizing::new(key_pair.serialize_der());
        let signing = SigningKey::from_pkcs8_der(&pkcs8).map_err(|e| NexusError::Io(e.to_string()))?;
        let public_key = public_key_of(&signing).map_err(|e| NexusError::Protocol(e.to_string()))?;
        let mut params = CertificateParams::new(vec!["nexus".into()]).map_err(|e| NexusError::Io(e.to_string()))?;
        params.distinguished_name.push(DnType::CommonName, device_name);
        let cert = params.self_signed(&key_pair).map_err(|e| NexusError::Io(e.to_string()))?;
        let certificate_der = cert.der().to_vec();
        Ok(Identity {
            device_id: Uuid::new_v4(),
            device_name: device_name.to_string(),
            platform: Platform::current(),
            platform_version: "0".into(),
            protocol_version: PROTOCOL_VERSION,
            capabilities: capability::advertised(),
            signing,
            public_key,
            certificate_der: certificate_der.clone(),
            cert_fingerprint: fingerprint(&certificate_der),
            key_pkcs8: pkcs8,
        })
    }

    fn load(path: &Path) -> Result<Identity, NexusError> {
        let text = fs::read_to_string(path).map_err(|e| NexusError::Io(e.to_string()))?;
        let file: IdentityFile = serde_json::from_str(&text).map_err(|e| NexusError::Io(e.to_string()))?;
        let revealed = reveal(&file)?;
        let signing = SigningKey::from_pkcs8_der(&revealed.key).map_err(|e| NexusError::Io(e.to_string()))?;
        let public_key = public_key_of(&signing).map_err(|e| NexusError::Protocol(e.to_string()))?;
        let stored_public = b64_decode(&file.public_key)?;
        if stored_public.as_slice() != public_key {
            return Err(NexusError::Io("identity public key does not match the private key".into()));
        }
        let certificate_der = b64_decode(&file.certificate_der)?;
        let identity = Identity {
            device_id: file.device_id,
            device_name: file.device_name,
            platform: Platform::parse(&file.platform),
            platform_version: file.platform_version,
            protocol_version: file.protocol_version,
            capabilities: capability::advertised(),
            signing,
            public_key,
            cert_fingerprint: fingerprint(&certificate_der),
            certificate_der,
            key_pkcs8: revealed.key,
        };
        if revealed.migrate {
            Self::save(path, &identity)?;
        }
        Ok(identity)
    }

    pub fn update_device_name(data_dir: &Path, name: &str) -> Result<(), NexusError> {
        if name.is_empty() || name.len() > 64 {
            return Err(NexusError::InvalidArgument("device name must be 1 to 64 bytes".into()));
        }
        let path = data_dir.join("identity.json");
        let mut identity = Self::load(&path)?;
        identity.device_name = name.to_string();
        Self::save(&path, &identity)
    }

    /// Forgets this device for Settings › Uninstall Nexus: the device key in the keychain (Mac, iPhone),
    /// identity.json, and the trust list (trust.json, a set-aside trust-unreadable-*.json, and their .tmp).
    /// A DPAPI key lives inside identity.json and goes with it. A key the app's own store sealed (the Linux
    /// Secret Service, the Android Keystore) is the app's to remove. No node may be open on `data_dir`.
    /// A folder without these files is not an error. Other files in `data_dir` stay.
    pub fn forget(data_dir: &Path) -> Result<(), NexusError> {
        let path = data_dir.join("identity.json");
        if let Ok(text) = fs::read_to_string(&path) {
            if let Ok(file) = serde_json::from_str::<IdentityFile>(&text) {
                if file.private_key_store.as_deref() == Some("keychain") {
                    secret::forget_keychain(&file.device_id.to_string())?;
                }
            }
        }
        let mut names = vec![
            "identity.json".to_string(),
            "identity.json.tmp".to_string(),
            "trust.json".to_string(),
            "trust.json.tmp".to_string(),
        ];
        if let Ok(entries) = fs::read_dir(data_dir) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().into_owned();
                if name.starts_with("trust-unreadable-") && name.ends_with(".json") {
                    names.push(name);
                }
            }
        }
        for name in names {
            match fs::remove_file(data_dir.join(&name)) {
                Ok(()) => {}
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(error) => return Err(NexusError::Io(format!("{name} could not be removed: {error}"))),
            }
        }
        Ok(())
    }

    fn save(path: &Path, identity: &Identity) -> Result<(), NexusError> {
        let (private_key_pkcs8, private_key_protected, private_key_store, private_key_sealed) =
            match secret::seal(&identity.device_id.to_string(), &identity.key_pkcs8)? {
                #[cfg(windows)]
                Seal::Protected(blob) => (None, Some(b64(&blob)), None, None),
                #[cfg(any(target_os = "macos", target_os = "ios"))]
                Seal::Keychain => (None, None, Some("keychain".to_string()), None),
                Seal::Store { name, blob } => (None, None, Some(name), Some(b64(&blob))),
                Seal::Clear(bytes) => (Some(b64(&bytes)), None, None, None),
            };
        let file = IdentityFile {
            device_id: identity.device_id,
            device_name: identity.device_name.clone(),
            platform: identity.platform.as_str().into(),
            platform_version: identity.platform_version.clone(),
            protocol_version: identity.protocol_version,
            public_key: b64(&identity.public_key),
            certificate_der: b64(&identity.certificate_der),
            private_key_pkcs8,
            private_key_protected,
            private_key_store,
            private_key_sealed,
        };
        let text = serde_json::to_string_pretty(&file).map_err(|e| NexusError::Io(e.to_string()))?;
        write_private(path, text.as_bytes())
    }
}

struct Revealed {
    key: Zeroizing<Vec<u8>>,
    migrate: bool,
}

fn reveal(file: &IdentityFile) -> Result<Revealed, NexusError> {
    if let Some(protected) = &file.private_key_protected {
        return Ok(Revealed { key: Zeroizing::new(secret::open_protected(&b64_decode(protected)?)?), migrate: false });
    }
    if file.private_key_store.as_deref() == Some("keychain") {
        return Ok(Revealed { key: Zeroizing::new(secret::open_keychain(&file.device_id.to_string())?), migrate: false });
    }
    if let (Some(store), Some(sealed)) = (&file.private_key_store, &file.private_key_sealed) {
        return Ok(Revealed { key: Zeroizing::new(secret::open_store(store, &file.device_id.to_string(), &b64_decode(sealed)?)?), migrate: false });
    }
    if let Some(clear) = &file.private_key_pkcs8 {
        return Ok(Revealed { key: Zeroizing::new(b64_decode(clear)?), migrate: secret::protects() });
    }
    Err(NexusError::Io("the device key is missing".into()))
}

fn b64(bytes: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

fn b64_decode(text: &str) -> Result<Vec<u8>, NexusError> {
    base64::engine::general_purpose::STANDARD
        .decode(text)
        .map_err(|e| NexusError::Io(e.to_string()))
}

/// Writes a file only this user can read (0600 on Unix) through a temporary file, so a crash leaves the old one whole.
pub(crate) fn write_private(path: &Path, bytes: &[u8]) -> Result<(), NexusError> {
    let tmp = path.with_extension("json.tmp");
    // A leftover temporary file would keep its old permissions through `truncate`.
    let _ = fs::remove_file(&tmp);
    if let Err(error) = write_new(&tmp, bytes) {
        let _ = fs::remove_file(&tmp);
        return Err(error);
    }
    if let Err(error) = replace_file(&tmp, path) {
        let _ = fs::remove_file(&tmp);
        return Err(error);
    }
    Ok(())
}

fn write_new(path: &Path, bytes: &[u8]) -> Result<(), NexusError> {
    let mut options = OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(path).map_err(|e| NexusError::Io(e.to_string()))?;
    file.write_all(bytes).map_err(|e| NexusError::Io(e.to_string()))?;
    file.sync_all().map_err(|e| NexusError::Io(e.to_string()))
}

fn replace_file(from: &Path, to: &Path) -> Result<(), NexusError> {
    #[cfg(windows)]
    {
        use std::os::windows::ffi::OsStrExt;
        let from_wide: Vec<u16> = from.as_os_str().encode_wide().chain(std::iter::once(0)).collect();
        let to_wide: Vec<u16> = to.as_os_str().encode_wide().chain(std::iter::once(0)).collect();
        let ok = unsafe { MoveFileExW(from_wide.as_ptr(), to_wide.as_ptr(), 0x1 | 0x8) };
        if ok == 0 {
            return Err(NexusError::Io(format!("identity could not be saved ({})", last_error())));
        }
        return Ok(());
    }
    #[cfg(not(windows))]
    {
        fs::rename(from, to).map_err(|e| NexusError::Io(e.to_string()))
    }
}

#[cfg(windows)]
fn last_error() -> u32 {
    unsafe { GetLastErrorRaw() }
}

#[cfg(windows)]
#[link(name = "kernel32")]
extern "system" {
    fn MoveFileExW(existing: *const u16, new: *const u16, flags: u32) -> i32;
    #[link_name = "GetLastError"]
    fn GetLastErrorRaw() -> u32;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identity_round_trip_keeps_the_same_device() {
        // This one test goes through the real keychain, and removes its key at the end.
        #[cfg(target_os = "macos")]
        secret::use_real_keychain(true);
        let dir = std::env::temp_dir().join(format!("nexus-id-{}", Uuid::new_v4()));
        let first = IdentityStore::load_or_create(&dir, "Desk").unwrap();
        let second = IdentityStore::load_or_create(&dir, "Desk").unwrap();
        assert_eq!(first.device_id, second.device_id);
        assert_eq!(first.public_key, second.public_key);
        assert!(first.capabilities == vec![Capability::FileTransfer]);
        if secret::protects() {
            let text = fs::read_to_string(dir.join("identity.json")).unwrap();
            assert!(!text.contains("privateKeyPkcs8"));
            assert!(!text.contains(&b64(&first.key_pkcs8)));
        }
        secret::discard(&first.device_id.to_string());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_clear_text_key_is_moved_out_of_the_file() {
        let dir = std::env::temp_dir().join(format!("nexus-id-{}", Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let created = IdentityStore::generate("Desk").unwrap();
        let legacy = IdentityFile {
            device_id: created.device_id,
            device_name: created.device_name.clone(),
            platform: created.platform.as_str().into(),
            platform_version: created.platform_version.clone(),
            protocol_version: created.protocol_version,
            public_key: b64(&created.public_key),
            certificate_der: b64(&created.certificate_der),
            private_key_pkcs8: Some(b64(&created.key_pkcs8)),
            private_key_protected: None,
            private_key_store: None,
            private_key_sealed: None,
        };
        let path = dir.join("identity.json");
        let text = serde_json::to_string_pretty(&legacy).unwrap();
        write_private(&path, text.as_bytes()).unwrap();
        let loaded = IdentityStore::load(&path).unwrap();
        assert_eq!(loaded.device_id, created.device_id);
        assert_eq!(loaded.public_key, created.public_key);
        let saved = fs::read_to_string(&path).unwrap();
        if secret::protects() {
            assert!(!saved.contains("privateKeyPkcs8"));
            assert!(!saved.contains(&b64(&created.key_pkcs8)));
        }
        let again = IdentityStore::load(&path).unwrap();
        assert_eq!(again.key_pkcs8, created.key_pkcs8);
        secret::discard(&created.device_id.to_string());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn two_devices_agree_on_one_udp_secret() {
        let left = IdentityStore::generate("Left").unwrap();
        let right = IdentityStore::generate("Right").unwrap();
        let forward = left.agree(&right.public_key).unwrap();
        let back = right.agree(&left.public_key).unwrap();
        assert_eq!(forward, back);
        assert_ne!(forward, [0; 32]);
    }

    #[test]
    fn saving_again_keeps_the_same_device_and_leaves_no_temp_file() {
        let dir = std::env::temp_dir().join(format!("nexus-id-{}", Uuid::new_v4()));
        let first = IdentityStore::load_or_create(&dir, "Desk").unwrap();
        IdentityStore::update_device_name(&dir, "Desk 2").unwrap();
        let second = IdentityStore::load_or_create(&dir, "Other").unwrap();
        assert_eq!(first.device_id, second.device_id);
        assert_eq!(first.public_key, second.public_key);
        assert_eq!(second.device_name, "Desk 2");
        assert!(!dir.join("identity.json.tmp").exists());
        assert!(dir.join("identity.json").is_file());
        secret::discard(&first.device_id.to_string());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn forgetting_removes_the_key_and_the_trust_list_and_keeps_the_rest() {
        let dir = std::env::temp_dir().join(format!("nexus-id-{}", Uuid::new_v4()));
        let first = IdentityStore::load_or_create(&dir, "Desk").unwrap();
        fs::write(dir.join("trust.json"), "{}").unwrap();
        fs::write(dir.join("trust-unreadable-1.json"), "{").unwrap();
        fs::write(dir.join("device-details.json"), "{}").unwrap();
        IdentityStore::forget(&dir).unwrap();
        assert!(!dir.join("identity.json").exists());
        assert!(!dir.join("trust.json").exists());
        assert!(!dir.join("trust-unreadable-1.json").exists());
        assert!(dir.join("device-details.json").is_file());
        #[cfg(target_os = "macos")]
        assert!(secret::open_keychain(&first.device_id.to_string()).is_err());
        let next = IdentityStore::load_or_create(&dir, "Desk").unwrap();
        assert_ne!(first.device_id, next.device_id);
        // Twice is fine: nothing is left to remove.
        IdentityStore::forget(&dir).unwrap();
        IdentityStore::forget(&dir.join("missing")).unwrap();
        secret::discard(&next.device_id.to_string());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn an_unreadable_identity_is_not_replaced() {
        let dir = std::env::temp_dir().join(format!("nexus-id-{}", Uuid::new_v4()));
        fs::create_dir_all(dir.join("identity.json")).unwrap();
        let error = IdentityStore::load_or_create(&dir, "Desk");
        assert!(error.is_err());
        assert!(dir.join("identity.json").is_dir());
        assert!(!dir.join("identity.json.tmp").exists());
        let _ = fs::remove_dir_all(dir);
    }
}
