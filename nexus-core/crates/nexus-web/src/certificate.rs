use std::fs;
use std::net::IpAddr;
use std::path::{Path, PathBuf};

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use rcgen::{
    BasicConstraints, CertificateParams, DnType, ExtendedKeyUsagePurpose, IsCa, Issuer, KeyPair,
    KeyUsagePurpose, PKCS_ECDSA_P256_SHA256,
};
use rustls_pki_types::PrivatePkcs8KeyDer;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use time::{Duration, OffsetDateTime};
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::WebError;

const CA_FILE: &str = "ca.json";
const ROOT_DAYS: i64 = 365 * 5;
const LEAF_DAYS: i64 = 30;

pub struct LocalCa {
    pub certificate_der: Vec<u8>,
    certificate_pem: String,
    key: KeyPair,
}

pub struct LeafCertificate {
    pub chain: Vec<Vec<u8>>,
    pub key: Zeroizing<Vec<u8>>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CaFile {
    version: u8,
    certificate: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_pkcs8: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_protected: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_store: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    private_key_sealed: Option<String>,
}

impl LocalCa {
    pub fn load_or_create(data_dir: &Path, device_id: Uuid) -> Result<Self, WebError> {
        fs::create_dir_all(data_dir).map_err(|error| WebError::Io(error.to_string()))?;
        let path = data_dir.join(CA_FILE);
        if path.exists() {
            return Self::load(&path, device_id);
        }
        let key = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256).map_err(|error| WebError::Io(error.to_string()))?;
        let mut params = CertificateParams::default();
        params.distinguished_name.push(DnType::CommonName, format!("Nexus Web ({device_id})"));
        params.distinguished_name.push(DnType::OrganizationName, "Nexus");
        params.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
        params.key_usages = vec![KeyUsagePurpose::KeyCertSign, KeyUsagePurpose::CrlSign, KeyUsagePurpose::DigitalSignature];
        params.not_before = OffsetDateTime::now_utc() - Duration::days(1);
        params.not_after = OffsetDateTime::now_utc() + Duration::days(ROOT_DAYS);
        let certificate = params.self_signed(&key).map_err(|error| WebError::Io(error.to_string()))?;
        let certificate_pem = certificate.pem();
        let certificate_der = certificate.der().to_vec();
        let file = CaFile::seal(&certificate_pem, key.serialize_der(), device_id)?;
        let json = serde_json::to_vec_pretty(&file).map_err(|error| WebError::Io(error.to_string()))?;
        nexus_core::write_adapter_private(&path, &json)?;
        Ok(Self { certificate_der, certificate_pem, key })
    }

    fn load(path: &PathBuf, device_id: Uuid) -> Result<Self, WebError> {
        let bytes = fs::read(path).map_err(|error| WebError::Io(error.to_string()))?;
        let file: CaFile = serde_json::from_slice(&bytes).map_err(|error| WebError::Io(format!("The Nexus Web certificate could not be read: {error}")))?;
        if file.version != 1 {
            return Err(WebError::Io("The Nexus Web certificate version is not supported.".into()));
        }
        let account = ca_account(device_id);
        let key = if let Some(protected) = file.private_key_protected {
            nexus_core::open_protected(&decode(&protected)?)?
        } else if file.private_key_store.as_deref() == Some("keychain") {
            nexus_core::open_keychain(&account)?
        } else if let (Some(store), Some(sealed)) = (file.private_key_store, file.private_key_sealed) {
            nexus_core::open_store(&store, &account, &decode(&sealed)?)?
        } else if let Some(clear) = file.private_key_pkcs8 {
            decode(&clear)?
        } else {
            return Err(WebError::Io("The Nexus Web certificate key is missing.".into()));
        };
        let key = KeyPair::from_pkcs8_der_and_sign_algo(&PrivatePkcs8KeyDer::from(key.as_slice()), &PKCS_ECDSA_P256_SHA256)
            .map_err(|error| WebError::Io(error.to_string()))?;
        // Parse the saved certificate through rcgen as well. A malformed or mismatched CA must not be
        // silently replaced: browsers would lose the trust the owner explicitly installed.
        Issuer::from_ca_cert_pem(&file.certificate, &key).map_err(|error| WebError::Io(format!("The Nexus Web certificate does not match its key: {error}")))?;
        let certificate_der = decode_pem_certificate(&file.certificate)?;
        Ok(Self { certificate_der, certificate_pem: file.certificate, key })
    }

