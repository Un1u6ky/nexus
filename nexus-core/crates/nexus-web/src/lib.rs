//! Nexus Web is a transport adapter inside the desktop core, not a second Nexus protocol.
//! NXS1 and NXRD stay unchanged. Browsers get a scoped HTTPS/WSS session and only the permissions
//! the computer's owner granted to that browser.
#![allow(clippy::too_many_arguments, clippy::type_complexity)]

mod certificate;
mod h264;
mod input;
mod media;
mod screen;
mod server;
mod store;

use std::fs;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use thiserror::Error;
use uuid::Uuid;

pub use server::{WebEventSink, WebServer};
pub use store::{BrowserInfo, Permissions, PERMISSION_NAMES};

const PREFERENCES_FILE: &str = "preferences.json";

pub const API_VERSION: &str = "nexus.web.v1";
pub const SERVICE_TYPE: &str = "_nexus-web._tcp.local.";
pub const DEFAULT_HTTPS_PORT: u16 = 47624;
pub const DEFAULT_BOOTSTRAP_PORT: u16 = 47625;

/// The policy decisions the desktop app keeps outside the core: per-device clipboard and notification
/// permissions and the global clipboard switch. `Nexus Web` asks before carrying either to a browser or
/// sending clipboard data to a device.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum WebPolicyKind {
    Clipboard = 1,
    Notifications = 2,
}

pub type WebPolicy = Arc<dyn Fn(WebPolicyKind, Uuid) -> bool + Send + Sync>;
/// Hands a browser media request to the app. A start returns `Err` with a person-readable reason when
/// the camera or microphone is busy; the server then rejects it with 409.
pub type HostMedia = Arc<dyn Fn(&str) -> Result<(), String> + Send + Sync>;
pub type HostMicrophone = Arc<dyn Fn(u64, &[u8]) + Send + Sync>;
pub type HostCameraFrame = Arc<dyn Fn(u64, bool, u16, u16, &[u8]) + Send + Sync>;

#[derive(Debug, Error)]
pub enum WebError {
    #[error("{0}")]
    Io(String),
    #[error("{0}")]
    InvalidArgument(String),
    #[error("{0}")]
    Rejected(String),
}

impl From<nexus_core::NexusError> for WebError {
    fn from(value: nexus_core::NexusError) -> Self {
        Self::Io(value.to_string())
    }
}

#[derive(Clone)]
pub struct WebConfig {
    /// The desktop node's own data folder. Nexus Web uses only its `web/` child.
    pub data_dir: PathBuf,
    pub device_id: Uuid,
    pub device_name: String,
    pub platform: String,
    pub capabilities: Vec<String>,
    pub bind: IpAddr,
    pub https_port: u16,
    pub bootstrap_port: u16,
    pub advertise: bool,
    /// The desktop node, when a browser may act on its trusted devices (clipboard).
    pub node: Option<Arc<nexus_core::NexusNode>>,
    /// Where a file the browser sends to this computer is saved, when it is known.
    pub save_dir: Option<PathBuf>,
    /// Puts text into this computer's own clipboard through the desktop app (the host is a clipboard target too).
    pub host_clipboard: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    /// Puts a PNG image into this computer's own clipboard through the desktop app.
    pub host_image: Option<Arc<dyn Fn(&[u8]) + Send + Sync>>,
    /// Hands a feature message from the browser to the desktop app as if it came from this computer.
    pub host_feature: Option<Arc<dyn Fn(&str, &str) + Send + Sync>>,
    /// Screen control from a browser: start, stop, keyframe refresh, quality, stats.
    pub host_screen: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    /// A validated remote-input message from a browser.
    pub host_input: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    /// Asks the app to accept or stop the browser camera and microphone. Busy sources return `Err`.
    pub host_media: Option<HostMedia>,
    /// Asks the app to start or stop capturing the computer's sound for browsers (`start` / `stop`).
    pub host_sound: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    /// One PCM block of the browser microphone, Int16 mono 48 kHz, to the app.
    pub host_microphone: Option<HostMicrophone>,
    /// One H.264 Annex-B frame of the browser camera, to the app.
    pub host_camera_frame: Option<HostCameraFrame>,
    /// The app's clipboard and notification policy. `None` allows everything, as in headless tests.
    pub policy: Option<WebPolicy>,
}

