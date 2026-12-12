use std::collections::HashMap;
use std::fs;
use std::path::Path;

use nexus_protocol::BlockVisibility;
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
    /// Older builds let trust lapse a day after the confirmation. Kept so their trust.json still loads; nothing reads it.
    #[serde(default)]
    pub session_expires_unix: Option<i64>,
    #[serde(default)]
    pub platform: String,
    /// Hex. Turns the device's rotating announcement id back into `device_id`. Sent by the device after pairing.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub presence_key: String,
    /// Hex, 65 bytes. Lets the screen and pointer channels agree on a key without the peer announcing its own.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub public_key: String,
}

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct TrustFile {
    records: Vec<TrustRecord>,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pending: HashMap<Uuid, PendingRevocation>,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    hidden: HashMap<Uuid, HiddenPeer>,
    /// The generation of this device's own presence key. It goes up each time a device is removed or blocked.
    #[serde(default, skip_serializing_if = "is_zero")]
    presence_generation: u32,
}

/// How long a used pairing nonce is remembered: longer than any pairing may take.
const NONCE_KEEP: std::time::Duration = std::time::Duration::from_secs(10 * 60);
const MAX_NONCES: usize = 4096;

fn unix_now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|time| time.as_secs()).unwrap_or(0)
}

fn is_zero(value: &u32) -> bool {
    *value == 0
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct PendingRevocation {
    fingerprint: String,
    presence_key: String,
    request: Uuid,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    visibility: Option<BlockVisibility>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct HiddenPeer {
    fingerprint: String,
    presence_key: String,
    announcements: Vec<Uuid>,
}

#[derive(Debug, Clone, Default)]
pub struct TrustStore {
    records: HashMap<Uuid, TrustRecord>,
    pending: HashMap<Uuid, PendingRevocation>,
    hidden: HashMap<Uuid, HiddenPeer>,
    /// Invalidates handshakes that started before this pairing was removed.
    revisions: HashMap<Uuid, u64>,
    pairing_approvals: HashMap<Uuid, (String, std::time::Instant)>,
    /// Pairing nonces used lately, with when. A pairing ends within `PAIR_TIMEOUT`; a replay later than that
    /// is stopped by TLS anyway, so the set keeps `NONCE_KEEP` and at most `MAX_NONCES` of them.
    seen_nonces: HashMap<String, std::time::Instant>,
    nonces_pruned: Option<std::time::Instant>,
    /// Presence keys of devices removed while this process runs, so a removed device is still listed once,
    /// under its own id, and not again under each rotating id. Not saved.
    forgotten: HashMap<Uuid, String>,
    presence_generation: u32,
}

impl TrustStore {
    pub fn load(path: &Path) -> Result<Self, NexusError> {
        if !path.exists() {
            return Ok(Self::default());
        }
        let text = fs::read_to_string(path).map_err(|e| NexusError::Io(e.to_string()))?;
        let file: TrustFile = match serde_json::from_str(&text) {
            Ok(file) => file,
            Err(_) => {
                // A file cut short by a crash or a power loss used to keep Nexus from starting at all. It is set
                // aside, and Nexus starts with no trusted devices; they are confirmed again.
                let aside = path.with_file_name(format!("trust-unreadable-{}.json", unix_now()));
                fs::rename(path, &aside).map_err(|e| NexusError::Io(e.to_string()))?;
                return Ok(Self::default());
            }
        };
        let mut pending = file.pending;
        let mut records = HashMap::new();
        for record in file.records {
            if record.state == TrustState::Blocked && !record.presence_key.is_empty() {
                pending.entry(record.device_id).or_insert_with(|| PendingRevocation::block(&record));
            }
            records.insert(record.device_id, record);
        }
        Ok(Self {
            records,
            pending,
            hidden: file.hidden,
            revisions: HashMap::new(),
            pairing_approvals: HashMap::new(),
            seen_nonces: HashMap::new(),
            nonces_pruned: None,
            forgotten: HashMap::new(),
            presence_generation: file.presence_generation,
        })
    }

    pub fn save(&self, path: &Path) -> Result<(), NexusError> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| NexusError::Io(e.to_string()))?;
        }
        let file = TrustFile {
            pending: self.pending.clone(),
            hidden: self.hidden.clone(),
            records: self.records.values().cloned().collect(),
            presence_generation: self.presence_generation,
        };
        let text = serde_json::to_string_pretty(&file).map_err(|e| NexusError::Io(e.to_string()))?;
        // Through a temporary file and a rename, readable only by this user: the presence keys are in it.
        crate::identity::write_private(path, text.as_bytes())
    }

    pub fn saved_change<T>(&mut self, path: &Path, change: impl FnOnce(&mut Self) -> T) -> Result<T, NexusError> {
        let mut next = self.clone();
        let result = change(&mut next);
        next.save(path)?;
        *self = next;
        Ok(result)
    }

    /// A Bluetooth sight often has no fingerprint. The saved device id is still the same phone or Mac.
    pub fn stored(&self, device_id: Uuid) -> TrustDecision {
        let Some(record) = self.records.get(&device_id) else {
            return TrustDecision::Unknown;
        };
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
        match record.state {
            TrustState::Trusted => TrustDecision::Trusted,
            TrustState::Blocked => TrustDecision::Blocked,
        }
    }

    /// Reuse a local confirmation while parallel handshakes finish the same pairing.
    pub fn approve_pairing(&mut self, device: Uuid, fingerprint: String, revision: u64) {
        if self.revision(device) == revision && self.stored(device) != TrustDecision::Blocked {
            let now = std::time::Instant::now();
            self.pairing_approvals.retain(|_, (_, until)| *until > now);
            self.pairing_approvals.insert(device, (fingerprint, now + nexus_transport::PAIR_TIMEOUT));
        }
    }

    pub fn pairing_approved(&self, device: Uuid, fingerprint: &str, revision: u64) -> bool {
        self.revision(device) == revision && (self.evaluate(device, fingerprint) == TrustDecision::Trusted
            || self.pairing_approvals.get(&device).is_some_and(|(key, until)| key == fingerprint && *until > std::time::Instant::now()))
    }

    pub fn remember_nonce(&mut self, nonce: &str) -> Result<(), NexusError> {
        self.remember_nonce_at(nonce, std::time::Instant::now())
    }

    fn remember_nonce_at(&mut self, nonce: &str, now: std::time::Instant) -> Result<(), NexusError> {
        // Every pairing attempt, refused ones and those from anyone on the network included, used to stay for good.
        let due = self.nonces_pruned.is_none_or(|at| now.saturating_duration_since(at) >= std::time::Duration::from_secs(60));
        if due || self.seen_nonces.len() >= MAX_NONCES {
            self.seen_nonces.retain(|_, at| now.saturating_duration_since(*at) < NONCE_KEEP);
            self.nonces_pruned = Some(now);
        }
        if self.seen_nonces.contains_key(nonce) {
            return Err(NexusError::Protocol("replayed nonce".into()));
        }
        if self.seen_nonces.len() >= MAX_NONCES {
            // The oldest quarter goes at once, so a flood does not sort the set on every attempt.
            let mut ages: Vec<(std::time::Instant, String)> = self.seen_nonces.iter().map(|(key, at)| (*at, key.clone())).collect();
            ages.sort();
            for (_, key) in ages.into_iter().take(MAX_NONCES / 4) {
                self.seen_nonces.remove(&key);
            }
        }
        self.seen_nonces.insert(nonce.to_string(), now);
        Ok(())
    }

    pub fn trust(&mut self, device_id: Uuid, fingerprint: String, name: String, platform: &str) {
        self.trust_key(device_id, fingerprint, name, platform, None);
    }

    /// Like `trust`, and keeps the device's public key when the connection proved it.
    pub fn trust_key(&mut self, device_id: Uuid, fingerprint: String, name: String, platform: &str, public_key: Option<&[u8]>) {
        self.pending.remove(&device_id);
        self.pairing_approvals.remove(&device_id);
        let key = public_key.map(hex::encode).unwrap_or_default();
        let previous = self.records.get(&device_id);
        if previous.map(|r| r.public_key_fingerprint.as_str()) == Some(fingerprint.as_str()) {
            if let Some(record) = self.records.get_mut(&device_id) {
                if !key.is_empty() {
                    record.public_key = key;
                }
                record.name = name;
                record.state = TrustState::Trusted;
                record.session_expires_unix = None;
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
                session_expires_unix: None,
                platform: platform.to_string(),
                presence_key: String::new(),
                public_key: key,
            },
        );
    }

    /// The public key of a trusted device, when a connection since this build stored it.
    pub fn trusted_key(&self, device_id: Uuid) -> Option<Vec<u8>> {
        let record = self.records.get(&device_id)?;
        if record.state != TrustState::Trusted {
            return None;
        }
        let key = hex::decode(&record.public_key).ok()?;
        (hex::encode(nexus_protocol::fingerprint(&key)) == record.public_key_fingerprint).then_some(key)
    }

    /// Stores the presence key a trusted device sent. Returns whether trust.json needs saving.
    pub fn set_presence_key(&mut self, device_id: Uuid, fingerprint: &str, key: &[u8; nexus_protocol::PRESENCE_KEY_LEN]) -> bool {
        let Some(record) = self.records.get_mut(&device_id) else {
            return false;
        };
        if record.state != TrustState::Trusted || record.public_key_fingerprint != fingerprint {
            return false;
        }
        let text = hex::encode(key);
        if record.presence_key == text {
            return false;
        }
        record.presence_key = text;
        true
    }

    /// The device that announced `id`: a trusted or blocked one, or one removed while this process runs.
    /// An id from anyone else stays unknown.
    pub fn resolve_presence(&self, id: &[u8; nexus_protocol::PRESENCE_ID_LEN]) -> Option<Uuid> {
        let saved = self.records.values().map(|record| (record.device_id, &record.presence_key));
        saved.chain(self.pending.iter().map(|(id, entry)| (*id, &entry.presence_key)))
            .chain(self.hidden.iter().map(|(id, entry)| (*id, &entry.presence_key)))
            .chain(self.forgotten.iter().map(|(device, key)| (*device, key))).find_map(|(device, key)| {
            let key: [u8; nexus_protocol::PRESENCE_KEY_LEN] = hex::decode(key).ok()?.try_into().ok()?;
            nexus_protocol::presence_matches(&key, id).then_some(device)
        })
    }

    /// A device blocked before it was confirmed, seen again under a new rotating id. Its announcement has no
    /// key this device can read, so its name and system are all that tell it again.
    pub fn blocked_unconfirmed(&self, name: &str, platform: &str) -> Option<Uuid> {
        if name.is_empty() {
            return None;
        }
        self.records
            .values()
            .find(|record| {
                record.state == TrustState::Blocked
                    && record.presence_key.is_empty()
                    && record.name == name
                    && (record.platform.is_empty() || platform.is_empty() || record.platform.eq_ignore_ascii_case(platform))
            })
            .map(|record| record.device_id)
    }

    /// A device blocked before it was confirmed connects with its real id and key: the block moves onto them, so
    /// its pairing requests and files are refused however its rotating id changes. True when the store changed.
    pub fn adopt_blocked(&mut self, device_id: Uuid, fingerprint: &str, name: &str, platform: &str) -> bool {
        if self.records.contains_key(&device_id) || fingerprint.is_empty() {
            return false;
        }
        // Only a block that has no key yet moves: one that has a key already belongs to that key.
        let Some(old) = self.blocked_unconfirmed(name, platform).filter(|old| {
            self.records.get(old).is_some_and(|record| record.public_key_fingerprint.is_empty())
        }) else {
            return false;
        };
        let Some(mut record) = self.records.remove(&old) else {
            return false;
        };
        record.device_id = device_id;
        record.public_key_fingerprint = fingerprint.to_string();
        if record.platform.is_empty() {
            record.platform = platform.to_string();
        }
        self.records.insert(device_id, record);
        true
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
        self.pairing_approvals.remove(&device_id);
        let kept = self.records.get(&device_id).map(|record| record.platform.clone()).unwrap_or_default();
        // A blocked device stays recognizable under its rotating id, so it is not offered again as a new one.
        let presence_key = self.records.get(&device_id).map(|record| record.presence_key.clone()).filter(|key| !key.is_empty())
            .or_else(|| self.forgotten.get(&device_id).cloned())
            .unwrap_or_default();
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
                presence_key,
                public_key: String::new(),
            },
        );
    }

    /// A previously confirmed peer can authenticate a visibility update even while it is offline here.
    pub fn block_locally(&mut self, device_id: Uuid, fingerprint: String, name: String, platform: &str) -> Option<Uuid> {
        if let Some(record) = self.records.get(&device_id).filter(|r| r.state == TrustState::Trusted) {
            self.pending.insert(device_id, PendingRevocation::block(record));
        } else if let Some(pending) = self.pending.get_mut(&device_id).filter(|p| p.visibility == Some(BlockVisibility::Released)) {
            pending.request = Uuid::new_v4();
            pending.visibility = Some(unsent_block());
        }
        let record = self.records.get(&device_id);
        let pending = self.pending.get(&device_id).filter(|p| matches!(p.visibility, Some(BlockVisibility::Hidden { .. })));
        let fingerprint = record.map(|r| &r.public_key_fingerprint).or(pending.map(|p| &p.fingerprint))
            .filter(|key| !key.is_empty()).cloned().unwrap_or(fingerprint);
        let name = record.filter(|r| name.is_empty() && !r.name.is_empty()).map_or(name, |r| r.name.clone());
        let request = pending.map(|p| p.request);
        self.block(device_id, fingerprint, name, platform);
        request
    }

    pub fn hidden(&self, id: Uuid) -> bool {
        self.hidden.contains_key(&id)
    }

    pub fn hidden_announcement(&self, id: Uuid) -> bool {
        self.hidden.values().any(|peer| peer.announcements.contains(&id))
    }

    pub fn visibility_changed(&self, device_id: Uuid, fingerprint: &str, visibility: BlockVisibility) -> bool {
        if let Some(peer) = self.hidden.get(&device_id) {
            return peer.fingerprint == fingerprint && match visibility {
                BlockVisibility::Hidden { announcement, next } => !announcement.is_nil()
                    && !next.is_nil() && !(peer.announcements.contains(&announcement) && peer.announcements.contains(&next)),
                BlockVisibility::Released => true,
            };
        }
        let paired = match self.evaluate(device_id, fingerprint) {
            TrustDecision::Trusted => true,
            TrustDecision::Blocked => self.records.get(&device_id).is_some_and(|record| !record.presence_key.is_empty()),
            TrustDecision::Unknown => false,
        };
        paired
            && matches!(visibility, BlockVisibility::Hidden { announcement, next } if !announcement.is_nil() && !next.is_nil())
    }

    pub fn apply_visibility(&mut self, device_id: Uuid, fingerprint: &str, visibility: BlockVisibility) -> bool {
        let BlockVisibility::Hidden { announcement, next } = visibility else {
            self.hidden.remove(&device_id);
            return false;
        };
        if let Some(peer) = self.hidden.get_mut(&device_id) {
            // Keep the latest announcements long enough for old LAN and Bluetooth sightings to expire.
            for id in [announcement, next] {
                if !peer.announcements.contains(&id) {
                    peer.announcements.push(id);
                }
            }
            let excess = peer.announcements.len().saturating_sub(16);
            peer.announcements.drain(..excess);
            return false;
        }
        let presence_key = self.records.get(&device_id).map(|r| r.presence_key.clone()).unwrap_or_default();
        let removed = self.evaluate(device_id, fingerprint) == TrustDecision::Trusted;
        if removed {
            self.remove(device_id);
        }
        self.hidden.insert(device_id, HiddenPeer {
            fingerprint: fingerprint.to_string(),
            presence_key,
            announcements: vec![announcement, next],
        });
        removed
    }

    pub fn presence_generation(&self) -> u32 {
        self.presence_generation
    }

    /// Moves this device to a new presence key, for after a device was removed or blocked.
    pub fn next_presence_generation(&mut self) -> u32 {
        self.presence_generation = self.presence_generation.wrapping_add(1);
        self.presence_generation
    }

    pub fn remove_locally(&mut self, device_id: Uuid) -> Option<Uuid> {
        if let Some(record) = self.records.get(&device_id).filter(|r| r.state == TrustState::Trusted) {
            self.pending.insert(device_id, PendingRevocation {
                fingerprint: record.public_key_fingerprint.clone(),
                presence_key: record.presence_key.clone(),
                request: Uuid::new_v4(),
                visibility: None,
            });
        } else if let Some(pending) = self.pending.get_mut(&device_id).filter(|p| matches!(p.visibility, Some(BlockVisibility::Hidden { .. }))) {
            pending.request = Uuid::new_v4();
            pending.visibility = Some(BlockVisibility::Released);
        }
        self.remove(device_id);
        self.pending.get(&device_id).map(|p| p.request)
    }

    pub fn has_pending_revocations(&self) -> bool {
        !self.pending.is_empty()
    }

    pub fn revision(&self, device_id: Uuid) -> u64 {
        self.revisions.get(&device_id).copied().unwrap_or_default()
    }

    pub fn has_pending(&self, device_id: Uuid) -> bool {
        self.pending.contains_key(&device_id)
    }

    pub fn needs_delivery(&self, device_id: Uuid, announcement: Uuid) -> bool {
        self.pending.get(&device_id).is_some_and(|p| !matches!(p.visibility,
            Some(BlockVisibility::Hidden { announcement: sent, .. }) if sent == announcement))
    }

    pub fn pending_for(&self, device_id: Uuid, fingerprint: &str, (announcement, next): (Uuid, Uuid)) -> Option<(Uuid, Option<BlockVisibility>)> {
        let pending = self.pending.get(&device_id).filter(|p| p.fingerprint == fingerprint)?;
        let visibility = match pending.visibility {
            Some(BlockVisibility::Hidden { announcement: last, .. }) if last == announcement => return None,
            Some(BlockVisibility::Hidden { .. }) => Some(BlockVisibility::Hidden { announcement, next }),
            other => other,
        };
        Some((pending.request, visibility))
    }

    pub fn acknowledge(&mut self, device_id: Uuid, request: Uuid, visibility: Option<BlockVisibility>) {
        if let Some(pending) = self.pending.get_mut(&device_id).filter(|p| p.request == request) {
            if matches!(visibility, Some(BlockVisibility::Hidden { .. })) {
                pending.visibility = visibility;
            } else {
                self.pending.remove(&device_id);
            }
        }
    }

    pub fn remove(&mut self, device_id: Uuid) {
        let had_approval = self.pairing_approvals.remove(&device_id).is_some();
        let record = self.records.remove(&device_id);
        if had_approval || record.is_some() {
            *self.revisions.entry(device_id).or_default() += 1;
        }
        if let Some(record) = record {
            if !record.presence_key.is_empty() {
                self.forgotten.insert(device_id, record.presence_key);
            }
        }
    }

    pub fn list(&self) -> Vec<TrustRecord> {
        self.records.values().cloned().collect()
    }
}