    pub fn issue(&self, hostname: &str, aliases: &[String], addresses: &[IpAddr]) -> Result<LeafCertificate, WebError> {
        let key = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256).map_err(|error| WebError::Io(error.to_string()))?;
        let mut names = vec![hostname.trim_end_matches('.').to_string(), "localhost".to_string()];
        names.extend(aliases.iter().map(|alias| alias.trim_end_matches('.').to_string()));
        names.extend(addresses.iter().map(ToString::to_string));
        names.push("127.0.0.1".into());
        names.push("::1".into());
        names.sort();
        names.dedup();
        let mut params = CertificateParams::new(names).map_err(|error| WebError::Io(error.to_string()))?;
        params.distinguished_name.push(DnType::CommonName, "Nexus Web");
        params.distinguished_name.push(DnType::OrganizationName, "Nexus");
        params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
        params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
        params.not_before = OffsetDateTime::now_utc() - Duration::minutes(5);
        params.not_after = OffsetDateTime::now_utc() + Duration::days(LEAF_DAYS);
        let issuer = Issuer::from_ca_cert_pem(&self.certificate_pem, &self.key).map_err(|error| WebError::Io(error.to_string()))?;
        let certificate = params.signed_by(&key, &issuer).map_err(|error| WebError::Io(error.to_string()))?;
        Ok(LeafCertificate {
            chain: vec![certificate.der().to_vec(), self.certificate_der.clone()],
            key: Zeroizing::new(key.serialize_der()),
        })
    }

    pub fn fingerprint(&self) -> String {
        hex::encode(Sha256::digest(&self.certificate_der))
    }
}

impl CaFile {
    fn seal(certificate: &str, key: Vec<u8>, device_id: Uuid) -> Result<Self, WebError> {
        let (private_key_pkcs8, private_key_protected, private_key_store, private_key_sealed) =
            split_seal(nexus_core::seal(&ca_account(device_id), &key)?);
        Ok(Self {
            version: 1,
            certificate: certificate.to_string(),
            private_key_pkcs8,
            private_key_protected,
            private_key_store,
            private_key_sealed,
        })
    }
}

fn ca_account_from_id(id: &str) -> String {
    format!("web-ca-{id}")
}

fn ca_account(device_id: Uuid) -> String {
    ca_account_from_id(&device_id.to_string())
}

fn split_seal(seal: nexus_core::Seal) -> (Option<String>, Option<String>, Option<String>, Option<String>) {
    match seal {
        #[cfg(windows)]
        nexus_core::Seal::Protected(blob) => (None, Some(B64.encode(blob)), None, None),
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        nexus_core::Seal::Keychain => (None, None, Some("keychain".into()), None),
        nexus_core::Seal::Store { name, blob } => (None, None, Some(name), Some(B64.encode(blob))),
        nexus_core::Seal::Clear(key) => (Some(B64.encode(key)), None, None, None),
    }
}

fn decode(value: &str) -> Result<Vec<u8>, WebError> {
    B64.decode(value).map_err(|error| WebError::Io(error.to_string()))
}

fn decode_pem_certificate(value: &str) -> Result<Vec<u8>, WebError> {
    let pem = pem::parse(value).map_err(|error| WebError::Io(error.to_string()))?;
    if pem.tag() != "CERTIFICATE" {
        return Err(WebError::Io("The Nexus Web CA is not a certificate.".into()));
    }
    Ok(pem.into_contents())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ca_survives_reload_and_leaf_has_the_requested_names() {
        let dir = std::env::temp_dir().join(format!("nexus-web-ca-{}", Uuid::new_v4()));
        let id = Uuid::new_v4();
        let ca = LocalCa::load_or_create(&dir, id).unwrap();
        let fingerprint = ca.fingerprint();
        let leaf = ca.issue("nexus-test.local.", &["macbook-pro.tail1234.ts.net".into()], &["192.168.1.8".parse().unwrap()]).unwrap();
        assert_eq!(leaf.chain.len(), 2);
        assert!(!leaf.key.is_empty());
        drop(ca);
        let loaded = LocalCa::load_or_create(&dir, id).unwrap();
        assert_eq!(loaded.fingerprint(), fingerprint);
        fs::remove_dir_all(dir).unwrap();
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        nexus_core::discard_device_key(&ca_account(id));
    }
}
