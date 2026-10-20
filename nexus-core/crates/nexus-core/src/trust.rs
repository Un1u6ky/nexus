use std::collections::HashMap;
use std::fs;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::error::NexusError;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TrustState {
    Trusted,
    Blocked,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrustDecision {
    Trusted,
    Blocked,
    Unknown,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TrustRecord {
    pub device_id: Uuid,
    pub public_key_fingerprint: String,
    pub name: String,
    pub state: TrustState,
    pub session_expires_unix: Option<i64>,
    #[serde(default)]
    pub platform: String,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct TrustFile {
    records: Vec<TrustRecord>,
}

#[derive(Debug, Default)]
pub struct TrustStore {
    records: HashMap<Uuid, TrustRecord>,
    seen_nonces: HashMap<String, ()>,
}

impl TrustStore {
    pub fn load(path: &Path) -> Result<Self, NexusError> {
        if !path.exists() {
            return Ok(Self::default());
        }
        let text = fs::read_to_string(path).map_err(|e| NexusError::Io(e.to_string()))?;
        let file: TrustFile = serde_json::from_str(&text).map_err(|e| NexusError::Io(e.to_string()))?;
        let mut records = HashMap::new();
        for record in file.records {
            records.insert(record.device_id, record);
        }
        Ok(Self {
            records,
            seen_nonces: HashMap::new(),
        })
    }

    pub fn save(&self, path: &Path) -> Result<(), NexusError> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| NexusError::Io(e.to_string()))?;
        }
        let file = TrustFile {
            records: self.records.values().cloned().collect(),
        };
        let text = serde_json::to_string_pretty(&file).map_err(|e| NexusError::Io(e.to_string()))?;
        fs::write(path, text).map_err(|e| NexusError::Io(e.to_string()))
    }

    /// A Bluetooth sight often has no fingerprint. The saved device id is still the same phone or Mac.
    pub fn stored(&self, device_id: Uuid) -> TrustDecision {
        let Some(record) = self.records.get(&device_id) else {
            return TrustDecision::Unknown;
        };
        if let Some(expiry) = record.session_expires_unix {
            if now_unix() > expiry {
                return TrustDecision::Unknown;
            }
        }
        match record.state {
            TrustState::Trusted => TrustDecision::Trusted,
            TrustState::Blocked => TrustDecision::Blocked,
        }
    }

    pub fn evaluate(&self, device_id: Uuid, fingerprint: &str) -> TrustDecision {
        let Some(record) = self.records.get(&device_id) else {
            return TrustDecision::Unknown;
        };
        if record.public_key_fingerprint != fingerprint {
            return TrustDecision::Unknown;
        }
        if let Some(expiry) = record.session_expires_unix {
            if now_unix() > expiry {
                return TrustDecision::Unknown;
            }
        }
        match record.state {
            TrustState::Trusted => TrustDecision::Trusted,
            TrustState::Blocked => TrustDecision::Blocked,
        }
    }

    pub fn remember_nonce(&mut self, nonce: &str) -> Result<(), NexusError> {
        if self.seen_nonces.contains_key(nonce) {
            return Err(NexusError::Protocol("replayed nonce".into()));
        }
        self.seen_nonces.insert(nonce.to_string(), ());
        Ok(())
    }

    pub fn trust(&mut self, device_id: Uuid, fingerprint: String, name: String, platform: &str) {
        let previous = self.records.get(&device_id);
        if previous.map(|r| r.public_key_fingerprint.as_str()) == Some(fingerprint.as_str()) {
            if let Some(record) = self.records.get_mut(&device_id) {
                record.name = name;
                record.state = TrustState::Trusted;
                record.session_expires_unix = Some(now_unix() + 86_400);
                if !platform.is_empty() {
                    record.platform = platform.to_string();
                }
                return;
            }
        }
        self.records.insert(
            device_id,
            TrustRecord {
                device_id,
                public_key_fingerprint: fingerprint,
                name,
                state: TrustState::Trusted,
                session_expires_unix: Some(now_unix() + 86_400),
                platform: platform.to_string(),
            },
        );
    }

    /// Fills a platform that was missing when the device was first trusted.
    pub fn remember_platform(&mut self, device_id: Uuid, platform: &str) -> bool {
        if platform.is_empty() {
            return false;
        }
        let Some(record) = self.records.get_mut(&device_id) else {
            return false;
        };
        if !record.platform.is_empty() {
            return false;
        }
        record.platform = platform.to_string();
        true
    }

    pub fn block(&mut self, device_id: Uuid, fingerprint: String, name: String, platform: &str) {
        let kept = self.records.get(&device_id).map(|record| record.platform.clone()).unwrap_or_default();
        let platform = if platform.is_empty() { kept } else { platform.to_string() };
        self.records.insert(
            device_id,
            TrustRecord {
                device_id,
                public_key_fingerprint: fingerprint,
                name,
                state: TrustState::Blocked,
                session_expires_unix: None,
                platform,
            },
        );
    }

    pub fn remove(&mut self, device_id: Uuid) {
        self.records.remove(&device_id);
    }

    pub fn list(&self) -> Vec<TrustRecord> {
        self.records.values().cloned().collect()
    }
}

fn now_unix() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn name_change_keeps_trust_and_key_change_does_not() {
        let mut store = TrustStore::default();
        let id = Uuid::new_v4();
        store.trust(id, "aa".into(), "old".into(), "windows");
        assert_eq!(store.evaluate(id, "aa"), TrustDecision::Trusted);
        store.trust(id, "aa".into(), "renamed".into(), "");
        assert_eq!(store.list()[0].name, "renamed");
        assert_eq!(store.list()[0].platform, "windows");
        assert_eq!(store.evaluate(id, "aa"), TrustDecision::Trusted);
        assert_eq!(store.evaluate(id, "bb"), TrustDecision::Unknown);
        assert_eq!(store.stored(id), TrustDecision::Trusted);
    }

    #[test]
    fn replayed_nonce_is_rejected() {
        let mut store = TrustStore::default();
        store.remember_nonce("n").unwrap();
        assert!(store.remember_nonce("n").is_err());
    }

    #[test]
    fn blocked_peer_stays_blocked() {
        let mut store = TrustStore::default();
        let id = Uuid::new_v4();
        store.block(id, "aa".into(), "nope".into(), "windows");
        assert_eq!(store.evaluate(id, "aa"), TrustDecision::Blocked);
    }
}