fn unsent_block() -> BlockVisibility {
    BlockVisibility::Hidden { announcement: Uuid::nil(), next: Uuid::nil() }
}

impl PendingRevocation {
    fn block(peer: &TrustRecord) -> Self {
        Self {
            fingerprint: peer.public_key_fingerprint.clone(),
            presence_key: peer.presence_key.clone(),
            request: Uuid::new_v4(),
            visibility: Some(unsent_block()),
        }
    }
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
    fn trust_from_an_older_build_does_not_lapse() {
        let text = r#"{"records":[{"deviceId":"4d2f2255-0379-4381-8f7b-bd4084c294d6","publicKeyFingerprint":"aa","name":"pc","state":"trusted","sessionExpiresUnix":1,"platform":"windows"}]}"#;
        let path = std::env::temp_dir().join(format!("nexus-trust-{}.json", Uuid::new_v4()));
        fs::write(&path, text).unwrap();
        let store = TrustStore::load(&path).unwrap();
        let _ = fs::remove_file(&path);
        let id = Uuid::parse_str("4d2f2255-0379-4381-8f7b-bd4084c294d6").unwrap();
        assert_eq!(store.evaluate(id, "aa"), TrustDecision::Trusted);
        assert_eq!(store.stored(id), TrustDecision::Trusted);
    }

