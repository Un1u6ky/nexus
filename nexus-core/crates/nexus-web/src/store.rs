use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::WebError;

const CLIENTS_FILE: &str = "clients.json";
const SESSION_IDLE_SECS: u64 = 30 * 60;
const SESSION_ABSOLUTE_SECS: u64 = 12 * 60 * 60;
pub const SESSION_COOKIE: &str = "nexus_web_session";
pub const PERMISSION_NAMES: &[&str] = &["device-info", "files", "clipboard", "handoff", "screen", "remote-input", "media", "notifications", "device-control"];

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct Permissions {
    pub device_info: bool,
    pub files: bool,
    pub clipboard: bool,
    pub handoff: bool,
    pub screen: bool,
    pub remote_input: bool,
    pub media: bool,
    pub notifications: bool,
    pub device_control: bool,
}

impl Default for Permissions {
    fn default() -> Self {
        Self {
            device_info: true,
            files: false,
            clipboard: false,
            handoff: false,
            screen: false,
            remote_input: false,
            media: false,
            notifications: false,
            device_control: false,
        }
    }
}

impl Permissions {
    pub fn allows(&self, name: &str) -> Option<bool> {
        match name {
            "device-info" => Some(self.device_info),
            "files" => Some(self.files),
            "clipboard" => Some(self.clipboard),
            "handoff" => Some(self.handoff),
            "screen" => Some(self.screen),
            "remote-input" => Some(self.remote_input),
            "media" => Some(self.media),
            "notifications" => Some(self.notifications),
            "device-control" => Some(self.device_control),
            _ => None,
        }
    }