impl WebConfig {
    pub fn new(data_dir: PathBuf, device_id: Uuid, device_name: String, platform: String) -> Self {
        Self {
            data_dir,
            device_id,
            device_name,
            platform,
            capabilities: Vec::new(),
            bind: IpAddr::V4(Ipv4Addr::UNSPECIFIED),
            https_port: DEFAULT_HTTPS_PORT,
            bootstrap_port: DEFAULT_BOOTSTRAP_PORT,
            advertise: true,
            node: None,
            save_dir: None,
            host_clipboard: None,
            host_image: None,
            host_feature: None,
            host_screen: None,
            host_input: None,
            host_media: None,
            host_sound: None,
            host_microphone: None,
            host_camera_frame: None,
            policy: None,
        }
    }

    pub fn socket_addr(&self, port: u16) -> SocketAddr {
        SocketAddr::new(self.bind, port)
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WebStatus {
    pub enabled: bool,
    pub url: String,
    pub urls: Vec<String>,
    pub bootstrap_url: String,
    pub https_port: u16,
    pub bootstrap_port: u16,
    pub pairing_code: String,
    pub pairing_code_expires_unix: u64,
    pub qr_svg: String,
    /// Rows of `0` and `1` for the same QR code, without the quiet zone, so native windows can draw it themselves.
    pub qr_matrix: Vec<String>,
    pub certificate_fingerprint: String,
    pub hostname: String,
    pub browsers: Vec<BrowserInfo>,
    /// Live counters for the native Nexus Web panel: screen, input, camera, microphone, and sound.
    pub activity: WebActivity,
}

/// What browsers are doing with this computer right now, and the counters the apps show.
#[derive(Debug, Clone, Default, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct WebActivity {
    pub screen: bool,
    pub screen_viewers: usize,
    pub screen_fps: u32,
    pub screen_frames: u64,
    pub screen_dropped: u64,
    pub input: bool,
    pub input_dropped: u64,
    pub camera: bool,
    pub microphone: bool,
    pub sound: bool,
    pub media_audio_blocks: u64,
    pub media_video_frames: u64,
    pub media_video_dropped: u64,
}

impl WebStatus {
    pub fn disabled() -> Self {
        Self {
            enabled: false,
            url: String::new(),
            urls: Vec::new(),
            bootstrap_url: String::new(),
            https_port: 0,
            bootstrap_port: 0,
            pairing_code: String::new(),
            pairing_code_expires_unix: 0,
            qr_svg: String::new(),
            qr_matrix: Vec::new(),
            certificate_fingerprint: String::new(),
            hostname: String::new(),
            browsers: Vec::new(),
            activity: WebActivity::default(),
        }
    }
}

/// What the person chose on this computer: whether Nexus Web stays on after a restart, and on which ports.
/// The browser list and the CA live beside it in the node's `web/` folder.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct WebPreferences {
    pub enabled: bool,
    pub https_port: u16,
    pub bootstrap_port: u16,
}

impl Default for WebPreferences {
    fn default() -> Self {
        Self {
            enabled: false,
            https_port: DEFAULT_HTTPS_PORT,
            bootstrap_port: DEFAULT_BOOTSTRAP_PORT,
        }
    }
}

impl WebPreferences {
    pub fn load(data_dir: &Path) -> Self {
        let path = data_dir.join("web").join(PREFERENCES_FILE);
        fs::read(&path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, data_dir: &Path) -> Result<(), WebError> {
        let dir = data_dir.join("web");
        fs::create_dir_all(&dir).map_err(|error| WebError::Io(error.to_string()))?;
        let json = serde_json::to_vec_pretty(self).map_err(|error| WebError::Io(error.to_string()))?;
        nexus_core::write_adapter_private(&dir.join(PREFERENCES_FILE), &json)?;
        Ok(())
    }
}
