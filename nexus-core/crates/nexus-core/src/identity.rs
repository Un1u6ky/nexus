use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::Path;

use base64::Engine;
use nexus_protocol::{fingerprint, public_key_of, PublicKeyBytes, PROTOCOL_VERSION};
use p256::ecdsa::SigningKey;
use p256::pkcs8::DecodePrivateKey;
use rcgen::{CertificateParams, DnType, KeyPair, PKCS_ECDSA_P256_SHA256};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::capability::{self, Capability};
use crate::error::NexusError;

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
    pub key_pkcs8: Vec<u8>,
}

impl Identity {
    pub fn public_key_fingerprint(&self) -> String {
        hex::encode(fingerprint(&self.public_key))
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
    private_key_pkcs8: String,
    certificate_der: String,
}

pub struct IdentityStore;

impl IdentityStore {
    pub fn load_or_create(data_dir: &Path, device_name: &str) -> Result<Identity, NexusError> {
        fs::create_dir_all(data_dir).map_err(|e| NexusError::Io(e.to_string()))?;
        let path = data_dir.join("identity.json");
        if path.exists() {
            return Self::load(&path);
        }
        let identity = Self::generate(device_name)?;
        Self::save(&path, &identity)?;
        Ok(identity)
    }

    fn generate(device_name: &str) -> Result<Identity, NexusError> {
        let key_pair = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256).map_err(|e| NexusError::Io(e.to_string()))?;
        let pkcs8 = key_pair.serialize_der();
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
        let pkcs8 = b64_decode(&file.private_key_pkcs8)?;
        let signing = SigningKey::from_pkcs8_der(&pkcs8).map_err(|e| NexusError::Io(e.to_string()))?;
        let public_key = public_key_of(&signing).map_err(|e| NexusError::Protocol(e.to_string()))?;
        let stored_public = b64_decode(&file.public_key)?;
        if stored_public.as_slice() != public_key {
            return Err(NexusError::Io("identity public key does not match the private key".into()));
        }
        let certificate_der = b64_decode(&file.certificate_der)?;
        Ok(Identity {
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
            key_pkcs8: pkcs8,
        })
    }

    pub fn update_device_name(data_dir: &Path, name: &str) -> Result<(), NexusError> {
        if name.is_empty() || name.len() > 64 {
            return Err(NexusError::InvalidArgument("device name must be 1 to 64 bytes".into()));
        }
        let path = data_dir.join("identity.json");
        let text = fs::read_to_string(&path).map_err(|e| NexusError::Io(e.to_string()))?;
        let mut file: IdentityFile = serde_json::from_str(&text).map_err(|e| NexusError::Io(e.to_string()))?;
        file.device_name = name.to_string();
        let text = serde_json::to_string_pretty(&file).map_err(|e| NexusError::Io(e.to_string()))?;
        write_private(&path, text.as_bytes())
    }

    fn save(path: &Path, identity: &Identity) -> Result<(), NexusError> {
        let file = IdentityFile {
            device_id: identity.device_id,
            device_name: identity.device_name.clone(),
            platform: identity.platform.as_str().into(),
            platform_version: identity.platform_version.clone(),
            protocol_version: identity.protocol_version,
            public_key: b64(&identity.public_key),
            private_key_pkcs8: b64(&identity.key_pkcs8),
            certificate_der: b64(&identity.certificate_der),
        };
        let text = serde_json::to_string_pretty(&file).map_err(|e| NexusError::Io(e.to_string()))?;
        write_private(path, text.as_bytes())
    }
}

fn b64(bytes: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

fn b64_decode(text: &str) -> Result<Vec<u8>, NexusError> {
    base64::engine::general_purpose::STANDARD
        .decode(text)
        .map_err(|e| NexusError::Io(e.to_string()))
}

fn write_private(path: &Path, bytes: &[u8]) -> Result<(), NexusError> {
    let mut options = OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(path).map_err(|e| NexusError::Io(e.to_string()))?;
    file.write_all(bytes).map_err(|e| NexusError::Io(e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identity_round_trip_keeps_the_same_device() {
        let dir = std::env::temp_dir().join(format!("nexus-id-{}", Uuid::new_v4()));
        let first = IdentityStore::load_or_create(&dir, "Desk").unwrap();
        let second = IdentityStore::load_or_create(&dir, "Desk").unwrap();
        assert_eq!(first.device_id, second.device_id);
        assert_eq!(first.public_key, second.public_key);
        assert!(first.capabilities == vec![Capability::FileTransfer]);
        let _ = fs::remove_dir_all(dir);
    }
}