    fn set(&mut self, name: &str, allowed: bool) -> bool {
        match name {
            "device-info" => self.device_info = allowed,
            "files" => self.files = allowed,
            "clipboard" => self.clipboard = allowed,
            "handoff" => self.handoff = allowed,
            "screen" => self.screen = allowed,
            "remote-input" => self.remote_input = allowed,
            "media" => self.media = allowed,
            "notifications" => self.notifications = allowed,
            "device-control" => self.device_control = allowed,
            _ => return false,
        }
        true
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct BrowserRecord {
    device_id: Uuid,
    name: String,
    credential_hash: String,
    created_unix: u64,
    last_seen_unix: u64,
    #[serde(default)]
    permissions: Permissions,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BrowserInfo {
    pub device_id: Uuid,
    pub name: String,
    pub platform: &'static str,
    pub connected: bool,
    pub active_sessions: usize,
    pub created_unix: u64,
    pub last_seen_unix: u64,
    pub permissions: Permissions,
}

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ClientsFile {
    #[serde(default)]
    browsers: Vec<BrowserRecord>,
}

#[derive(Debug)]
struct Session {
    device_id: Uuid,
    idle_deadline: u64,
    absolute_deadline: u64,
}

#[derive(Debug)]
pub struct BrowserStore {
    path: PathBuf,
    browsers: HashMap<Uuid, BrowserRecord>,
    sessions: HashMap<String, Session>,
    connections: HashMap<Uuid, usize>,
}

#[derive(Debug, Clone)]
pub struct AuthenticatedBrowser {
    pub device_id: Uuid,
    pub permissions: Permissions,
}

impl BrowserStore {
    pub fn load(data_dir: &Path) -> Result<Self, WebError> {
        fs::create_dir_all(data_dir).map_err(|error| WebError::Io(error.to_string()))?;
        let path = data_dir.join(CLIENTS_FILE);
        let browsers = if path.exists() {
            let bytes = fs::read(&path).map_err(|error| WebError::Io(error.to_string()))?;
            let file: ClientsFile = serde_json::from_slice(&bytes).map_err(|error| WebError::Io(format!("The Nexus Web browser list could not be read: {error}")))?;
            file.browsers.into_iter().map(|browser| (browser.device_id, browser)).collect()
        } else {
            HashMap::new()
        };
        Ok(Self { path, browsers, sessions: HashMap::new(), connections: HashMap::new() })
    }

    pub fn pair(&mut self, name: &str, credential: &[u8]) -> Result<BrowserInfo, WebError> {
        let now = unix_now();
        let record = BrowserRecord {
            device_id: Uuid::new_v4(),
            name: clean_browser_name(name)?,
            credential_hash: credential_hash(&Uuid::nil(), credential),
            created_unix: now,
            last_seen_unix: now,
            permissions: Permissions::default(),
        };
        let id = record.device_id;
        // Include the real id in the hash domain so copied records cannot be swapped between browsers.
        let mut record = record;
        record.credential_hash = credential_hash(&id, credential);
        self.browsers.insert(id, record);
        self.save()?;
        Ok(self.info(id).expect("the browser was just inserted"))
    }

    pub fn open_session(&mut self, credential: &[u8]) -> Result<(Zeroizing<Vec<u8>>, BrowserInfo), WebError> {
        self.purge_sessions();
        let id = self.browsers.iter().find_map(|(id, browser)| {
            let expected = credential_hash(id, credential);
            bool::from(expected.as_bytes().ct_eq(browser.credential_hash.as_bytes())).then_some(*id)
        });
        let Some(id) = id else {
            return Err(WebError::Rejected("This browser is no longer trusted.".into()));
        };
        let token = random_secret();
        let session_id = encode_secret(&token);
        let now = unix_now();
        self.sessions.insert(session_hash(session_id.as_bytes()), Session {
            device_id: id,
            idle_deadline: now + SESSION_IDLE_SECS,
            absolute_deadline: now + SESSION_ABSOLUTE_SECS,
        });
        if let Some(browser) = self.browsers.get_mut(&id) {
            browser.last_seen_unix = now;
        }
        self.save()?;
        let info = self.info(id).expect("the paired browser exists");
        Ok((token, info))
    }

    pub fn authenticate(&mut self, token: &str) -> Option<AuthenticatedBrowser> {
        let hash = session_hash(token.as_bytes());
        let now = unix_now();
        let session = self.sessions.get_mut(&hash)?;
        if now >= session.idle_deadline || now >= session.absolute_deadline {
            self.sessions.remove(&hash);
            return None;
        }
        session.idle_deadline = now.saturating_add(SESSION_IDLE_SECS).min(session.absolute_deadline);
        let browser = self.browsers.get(&session.device_id)?;
        Some(AuthenticatedBrowser {
            device_id: browser.device_id,
            permissions: browser.permissions.clone(),
        })
    }

    pub fn set_permission(&mut self, device_id: Uuid, name: &str, allowed: bool) -> Result<BrowserInfo, WebError> {
        let browser = self.browsers.get_mut(&device_id).ok_or_else(|| WebError::InvalidArgument("Unknown browser.".into()))?;
        if !browser.permissions.set(name, allowed) {
            return Err(WebError::InvalidArgument("Unknown permission.".into()));
        }
        self.save()?;
        self.info(device_id).ok_or_else(|| WebError::Io("The browser disappeared while its permission changed.".into()))
    }

    pub fn disconnect(&mut self, device_id: Uuid) -> Result<BrowserInfo, WebError> {
        if !self.browsers.contains_key(&device_id) {
            return Err(WebError::InvalidArgument("Unknown browser.".into()));
        }
        self.sessions.retain(|_, session| session.device_id != device_id);
        self.info(device_id).ok_or_else(|| WebError::Io("The browser list could not be updated.".into()))
    }

    pub fn revoke(&mut self, device_id: Uuid) -> Result<(), WebError> {
        if self.browsers.remove(&device_id).is_none() {
            return Err(WebError::InvalidArgument("Unknown browser.".into()));
        }
        self.sessions.retain(|_, session| session.device_id != device_id);
        self.connections.remove(&device_id);
        self.save()
    }

    pub fn connection_opened(&mut self, device_id: Uuid) {
        *self.connections.entry(device_id).or_default() += 1;
        if let Some(browser) = self.browsers.get_mut(&device_id) {
            browser.last_seen_unix = unix_now();
        }
    }

    pub fn connection_closed(&mut self, device_id: Uuid) {
        if let Some(count) = self.connections.get_mut(&device_id) {
            *count = count.saturating_sub(1);
            if *count == 0 {
                self.connections.remove(&device_id);
            }
        }
    }

    pub fn list(&self) -> Vec<BrowserInfo> {
        let mut result: Vec<_> = self.browsers.keys().filter_map(|id| self.info(*id)).collect();
        result.sort_by_key(|browser| (browser.name.to_lowercase(), browser.device_id));
        result
    }

    pub fn browser(&self, device_id: Uuid) -> Option<BrowserInfo> {
        self.info(device_id)
    }

    fn info(&self, device_id: Uuid) -> Option<BrowserInfo> {
        let browser = self.browsers.get(&device_id)?;
        let now = unix_now();
        Some(BrowserInfo {
            device_id,
            name: browser.name.clone(),
            platform: "web",
            connected: self.connections.get(&device_id).copied().unwrap_or(0) > 0,
            active_sessions: self.sessions.values().filter(|session| session.device_id == device_id && now < session.idle_deadline && now < session.absolute_deadline).count(),
            created_unix: browser.created_unix,
            last_seen_unix: browser.last_seen_unix,
            permissions: browser.permissions.clone(),
        })
    }

    fn purge_sessions(&mut self) {
        let now = unix_now();
        self.sessions.retain(|_, session| now < session.idle_deadline && now < session.absolute_deadline);
    }

    fn save(&self) -> Result<(), WebError> {
        let file = ClientsFile { browsers: self.browsers.values().cloned().collect() };
        let json = serde_json::to_vec_pretty(&file).map_err(|error| WebError::Io(error.to_string()))?;
        nexus_core::write_adapter_private(&self.path, &json)?;
        Ok(())
    }
}

pub fn random_secret() -> Zeroizing<Vec<u8>> {
    Zeroizing::new(nexus_protocol::random_bytes::<32>().to_vec())
}

pub fn encode_secret(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

pub fn decode_secret(value: &str) -> Option<Zeroizing<Vec<u8>>> {
    let bytes = URL_SAFE_NO_PAD.decode(value).ok()?;
    (bytes.len() == 32).then(|| Zeroizing::new(bytes))
}

fn clean_browser_name(name: &str) -> Result<String, WebError> {
    let name = name.trim().chars().filter(|character| !character.is_control()).collect::<String>();
    if name.is_empty() || name.len() > 64 {
        return Err(WebError::InvalidArgument("The browser name must be 1 to 64 UTF-8 bytes.".into()));
    }
    Ok(name)
}

fn credential_hash(id: &Uuid, credential: &[u8]) -> String {
    let mut hash = Sha256::new();
    hash.update(b"nexus-web-credential-v1");
    hash.update(id.as_bytes());
    hash.update(credential);
    hex::encode(hash.finalize())
}

fn session_hash(token: &[u8]) -> String {
    let mut hash = Sha256::new();
    hash.update(b"nexus-web-session-v1");
    hash.update(token);
    hex::encode(hash.finalize())
}

pub fn unix_now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |duration| duration.as_secs())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn credential_is_not_saved_and_revocation_kills_sessions() {
        let dir = std::env::temp_dir().join(format!("nexus-web-store-{}", Uuid::new_v4()));
        let mut store = BrowserStore::load(&dir).unwrap();
        let credential = random_secret();
        let browser = store.pair("Test iPad", &credential).unwrap();
        let (token, _) = store.open_session(&credential).unwrap();
        assert!(store.authenticate(&encode_secret(&token)).is_some());
        let saved = fs::read_to_string(dir.join(CLIENTS_FILE)).unwrap();
        assert!(!saved.contains(&encode_secret(&credential)));
        assert!(!saved.contains(&encode_secret(&token)));
        store.revoke(browser.device_id).unwrap();
        assert!(store.authenticate(&encode_secret(&token)).is_none());
        assert!(store.open_session(&credential).is_err());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn permissions_are_scoped_and_persistent() {
        let dir = std::env::temp_dir().join(format!("nexus-web-permissions-{}", Uuid::new_v4()));
        let mut store = BrowserStore::load(&dir).unwrap();
        let credential = random_secret();
        let browser = store.pair("Browser", &credential).unwrap();
        assert!(!store.browser(browser.device_id).unwrap().permissions.remote_input);
        store.set_permission(browser.device_id, "remote-input", true).unwrap();
        drop(store);
        let mut store = BrowserStore::load(&dir).unwrap();
        assert!(store.browser(browser.device_id).unwrap().permissions.remote_input);
        assert!(store.set_permission(Uuid::new_v4(), "remote-input", true).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
}