    #[test]
    fn a_cut_short_trust_file_is_set_aside_and_nexus_starts() {
        let dir = std::env::temp_dir().join(format!("nexus-trust-cut-{}", Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("trust.json");
        fs::write(&path, r#"{"records":[{"deviceId":"4d2f2255-0379"#).unwrap();
        let store = TrustStore::load(&path).unwrap();
        assert!(store.list().is_empty());
        assert!(!path.exists());
        let aside: Vec<_> = fs::read_dir(&dir).unwrap().flatten().map(|entry| entry.file_name().to_string_lossy().into_owned()).collect();
        assert!(aside.iter().any(|name| name.starts_with("trust-unreadable-")), "{aside:?}");
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn trust_is_saved_whole_and_private() {
        let dir = std::env::temp_dir().join(format!("nexus-trust-save-{}", Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("trust.json");
        let mut store = TrustStore::default();
        store.trust(Uuid::new_v4(), "aa".into(), "mac".into(), "macos");
        store.save(&path).unwrap();
        store.save(&path).unwrap();
        assert_eq!(TrustStore::load(&path).unwrap().list().len(), 1);
        assert!(!dir.join("trust.json.tmp").exists());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
        }
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn replayed_nonce_is_rejected() {
        let mut store = TrustStore::default();
        store.remember_nonce("n").unwrap();
        assert!(store.remember_nonce("n").is_err());
    }

    #[test]
    fn used_nonces_are_kept_for_a_while_and_not_without_limit() {
        let mut store = TrustStore::default();
        let start = std::time::Instant::now();
        for index in 0..100_000 {
            store.remember_nonce_at(&index.to_string(), start).unwrap();
        }
        assert!(store.seen_nonces.len() <= MAX_NONCES);
        assert!(store.remember_nonce_at("99999", start).is_err(), "a recent nonce is still refused");
        store.remember_nonce_at("late", start + NONCE_KEEP + std::time::Duration::from_secs(1)).unwrap();
        assert_eq!(store.seen_nonces.len(), 1, "old nonces are gone");
    }

    #[test]
    fn presence_key_resolves_only_a_trusted_device() {
        let mut store = TrustStore::default();
        let id = Uuid::new_v4();
        let key = nexus_protocol::presence_key(b"device");
        let seen = nexus_protocol::presence_id(&key, [9; 8]);
        assert!(!store.set_presence_key(id, "aa", &key));
        store.trust(id, "aa".into(), "mac".into(), "macos");
        assert!(!store.set_presence_key(id, "bb", &key));
        assert!(store.set_presence_key(id, "aa", &key));
        assert!(!store.set_presence_key(id, "aa", &key));
        assert_eq!(store.resolve_presence(&seen), Some(id));
        store.trust(id, "aa".into(), "renamed".into(), "");
        assert_eq!(store.resolve_presence(&seen), Some(id));
        store.remove(id);
        assert_eq!(store.resolve_presence(&seen), Some(id), "a removed device is still listed under its own id");
        store.block(id, "aa".into(), "mac".into(), "");
        assert_eq!(store.resolve_presence(&seen), Some(id), "a blocked device is recognized, not offered again");
        assert_eq!(store.stored(id), TrustDecision::Blocked);
        assert_eq!(TrustStore::default().resolve_presence(&seen), None);
    }

    #[test]
    fn a_device_blocked_before_confirmation_is_known_by_name_and_system() {
        let mut store = TrustStore::default();
        let id = Uuid::new_v4();
        store.block(id, String::new(), "Pixel".into(), "android");
        assert_eq!(store.blocked_unconfirmed("Pixel", "android"), Some(id));
        assert_eq!(store.blocked_unconfirmed("Pixel", "windows"), None, "another system is another device");
        assert_eq!(store.blocked_unconfirmed("Mac", "android"), None);
        assert_eq!(store.blocked_unconfirmed("", "android"), None);
        store.remove(id);
        assert_eq!(store.blocked_unconfirmed("Pixel", "android"), None, "an unblocked device is offered again");
    }

    #[test]
    fn a_device_blocked_before_confirmation_stays_blocked_when_it_connects() {
        let mut store = TrustStore::default();
        let seen = Uuid::new_v4();
        let real = Uuid::new_v4();
        store.block(seen, String::new(), "Pixel".into(), "android");
        assert!(!store.adopt_blocked(real, "ff", "Pixel", "windows"), "another system is another device");
        assert!(store.adopt_blocked(real, "ff", "Pixel", "android"));
        assert_eq!(store.evaluate(real, "ff"), TrustDecision::Blocked, "its pairing request is refused");
        assert_eq!(store.stored(seen), TrustDecision::Unknown, "listed once, under its real id");
        assert!(!store.adopt_blocked(Uuid::new_v4(), "ee", "Pixel", "android"), "a block with a key is not moved again");
        assert_eq!(store.blocked_unconfirmed("Pixel", "android"), Some(real), "its rotating announcements stay hidden");
    }

    #[test]
    fn blocked_peer_stays_blocked() {
        let mut store = TrustStore::default();
        let id = Uuid::new_v4();
        store.block(id, "aa".into(), "nope".into(), "windows");
        assert_eq!(store.evaluate(id, "aa"), TrustDecision::Blocked);
    }

    #[test]
    fn a_legacy_paired_block_can_sync_after_an_upgrade() {
        let path = std::env::temp_dir().join(format!("nexus-legacy-block-{}.json", Uuid::new_v4()));
        let mut store = TrustStore::default();
        let device = Uuid::new_v4();
        store.trust(device, "aa".into(), "Phone".into(), "ios");
        store.set_presence_key(device, "aa", &nexus_protocol::presence_key(b"phone"));
        store.block(device, "aa".into(), "Phone".into(), "ios");
        store.save(&path).unwrap();

        let store = TrustStore::load(&path).unwrap();
        let (announcement, next) = (Uuid::new_v4(), Uuid::new_v4());
        let (_, visibility) = store.pending_for(device, "aa", (announcement, next)).unwrap();
        assert_eq!(visibility, Some(BlockVisibility::Hidden { announcement, next }));
        assert!(store.pending_for(device, "wrong key", (announcement, next)).is_none());
        assert_eq!(store.stored(device), TrustDecision::Blocked);
        fs::remove_file(&path).unwrap();
    }
}
