use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::time::Duration;

use axum::body::{Body, Bytes};
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{ConnectInfo, DefaultBodyLimit, Path, Query, State};
use axum::http::{header, HeaderMap, HeaderValue, Method, Request, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use axum_server::tls_rustls::RustlsConfig;
use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use futures_util::{stream, StreamExt};
use include_dir::{include_dir, Dir};
use qrcode::render::svg;
use qrcode::QrCode;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::runtime::Runtime;
use tokio::sync::broadcast;
use tower::limit::ConcurrencyLimitLayer;
use uuid::Uuid;

use nexus_core::{NexusEvent, TrustState};

use crate::certificate::LocalCa;
use crate::h264::{annexb_units, avcc, avcc_description, avcc_length_size, avcc_parameter_sets, avcc_to_annexb, codec_string, nal_kind};
use crate::input::{validate_input, INPUT_PER_SECOND, MAX_INPUT_MESSAGE};
use crate::media::{parse_media_binary, MediaHub, MAX_MEDIA_AUDIO, MAX_MEDIA_VIDEO, MEDIA_AUDIO, MEDIA_CONFIG, MEDIA_FRAME};
use crate::screen::{quality_step, screen_config_binary, screen_control, screen_frame_binary, RateLimit, ScreenConfig, ScreenFrame, ScreenHub, MAX_SCREEN_FRAME};
use crate::store::{decode_secret, encode_secret, random_secret, unix_now, AuthenticatedBrowser, BrowserStore, SESSION_COOKIE};
use crate::*;

static ASSETS: Dir<'_> = include_dir!("$CARGO_MANIFEST_DIR/../../../nexus-web/dist");
const PAIR_CODE_LIFETIME: u64 = 5 * 60;
const PAIR_FAILURES: u32 = 5;
const PAIR_WINDOW: u64 = 5 * 60;
const PAIR_LOCK_BASE: u64 = 60;
const MAX_PAIR_SOURCES: usize = 64;
/// What one browser clipboard event may carry. The core allows far more, but a tab has to hold it in a string.
pub const MAX_WEB_CLIPBOARD: usize = 1_000_000;
/// The largest file a browser may upload. The desktop app has no such limit; a tab's request does.
const MAX_WEB_UPLOAD: u64 = 8_000_000_000;
/// How many received files stay offered for download in one server run.
const MAX_RECEIVED_OFFERS: usize = 100;
/// The longest notification JSON a browser is given; the app's envelope is far shorter.
const MAX_WEB_NOTIFICATION: usize = 16 * 1024;
/// The largest clipboard image a browser may send or fetch.
const MAX_WEB_IMAGE: usize = 20_000_000;
/// How many clipboard images stay kept for the browser in one server run.
const MAX_RECEIVED_IMAGES: usize = 20;

#[derive(Debug, Clone)]
enum ServerEvent {
    State,
    Disconnect(Uuid),
    Permissions(Uuid),
    /// A clipboard text from a trusted device, for browsers the owner allowed to see it.
    /// `target` is `None` for a broadcast and `Some(browser)` for a delivery to one browser.
    Clipboard {
        target: Option<Uuid>,
        device_id: Uuid,
        /// `None` when the text is over the browser limit; `bytes` still says how large it was.
        text: Option<String>,
        bytes: usize,
    },
    TransferProgress {
        device_id: Uuid,
        transfer_id: Uuid,
        name: String,
        done: u64,
        total: u64,
        speed: u64,
        eta: i64,
    },
    TransferCompleted {
        transfer_id: Uuid,
        sha256: String,
        /// True when the computer saved the file and the browser may download it.
        downloadable: bool,
    },
    TransferFailed {
        transfer_id: Uuid,
        message: String,
    },
    TransferCancelled {
        transfer_id: Uuid,
    },
    /// A feature message from a device as it arrived; the browser reads the JSON itself.
    Notification {
        target: Option<Uuid>,
        device_id: Uuid,
        json: String,
    },
    /// A file sent to a browser device from this computer or another browser.
    BrowserFile {
        target: Uuid,
        device_id: Uuid,
        id: Uuid,
        name: String,
        bytes: u64,
    },
    /// A link or text sent to a browser device from this computer.
    Handoff {
        target: Uuid,
        device_id: Uuid,
        url: Option<String>,
        text: Option<String>,
    },
    /// A request from the desktop app to the browser (for example to start a source).
    Command {
        target: Uuid,
        action: String,
        json: String,
    },
    /// The controlled computer's current volume, mute state, and allowed actions.
    DeviceState {
        volume: Option<f64>,
        muted: Option<bool>,
        actions: Vec<String>,
    },
    /// A clipboard image from a device, kept under `id` for the browser to fetch.
    ClipboardImage {
        target: Option<Uuid>,
        device_id: Uuid,
        id: Uuid,
        bytes: u64,
    },
    /// The phone's microphone format is known.
    MediaReady {
        sample_rate: u32,
        channels: u32,
    },
    /// One block of the phone's microphone, Int16 PCM, base64.
    MediaAudio {
        timestamp_us: u64,
        sample_rate: u32,
        channels: u32,
        data: String,
    },
    MediaStopped,
    /// The decoder setup for the camera picture: the codec string and the avcC description, both base64 for the description.
    MediaVideoConfig {
        codec: String,
        description: String,
    },
    /// One H.264 access unit as AVCC, base64.
    MediaVideo {
        timestamp_us: u64,
        keyframe: bool,
        data: String,
    },
}

/// A handle the desktop core uses to pass its events into the open browser sessions.
/// The queue is bounded: a browser that falls behind loses old events and is sent the state again.
#[derive(Clone)]
pub struct WebEventSink {
    state: Arc<AppState>,
}

impl WebEventSink {
    /// Copies the events Nexus Web shows in a browser. Text over the browser limit is announced by size only.
    pub fn publish(&self, event: &NexusEvent) {
        match event {
            NexusEvent::TransferProgress { transfer_id, name, .. } => {
                // A browser may cancel a transfer only while an upload it started is sending that name.
                let started = self.state.started_uploads.lock().unwrap_or_else(PoisonError::into_inner).get(name.as_str()).copied().unwrap_or(0) > 0;
                if started {
                    self.state.started_transfers.lock().unwrap_or_else(PoisonError::into_inner).insert(*transfer_id);
                }
            }
            NexusEvent::TransferCompleted { transfer_id, .. }
            | NexusEvent::TransferFailed { transfer_id, .. }
            | NexusEvent::TransferCancelled { transfer_id } => {
                self.state.started_transfers.lock().unwrap_or_else(PoisonError::into_inner).remove(transfer_id);
            }
            _ => {}
        }
        // The desktop app owns per-device clipboard and notification permissions; its policy gates the bridge.
        match event {
            NexusEvent::ClipboardReceived { device_id, .. } if !self.state.allows(WebPolicyKind::Clipboard, *device_id) => return,
            NexusEvent::ClipboardImageReceived { device_id, .. } if !self.state.allows(WebPolicyKind::Clipboard, *device_id) => return,
            NexusEvent::FeatureReceived { device_id, feature, .. } if feature == "notifications" && !self.state.allows(WebPolicyKind::Notifications, *device_id) => return,
            _ => {}
        }
        // The app reads and removes the image file; a hard link keeps a copy for the browser.
        if let NexusEvent::ClipboardImageReceived { device_id, path } = event {
            self.keep_image(*device_id, path);
        }
        // A file the computer saved can be downloaded by the browser that received it.
        if let NexusEvent::TransferCompleted { transfer_id, paths, .. } = event {
            if !paths.is_empty() {
                let mut received = self.state.received.lock().unwrap_or_else(PoisonError::into_inner);
                if received.len() >= MAX_RECEIVED_OFFERS {
                    if let Some(oldest) = received.keys().next().copied() {
                        received.remove(&oldest);
                    }
                }
                received.insert(*transfer_id, paths.iter().map(PathBuf::from).collect());
            }
        }
        if let Some(mut message) = server_event(event) {
            if let ServerEvent::TransferCompleted { transfer_id, downloadable, .. } = &mut message {
                *downloadable = self.state.received.lock().unwrap_or_else(PoisonError::into_inner).contains_key(transfer_id);
            }
            let _ = self.state.events.send(message);
        }
    }

    /// Keeps a copy of a received clipboard image for the browser. The hard link costs no copy and
    /// survives the app removing the original from `clipboard-in`.
    fn keep_image(&self, device_id: Uuid, path: &str) {
        // An image the host itself put in its clipboard is already there; sending it back would only echo.
        if device_id == self.state.config.device_id {
            return;
        }
        let folder = self.state.config.data_dir.join("web").join("clipboard-in");
        if std::fs::create_dir_all(&folder).is_err() {
            return;
        }
        let id = Uuid::new_v4();
        let kept = folder.join(id.to_string());
        if std::fs::hard_link(path, &kept).is_err() {
            return;
        }
        let bytes = std::fs::metadata(&kept).map(|metadata| metadata.len()).unwrap_or(0);
        let mut images = self.state.received_images.lock().unwrap_or_else(PoisonError::into_inner);
        while images.len() >= MAX_RECEIVED_IMAGES {
            let Some(oldest) = images.keys().next().copied() else { break };
            if let Some(old) = images.remove(&oldest) {
                let _ = std::fs::remove_file(old);
            }
        }
        images.insert(id, kept);
        drop(images);
        let _ = self.state.events.send(ServerEvent::ClipboardImage { target: None, device_id, id, bytes });
    }

    /// Passes the phone microphone and camera to browsers. The sound stream stays out: it belongs
    /// to the phone it was opened for.
    pub fn publish_media(&self, notice: &nexus_core::MediaNotice) {
        let message = match notice {
            nexus_core::MediaNotice::Ready { sample_rate, channels, .. } => {
                *self.state.media_format.lock().unwrap_or_else(PoisonError::into_inner) = (*sample_rate, *channels);
                ServerEvent::MediaReady { sample_rate: *sample_rate, channels: *channels }
            }
            nexus_core::MediaNotice::Audio { timestamp_us, bytes } => {
                let (sample_rate, channels) = *self.state.media_format.lock().unwrap_or_else(PoisonError::into_inner);
                if sample_rate == 0 || channels == 0 {
                    return;
                }
                ServerEvent::MediaAudio { timestamp_us: *timestamp_us, sample_rate, channels, data: BASE64.encode(bytes) }
            }
            nexus_core::MediaNotice::Video { timestamp_us, keyframe, bytes } => {
                let units = annexb_units(bytes);
                let sps = units.iter().find(|unit| nal_kind(unit) == 7);
                let pps = units.iter().find(|unit| nal_kind(unit) == 8);
                if let (Some(sps), Some(pps)) = (sps, pps) {
                    if sps.len() >= 4 {
                        let codec = codec_string(sps);
                        let description = BASE64.encode(avcc_description(sps, pps));
                        let mut config = self.state.video_config.lock().unwrap_or_else(PoisonError::into_inner);
                        if config.as_ref() != Some(&(codec.clone(), description.clone())) {
                            *config = Some((codec.clone(), description.clone()));
                            drop(config);
                            let _ = self.state.events.send(ServerEvent::MediaVideoConfig { codec, description });
                        }
                    }
                }
                let slices: Vec<&[u8]> = units.into_iter().filter(|unit| !matches!(nal_kind(unit), 7..=9)).collect();
                if slices.is_empty() {
                    return;
                }
                ServerEvent::MediaVideo { timestamp_us: *timestamp_us, keyframe: *keyframe, data: BASE64.encode(avcc(&slices)) }
            }
            nexus_core::MediaNotice::Stopped { .. } => {
                *self.state.media_format.lock().unwrap_or_else(PoisonError::into_inner) = (0, 0);
                *self.state.video_config.lock().unwrap_or_else(PoisonError::into_inner) = None;
                ServerEvent::MediaStopped
            }
            _ => return,
        };
        let _ = self.state.events.send(message);
    }
}

fn server_event(event: &NexusEvent) -> Option<ServerEvent> {
    match event {
        NexusEvent::ClipboardReceived { device_id, text } => {
            let (text, bytes) = if text.len() <= MAX_WEB_CLIPBOARD { (Some(text.clone()), text.len()) } else { (None, text.len()) };
            Some(ServerEvent::Clipboard { target: None, device_id: *device_id, text, bytes })
        }
        NexusEvent::TransferProgress { device_id, transfer_id, name, bytes_done, bytes_total, speed_bps, eta_ms } => Some(ServerEvent::TransferProgress {
            device_id: *device_id,
            transfer_id: *transfer_id,
            name: name.clone(),
            done: *bytes_done,
            total: *bytes_total,
            speed: *speed_bps,
            eta: *eta_ms,
        }),
        NexusEvent::TransferCompleted { transfer_id, sha256, .. } => Some(ServerEvent::TransferCompleted { transfer_id: *transfer_id, sha256: sha256.clone(), downloadable: false }),
        NexusEvent::TransferFailed { transfer_id, message } => Some(ServerEvent::TransferFailed { transfer_id: *transfer_id, message: message.clone() }),
        NexusEvent::TransferCancelled { transfer_id } => Some(ServerEvent::TransferCancelled { transfer_id: *transfer_id }),
        // Only the notification feature goes to the browser; other feature messages stay with the app.
        NexusEvent::FeatureReceived { device_id, feature, json } if feature == "notifications" => Some(ServerEvent::Notification {
            target: None,
            device_id: *device_id,
            json: json.chars().take(MAX_WEB_NOTIFICATION).collect(),
        }),
        _ => None,
    }
}

#[derive(Debug, Clone)]
struct PairCode {
    digits: String,
    expires_unix: u64,
}

#[derive(Debug, Default)]
struct PairFailures {
    entries: HashMap<IpAddr, (u32, u64, u64)>,
}

impl PairFailures {
    fn check(&mut self, source: IpAddr) -> Result<(), u64> {
        let now = unix_now();
        self.entries.retain(|_, (_, first, _)| now.saturating_sub(*first) < PAIR_WINDOW);
        if self.entries.len() > MAX_PAIR_SOURCES {
            let oldest = self.entries.iter().min_by_key(|(_, (_, first, _))| *first).map(|(ip, _)| *ip);
            if let Some(oldest) = oldest {
                self.entries.remove(&oldest);
            }
        }
        if let Some((_, _, locked)) = self.entries.get(&source) {
            if now < *locked {
                return Err(*locked);
            }
        }
        Ok(())
    }

    fn failed(&mut self, source: IpAddr) {
        let now = unix_now();
        let (count, first, previous_lock) = self.entries.get(&source).copied().unwrap_or((0, now, 0));
        let count = count.saturating_add(1);
        let lock = if count >= PAIR_FAILURES {
            let exponent = (count - PAIR_FAILURES).min(4);
            now + PAIR_LOCK_BASE.saturating_mul(1u64 << exponent)
        } else {
            previous_lock
        };
        self.entries.insert(source, (count, first, lock));
    }

    fn succeeded(&mut self, source: IpAddr) {
        self.entries.remove(&source);
    }
}

#[derive(Debug, Clone)]
struct BrowserFileOffer {
    path: PathBuf,
    name: String,
    bytes: u64,
    device_id: Uuid,
}

/// The browser camera/microphone source currently accepted by the desktop app.
#[derive(Debug, Clone)]
struct WebMediaSource {
    owner: Option<u64>,
    camera: bool,
    microphone: bool,
}

/// The last state the controlled computer reported for the Control page.
#[derive(Debug, Clone, Default)]
struct DeviceStateSnapshot {
    volume: Option<f64>,
    muted: Option<bool>,
    actions: Vec<String>,
}

impl DeviceStateSnapshot {
    fn to_json(&self) -> Value {
        json!({
            "volume": self.volume,
            "muted": self.muted,
            "actions": self.actions,
        })
    }
}

struct AppState {
    config: WebConfig,
    /// The desktop node, when a browser may act on its trusted devices. `None` in tests and headless runs.
    node: Option<Arc<nexus_core::NexusNode>>,
    /// Writes text into this computer's clipboard through the desktop app.
    host_clipboard: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    /// Writes a PNG image into this computer's clipboard through the desktop app.
    host_image: Option<Arc<dyn Fn(&[u8]) + Send + Sync>>,
    /// Hands a feature message from the browser to the desktop app as if it came from this computer.
    host_feature: Option<Arc<dyn Fn(&str, &str) + Send + Sync>>,
    host_screen: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    host_input: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    host_media: Option<HostMedia>,
    host_sound: Option<Arc<dyn Fn(&str) + Send + Sync>>,
    host_microphone: Option<HostMicrophone>,
    host_camera_frame: Option<HostCameraFrame>,
    screen: ScreenHub,
    media: MediaHub,
    web_source: Mutex<Option<WebMediaSource>>,
    screen_active: AtomicUsize,
    input_active: AtomicUsize,
    input_dropped: AtomicU64,
    sound_notice: AtomicBool,
    sound_muted: AtomicBool,
    /// The latest volume/mute state reported by the app for the Control page.
    device_state: Mutex<Option<DeviceStateSnapshot>>,
    /// Clipboard images from devices, by id, kept for the browser to fetch.
    received_images: Mutex<HashMap<Uuid, PathBuf>>,
    ca: LocalCa,
    hostname: String,
    aliases: Vec<String>,
    addresses: Vec<IpAddr>,
    https_port: u16,
    bootstrap_port: u16,
    store: Mutex<BrowserStore>,
    code: Mutex<PairCode>,
    failures: Mutex<PairFailures>,
    events: broadcast::Sender<ServerEvent>,
    /// App-level clipboard and notification policy.
    policy: Option<WebPolicy>,
    /// Names of uploads the browser started and has not finished, with active senders per name.
    started_uploads: Mutex<HashMap<String, usize>>,
    /// Transfer ids started by a browser upload, so it may cancel only those.
    started_transfers: Mutex<HashSet<Uuid>>,
    /// Serializes writes and finishing of one upload.
    upload_locks: Mutex<HashMap<Uuid, Arc<tokio::sync::Mutex<()>>>>,
    /// Files the computer received, by transfer id, offered to the browser for download.
    received: Mutex<HashMap<Uuid, Vec<PathBuf>>>,
    /// Files sent to a browser device, offered for download by its id.
    browser_files: Mutex<HashMap<Uuid, BrowserFileOffer>>,
    /// The phone microphone format, from the last Ready notice.
    media_format: Mutex<(u32, u32)>,
    /// The codec and avcC description sent to the browser, so it is sent again only when they change.
    video_config: Mutex<Option<(String, String)>>,
    /// The QR code of the bootstrap address is fixed while the server runs.
    qr_svg: String,
    qr_matrix: Vec<String>,
}

impl AppState {
    fn allows(&self, kind: WebPolicyKind, device: Uuid) -> bool {
        self.policy.as_ref().is_none_or(|policy| policy(kind, device))
    }

    fn upload_lock(&self, id: Uuid) -> Arc<tokio::sync::Mutex<()>> {
        let mut locks = self.upload_locks.lock().unwrap_or_else(PoisonError::into_inner);
        Arc::clone(locks.entry(id).or_insert_with(|| Arc::new(tokio::sync::Mutex::new(()))))
    }

    fn https_urls(&self) -> Vec<String> {
        let mut urls = vec![self.canonical_url()];
        urls.extend(self.aliases.iter().map(|alias| format!("https://{}:{}/", alias, self.https_port)));
        urls.extend(self.addresses.iter().filter(|address| !address.is_unspecified()).map(|address| format_url("https", *address, self.https_port)));
        let mut seen = HashSet::new();
        urls.retain(|url| seen.insert(url.clone()));
        urls
    }

    fn bootstrap_urls(&self) -> Vec<String> {
        let mut urls = vec![format!("http://{}:{}/", host_for_url(self.hostname.clone()), self.bootstrap_port)];
        urls.extend(self.aliases.iter().map(|alias| format!("http://{alias}:{}/", self.bootstrap_port)));
        urls.extend(self.addresses.iter().filter(|address| !address.is_unspecified()).map(|address| format_url("http", *address, self.bootstrap_port)));
        let mut seen = HashSet::new();
        urls.retain(|url| seen.insert(url.clone()));
        urls
    }

    fn status(&self) -> WebStatus {
        let canonical = self.canonical_url();
        let urls = self.https_urls();
        let bootstrap_url = format!("http://{}:{}/", host_for_url(self.hostname.clone()), self.bootstrap_port);
        let code = { let guard = self.code.lock().unwrap_or_else(PoisonError::into_inner); (*guard).clone() };
        WebStatus {
            enabled: true,
            url: canonical,
            urls,
            bootstrap_url,
            https_port: self.https_port,
            bootstrap_port: self.bootstrap_port,
            pairing_code: display_code(&code.digits),
            pairing_code_expires_unix: code.expires_unix,
            qr_svg: self.qr_svg.clone(),
            qr_matrix: self.qr_matrix.clone(),
            certificate_fingerprint: self.ca.fingerprint(),
            hostname: self.hostname.trim_end_matches('.').to_string(),
            browsers: self.store.lock().unwrap_or_else(PoisonError::into_inner).list(),
            activity: self.activity(),
        }
    }

    fn activity(&self) -> WebActivity {
        let source = self.web_source.lock().unwrap_or_else(PoisonError::into_inner).clone();
        WebActivity {
            screen: self.screen.active_viewers() > 0,
            screen_viewers: self.screen.viewers(),
            screen_fps: self.screen.fps(),
            screen_frames: self.screen.frames_sent(),
            screen_dropped: self.screen.dropped_frames(),
            input: self.input_active.load(Ordering::Relaxed) > 0,
            input_dropped: self.input_dropped.load(Ordering::Relaxed),
            camera: source.as_ref().is_some_and(|source| source.camera),
            microphone: source.as_ref().is_some_and(|source| source.microphone),
            sound: self.media.sound_listeners() > 0,
            media_audio_blocks: self.media.audio_blocks(),
            media_video_frames: self.media.video_frames(),
            media_video_dropped: self.media.dropped_video(),
        }
    }

    /// Starts or updates the browser camera/microphone source. Another owner cannot take it over.
    fn start_web_source(&self, owner: Option<u64>, camera: bool, microphone: bool) -> Result<(), String> {
        let mut source = self.web_source.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(current) = source.as_ref() {
            if current.owner != owner {
                return Err("The camera or microphone is already in use.".into());
            }
            if current.camera == camera && current.microphone == microphone {
                return Ok(());
            }
            let json = serde_json::json!({ "camera": camera, "microphone": microphone }).to_string();
            if let Some(host) = &self.host_media {
                host(&json)?;
            }
            if camera || microphone {
                *source = Some(WebMediaSource { owner, camera, microphone });
            } else {
                *source = None;
            }
            return Ok(());
        }
        if !camera && !microphone {
            return Ok(());
        }
        if self.node.as_ref().is_some_and(|node| node.media_busy()) {
            return Err("This computer is already sharing its camera or microphone with a device.".into());
        }
        let json = serde_json::json!({ "camera": camera, "microphone": microphone }).to_string();
        if let Some(host) = &self.host_media {
            host(&json)?;
        }
        *source = Some(WebMediaSource { owner, camera, microphone });
        Ok(())
    }

    /// Stops the browser source if `owner` is None or matches its owner. Returns true if it was running.
    fn stop_web_source(&self, owner: Option<u64>) -> bool {
        let removed = {
            let mut source = self.web_source.lock().unwrap_or_else(PoisonError::into_inner);
            match source.as_ref() {
                Some(current) if owner.is_none() || current.owner == owner => source.take(),
                _ => None,
            }
        };
        if removed.is_some() {
            if let Some(host) = &self.host_media {
                let _ = host(r#"{"camera":false,"microphone":false}"#);
            }
            true
        } else {
            false
        }
    }

    fn media_source_flags(&self) -> (bool, bool) {
        self.web_source.lock().unwrap_or_else(PoisonError::into_inner).as_ref().map_or((false, false), |source| (source.camera, source.microphone))
    }

    fn send_screen_event(&self, json: &str) {
        if let Some(host) = &self.host_screen {
            host(json);
        }
    }

    fn send_input_event(&self, json: &str) {
        if let Some(host) = &self.host_input {
            host(json);
        }
    }

    fn send_sound_event(&self, action: &str) {
        if let Some(host) = &self.host_sound {
            host(action);
        }
    }

    fn stop_sound_capture(&self) {
        self.sound_muted.store(false, Ordering::Release);
        if self.media.clear_sound() && self.sound_notice.swap(false, Ordering::AcqRel) {
            self.send_sound_event("stop");
        }
    }

    fn announce_sound_mute(&self, muted: bool) {
        let previous = self.sound_muted.swap(muted, Ordering::AcqRel);
        if previous != muted && self.media.sound_listeners() > 0 {
            self.send_sound_event(if muted { "mute" } else { "unmute" });
        }
    }

    fn stop_all_browser_actions(&self) {
        if self.input_active.swap(0, Ordering::AcqRel) > 0 {
            self.send_input_event(r#"{"kind":"control","action":"release"}"#);
            self.send_input_event(r#"{"kind":"control","action":"stop"}"#);
        }
        if self.screen_active.swap(0, Ordering::AcqRel) > 0 {
            self.send_screen_event(r#"{"kind":"control","action":"stop"}"#);
        }
        self.stop_web_source(None);
        self.stop_sound_capture();
    }

    fn canonical_url(&self) -> String {
        format!("https://{}:{}/", self.hostname.trim_end_matches('.'), self.https_port)
    }

    fn ensure_code(&self) {
        let now = unix_now();
        let mut code = self.code.lock().unwrap_or_else(PoisonError::into_inner);
        if now >= code.expires_unix {
            *code = new_pair_code();
        }
    }

    fn validate_host(&self, request: &Request<Body>, port: u16) -> bool {
        host_matches(request_host(request).as_deref(), &self.hostname, &self.aliases, &self.addresses, port)
    }

    fn validate_origin(&self, request: &Request<Body>, _websocket: bool) -> bool {
        let Some(origin) = request.headers().get(header::ORIGIN).and_then(|value| value.to_str().ok()) else {
            return false;
        };
        // HTTP/2 carries the address in `:authority` and sends no `Host` header.
        let Some(host) = request_host(request) else {
            return false;
        };
        origin.strip_prefix("https://").is_some_and(|origin_host| origin_host.eq_ignore_ascii_case(&host))
    }
}

pub struct WebServer {
    state: Arc<AppState>,
    runtime: Option<Runtime>,
    mdns: Option<mdns_sd::ServiceDaemon>,
    mdns_fullname: String,
}

impl WebServer {
    pub fn start(config: WebConfig) -> Result<Self, WebError> {
        validate_config(&config)?;
        let web_dir = config.data_dir.join("web");
        // Uploads of an earlier run never outlive it: their transfers are gone.
        let _ = std::fs::remove_dir_all(web_dir.join("uploads"));
        let _ = std::fs::remove_dir_all(web_dir.join("clipboard-in"));
        let ca = LocalCa::load_or_create(&web_dir, config.device_id)?;
        let store = BrowserStore::load(&web_dir)?;
        // The suffix comes from the CA fingerprint, not the device id: announcements then carry no permanent identifier.
        let hostname = unique_hostname(&config.device_name, &ca.fingerprint());
        let aliases = system_host_aliases(&hostname);
        let mut addresses = nexus_discovery::local_ipv4s().into_iter().map(IpAddr::V4).collect::<Vec<_>>();
        if config.bind.is_loopback() && !addresses.contains(&config.bind) {
            addresses.push(config.bind);
        }
        addresses.sort();
        addresses.dedup();
        let leaf = ca.issue(&hostname, &aliases, &addresses)?;
        let https_listener = std::net::TcpListener::bind(config.socket_addr(config.https_port)).map_err(|error| WebError::Io(format!("The Nexus Web HTTPS port could not be opened: {error}")))?;
        let https_port = https_listener.local_addr().map_err(|error| WebError::Io(error.to_string()))?.port();
        let bootstrap_listener = std::net::TcpListener::bind(config.socket_addr(config.bootstrap_port)).map_err(|error| WebError::Io(format!("The Nexus Web bootstrap port could not be opened: {error}")))?;
        bootstrap_listener.set_nonblocking(true).map_err(|error| WebError::Io(error.to_string()))?;
        let bootstrap_port = bootstrap_listener.local_addr().map_err(|error| WebError::Io(error.to_string()))?.port();
        let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).thread_name("nexus-web").enable_all().build().map_err(|error| WebError::Io(error.to_string()))?;
        let (events, _) = broadcast::channel(64);
        let bootstrap_url = format!("http://{}:{}/", host_for_url(hostname.clone()), bootstrap_port);
        let qr_svg = qr_svg(&bootstrap_url).unwrap_or_default();
        let qr_matrix = qr_matrix(&bootstrap_url);
        let state = Arc::new(AppState {
            config: config.clone(),
            node: config.node.clone(),
            host_clipboard: config.host_clipboard.clone(),
            host_image: config.host_image.clone(),
            host_feature: config.host_feature.clone(),
            host_screen: config.host_screen.clone(),
            host_input: config.host_input.clone(),
            host_media: config.host_media.clone(),
            host_sound: config.host_sound.clone(),
            host_microphone: config.host_microphone.clone(),
            host_camera_frame: config.host_camera_frame.clone(),
            screen: ScreenHub::default(),
            media: MediaHub::default(),
            web_source: Mutex::new(None),
            screen_active: AtomicUsize::new(0),
            input_active: AtomicUsize::new(0),
            input_dropped: AtomicU64::new(0),
            sound_notice: AtomicBool::new(false),
            sound_muted: AtomicBool::new(false),
            device_state: Mutex::new(None),
            policy: config.policy.clone(),
            received_images: Mutex::new(HashMap::new()),
            ca,
            hostname,
            aliases,
            addresses,
            https_port,
            bootstrap_port,
            store: Mutex::new(store),
            code: Mutex::new(new_pair_code()),
            failures: Mutex::new(PairFailures::default()),
            events,
            started_uploads: Mutex::new(HashMap::new()),
            started_transfers: Mutex::new(HashSet::new()),
            upload_locks: Mutex::new(HashMap::new()),
            received: Mutex::new(HashMap::new()),
            browser_files: Mutex::new(HashMap::new()),
            media_format: Mutex::new((0, 0)),
            video_config: Mutex::new(None),
            qr_svg,
            qr_matrix,
        });
        let tls = runtime.block_on(RustlsConfig::from_der(leaf.chain, leaf.key.to_vec())).map_err(|error| WebError::Io(error.to_string()))?;
        runtime.block_on(async {
            let app = app_router(Arc::clone(&state));
            let https = axum_server::from_tcp_rustls(https_listener, tls)
                .map_err(|error| WebError::Io(error.to_string()))?
                .serve(app.into_make_service_with_connect_info::<SocketAddr>());
            tokio::spawn(https);
            let listener = tokio::net::TcpListener::from_std(bootstrap_listener).map_err(|error| WebError::Io(error.to_string()))?;
            let bootstrap = axum::serve(listener, bootstrap_router(Arc::clone(&state)).into_make_service_with_connect_info::<SocketAddr>());
            tokio::spawn(async move { bootstrap.await });
            Ok::<(), WebError>(())
        })?;
        let (mdns, mdns_fullname) = if config.advertise {
            let (daemon, fullname) = advertise(&state)?;
            (Some(daemon), fullname)
        } else {
            (None, String::new())
        };
        state.ensure_code();
        Ok(Self { state, runtime: Some(runtime), mdns, mdns_fullname })
    }

    pub fn status(&self) -> WebStatus {
        self.state.ensure_code();
        self.state.status()
    }

    pub fn rotate_pairing_code(&self) -> WebStatus {
        *self.state.code.lock().unwrap_or_else(PoisonError::into_inner) = new_pair_code();
        self.state.status()
    }

    pub fn certificate_pem(&self) -> String {
        pem::encode(&pem::Pem::new("CERTIFICATE", self.state.ca.certificate_der.clone()))
    }

    pub fn certificate_der(&self) -> Vec<u8> {
        self.state.ca.certificate_der.clone()
    }

    /// The handle the desktop core passes its events through. It stays valid while the server runs.
    pub fn event_sink(&self) -> WebEventSink {
        WebEventSink { state: Arc::clone(&self.state) }
    }

    pub fn set_permission(&self, device_id: Uuid, name: &str, allowed: bool) -> Result<(), WebError> {
        self.state.store.lock().unwrap_or_else(PoisonError::into_inner).set_permission(device_id, name, allowed)?;
        let _ = self.state.events.send(ServerEvent::Permissions(device_id));
        if !allowed && name == "media" {
            if let Some(node) = &self.state.node {
                node.stop_media_with("browser");
            }
            self.state.stop_web_source(None);
            self.state.stop_sound_capture();
        }
        Ok(())
    }

    /// Accepts one compressed H.264 Annex-B frame from the desktop app and queues it for browser viewers.
    pub fn screen_frame(&self, data: &[u8], timestamp_us: u64, keyframe: bool, width: u16, height: u16, fps: u16) -> Result<(), WebError> {
        if data.is_empty() || data.len() > MAX_SCREEN_FRAME {
            return Err(WebError::InvalidArgument("The screen frame is empty or larger than 4 MB.".into()));
        }
        if width == 0 || height == 0 {
            return Err(WebError::InvalidArgument("The screen frame has no size.".into()));
        }
        let units = annexb_units(data);
        if units.is_empty() {
            return Err(WebError::Io("The screen frame is not Annex-B H.264.".into()));
        }
        let sps = units.iter().find(|unit| nal_kind(unit) == 7).copied();
        let pps = units.iter().find(|unit| nal_kind(unit) == 8).copied();
        if let (Some(sps), Some(pps)) = (sps, pps) {
            if sps.len() >= 4 {
                let config = ScreenConfig {
                    codec: codec_string(sps),
                    description: avcc_description(sps, pps),
                    width,
                    height,
                    fps,
                };
                self.state.screen.publish_config(config);
            }
        }
        let slices: Vec<&[u8]> = units.into_iter().filter(|unit| !matches!(nal_kind(unit), 7..=9)).collect();
        if slices.is_empty() {
            return Ok(());
        }
        let payload = avcc(&slices);
        if payload.len() > MAX_SCREEN_FRAME {
            return Err(WebError::InvalidArgument("The screen frame is larger than 4 MB.".into()));
        }
        self.state.screen.publish_frame(Arc::new(ScreenFrame { timestamp_us, keyframe, width, height, data: payload }));
        Ok(())
    }

    /// Copies one system sound block (Int16 stereo 48 kHz) into the queues of browsers listening to it.
    pub fn sound_audio(&self, timestamp_us: u64, data: &[u8]) -> Result<(), WebError> {
        if data.is_empty() || !data.len().is_multiple_of(2) {
            return Err(WebError::InvalidArgument("The sound block is empty or not Int16 PCM.".into()));
        }
        if data.len() > 1024 * 1024 {
            return Err(WebError::InvalidArgument("The sound block is larger than 1 MB.".into()));
        }
        self.state.media.publish_sound(timestamp_us, data);
        Ok(())
    }

    /// Stops the browser camera/microphone source and any browser sound capture from the native window.
    pub fn stop_browser_media(&self) {
        self.state.stop_web_source(None);
        self.state.stop_sound_capture();
        self.state.media.broadcast_text(&json!({"type": "media", "state": "stopped", "reason": "stop"}).to_string());
    }

    /// Tells connected browsers why the app could not start the screen or input.
    pub fn report_error(&self, code: &str, message: &str) {
        let code = match code {
            "permission" | "session" | "core" | "too_many" | "no_accessibility" | "no_screen_recording" | "media_busy" | "no_encoder" | "no_capture" => code,
            _ => "core",
        };
        let safe: String = message.chars().filter(|character| !character.is_control()).take(256).collect();
        let text = json!({ "type": "error", "code": code, "message": safe }).to_string();
        self.state.screen.push_error(text.clone());
        self.state.media.broadcast_text(&text);
    }

    pub fn disconnect(&self, device_id: Uuid) -> Result<(), WebError> {
        self.state.store.lock().unwrap_or_else(PoisonError::into_inner).disconnect(device_id)?;
        let _ = self.state.events.send(ServerEvent::Disconnect(device_id));
        Ok(())
    }

    pub fn revoke(&self, device_id: Uuid) -> Result<(), WebError> {
        self.state.store.lock().unwrap_or_else(PoisonError::into_inner).revoke(device_id)?;
        let _ = self.state.events.send(ServerEvent::Disconnect(device_id));
        Ok(())
    }

    /// Every browser paired through Nexus Web, for the desktop app's device list.
    pub fn browsers(&self) -> Vec<BrowserInfo> {
        self.state.store.lock().unwrap_or_else(PoisonError::into_inner).list()
    }

    pub fn browser(&self, device_id: Uuid) -> Option<BrowserInfo> {
        self.state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(device_id)
    }

    pub fn is_browser(&self, device_id: Uuid) -> bool {
        self.browser(device_id).is_some()
    }

    fn check_browser_permission(&self, target: Uuid, allowed: impl Fn(&Permissions) -> bool, message: &str) -> Result<(), WebError> {
        let browser = self.browser(target).ok_or_else(|| WebError::InvalidArgument("Unknown browser.".into()))?;
        if !allowed(&browser.permissions) {
            return Err(WebError::Rejected(message.into()));
        }
        Ok(())
    }

    fn deliver_clipboard_text(&self, target: Uuid, from: Uuid, text: &str) -> Result<(), WebError> {
        self.check_browser_permission(target, |permissions| permissions.clipboard, "The clipboard is not allowed for this browser.")?;
        if text.is_empty() || text.len() > MAX_WEB_CLIPBOARD {
            return Err(WebError::InvalidArgument("The clipboard text is empty or too long.".into()));
        }
        let _ = self.state.events.send(ServerEvent::Clipboard { target: Some(target), device_id: from, text: Some(text.to_string()), bytes: text.len() });
        Ok(())
    }

    pub fn deliver_clipboard(&self, target: Uuid, from: Uuid, text: &str) -> Result<(), WebError> {
        self.deliver_clipboard_text(target, from, text)
    }

    pub fn deliver_clipboard_image(&self, target: Uuid, from: Uuid, bytes: &[u8]) -> Result<Uuid, WebError> {
        self.check_browser_permission(target, |permissions| permissions.clipboard, "The clipboard is not allowed for this browser.")?;
        if bytes.is_empty() || bytes.len() > MAX_WEB_IMAGE {
            return Err(WebError::InvalidArgument("The image is empty or too large.".into()));
        }
        let folder = self.state.config.data_dir.join("web").join("clipboard-in");
        std::fs::create_dir_all(&folder).map_err(|error| WebError::Io(error.to_string()))?;
        let id = Uuid::new_v4();
        let path = folder.join(id.to_string());
        std::fs::write(&path, bytes).map_err(|error| WebError::Io(error.to_string()))?;
        {
            let mut images = self.state.received_images.lock().unwrap_or_else(PoisonError::into_inner);
            while images.len() >= MAX_RECEIVED_IMAGES {
                let Some(oldest) = images.keys().next().copied() else { break };
                if let Some(old) = images.remove(&oldest) {
                    let _ = std::fs::remove_file(old);
                }
            }
            images.insert(id, path);
        }
        let _ = self.state.events.send(ServerEvent::ClipboardImage { target: Some(target), device_id: from, id, bytes: bytes.len() as u64 });
        Ok(id)
    }

    fn store_browser_file(&self, target: Uuid, from: Uuid, name: &str, source: &std::path::Path) -> Result<(Uuid, String, u64), WebError> {
        self.check_browser_permission(target, |permissions| permissions.files, "Files are not allowed for this browser.")?;
        let metadata = std::fs::metadata(source).map_err(|error| WebError::Io(error.to_string()))?;
        if !metadata.is_file() {
            return Err(WebError::InvalidArgument("Only a file can be sent to a browser.".into()));
        }
        let safe = safe_file_name(name).ok_or_else(|| WebError::InvalidArgument("The file name is not valid.".into()))?;
        let bytes = metadata.len();
        let sha256 = hash_file(source).map_err(WebError::Io)?;
        let id = Uuid::new_v4();
        let folder = self.state.config.data_dir.join("web").join("inbox").join(id.to_string());
        std::fs::create_dir_all(&folder).map_err(|error| WebError::Io(error.to_string()))?;
        let destination = folder.join(&safe);
        std::fs::copy(source, &destination).map_err(|error| WebError::Io(error.to_string()))?;
        {
            let mut files = self.state.browser_files.lock().unwrap_or_else(PoisonError::into_inner);
            while files.len() >= MAX_RECEIVED_OFFERS {
                let Some(oldest) = files.keys().next().copied() else { break };
                if let Some(old) = files.remove(&oldest) {
                    if let Some(parent) = old.path.parent() {
                        let _ = std::fs::remove_dir_all(parent);
                    }
                }
            }
            files.insert(id, BrowserFileOffer { path: destination, name: safe.clone(), bytes, device_id: target });
        }
        let _ = self.state.events.send(ServerEvent::BrowserFile { target, device_id: from, id, name: safe, bytes });
        Ok((id, sha256, bytes))
    }

    pub fn deliver_file(&self, target: Uuid, from: Uuid, path: &std::path::Path) -> Result<(Uuid, String, u64), WebError> {
        self.store_browser_file(target, from, path.file_name().and_then(|name| name.to_str()).unwrap_or("file"), path)
    }

    pub fn deliver_handoff(&self, target: Uuid, from: Uuid, json: &str) -> Result<(), WebError> {
        self.check_browser_permission(target, |permissions| permissions.handoff, "Handoff is not allowed for this browser.")?;
        let value: Value = serde_json::from_str(json).map_err(|_| WebError::InvalidArgument("The handoff message is not JSON.".into()))?;
        let url = value.get("url").and_then(Value::as_str).filter(|url| !url.is_empty()).map(str::to_string);
        let text = value.get("text").and_then(Value::as_str).filter(|text| !text.is_empty()).map(str::to_string);
        if url.is_none() && text.is_none() {
            return Err(WebError::InvalidArgument("The handoff message is empty.".into()));
        }
        let _ = self.state.events.send(ServerEvent::Handoff { target, device_id: from, url, text });
        Ok(())
    }

    pub fn deliver_feature(&self, target: Uuid, from: Uuid, feature: &str, json: &str) -> Result<(), WebError> {
        match feature {
            // Notifications travel only from a phone to the computer and the browser; never from the computer.
            "handoff" => self.deliver_handoff(target, from, json),
            _ => Err(WebError::InvalidArgument("That feature is not available in a browser.".into())),
        }
    }

    /// Forwards a phone notification the desktop app received outside the core (an iPhone's ANCS
    /// notification on Windows and Linux) to browsers that allow notifications. The app has already
    /// checked the device's permission; the policy check keeps a turned-off device from reaching them.
    pub fn publish_phone_notification(&self, device_id: Uuid, json: &str) -> Result<(), WebError> {
        if json.is_empty() || json.len() > MAX_WEB_NOTIFICATION {
            return Err(WebError::InvalidArgument("The phone notification is empty or too large.".into()));
        }
        serde_json::from_str::<Value>(json).map_err(|_| WebError::InvalidArgument("The phone notification is not JSON.".into()))?;
        if device_id != Uuid::nil() && !self.state.allows(WebPolicyKind::Notifications, device_id) {
            return Ok(());
        }
        let _ = self.state.events.send(ServerEvent::Notification {
            target: None,
            device_id,
            json: json.to_string(),
        });
        Ok(())
    }

    /// Stores and broadcasts the controlled computer's latest volume and mute state. The app reports it
    /// after a command or state request through `nexus_send_feature` to its own id. Only device-control
    /// state is accepted; anything else is ignored by the caller.
    pub fn publish_device_state(&self, json: &str) -> Result<(), WebError> {
        let value: Value = serde_json::from_str(json).map_err(|_| WebError::InvalidArgument("The device state is not JSON.".into()))?;
        let feature = value.get("feature").and_then(Value::as_str).unwrap_or("");
        let kind = value.get("kind").and_then(Value::as_str).unwrap_or("");
        if !matches!(feature, "device-control" | "media-control") || kind != "state" {
            return Err(WebError::InvalidArgument("That feature message is not a device state.".into()));
        }
        let snapshot = DeviceStateSnapshot {
            volume: value.get("volume").and_then(Value::as_f64).map(|volume| volume.clamp(0.0, 1.0)),
            muted: value.get("muted").and_then(Value::as_bool),
            actions: value.get("actions")
                .and_then(Value::as_array)
                .map(|items| items.iter().filter_map(Value::as_str).map(|action| action.chars().take(32).collect()).collect())
                .unwrap_or_default(),
        };
        *self.state.device_state.lock().unwrap_or_else(PoisonError::into_inner) = Some(snapshot.clone());
        let _ = self.state.events.send(ServerEvent::DeviceState { volume: snapshot.volume, muted: snapshot.muted, actions: snapshot.actions });
        Ok(())
    }

    pub fn command_browser(&self, target: Uuid, action: &str, json: &str) -> Result<(), WebError> {
        if !self.is_browser(target) {
            return Err(WebError::InvalidArgument("Unknown browser.".into()));
        }
        let action: String = action.chars().filter(|character| character.is_ascii_alphanumeric() || *character == '-' || *character == '_').take(32).collect();
        if action.is_empty() {
            return Err(WebError::InvalidArgument("The command is empty.".into()));
        }
        let safe: String = json.chars().filter(|character| !character.is_control()).take(2048).collect();
        let _ = self.state.events.send(ServerEvent::Command { target, action, json: safe });
        Ok(())
    }

    pub fn stop(&mut self) {
        self.state.stop_all_browser_actions();
        if let Some(daemon) = self.mdns.take() {
            if !self.mdns_fullname.is_empty() {
                let _ = daemon.unregister(&self.mdns_fullname);
            }
            let _ = daemon.shutdown();
        }
        self.runtime.take();
        // Kept clipboard images belong to this run only.
        let images = std::mem::take(&mut *self.state.received_images.lock().unwrap_or_else(PoisonError::into_inner));
        for path in images.values() {
            let _ = std::fs::remove_file(path);
        }
        // Files sent to browsers belong to this run only.
        let files = std::mem::take(&mut *self.state.browser_files.lock().unwrap_or_else(PoisonError::into_inner));
        for offer in files.values() {
            if let Some(parent) = offer.path.parent() {
                let _ = std::fs::remove_dir_all(parent);
            }
        }
        let inbox = self.state.config.data_dir.join("web").join("inbox");
        let _ = std::fs::remove_dir_all(inbox);
    }
}

impl Drop for WebServer {
    fn drop(&mut self) {
        self.stop();
    }
}

fn app_router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/", get(static_asset))
        .route("/manifest.webmanifest", get(static_asset))
        .route("/sw.js", get(static_asset))
        .route("/precache.json", get(static_asset))
        .route("/favicon.svg", get(static_asset))
        .route("/icons/{*path}", get(static_asset))
        .route("/assets/{*path}", get(static_asset))
        .route("/api/v1/info", get(public_info))
        .route("/api/v1/pair", post(pair_browser))
        .route("/api/v1/sessions", post(open_session))
        .route("/api/v1/session", get(session_state).delete(close_session))
        .route("/api/v1/clipboard", post(send_clipboard).layer(DefaultBodyLimit::max(MAX_WEB_CLIPBOARD * 6 + 4096)))
        .route("/api/v1/clipboard/devices", get(clipboard_devices))
        .route("/api/v1/clipboard/image", post(send_clipboard_image))
        .route("/api/v1/clipboard/images/{id}", get(clipboard_image))
        .route("/api/v1/uploads", post(create_upload))
        .route("/api/v1/uploads/{id}", put(put_upload).delete(delete_upload))
        .route("/api/v1/uploads/{id}/finish", post(finish_upload))
        .route("/api/v1/files/devices", get(file_devices))
        .route("/api/v1/files/{id}/cancel", post(cancel_transfer))
        .route("/api/v1/files/received/{id}", get(download_received))
        .route("/api/v1/files/inbox/{id}", get(download_browser_file))
        .route("/api/v1/devices", get(trusted_devices))
        .route("/api/v1/browsers", get(web_browsers))
        .route("/api/v1/device/command", post(device_command))
        .route("/api/v1/device/state", get(device_state).post(request_device_state))
        .route("/api/v1/notifications/reply", post(reply_notification))
        .route("/api/v1/media/devices", get(media_devices))
        .route("/api/v1/media/open", post(media_open))
        .route("/api/v1/media/close", post(media_close))
        .route("/api/v1/media/source", post(media_source))
        .route("/api/v1/media", get(media_socket))
        .route("/api/v1/screen", get(screen_socket))
        .route("/api/v1/handoff", post(handoff).layer(DefaultBodyLimit::max(12_000 * 6 + 4096)))
        .route("/api/v1/handoff/devices", get(handoff_devices))
        .route("/api/v1/events", get(events_socket))
        .fallback(not_found)
        .layer(DefaultBodyLimit::max(16 * 1024))
        .layer(middleware::from_fn_with_state(Arc::clone(&state), move |State(state): State<Arc<AppState>>, request: Request<Body>, next: Next| async move {
            if !state.validate_host(&request, state.https_port) {
                return api_error(StatusCode::MISDIRECTED_REQUEST, "bad_host", "Use the address shown in Nexus Web on the computer.").into_response();
            }
            let websocket = matches!(request.uri().path(), "/api/v1/events" | "/api/v1/screen" | "/api/v1/media");
            let mutating = matches!(*request.method(), Method::POST | Method::DELETE | Method::PUT | Method::PATCH);
            if (mutating || websocket) && !state.validate_origin(&request, websocket) {
                return api_error(StatusCode::FORBIDDEN, "bad_origin", "The request did not come from this Nexus Web page.").into_response();
            }
            next.run(request).await
        }))
        .layer(middleware::from_fn(no_store_api))
        .layer(middleware::from_fn_with_state(Arc::clone(&state), security_headers))
        .layer(middleware::from_fn(api_timeout))
        .layer(ConcurrencyLimitLayer::new(64))
        .with_state(state)
}

fn bootstrap_router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/", get(bootstrap_page))
        .route("/bootstrap.css", get(bootstrap_css))
        .route("/favicon.svg", get(static_asset))
        .route("/ca.cer", get(ca_der))
        .route("/ca.pem", get(ca_pem))
        .fallback(|| async { StatusCode::NOT_FOUND })
        .layer(middleware::from_fn_with_state(Arc::clone(&state), move |State(state): State<Arc<AppState>>, request: Request<Body>, next: Next| async move {
            if !state.validate_host(&request, state.bootstrap_port) {
                return (StatusCode::MISDIRECTED_REQUEST, "Use the bootstrap address shown in Nexus Web on the computer.").into_response();
            }
            next.run(request).await
        }))
        .layer(middleware::from_fn_with_state(Arc::clone(&state), security_headers))
        .with_state(state)
}

/// Ordinary API calls are bounded in time; uploads and clipboard sends wait for the peer or the transfer.
async fn api_timeout(request: Request<Body>, next: Next) -> Response {
    let path = request.uri().path().to_string();
    let limit = if path.starts_with("/api/v1/uploads") || path.starts_with("/api/v1/clipboard") {
        Duration::from_secs(6 * 60 * 60)
    } else {
        Duration::from_secs(15)
    };
    match tokio::time::timeout(limit, next.run(request)).await {
        Ok(response) => response,
        Err(_) => api_error(StatusCode::REQUEST_TIMEOUT, "timeout", "The request took too long.").into_response(),
    }
}

async fn no_store_api(request: Request<Body>, next: Next) -> Response {
    let api = request.uri().path().starts_with("/api/");
    let mut response = next.run(request).await;
    if api {
        response.headers_mut().insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    }
    response
}

async fn security_headers(State(state): State<Arc<AppState>>, request: Request<Body>, next: Next) -> Response {
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    let host = state.hostname.trim_end_matches('.');
    let mut connect = vec!["'self'".to_string(), format!("wss://{host}:{}", state.https_port), format!("wss://localhost:{}", state.https_port)];
    for alias in &state.aliases {
        connect.push(format!("wss://{alias}:{}", state.https_port));
    }
    for address in &state.addresses {
        connect.push(match address {
            IpAddr::V4(address) => format!("wss://{address}:{}", state.https_port),
            IpAddr::V6(address) => format!("wss://[{address}]:{}", state.https_port),
        });
    }
    let csp = format!(
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src {}; font-src 'self'; media-src 'self' blob:; worker-src 'self'; manifest-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'",
        connect.join(" ")
    );
    if let Ok(value) = HeaderValue::from_str(&csp) {
        headers.insert(header::CONTENT_SECURITY_POLICY, value);
    }
    let values = [
        (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        (header::X_FRAME_OPTIONS, "DENY"),
        (header::REFERRER_POLICY, "no-referrer"),
        (header::HeaderName::from_static("permissions-policy"), "camera=(self), microphone=(self), display-capture=(self), fullscreen=(self), geolocation=(), payment=(), usb=()"),
        (header::HeaderName::from_static("cross-origin-opener-policy"), "same-origin"),
        (header::HeaderName::from_static("cross-origin-resource-policy"), "same-origin"),
    ];
    for (name, value) in values {
        headers.insert(name, HeaderValue::from_static(value));
    }
    response
}

async fn static_asset(State(_state): State<Arc<AppState>>, request: Request<Body>) -> Response {
    let path = request.uri().path().trim_start_matches('/');
    let path = if path.is_empty() { "index.html" } else { path };
    if path.contains("..") || path.contains('\\') || path.contains('\0') {
        return StatusCode::BAD_REQUEST.into_response();
    }
    let Some(file) = ASSETS.get_file(path) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let cache = if path.starts_with("assets/") { "public, max-age=31536000, immutable" } else { "no-store" };
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, mime_guess::from_path(path).first_or_octet_stream().as_ref())
        .header(header::CACHE_CONTROL, cache)
        .body(Body::from(file.contents()))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

async fn public_info(State(state): State<Arc<AppState>>) -> Json<Value> {
    Json(json!({
        "service": "Nexus Web",
        "apiVersion": API_VERSION,
        "deviceName": state.config.device_name,
        "pairingRequired": true,
        "certificateFingerprint": state.ca.fingerprint(),
        "urls": state.https_urls(),
        "bootstrapUrls": state.bootstrap_urls(),
    }))
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PairRequest {
    code: String,
    name: String,
}

async fn pair_browser(
    State(state): State<Arc<AppState>>,
    ConnectInfo(remote): ConnectInfo<SocketAddr>,
    Json(request): Json<PairRequest>,
) -> Response {
    let source = remote.ip();
    if let Err(locked) = state.failures.lock().unwrap_or_else(PoisonError::into_inner).check(source) {
        return api_error(StatusCode::TOO_MANY_REQUESTS, "pairing_limited", &format!("Pairing is temporarily locked until {locked}.")).into_response();
    }
    state.ensure_code();
    let supplied: String = request.code.chars().filter(char::is_ascii_digit).collect();
    let expected = state.code.lock().unwrap_or_else(PoisonError::into_inner).digits.clone();
    if supplied.len() != expected.len() || !bool::from(supplied.as_bytes().ct_eq(expected.as_bytes())) {
        state.failures.lock().unwrap_or_else(PoisonError::into_inner).failed(source);
        return api_error(StatusCode::UNAUTHORIZED, "pairing_code", "The one-time code is wrong or has expired.").into_response();
    }
    // Consume before constructing the response. A second request with the same code can never pair,
    // even when the first response is interrupted after the browser has stored its credential.
    *state.code.lock().unwrap_or_else(PoisonError::into_inner) = new_pair_code();
    state.failures.lock().unwrap_or_else(PoisonError::into_inner).succeeded(source);
    let credential = random_secret();
    let _browser = match state.store.lock().unwrap_or_else(PoisonError::into_inner).pair(&request.name, &credential) {
        Ok(browser) => browser,
        Err(error) => return web_error(error).into_response(),
    };
    let (token, browser) = match state.store.lock().unwrap_or_else(PoisonError::into_inner).open_session(&credential) {
        Ok(session) => session,
        Err(error) => return web_error(error).into_response(),
    };
    let mut response = Json(json!({
        "credential": encode_secret(&credential),
        "browser": browser,
        "state": session_payload(&state, &AuthenticatedBrowser { device_id: browser.device_id, permissions: browser.permissions.clone() }),
    }))
    .into_response();
    set_session_cookie(&mut response, &token);
    let _ = state.events.send(ServerEvent::State);
    response
}

async fn open_session(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(credential) = bearer(headers.get(header::AUTHORIZATION)).and_then(decode_secret) else {
        return api_error(StatusCode::UNAUTHORIZED, "unauthorized", "The saved browser credential is missing or invalid.").into_response();
    };
    let result = state.store.lock().unwrap_or_else(PoisonError::into_inner).open_session(&credential);
    let (token, browser) = match result {
        Ok(result) => result,
        Err(_) => return api_error(StatusCode::UNAUTHORIZED, "revoked", "This browser is no longer trusted. Pair it again on the computer.").into_response(),
    };
    let mut response = Json(json!({ "browser": browser, "state": session_payload(&state, &AuthenticatedBrowser { device_id: browser.device_id, permissions: browser.permissions.clone() }) })).into_response();
    set_session_cookie(&mut response, &token);
    response
}

async fn session_state(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired. Reconnect with the saved browser credential.").into_response();
    };
    Json(session_payload(&state, &browser)).into_response()
}

async fn close_session(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    let _ = state.store.lock().unwrap_or_else(PoisonError::into_inner).disconnect(browser.device_id);
    let mut response = StatusCode::NO_CONTENT.into_response();
    response.headers_mut().append(header::SET_COOKIE, HeaderValue::from_static("nexus_web_session=; Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=0"));
    response
}

/// Checks the browser's permission as it is now, not as it was when the session opened.
fn permission_allowed(state: &Arc<AppState>, device_id: Uuid, allowed: impl Fn(&Permissions) -> bool) -> bool {
    state.store.lock().unwrap_or_else(PoisonError::into_inner)
        .browser(device_id)
        .is_some_and(|browser| allowed(&browser.permissions))
}

fn transfer_message(event: &ServerEvent) -> Option<Value> {
    match event {
        ServerEvent::TransferProgress { device_id, transfer_id, name, done, total, speed, eta } => Some(json!({
            "type": "event", "kind": "transfer", "state": "progress", "deviceId": device_id, "transferId": transfer_id,
            "name": name, "done": done, "total": total, "speed": speed, "eta": eta, "at": unix_now(),
        })),
        ServerEvent::TransferCompleted { transfer_id, sha256, downloadable } => Some(json!({
            "type": "event", "kind": "transfer", "state": "completed", "transferId": transfer_id, "sha256": sha256,
            "downloadable": downloadable, "at": unix_now(),
        })),
        ServerEvent::TransferFailed { transfer_id, message } => Some(json!({
            "type": "event", "kind": "transfer", "state": "failed", "transferId": transfer_id, "message": message, "at": unix_now(),
        })),
        ServerEvent::TransferCancelled { transfer_id } => Some(json!({
            "type": "event", "kind": "transfer", "state": "cancelled", "transferId": transfer_id, "at": unix_now(),
        })),
        _ => None,
    }
}

fn clipboard_allowed(state: &Arc<AppState>, device_id: Uuid) -> bool {
    permission_allowed(state, device_id, |permissions| permissions.clipboard)
}

/// The host first, then every trusted device and every paired browser. Both the clipboard and the file
/// pages pick from it; a browser is a target too, so a browser can receive from this computer or another browser.
async fn devices_payload(state: &Arc<AppState>, current: Option<Uuid>) -> Result<Value, Response> {
    // The computer running the server is a target too: text or files sent to it stay on it.
    let mut list = vec![json!({
        "deviceId": state.config.device_id,
        "name": state.config.device_name,
        "platform": state.config.platform,
        "host": true,
    })];
    if let Some(node) = state.node.clone() {
        let Ok(devices) = tokio::task::spawn_blocking(move || node.trusted()).await else {
            return Err(api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response());
        };
        list.extend(devices.into_iter()
            .filter(|record| record.state == TrustState::Trusted)
            .map(|record| json!({ "deviceId": record.device_id, "name": record.name, "platform": record.platform, "host": false })));
    }
    let browsers = state.store.lock().unwrap_or_else(PoisonError::into_inner).list();
    for browser in browsers {
        list.push(json!({
            "deviceId": browser.device_id,
            "name": browser.name,
            "platform": "web",
            "host": false,
            "browser": true,
            "current": current == Some(browser.device_id),
        }));
    }
    Ok(json!({ "devices": list }))
}

/// The browsers paired with this computer through Nexus Web, for the Devices page. Native Nexus
/// devices of the computer are not listed here: they belong to the desktop app, not to Nexus Web.
async fn web_browsers(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.device_info) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not share device information with this browser.").into_response();
    }
    let browsers = state.store.lock().unwrap_or_else(PoisonError::into_inner).list().into_iter().map(|info| json!({
        "deviceId": info.device_id,
        "name": info.name,
        "platform": info.platform,
        "connected": info.connected,
        "current": info.device_id == browser.device_id,
    })).collect::<Vec<_>>();
    Json(json!({ "browsers": browsers })).into_response()
}

async fn clipboard_devices(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !clipboard_allowed(&state, browser.device_id) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow the clipboard for this browser.").into_response();
    }
    match devices_payload(&state, Some(browser.device_id)).await {
        Ok(value) => Json(value).into_response(),
        Err(response) => response,
    }
}

async fn file_devices(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    match devices_payload(&state, Some(browser.device_id)).await {
        Ok(value) => Json(value).into_response(),
        Err(response) => response,
    }
}

async fn trusted_devices(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.device_info) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not share device information with this browser.").into_response();
    }
    match devices_payload(&state, Some(browser.device_id)).await {
        Ok(value) => Json(value).into_response(),
        Err(response) => response,
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ClipboardRequest {
    device_id: Uuid,
    text: String,
}

async fn send_clipboard(State(state): State<Arc<AppState>>, headers: HeaderMap, Json(request): Json<ClipboardRequest>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !clipboard_allowed(&state, browser.device_id) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow the clipboard for this browser.").into_response();
    }
    if request.text.is_empty() || request.text.len() > MAX_WEB_CLIPBOARD {
        return api_error(StatusCode::BAD_REQUEST, "clipboard", "The clipboard text is empty or too long.").into_response();
    }
    let device = request.device_id;
    if state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(device).is_some() {
        let target = state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(device).unwrap();
        if !target.permissions.clipboard {
            return api_error(StatusCode::FORBIDDEN, "permission", "The clipboard is not allowed for that browser.").into_response();
        }
        let _ = state.events.send(ServerEvent::Clipboard {
            target: Some(device),
            device_id: browser.device_id,
            text: Some(request.text.clone()),
            bytes: request.text.len(),
        });
        return StatusCode::NO_CONTENT.into_response();
    }
    if !state.allows(WebPolicyKind::Clipboard, device) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The clipboard is turned off for this device.").into_response();
    }
    let text = request.text;
    if device == state.config.device_id {
        let Some(write) = state.host_clipboard.clone() else {
            return api_error(StatusCode::SERVICE_UNAVAILABLE, "clipboard", "The clipboard of this computer is not available.").into_response();
        };
        return match tokio::task::spawn_blocking(move || write(&text)).await {
            Ok(()) => StatusCode::NO_CONTENT.into_response(),
            Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
        };
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    // The send waits for the peer's acknowledgement, so it stays off the async workers.
    match tokio::task::spawn_blocking(move || node.send_clipboard(device, &text)).await {
        Ok(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Ok(Err(error)) => api_error(StatusCode::CONFLICT, "clipboard", &error.to_string()).into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

/// Keeps only the last path part of the name the browser sent, and refuses the rest.
fn safe_file_name(name: &str) -> Option<String> {
    let trimmed = name.trim();
    if trimmed.is_empty() || trimmed.len() > 255 {
        return None;
    }
    let file = std::path::Path::new(trimmed).file_name()?.to_str()?;
    if file == "." || file == ".." || file.chars().any(char::is_control) {
        return None;
    }
    Some(file.to_string())
}

/// A name in `directory` that is not taken yet.
fn unique_path(directory: &std::path::Path, name: &str) -> PathBuf {
    let original = directory.join(name);
    if !original.exists() {
        return original;
    }
    let path = std::path::Path::new(name);
    let stem = path.file_stem().and_then(|stem| stem.to_str()).unwrap_or("file");
    let extension = path.extension().and_then(|extension| extension.to_str());
    for index in 1..10_000 {
        let candidate = match extension {
            Some(extension) => directory.join(format!("{stem} ({index}).{extension}")),
            None => directory.join(format!("{stem} ({index})")),
        };
        if !candidate.exists() {
            return candidate;
        }
    }
    directory.join(format!("{stem}-{}.file", Uuid::new_v4().simple()))
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
struct UploadMeta {
    name: String,
    size: u64,
    device: Uuid,
}

fn upload_folder(state: &AppState, id: Uuid) -> PathBuf {
    state.config.data_dir.join("web").join("uploads").join(id.to_string())
}

fn read_upload_meta(folder: &std::path::Path) -> Option<UploadMeta> {
    serde_json::from_slice(&std::fs::read(folder.join("meta.json")).ok()?).ok()
}

fn upload_len(folder: &std::path::Path) -> u64 {
    std::fs::metadata(folder.join("part")).map(|metadata| metadata.len()).unwrap_or(0)
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct NewUpload {
    name: String,
    size: u64,
    device: Uuid,
}

/// Starts an upload, or finds the unfinished one for the same file and device, so a browser can
/// continue after a lost connection or a reloaded page.
async fn create_upload(State(state): State<Arc<AppState>>, headers: HeaderMap, Json(request): Json<NewUpload>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    let Some(name) = safe_file_name(&request.name) else {
        return api_error(StatusCode::BAD_REQUEST, "file", "The file name is not valid.").into_response();
    };
    if request.size == 0 {
        return api_error(StatusCode::BAD_REQUEST, "file", "The file size is not valid.").into_response();
    }
    if request.size > MAX_WEB_UPLOAD {
        return api_error(StatusCode::PAYLOAD_TOO_LARGE, "file", "The file is too large for a browser transfer (limit 8 GB).").into_response();
    }
    let root = state.config.data_dir.join("web").join("uploads");
    let wanted = UploadMeta { name: name.clone(), size: request.size, device: request.device };
    let scan_root = root.clone();
    let scan = wanted.clone();
    let found = tokio::task::spawn_blocking(move || {
        let entries = std::fs::read_dir(&scan_root).ok()?;
        entries.flatten().find_map(|entry| {
            let folder = entry.path();
            (read_upload_meta(&folder).as_ref() == Some(&scan))
                .then(|| (entry.file_name().to_string_lossy().to_string(), upload_len(&folder)))
        })
    }).await.ok().flatten();
    if let Some((upload_id, offset)) = found {
        return Json(json!({ "uploadId": upload_id, "offset": offset, "name": name, "size": request.size })).into_response();
    }
    let id = Uuid::new_v4();
    let folder = root.join(id.to_string());
    if let Err(error) = tokio::fs::create_dir_all(&folder).await {
        return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", &error.to_string()).into_response();
    }
    let meta = serde_json::to_vec(&wanted).unwrap_or_default();
    if tokio::fs::write(folder.join("meta.json"), meta).await.is_err() || tokio::fs::write(folder.join("part"), b"").await.is_err() {
        let _ = tokio::fs::remove_dir_all(&folder).await;
        return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", "The upload could not be saved.").into_response();
    }
    Json(json!({ "uploadId": id, "offset": 0, "name": name, "size": request.size })).into_response()
}

/// Appends one slice of the file at the offset the browser last reached.
async fn put_upload(State(state): State<Arc<AppState>>, headers: HeaderMap, Path(id): Path<Uuid>, body: Body) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    let lock = state.upload_lock(id);
    let _guard = lock.lock().await;
    let folder = upload_folder(&state, id);
    let Some(meta) = read_upload_meta(&folder) else {
        return api_error(StatusCode::NOT_FOUND, "upload", "That upload is no longer offered.").into_response();
    };
    let Some(offset) = headers.get("x-offset").and_then(|value| value.to_str().ok()).and_then(|value| value.parse::<u64>().ok()) else {
        return api_error(StatusCode::BAD_REQUEST, "offset", "The offset is missing.").into_response();
    };
    if offset != upload_len(&folder) {
        return api_error(StatusCode::CONFLICT, "offset", "The upload continues from another offset.").into_response();
    }
    let Ok(mut file) = tokio::fs::OpenOptions::new().append(true).open(folder.join("part")).await else {
        return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", "The upload could not be written.").into_response();
    };
    let mut written = offset;
    let mut stream = body.into_data_stream();
    while let Some(chunk) = stream.next().await {
        let Ok(chunk) = chunk else {
            return api_error(StatusCode::BAD_REQUEST, "file", "The upload was interrupted.").into_response();
        };
        written = written.saturating_add(chunk.len() as u64);
        if written > meta.size {
            return api_error(StatusCode::PAYLOAD_TOO_LARGE, "file", "The file is larger than announced.").into_response();
        }
        if file.write_all(&chunk).await.is_err() {
            return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", "The upload could not be written.").into_response();
        }
    }
    if file.flush().await.is_err() {
        return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", "The upload could not be written.").into_response();
    }
    Json(json!({ "offset": written })).into_response()
}

fn hash_file(path: &std::path::Path) -> Result<String, String> {
    use std::io::Read;
    let mut file = std::fs::File::open(path).map_err(|error| error.to_string())?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 64 * 1024];
    loop {
        let read = file.read(&mut buffer).map_err(|error| error.to_string())?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hex::encode(hasher.finalize()))
}

fn is_cross_device(error: &std::io::Error) -> bool {
    #[cfg(unix)]
    {
        error.raw_os_error() == Some(18)
    }
    #[cfg(windows)]
    {
        error.raw_os_error() == Some(17)
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = error;
        false
    }
}

/// Moves a staged file into place, copying across file systems when a rename cannot.
fn move_file(from: &std::path::Path, to: &std::path::Path) -> std::io::Result<()> {
    match std::fs::rename(from, to) {
        Ok(()) => Ok(()),
        Err(error) if is_cross_device(&error) => {
            if let Err(copy_error) = std::fs::copy(from, to) {
                let _ = std::fs::remove_file(to);
                return Err(copy_error);
            }
            std::fs::remove_file(from)
        }
        Err(error) => Err(error),
    }
}

/// Closes an upload once every byte is there: checks the size, hashes the file, and hands it to
/// this computer's save folder or to the device. The temporary folder is removed in every path.
async fn finish_upload(State(state): State<Arc<AppState>>, headers: HeaderMap, Path(id): Path<Uuid>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    let lock = state.upload_lock(id);
    let _guard = lock.lock().await;
    let folder = upload_folder(&state, id);
    let Some(meta) = read_upload_meta(&folder) else {
        let _ = tokio::fs::remove_dir_all(&folder).await;
        return api_error(StatusCode::NOT_FOUND, "upload", "That upload is no longer offered.").into_response();
    };
    let length = upload_len(&folder);
    if length != meta.size {
        return api_error(StatusCode::CONFLICT, "size", "The upload is not complete.").into_response();
    }
    // The staged data gets its own name so a user file called meta.json or part cannot overwrite the upload state.
    let staged = folder.join("payload");
    if tokio::fs::rename(folder.join("part"), &staged).await.is_err() {
        let _ = tokio::fs::remove_dir_all(&folder).await;
        return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", "The upload could not be read.").into_response();
    }
    let hash_path = staged.clone();
    let sha256 = match tokio::task::spawn_blocking(move || hash_file(&hash_path)).await {
        Ok(Ok(sha256)) => sha256,
        _ => {
            let _ = tokio::fs::remove_dir_all(&folder).await;
            return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", "The upload could not be read.").into_response();
        }
    };
    let browser_target = state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(meta.device);
    if let Some(target) = browser_target {
        if !target.permissions.files {
            let _ = tokio::fs::remove_dir_all(&folder).await;
            return api_error(StatusCode::FORBIDDEN, "permission", "Files are not allowed for that browser.").into_response();
        }
        let id = Uuid::new_v4();
        let destination_dir = state.config.data_dir.join("web").join("inbox").join(id.to_string());
        if let Err(error) = tokio::fs::create_dir_all(&destination_dir).await {
            let _ = tokio::fs::remove_dir_all(&folder).await;
            return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", &error.to_string()).into_response();
        }
        let destination = destination_dir.join(&meta.name);
        let moved = tokio::fs::copy(&staged, &destination).await;
        let _ = tokio::fs::remove_dir_all(&folder).await;
        if let Err(error) = moved {
            let _ = tokio::fs::remove_dir_all(&destination_dir).await;
            return api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", &error.to_string()).into_response();
        }
        {
            let mut files = state.browser_files.lock().unwrap_or_else(PoisonError::into_inner);
            while files.len() >= MAX_RECEIVED_OFFERS {
                let Some(oldest) = files.keys().next().copied() else { break };
                if let Some(old) = files.remove(&oldest) {
                    if let Some(parent) = old.path.parent() {
                        let _ = std::fs::remove_dir_all(parent);
                    }
                }
            }
            files.insert(id, BrowserFileOffer { path: destination, name: meta.name.clone(), bytes: length, device_id: meta.device });
        }
        let _ = state.events.send(ServerEvent::BrowserFile { target: meta.device, device_id: browser.device_id, id, name: meta.name.clone(), bytes: length });
        return Json(json!({
            "transferId": id,
            "name": meta.name,
            "bytes": length,
            "sha256": sha256,
        })).into_response();
    }
    if meta.device == state.config.device_id {
        let Some(save_dir) = state.config.save_dir.clone() else {
            let _ = tokio::fs::remove_dir_all(&folder).await;
            return api_error(StatusCode::SERVICE_UNAVAILABLE, "file", "The save folder of this computer is not known.").into_response();
        };
        let host_name = meta.name.clone();
        let upload_folder = folder.clone();
        let result = tokio::task::spawn_blocking(move || -> Result<(), String> {
            let outcome = {
                let target = unique_path(&save_dir, &host_name);
                move_file(&staged, &target).map_err(|error| error.to_string())
            };
            let _ = std::fs::remove_dir_all(&upload_folder);
            outcome
        }).await;
        let _ = tokio::fs::remove_dir_all(&folder).await;
        return match result {
            Ok(Ok(())) => Json(json!({
                "transferId": Uuid::new_v4(),
                "name": meta.name,
                "bytes": length,
                "sha256": sha256,
                "saved": true,
            })).into_response(),
            Ok(Err(error)) => api_error(StatusCode::CONFLICT, "file", &error).into_response(),
            Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
        };
    }
    let Some(node) = state.node.clone() else {
        let _ = tokio::fs::remove_dir_all(&folder).await;
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let peer = meta.device;
    let name = meta.name.clone();
    {
        let mut uploads = state.started_uploads.lock().unwrap_or_else(PoisonError::into_inner);
        *uploads.entry(name.clone()).or_insert(0) += 1;
    }
    let state_for_send = Arc::clone(&state);
    let upload_folder = folder.clone();
    let send_name = name.clone();
    let send_path = staged.clone();
    // The send runs the whole transfer, so it stays off the async workers. Cleanup runs even if the request is dropped.
    let result = tokio::task::spawn_blocking(move || {
        let outcome = node.send_file(peer, &send_path);
        {
            let mut uploads = state_for_send.started_uploads.lock().unwrap_or_else(PoisonError::into_inner);
            if let Some(count) = uploads.get_mut(&send_name) {
                *count = count.saturating_sub(1);
                if *count == 0 {
                    uploads.remove(&send_name);
                }
            }
        }
        let _ = std::fs::remove_dir_all(&upload_folder);
        outcome
    }).await;
    let _ = tokio::fs::remove_dir_all(&folder).await;
    match result {
        Ok(Ok(transfer_id)) => Json(json!({
            "transferId": transfer_id,
            "name": name,
            "bytes": length,
            "sha256": sha256,
        })).into_response(),
        Ok(Err(error)) => api_error(StatusCode::CONFLICT, "file", &error.to_string()).into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

async fn delete_upload(State(state): State<Arc<AppState>>, headers: HeaderMap, Path(id): Path<Uuid>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    let lock = state.upload_lock(id);
    let _guard = lock.lock().await;
    match tokio::fs::remove_dir_all(upload_folder(&state, id)).await {
        Ok(()) => StatusCode::NO_CONTENT.into_response(),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => StatusCode::NO_CONTENT.into_response(),
        Err(error) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "file", &error.to_string()).into_response(),
    }
}

async fn cancel_transfer(State(state): State<Arc<AppState>>, headers: HeaderMap, Path(id): Path<Uuid>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    let started = state.started_transfers.lock().unwrap_or_else(PoisonError::into_inner).contains(&id);
    if !started {
        return api_error(StatusCode::NOT_FOUND, "transfer", "This transfer was not started by the browser.").into_response();
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    node.cancel_transfer(id);
    StatusCode::NO_CONTENT.into_response()
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct NotificationReply {
    device_id: Uuid,
    id: String,
    text: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct MediaRequest {
    device_id: Uuid,
    video: bool,
    audio: bool,
}

/// The phones on this network that can send a camera or microphone picture, for the browser's Media page.
async fn media_devices(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.media) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow media for this browser.").into_response();
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let devices = match tokio::task::spawn_blocking(move || {
        let trusted: HashSet<Uuid> = node.trusted().into_iter()
            .filter(|record| record.state == TrustState::Trusted)
            .map(|record| record.device_id)
            .collect();
        node.discover().unwrap_or_default().into_iter()
            .filter(|info| trusted.contains(&info.device_id))
            .filter(|info| info.capabilities.iter().any(|capability| capability == "camera" || capability == "microphone"))
            .map(|info| json!({
                "deviceId": info.device_id,
                "name": info.name,
                "platform": info.platform,
                "camera": info.capabilities.iter().any(|capability| capability == "camera"),
                "microphone": info.capabilities.iter().any(|capability| capability == "microphone"),
            }))
            .collect::<Vec<_>>()
    }).await {
        Ok(devices) => devices,
        Err(_) => return api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    };
    Json(json!({ "devices": devices })).into_response()
}

/// Opens the phone's camera or microphone session from the browser.
async fn media_open(State(state): State<Arc<AppState>>, headers: HeaderMap, Json(request): Json<MediaRequest>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.media) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow media for this browser.").into_response();
    }
    if !request.video && !request.audio {
        return api_error(StatusCode::BAD_REQUEST, "media", "Choose the camera, the microphone, or both.").into_response();
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let device = request.device_id;
    let video = request.video;
    let audio = request.audio;
    match tokio::task::spawn_blocking(move || {
        let trusted = node.trusted().into_iter().any(|record| record.device_id == device && record.state == TrustState::Trusted);
        if !trusted {
            return Err("That device is not trusted.".to_string());
        }
        let info = node.discover().map_err(|error| error.to_string())?
            .into_iter().find(|info| info.device_id == device)
            .ok_or_else(|| "That device is not on this network.".to_string())?;
        if info.host.is_empty() || info.port == 0 {
            return Err("That device is not on this network.".to_string());
        }
        node.open_media(&info.host, info.port, video, audio,
            if video { 1920 } else { 0 }, if video { 1080 } else { 0 }, if video { 60 } else { 0 })
            .map_err(|error| error.to_string())
    }).await {
        Ok(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Ok(Err(message)) => api_error(StatusCode::CONFLICT, "media", &message).into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

async fn media_close(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.media) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow media for this browser.").into_response();
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    node.stop_media_with("browser");
    StatusCode::NO_CONTENT.into_response()
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct HandoffRequest {
    device_id: Uuid,
    url: Option<String>,
    text: Option<String>,
}

/// The handoff envelope the native apps send: a link to open, or text to put on the device's clipboard.
fn handoff_payload(request: &HandoffRequest) -> Option<Value> {
    let text = request.text.as_deref().or(request.url.as_deref())?.trim();
    if text.is_empty() || text.len() > 12_000 {
        return None;
    }
    if let Some(url) = link_of(text) {
        return Some(json!({ "feature": "handoff", "kind": "open", "url": url }));
    }
    Some(json!({ "feature": "handoff", "kind": "open", "text": text }))
}

/// A link the other device opens, as the native apps read it: a known scheme, or a bare host with a dot.
fn link_of(text: &str) -> Option<String> {
    if text.contains(char::is_whitespace) {
        return None;
    }
    if let Some((scheme, _)) = text.split_once(':') {
        let scheme = scheme.to_ascii_lowercase();
        return ["http", "https", "mailto", "tel", "sms"].contains(&scheme.as_str()).then(|| text.to_string());
    }
    text.contains('.').then(|| format!("https://{text}"))
}

async fn handoff_devices(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.handoff) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow Handoff for this browser.").into_response();
    }
    match devices_payload(&state, Some(browser.device_id)).await {
        Ok(value) => Json(value).into_response(),
        Err(response) => response,
    }
}

/// Continues a link or text on another device, as the native Handoff page does.
async fn handoff(State(state): State<Arc<AppState>>, headers: HeaderMap, Json(request): Json<HandoffRequest>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    // Handoff has its own permission: sending a link to a device is not the clipboard.
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.handoff) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow Handoff for this browser.").into_response();
    }
    let Some(payload) = handoff_payload(&request) else {
        return api_error(StatusCode::BAD_REQUEST, "handoff", "Send a web, mail, phone, or message link, or a short text.").into_response();
    };
    let json = payload.to_string();
    if state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(request.device_id).is_some() {
        let target = state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(request.device_id).unwrap();
        if !target.permissions.handoff {
            return api_error(StatusCode::FORBIDDEN, "permission", "Handoff is not allowed for that browser.").into_response();
        }
        let url = payload.get("url").and_then(Value::as_str).map(str::to_string);
        let text = payload.get("text").and_then(Value::as_str).map(str::to_string);
        let _ = state.events.send(ServerEvent::Handoff { target: request.device_id, device_id: browser.device_id, url, text });
        return StatusCode::NO_CONTENT.into_response();
    }
    if request.device_id == state.config.device_id {
        let Some(send) = state.host_feature.clone() else {
            return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
        };
        return match tokio::task::spawn_blocking(move || send("handoff", &json)).await {
            Ok(()) => StatusCode::NO_CONTENT.into_response(),
            Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
        };
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let device = request.device_id;
    match tokio::task::spawn_blocking(move || node.send_feature(device, &json)).await {
        Ok(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Ok(Err(error)) => api_error(StatusCode::CONFLICT, "handoff", &error.to_string()).into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

async fn reply_notification(State(state): State<Arc<AppState>>, headers: HeaderMap, Json(request): Json<NotificationReply>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.notifications) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow notifications for this browser.").into_response();
    }
    if request.id.is_empty() || request.id.len() > 128 || request.text.trim().is_empty() || request.text.len() > 4096 {
        return api_error(StatusCode::BAD_REQUEST, "notification", "The reply is empty or too long.").into_response();
    }
    if !state.allows(WebPolicyKind::Notifications, request.device_id) {
        return api_error(StatusCode::FORBIDDEN, "permission", "Notifications are turned off for this device.").into_response();
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let payload = json!({
        "feature": "notifications",
        "kind": "reply",
        "id": request.id,
        "text": request.text,
    }).to_string();
    let device = request.device_id;
    match tokio::task::spawn_blocking(move || node.send_feature(device, &payload)).await {
        Ok(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Ok(Err(error)) => api_error(StatusCode::CONFLICT, "notification", &error.to_string()).into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

fn file_body(file: tokio::fs::File) -> Body {
    Body::from_stream(stream::unfold(file, |mut file| async move {
        let mut buffer = vec![0u8; 64 * 1024];
        match file.read(&mut buffer).await {
            Ok(0) => None,
            Ok(read) => {
                buffer.truncate(read);
                Some((Ok::<_, std::io::Error>(Bytes::from(buffer)), file))
            }
            Err(error) => Some((Err(error), file)),
        }
    }))
}

async fn download_received(State(state): State<Arc<AppState>>, headers: HeaderMap, Path(id): Path<Uuid>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    let Some(save_dir) = state.config.save_dir.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "file", "The save folder of this computer is not known.").into_response();
    };
    let Some(path) = state.received.lock().unwrap_or_else(PoisonError::into_inner).get(&id).and_then(|paths| paths.first().cloned()) else {
        return api_error(StatusCode::NOT_FOUND, "file", "That received file is no longer offered.").into_response();
    };
    // Only what the core saved under the save folder leaves the computer.
    let (Ok(real), Ok(root)) = (tokio::fs::canonicalize(&path).await, tokio::fs::canonicalize(&save_dir).await) else {
        return api_error(StatusCode::NOT_FOUND, "file", "That received file is gone.").into_response();
    };
    if !real.starts_with(&root) {
        return api_error(StatusCode::FORBIDDEN, "file", "That path is outside the save folder.").into_response();
    }
    let Ok(metadata) = tokio::fs::metadata(&real).await else {
        return api_error(StatusCode::NOT_FOUND, "file", "That received file is gone.").into_response();
    };
    if !metadata.is_file() {
        return api_error(StatusCode::CONFLICT, "file", "A folder cannot be downloaded in the browser.").into_response();
    }
    let Ok(file) = tokio::fs::File::open(&real).await else {
        return api_error(StatusCode::NOT_FOUND, "file", "That received file is gone.").into_response();
    };
    let name = real.file_name().and_then(|name| name.to_str()).unwrap_or("file");
    let safe: String = name.chars()
        .map(|character| if character.is_ascii_graphic() && character != '"' && character != '\\' { character } else { '_' })
        .collect();
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, mime_guess::from_path(&real).first_or_octet_stream().as_ref())
        .header(header::CONTENT_LENGTH, metadata.len())
        .header(header::CONTENT_DISPOSITION, format!("attachment; filename=\"{safe}\""))
        .header(header::CACHE_CONTROL, "no-store")
        .body(file_body(file))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

async fn download_browser_file(State(state): State<Arc<AppState>>, headers: HeaderMap, Path(id): Path<Uuid>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.files) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow file transfer for this browser.").into_response();
    }
    let Some(offer) = state.browser_files.lock().unwrap_or_else(PoisonError::into_inner).get(&id).cloned() else {
        return api_error(StatusCode::NOT_FOUND, "file", "That file is no longer offered.").into_response();
    };
    if offer.device_id != browser.device_id {
        return api_error(StatusCode::FORBIDDEN, "file", "That file belongs to another browser.").into_response();
    }
    let Ok(file) = tokio::fs::File::open(&offer.path).await else {
        return api_error(StatusCode::NOT_FOUND, "file", "That file is gone.").into_response();
    };
    let safe: String = offer.name.chars()
        .map(|character| if character.is_ascii_graphic() && character != '"' && character != '\\' { character } else { '_' })
        .collect();
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, mime_guess::from_path(&offer.path).first_or_octet_stream().as_ref())
        .header(header::CONTENT_LENGTH, offer.bytes)
        .header(header::CONTENT_DISPOSITION, format!("attachment; filename=\"{safe}\""))
        .header(header::CACHE_CONTROL, "no-store")
        .body(file_body(file))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

#[derive(Debug, Deserialize)]
struct DeviceTarget {
    device: Uuid,
}

async fn send_clipboard_image(State(state): State<Arc<AppState>>, headers: HeaderMap, Query(query): Query<DeviceTarget>, body: Body) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !clipboard_allowed(&state, browser.device_id) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow the clipboard for this browser.").into_response();
    }
    let Ok(bytes) = axum::body::to_bytes(body, MAX_WEB_IMAGE).await else {
        return api_error(StatusCode::PAYLOAD_TOO_LARGE, "image", "The image is too large.").into_response();
    };
    if bytes.is_empty() {
        return api_error(StatusCode::BAD_REQUEST, "image", "The image is empty.").into_response();
    }
    if !bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        return api_error(StatusCode::BAD_REQUEST, "image", "The image is not a PNG.").into_response();
    }
    if state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(query.device).is_some() {
        let target = state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(query.device).unwrap();
        if !target.permissions.clipboard {
            return api_error(StatusCode::FORBIDDEN, "permission", "The clipboard is not allowed for that browser.").into_response();
        }
        let folder = state.config.data_dir.join("web").join("clipboard-in");
        if let Err(error) = tokio::fs::create_dir_all(&folder).await {
            return api_error(StatusCode::INTERNAL_SERVER_ERROR, "clipboard", &error.to_string()).into_response();
        }
        let id = Uuid::new_v4();
        let path = folder.join(id.to_string());
        if let Err(error) = tokio::fs::write(&path, &bytes).await {
            return api_error(StatusCode::INTERNAL_SERVER_ERROR, "clipboard", &error.to_string()).into_response();
        }
        {
            let mut images = state.received_images.lock().unwrap_or_else(PoisonError::into_inner);
            while images.len() >= MAX_RECEIVED_IMAGES {
                let Some(oldest) = images.keys().next().copied() else { break };
                if let Some(old) = images.remove(&oldest) {
                    let _ = std::fs::remove_file(old);
                }
            }
            images.insert(id, path);
        }
        let _ = state.events.send(ServerEvent::ClipboardImage { target: Some(query.device), device_id: browser.device_id, id, bytes: bytes.len() as u64 });
        return StatusCode::NO_CONTENT.into_response();
    }
    if !state.allows(WebPolicyKind::Clipboard, query.device) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The clipboard is turned off for this device.").into_response();
    }
    if query.device == state.config.device_id {
        let Some(write) = state.host_image.clone() else {
            return api_error(StatusCode::SERVICE_UNAVAILABLE, "clipboard", "The clipboard of this computer is not available.").into_response();
        };
        return match tokio::task::spawn_blocking(move || write(&bytes)).await {
            Ok(()) => StatusCode::NO_CONTENT.into_response(),
            Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
        };
    }
    let Some(node) = state.node.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let device = query.device;
    match tokio::task::spawn_blocking(move || node.send_clipboard_image(device, &bytes)).await {
        Ok(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Ok(Err(error)) => api_error(StatusCode::CONFLICT, "clipboard", &error.to_string()).into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

async fn clipboard_image(State(state): State<Arc<AppState>>, headers: HeaderMap, Path(id): Path<Uuid>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !clipboard_allowed(&state, browser.device_id) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow the clipboard for this browser.").into_response();
    }
    let Some(path) = state.received_images.lock().unwrap_or_else(PoisonError::into_inner).get(&id).cloned() else {
        return api_error(StatusCode::NOT_FOUND, "image", "That image is no longer offered.").into_response();
    };
    let (Ok(metadata), Ok(file)) = (tokio::fs::metadata(&path).await, tokio::fs::File::open(&path).await) else {
        return api_error(StatusCode::NOT_FOUND, "image", "That image is gone.").into_response();
    };
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "image/png")
        .header(header::CONTENT_LENGTH, metadata.len())
        .header(header::CACHE_CONTROL, "no-store")
        .body(file_body(file))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

/// The actions the app runs for a browser, split by the feature that carries them.
const DEVICE_ACTIONS: &[&str] = &["lock", "sleep", "display-sleep", "shutdown", "volume-up", "volume-down", "mute", "set-volume"];
const MEDIA_ACTIONS: &[&str] = &["play-pause", "next", "previous"];

#[derive(Debug, Deserialize)]
struct DeviceCommand {
    action: String,
    value: Option<f64>,
}

async fn device_state(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.device_control) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow device control for this browser.").into_response();
    }
    let snapshot = state.device_state.lock().unwrap_or_else(PoisonError::into_inner).clone().unwrap_or_default();
    Json(snapshot.to_json()).into_response()
}

/// Asks the app to re-read this computer's volume and mute state. The answer arrives as a `device-state` event.
async fn request_device_state(State(state): State<Arc<AppState>>, headers: HeaderMap) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.device_control) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow device control for this browser.").into_response();
    }
    let Some(send) = state.host_feature.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let json = json!({ "feature": "device-control", "kind": "state-request" }).to_string();
    match tokio::task::spawn_blocking(move || send("device-control", &json)).await {
        Ok(()) => StatusCode::NO_CONTENT.into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

async fn device_command(State(state): State<Arc<AppState>>, headers: HeaderMap, Json(request): Json<DeviceCommand>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.device_control) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow device control for this browser.").into_response();
    }
    let feature = if MEDIA_ACTIONS.contains(&request.action.as_str()) {
        "media-control"
    } else if DEVICE_ACTIONS.contains(&request.action.as_str()) {
        "device-control"
    } else {
        return api_error(StatusCode::BAD_REQUEST, "command", "Unknown command.").into_response();
    };
    if request.action == "set-volume" && !matches!(request.value, Some(value) if (0.0..=1.0).contains(&value)) {
        return api_error(StatusCode::BAD_REQUEST, "command", "The volume must be between 0 and 1.").into_response();
    }
    let Some(send) = state.host_feature.clone() else {
        return api_error(StatusCode::SERVICE_UNAVAILABLE, "core", "Nexus is not ready.").into_response();
    };
    let mut payload = json!({ "feature": feature, "kind": "command", "action": request.action });
    if let Some(value) = request.value {
        payload["value"] = json!(value);
    }
    let json = payload.to_string();
    match tokio::task::spawn_blocking(move || send(feature, &json)).await {
        Ok(()) => StatusCode::NO_CONTENT.into_response(),
        Err(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "core", "Nexus is not ready.").into_response(),
    }
}

fn current_permissions(state: &Arc<AppState>, id: Uuid) -> Option<Permissions> {
    state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(id).map(|browser| browser.permissions)
}

fn normalized_quality(value: &Value) -> (u16, u16, u16) {
    let width = value.get("width").and_then(Value::as_u64).unwrap_or(1920) as u16;
    let height = value.get("height").and_then(Value::as_u64).unwrap_or(1080) as u16;
    let fps = value.get("fps").and_then(Value::as_u64).unwrap_or(60) as u16;
    quality_step(width, height, fps)
}

#[derive(Debug, Deserialize)]
struct MediaSourceRequest {
    camera: bool,
    microphone: bool,
}

async fn media_source(State(state): State<Arc<AppState>>, headers: HeaderMap, Json(request): Json<MediaSourceRequest>) -> Response {
    let Some(browser) = authenticate_headers(&state, &headers) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired. Reconnect with the saved browser credential.").into_response();
    };
    if !permission_allowed(&state, browser.device_id, |permissions| permissions.media) {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow media for this browser.").into_response();
    }
    if !request.camera && !request.microphone {
        return api_error(StatusCode::BAD_REQUEST, "media", "Choose the camera, the microphone, or both.").into_response();
    }
    match state.start_web_source(None, request.camera, request.microphone) {
        Ok(()) => {
            state.media.broadcast_text(&json!({"type": "media", "state": "ready", "sampleRate": 48000, "channels": 1}).to_string());
            StatusCode::NO_CONTENT.into_response()
        }
        Err(message) => api_error(StatusCode::CONFLICT, "media_busy", &message).into_response(),
    }
}

async fn media_socket(State(state): State<Arc<AppState>>, headers: HeaderMap, upgrade: WebSocketUpgrade) -> Response {
    let Some(token) = cookie(&headers, SESSION_COOKIE) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired. Reconnect with the saved browser credential.").into_response();
    };
    let Some(browser) = state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired. Reconnect with the saved browser credential.").into_response();
    };
    if !browser.permissions.media {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow media for this browser.").into_response();
    }
    upgrade
        .read_buffer_size(16 * 1024)
        .max_message_size(MAX_MEDIA_VIDEO + 64)
        .max_frame_size(MAX_MEDIA_VIDEO + 64)
        .on_upgrade(move |socket| media_loop(state, browser.device_id, token, socket))
}

async fn media_loop(state: Arc<AppState>, id: Uuid, token: String, mut socket: WebSocket) {
    let (session_id, session) = state.media.register();
    let mut events = state.events.subscribe();
    let ready = json!({"type": "media", "state": "ready", "sampleRate": 48000, "channels": 1}).to_string();
    if socket.send(Message::Text(ready.into())).await.is_err() {
        state.media.unregister(session_id);
        return;
    }
    let mut config: Option<Vec<u8>> = None;
    let mut size = (1920u16, 1080u16);
    let mut source_started = false;
    let mut sound_on = false;
    let mut rate = RateLimit::new(INPUT_PER_SECOND);
    let mut interval = tokio::time::interval(Duration::from_millis(50));
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    loop {
        tokio::select! {
            incoming = socket.recv() => {
                match incoming {
                    Some(Ok(Message::Text(text))) => {
                        if text.len() > MAX_INPUT_MESSAGE || !rate.allow(std::time::Instant::now()) {
                            state.media.note_audio();
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "too_many", "message": "Too many messages."}).to_string().into())).await;
                            continue;
                        }
                        if !permission_allowed(&state, id, |permissions| permissions.media) {
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "permission", "message": "Media is not allowed."}).to_string().into())).await;
                            break;
                        }
                        let Ok(value) = serde_json::from_str::<Value>(&text) else {
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "core", "message": "The media message is not JSON."}).to_string().into())).await;
                            continue;
                        };
                        if value.get("type").and_then(Value::as_str) != Some("media") {
                            continue;
                        }
                        match value.get("action").and_then(Value::as_str) {
                            Some("start") => {
                                let camera = value.get("camera").and_then(Value::as_bool).unwrap_or(false);
                                let microphone = value.get("microphone").and_then(Value::as_bool).unwrap_or(false);
                                if !camera && !microphone {
                                    if source_started {
                                        state.stop_web_source(Some(session_id));
                                        source_started = false;
                                        let _ = socket.send(Message::Text(json!({"type": "media", "state": "stopped", "reason": "stop", "source": "camera"}).to_string().into())).await;
                                    }
                                    continue;
                                }
                                let width = value.get("width").and_then(Value::as_u64).unwrap_or(1920).clamp(1, 1920) as u16;
                                let height = value.get("height").and_then(Value::as_u64).unwrap_or(1080).clamp(1, 1080) as u16;
                                match state.start_web_source(Some(session_id), camera, microphone) {
                                    Ok(()) => {
                                        source_started = true;
                                        size = (width, height);
                                        let _ = socket.send(Message::Text(json!({"type": "media", "state": "ready", "sampleRate": 48000, "channels": 1}).to_string().into())).await;
                                    }
                                    Err(message) => {
                                        let stopped = json!({"type": "media", "state": "stopped", "reason": "media_busy", "source": "camera", "message": message}).to_string();
                                        let _ = socket.send(Message::Text(stopped.into())).await;
                                    }
                                }
                            }
                            Some("stop") => {
                                if source_started {
                                    state.stop_web_source(Some(session_id));
                                    source_started = false;
                                    let _ = socket.send(Message::Text(json!({"type": "media", "state": "stopped", "reason": "stop", "source": "camera"}).to_string().into())).await;
                                }
                            }
                            Some("size") => {
                                let width = value.get("width").and_then(Value::as_u64).unwrap_or(1920).clamp(1, 1920) as u16;
                                let height = value.get("height").and_then(Value::as_u64).unwrap_or(1080).clamp(1, 1080) as u16;
                                size = (width, height);
                            }
                            Some("sound") => {
                                let start = value.get("start").and_then(Value::as_bool).unwrap_or(false);
                                if start {
                                    if !sound_on {
                                        sound_on = true;
                                        let first = state.media.listen_sound(session_id, true);
                                        if first {
                                            state.sound_notice.store(true, Ordering::Release);
                                            state.send_sound_event("start");
                                        }
                                        let ready = json!({"type": "media", "state": "ready", "sampleRate": 48000, "channels": 2, "sound": true}).to_string();
                                        let _ = socket.send(Message::Text(ready.into())).await;
                                    }
                                    if let Some(mute) = value.get("mute").and_then(Value::as_bool) {
                                        let muted = state.media.set_sound_mute(session_id, mute);
                                        state.announce_sound_mute(muted);
                                    }
                                } else if sound_on {
                                    sound_on = false;
                                    let none = state.media.listen_sound(session_id, false);
                                    if none {
                                        state.sound_muted.store(false, Ordering::Release);
                                        if state.sound_notice.swap(false, Ordering::AcqRel) {
                                            state.send_sound_event("stop");
                                        }
                                    } else {
                                        let muted = state.media.sound_muted();
                                        state.announce_sound_mute(muted);
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                    Some(Ok(Message::Binary(bytes))) => {
                        if !permission_allowed(&state, id, |permissions| permissions.media) {
                            break;
                        }
                        let Ok((kind, timestamp, flags, payload)) = parse_media_binary(&bytes) else {
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "core", "message": "The media frame header is not valid."}).to_string().into())).await;
                            continue;
                        };
                        match kind {
                            MEDIA_AUDIO => {
                                if payload.len() > MAX_MEDIA_AUDIO || !source_started || !state.media_source_flags().1 {
                                    let _ = socket.send(Message::Text(json!({"type": "error", "code": "too_many", "message": "The microphone block is too large or the microphone is not active."}).to_string().into())).await;
                                    continue;
                                }
                                if let Some(host) = &state.host_microphone {
                                    host(timestamp, payload);
                                }
                                state.media.note_audio();
                            }
                            MEDIA_CONFIG => {
                                if payload.len() > 4096 || payload.len() < 7 {
                                    continue;
                                }
                                config = Some(payload.to_vec());
                            }
                            MEDIA_FRAME => {
                                if payload.len() > MAX_MEDIA_VIDEO || !source_started || !state.media_source_flags().0 {
                                    let _ = socket.send(Message::Text(json!({"type": "error", "code": "too_many", "message": "The camera frame is too large or the camera is not active."}).to_string().into())).await;
                                    continue;
                                }
                                let keyframe = flags & 1 != 0;
                                let Some(description) = config.as_deref() else {
                                    let _ = socket.send(Message::Text(json!({"type": "error", "code": "core", "message": "The camera frame came before its configuration."}).to_string().into())).await;
                                    continue;
                                };
                                let sets = if keyframe { avcc_parameter_sets(description) } else { Vec::new() };
                                let annex = avcc_to_annexb(payload, avcc_length_size(description), &sets);
                                if annex.is_empty() {
                                    continue;
                                }
                                if let Some(host) = &state.host_camera_frame {
                                    host(timestamp, keyframe, size.0, size.1, &annex);
                                }
                                state.media.note_video();
                            }
                            _ => {}
                        }
                    }
                    Some(Ok(Message::Close(_))) | None | Some(Err(_)) => break,
                    Some(Ok(Message::Ping(bytes))) => {
                        if socket.send(Message::Pong(bytes)).await.is_err() { break; }
                    }
                    Some(Ok(_)) => {}
                }
            }
            event = events.recv() => {
                match event {
                    Ok(ServerEvent::Permissions(changed)) if changed == id => {
                        if !permission_allowed(&state, id, |permissions| permissions.media) {
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "permission", "message": "Media is not allowed."}).to_string().into())).await;
                            let _ = socket.send(Message::Text(json!({"type": "media", "state": "stopped", "reason": "permission"}).to_string().into())).await;
                            break;
                        }
                    }
                    Ok(ServerEvent::Disconnect(disconnected)) if disconnected == id => break,
                    Ok(_) => {}
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        if state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token).is_none() { break; }
                    }
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
            _ = session.notify.notified() => {
                let (items, lagged) = session.drain();
                if lagged && socket.send(Message::Text(json!({"type": "media", "state": "ready", "sampleRate": 48000, "channels": 1}).to_string().into())).await.is_err() { break; }
                let mut failed = false;
                for item in items {
                    let message = match (item.text, item.binary) {
                        (Some(text), _) => Message::Text(text.into()),
                        (_, Some(bytes)) => Message::Binary(bytes.into()),
                        _ => continue,
                    };
                    if socket.send(message).await.is_err() {
                        failed = true;
                        break;
                    }
                    session.sent.fetch_add(1, Ordering::Relaxed);
                }
                if failed { break; }
            }
            _ = interval.tick() => {
                if state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token).is_none() { break; }
                if !permission_allowed(&state, id, |permissions| permissions.media) { break; }
            }
        }
    }
    if source_started {
        state.stop_web_source(Some(session_id));
    }
    if sound_on {
        let none = state.media.listen_sound(session_id, false);
        if none {
            state.sound_muted.store(false, Ordering::Release);
            if state.sound_notice.swap(false, Ordering::AcqRel) {
                state.send_sound_event("stop");
            }
        } else {
            let muted = state.media.sound_muted();
            state.announce_sound_mute(muted);
        }
    }
    state.media.unregister(session_id);
}

async fn screen_socket(State(state): State<Arc<AppState>>, headers: HeaderMap, upgrade: WebSocketUpgrade) -> Response {
    let Some(token) = cookie(&headers, SESSION_COOKIE) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired. Reconnect with the saved browser credential.").into_response();
    };
    let Some(browser) = state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired. Reconnect with the saved browser credential.").into_response();
    };
    if !browser.permissions.screen && !browser.permissions.remote_input {
        return api_error(StatusCode::FORBIDDEN, "permission", "The computer's owner did not allow the screen or remote control for this browser.").into_response();
    }
    upgrade
        .read_buffer_size(16 * 1024)
        .max_message_size(MAX_SCREEN_FRAME + 64)
        .max_frame_size(MAX_SCREEN_FRAME + 64)
        .on_upgrade(move |socket| screen_loop(state, browser.device_id, token, socket))
}

async fn screen_loop(state: Arc<AppState>, id: Uuid, token: String, mut socket: WebSocket) {
    let (session_id, session) = state.screen.register();
    let mut events = state.events.subscribe();
    let mut input_started = false;
    let mut screen_started = false;
    let mut rate = RateLimit::new(INPUT_PER_SECOND);
    let mut last_input: Option<std::time::Instant> = None;
    let mut release_pending = false;
    let mut last_too_many = std::time::Instant::now() - Duration::from_secs(2);
    let mut interval = tokio::time::interval(Duration::from_millis(100));
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    loop {
        tokio::select! {
            incoming = socket.recv() => {
                match incoming {
                    Some(Ok(Message::Text(text))) => {
                        if text.len() > MAX_INPUT_MESSAGE {
                            state.input_dropped.fetch_add(1, Ordering::Relaxed);
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "too_many", "message": "The input message is too large."}).to_string().into())).await;
                            continue;
                        }
                        let Ok(value) = serde_json::from_str::<Value>(&text) else { continue; };
                        let fresh = current_permissions(&state, id);
                        let screen_allowed = fresh.as_ref().is_some_and(|permissions| permissions.screen);
                        let input_allowed = fresh.as_ref().is_some_and(|permissions| permissions.remote_input);
                        if value.get("kind").and_then(Value::as_str) == Some("control") {
                            let action = value.get("action").and_then(Value::as_str).unwrap_or("");
                            match action {
                                "start" => {
                                    if !screen_allowed && !input_allowed {
                                        let _ = socket.send(Message::Text(json!({"type": "error", "code": "permission", "message": "The screen and remote control are not allowed."}).to_string().into())).await;
                                        continue;
                                    }
                                    let wants_screen = value.get("screen").and_then(Value::as_bool).unwrap_or(true);
                                    if wants_screen && !screen_allowed {
                                        let _ = socket.send(Message::Text(json!({"type": "error", "code": "permission", "message": "Screen sharing is not allowed."}).to_string().into())).await;
                                        continue;
                                    }
                                    let want_screen = wants_screen && screen_allowed;
                                    let want_input = value.get("input").and_then(Value::as_bool).unwrap_or(true) && input_allowed;
                                    if want_screen {
                                        let (width, height, fps) = normalized_quality(&value);
                                        session.set_quality(width, height, fps);
                                        if !screen_started {
                                            screen_started = true;
                                            session.active.store(true, Ordering::Release);
                                            state.screen_active.fetch_add(1, Ordering::AcqRel);
                                        }
                                        let virtual_display = value.get("virtual").and_then(Value::as_bool).unwrap_or(false);
                                        let event = json!({"kind": "control", "action": "start", "width": width, "height": height, "fps": fps, "virtual": virtual_display}).to_string();
                                        state.send_screen_event(&event);
                                        let _ = socket.send(Message::Text(json!({"type": "screen", "state": "started", "width": width, "height": height, "fps": fps}).to_string().into())).await;
                                    }
                                    if want_input && !input_started {
                                        input_started = true;
                                        state.input_active.fetch_add(1, Ordering::AcqRel);
                                        state.send_input_event(r#"{"kind":"control","action":"start"}"#);
                                    }
                                }
                                "stop" => {
                                    if input_started {
                                        state.send_input_event(r#"{"kind":"control","action":"release"}"#);
                                        state.send_input_event(r#"{"kind":"control","action":"stop"}"#);
                                        input_started = false;
                                        state.input_active.fetch_sub(1, Ordering::AcqRel);
                                    }
                                    if screen_started {
                                        screen_started = false;
                                        session.active.store(false, Ordering::Release);
                                        state.screen_active.fetch_sub(1, Ordering::AcqRel);
                                        state.send_screen_event(r#"{"kind":"control","action":"stop"}"#);
                                    }
                                    release_pending = false;
                                }
                                "keyframe" | "refresh" => {
                                    if screen_started && screen_allowed {
                                        state.send_screen_event(r#"{"kind":"control","action":"keyframe"}"#);
                                    }
                                }
                                "quality" => {
                                    if screen_started && screen_allowed {
                                        let (width, height, fps) = normalized_quality(&value);
                                        session.set_quality(width, height, fps);
                                        let event = json!({"kind": "control", "action": "quality", "width": width, "height": height, "fps": fps}).to_string();
                                        state.send_screen_event(&event);
                                    }
                                }
                                "stats" => {
                                    if screen_started && screen_allowed {
                                        if let Some(event) = screen_control(&value) {
                                            state.send_screen_event(&event.to_string());
                                        }
                                    }
                                }
                                "release" if input_started && input_allowed => {
                                    state.send_input_event(r#"{"kind":"control","action":"release"}"#);
                                }
                                _ => {}
                            }
                            continue;
                        }
                        // Pointer and key events need an active remote-input session.
                        if !input_started || !input_allowed {
                            state.input_dropped.fetch_add(1, Ordering::Relaxed);
                            if last_too_many.elapsed() >= Duration::from_secs(1) {
                                last_too_many = std::time::Instant::now();
                                let _ = socket.send(Message::Text(json!({"type": "error", "code": "permission", "message": "Start remote control first."}).to_string().into())).await;
                            }
                            continue;
                        }
                        if !rate.allow(std::time::Instant::now()) {
                            state.input_dropped.fetch_add(1, Ordering::Relaxed);
                            if last_too_many.elapsed() >= Duration::from_secs(1) {
                                last_too_many = std::time::Instant::now();
                                let _ = socket.send(Message::Text(json!({"type": "error", "code": "too_many", "message": "Too many input messages."}).to_string().into())).await;
                            }
                            continue;
                        }
                        let Some(normalized) = validate_input(&text) else {
                            state.input_dropped.fetch_add(1, Ordering::Relaxed);
                            continue;
                        };
                        state.send_input_event(&normalized);
                        last_input = Some(std::time::Instant::now());
                        release_pending = true;
                    }
                    Some(Ok(Message::Close(_))) | None | Some(Err(_)) => break,
                    Some(Ok(Message::Ping(bytes))) => {
                        if socket.send(Message::Pong(bytes)).await.is_err() { break; }
                    }
                    Some(Ok(_)) => {}
                }
            }
            _ = session.notify.notified() => {
                let mut failed = false;
                for error in state.screen.drain_errors() {
                    if socket.send(Message::Text(error.into())).await.is_err() { failed = true; break; }
                }
                if failed { break; }
                if screen_started {
                    let screen_allowed = permission_allowed(&state, id, |permissions| permissions.screen);
                    if screen_allowed {
                        if session.take_config_flag() {
                            if let Some(config) = state.screen.latest_config() {
                                let message = screen_config_binary(&config);
                                if socket.send(Message::Binary(message.into())).await.is_err() { break; }
                            }
                        }
                        while let Some(frame) = session.pop_frame() {
                            let message = screen_frame_binary(&frame);
                            if socket.send(Message::Binary(message.into())).await.is_err() { failed = true; break; }
                            session.sent.fetch_add(1, Ordering::Relaxed);
                        }
                    } else {
                        while session.pop_frame().is_some() {}
                    }
                } else {
                    while session.pop_frame().is_some() {}
                }
                if failed { break; }
            }
            event = events.recv() => {
                match event {
                    Ok(ServerEvent::Permissions(changed)) if changed == id => {
                        let permissions = current_permissions(&state, id).unwrap_or_default();
                        if !permissions.remote_input && input_started {
                            state.send_input_event(r#"{"kind":"control","action":"release"}"#);
                            state.send_input_event(r#"{"kind":"control","action":"stop"}"#);
                            input_started = false;
                            state.input_active.fetch_sub(1, Ordering::AcqRel);
                            release_pending = false;
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "permission", "message": "Remote control is not allowed."}).to_string().into())).await;
                        }
                        if !permissions.screen && screen_started {
                            screen_started = false;
                            session.active.store(false, Ordering::Release);
                            state.screen_active.fetch_sub(1, Ordering::AcqRel);
                            state.send_screen_event(r#"{"kind":"control","action":"stop"}"#);
                            while session.pop_frame().is_some() {}
                            let _ = socket.send(Message::Text(json!({"type": "error", "code": "permission", "message": "Screen sharing is not allowed."}).to_string().into())).await;
                        }
                        if !permissions.screen && !permissions.remote_input {
                            let _ = socket.send(Message::Close(None)).await;
                            break;
                        }
                    }
                    Ok(ServerEvent::Disconnect(disconnected)) if disconnected == id => {
                        let _ = socket.send(Message::Close(None)).await;
                        break;
                    }
                    Ok(_) => {}
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        if state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token).is_none() { break; }
                    }
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
            _ = interval.tick() => {
                if state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token).is_none() { break; }
                if release_pending && last_input.is_some_and(|at| at.elapsed() >= Duration::from_secs(2)) {
                    if input_started && permission_allowed(&state, id, |permissions| permissions.remote_input) {
                        state.send_input_event(r#"{"kind":"control","action":"release"}"#);
                    }
                    release_pending = false;
                }
            }
        }
    }
    if input_started {
        state.send_input_event(r#"{"kind":"control","action":"release"}"#);
        state.send_input_event(r#"{"kind":"control","action":"stop"}"#);
        state.input_active.fetch_sub(1, Ordering::AcqRel);
    }
    if screen_started {
        session.active.store(false, Ordering::Release);
        state.screen_active.fetch_sub(1, Ordering::AcqRel);
        state.send_screen_event(r#"{"kind":"control","action":"stop"}"#);
    }
    state.screen.unregister(session_id);
}

async fn events_socket(State(state): State<Arc<AppState>>, headers: HeaderMap, upgrade: WebSocketUpgrade) -> Response {
    let Some(token) = cookie(&headers, SESSION_COOKIE) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    let Some(browser) = state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token) else {
        return api_error(StatusCode::UNAUTHORIZED, "session", "The session has expired.").into_response();
    };
    upgrade
        .read_buffer_size(16 * 1024)
        .max_message_size(16 * 1024)
        .max_frame_size(16 * 1024)
        .on_upgrade(move |socket| event_loop(state, browser, token, socket))
}

async fn send_media_snapshot(state: &Arc<AppState>, socket: &mut WebSocket, browser: &AuthenticatedBrowser) -> bool {
    if !browser.permissions.media {
        return true;
    }
    let (sample_rate, channels) = *state.media_format.lock().unwrap_or_else(PoisonError::into_inner);
    if sample_rate != 0 && channels != 0 {
        let message = json!({
            "type": "event", "kind": "media", "state": "ready",
            "sampleRate": sample_rate, "channels": channels, "at": unix_now(),
        });
        if socket.send(Message::Text(message.to_string().into())).await.is_err() {
            return false;
        }
    }
    let config = state.video_config.lock().unwrap_or_else(PoisonError::into_inner).clone();
    if let Some((codec, description)) = config {
        let message = json!({
            "type": "event", "kind": "media", "state": "video-config",
            "codec": codec, "description": description, "at": unix_now(),
        });
        if socket.send(Message::Text(message.to_string().into())).await.is_err() {
            return false;
        }
    }
    true
}

async fn event_loop(state: Arc<AppState>, browser: AuthenticatedBrowser, token: String, mut socket: WebSocket) {
    let id = browser.device_id;
    state.store.lock().unwrap_or_else(PoisonError::into_inner).connection_opened(id);
    let mut events = state.events.subscribe();
    let initial = Message::Text(session_payload(&state, &browser).to_string().into());
    if socket.send(initial).await.is_err() {
        state.store.lock().unwrap_or_else(PoisonError::into_inner).connection_closed(id);
        return;
    }
    if !send_media_snapshot(&state, &mut socket, &browser).await {
        state.store.lock().unwrap_or_else(PoisonError::into_inner).connection_closed(id);
        return;
    }
    let mut interval = tokio::time::interval(Duration::from_secs(20));
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tokio::select! {
            incoming = socket.recv() => {
                match incoming {
                    Some(Ok(Message::Text(text))) if text.as_str() == "ping" || text.as_str() == "{\"type\":\"ping\"}" => {
                        if socket.send(Message::Text("{\"type\":\"pong\"}".into())).await.is_err() { break; }
                    }
                    Some(Ok(Message::Ping(bytes))) => {
                        if socket.send(Message::Pong(bytes)).await.is_err() { break; }
                    }
                    Some(Ok(Message::Close(_))) | None | Some(Err(_)) => break,
                    Some(Ok(_)) => {}
                }
            }
            event = events.recv() => {
                match event {
                    Ok(ServerEvent::State) => {
                        let Some(current) = state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token) else { break; };
                        if socket.send(Message::Text(session_payload(&state, &current).to_string().into())).await.is_err() { break; }
                    }
                    Ok(ServerEvent::Permissions(changed)) if changed == id => {
                        let Some(current) = state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token) else { break; };
                        if socket.send(Message::Text(session_payload(&state, &current).to_string().into())).await.is_err() { break; }
                        if !send_media_snapshot(&state, &mut socket, &current).await { break; }
                    }
                    Ok(ServerEvent::Disconnect(disconnected)) if disconnected == id => {
                        let _ = socket.send(Message::Close(None)).await;
                        break;
                    }
                    Ok(ServerEvent::Clipboard { target, device_id, text, bytes }) => {
                        if target.is_some_and(|target| target != id) { continue; }
                        // The permission is read now, so a browser that lost it stops receiving at once.
                        if permission_allowed(&state, id, |permissions| permissions.clipboard) {
                            let message = json!({
                                "type": "event",
                                "kind": "clipboard",
                                "deviceId": device_id,
                                "text": text,
                                "bytes": bytes,
                                "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(event @ (ServerEvent::TransferProgress { .. } | ServerEvent::TransferCompleted { .. }
                        | ServerEvent::TransferFailed { .. } | ServerEvent::TransferCancelled { .. })) => {
                        if permission_allowed(&state, id, |permissions| permissions.files) {
                            if let Some(message) = transfer_message(&event) {
                                if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                            }
                        }
                    }
                    Ok(ServerEvent::Notification { target, device_id, json: payload }) => {
                        if target.is_some_and(|target| target != id) { continue; }
                        if permission_allowed(&state, id, |permissions| permissions.notifications) {
                            let message = json!({
                                "type": "event",
                                "kind": "notification",
                                "deviceId": device_id,
                                "json": payload,
                                "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::ClipboardImage { target, device_id, id: image, bytes }) => {
                        if target.is_some_and(|target| target != id) { continue; }
                        if permission_allowed(&state, id, |permissions| permissions.clipboard) {
                            let message = json!({
                                "type": "event",
                                "kind": "clipboard-image",
                                "deviceId": device_id,
                                "id": image,
                                "bytes": bytes,
                                "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::MediaReady { sample_rate, channels }) => {
                        if permission_allowed(&state, id, |permissions| permissions.media) {
                            let message = json!({
                                "type": "event", "kind": "media", "state": "ready",
                                "sampleRate": sample_rate, "channels": channels, "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::MediaAudio { timestamp_us, sample_rate, channels, data }) => {
                        if permission_allowed(&state, id, |permissions| permissions.media) {
                            let message = json!({
                                "type": "event", "kind": "media", "state": "audio", "timestamp": timestamp_us,
                                "sampleRate": sample_rate, "channels": channels, "data": data, "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::MediaStopped) => {
                        if permission_allowed(&state, id, |permissions| permissions.media) {
                            let message = json!({ "type": "event", "kind": "media", "state": "stopped", "at": unix_now() });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::MediaVideoConfig { codec, description }) => {
                        if permission_allowed(&state, id, |permissions| permissions.media) {
                            let message = json!({
                                "type": "event", "kind": "media", "state": "video-config",
                                "codec": codec, "description": description, "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::MediaVideo { timestamp_us, keyframe, data }) => {
                        if permission_allowed(&state, id, |permissions| permissions.media) {
                            let message = json!({
                                "type": "event", "kind": "media", "state": "video", "timestamp": timestamp_us,
                                "keyframe": keyframe, "data": data, "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::BrowserFile { target, device_id, id: file, name, bytes }) if target == id => {
                        if permission_allowed(&state, id, |permissions| permissions.files) {
                            let message = json!({
                                "type": "event", "kind": "file", "id": file,
                                "deviceId": device_id, "name": name, "bytes": bytes, "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::Handoff { target, device_id, url, text }) if target == id => {
                        if permission_allowed(&state, id, |permissions| permissions.handoff) {
                            let message = json!({
                                "type": "event", "kind": "handoff", "deviceId": device_id,
                                "url": url, "text": text, "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(ServerEvent::Command { target, action, json: payload }) if target == id => {
                        let message = json!({
                            "type": "event", "kind": "command", "action": action, "json": payload, "at": unix_now(),
                        });
                        if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                    }
                    Ok(ServerEvent::DeviceState { volume, muted, actions }) => {
                        if permission_allowed(&state, id, |permissions| permissions.device_control) {
                            let message = json!({
                                "type": "event", "kind": "device-state",
                                "volume": volume, "muted": muted, "actions": actions, "at": unix_now(),
                            });
                            if socket.send(Message::Text(message.to_string().into())).await.is_err() { break; }
                        }
                    }
                    Ok(_) => {}
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        if socket.send(Message::Text(session_payload(&state, &browser).to_string().into())).await.is_err() { break; }
                    }
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
            _ = interval.tick() => {
                let Some(_current) = state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token) else { break; };
                if socket.send(Message::Ping(Vec::new().into())).await.is_err() { break; }
            }
        }
    }
    state.store.lock().unwrap_or_else(PoisonError::into_inner).connection_closed(id);
}

fn session_payload(state: &Arc<AppState>, browser: &AuthenticatedBrowser) -> Value {
    let current = state.store.lock().unwrap_or_else(PoisonError::into_inner).browser(browser.device_id);
    let permissions = current.as_ref().map_or_else(|| browser.permissions.clone(), |info| info.permissions.clone());
    // A section exists only while its permission does, so the browser never shows a page it cannot use.
    let sections = sections_for(&permissions);
    let host_name = if permissions.device_info { state.config.device_name.clone() } else { String::new() };
    let host_platform = if permissions.device_info { state.config.platform.clone() } else { String::new() };
    json!({
        "type": "state",
        "apiVersion": API_VERSION,
        "browser": current,
        "host": {
            "deviceId": state.config.device_id,
            "name": host_name,
            "platform": host_platform,
            "capabilities": if permissions.device_info { state.config.capabilities.clone() } else { Vec::new() },
            "webAccess": true,
        },
        "permissions": permissions,
        "sections": sections,
        "serverTime": unix_now(),
    })
}

/// The sections a browser may open: each exists only while its permission does.
fn sections_for(permissions: &Permissions) -> Vec<&'static str> {
    let mut sections = vec!["overview", "devices"];
    if permissions.files {
        sections.push("files");
    }
    if permissions.clipboard {
        sections.push("clipboard");
    }
    if permissions.handoff {
        sections.push("handoff");
    }
    if permissions.notifications {
        sections.push("notifications");
    }
    if permissions.media {
        sections.push("media");
    }
    if permissions.screen {
        sections.push("screen");
    }
    if permissions.remote_input {
        sections.push("remote");
    }
    if permissions.device_control {
        sections.push("control");
    }
    sections.push("settings");
    sections
}

fn authenticate_headers(state: &Arc<AppState>, headers: &HeaderMap) -> Option<AuthenticatedBrowser> {
    let token = cookie(headers, SESSION_COOKIE)?;
    state.store.lock().unwrap_or_else(PoisonError::into_inner).authenticate(&token)
}

fn cookie(headers: &HeaderMap, name: &str) -> Option<String> {
    let cookies = headers.get(header::COOKIE)?.to_str().ok()?;
    if cookies.len() > 4096 {
        return None;
    }
    cookies.split(';').filter_map(|part| part.trim().split_once('=')).find_map(|(key, value)| (key == name && value.len() <= 128).then(|| value.to_string()))
}

fn bearer(value: Option<&HeaderValue>) -> Option<&str> {
    value?.to_str().ok()?.strip_prefix("Bearer ")
}

fn set_session_cookie(response: &mut Response, token: &[u8]) {
    let value = format!("{SESSION_COOKIE}={}; Secure; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200", encode_secret(token));
    if let Ok(value) = HeaderValue::from_str(&value) {
        response.headers_mut().append(header::SET_COOKIE, value);
    }
}

async fn bootstrap_page(State(state): State<Arc<AppState>>) -> Html<String> {
    let urls = state.https_urls();
    let https = html_escape(&urls[0]);
    let other = urls.iter().skip(1).map(|url| format!(r#"<li><a href="{0}">{0}</a></li>"#, html_escape(url))).collect::<String>();
    let other_en = if other.is_empty() { String::new() } else { format!("<p>Other addresses of this computer:</p><ul>{other}</ul>") };
    let other_ru = if other.is_empty() { String::new() } else { format!("<p>Другие адреса этого компьютера:</p><ul>{other}</ul>") };
    let fingerprint = state.ca.fingerprint();
    Html(format!(r##"<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Nexus Web — secure setup</title><link rel="icon" href="/favicon.svg" type="image/svg+xml"><link rel="stylesheet" href="/bootstrap.css"></head>
<body><main><img src="/favicon.svg" alt="Nexus" class="icon">
<h1>Nexus Web</h1><section lang="en"><h2>One-time secure setup</h2>
<p>This page serves only the public Nexus certificate. No pairing code, session, file, or personal data travels over HTTP.</p>
<ol><li>Download and install <a href="/ca.cer">the Nexus local certificate</a> (<a href="/ca.pem">PEM</a>) on this browser’s device.</li>
<li>iPhone/iPad: open the download, then Settings › Profile Downloaded › Install. Enable it under Settings › General › About › Certificate Trust Settings. On Android, install it as a CA certificate in Security settings. On a computer, add it to your user’s trusted root certificates.</li>
<li>Compare the fingerprint with Nexus Web on the computer:<br><code>{fingerprint}</code></li>
<li><a class="button" href="{https}">Continue to Nexus Web over HTTPS</a> and enter the one-time code shown on the computer.</li></ol>
<p>Do not bypass certificate warnings. If the name or fingerprint differs, stop and check the address in Nexus.</p>{other_en}</section>
<section lang="ru"><h2>Однократная безопасная настройка</h2>
<p>Эта страница отдаёт только открытый сертификат Nexus. Код сопряжения, сеансы, файлы и личные данные по HTTP не передаются.</p>
<ol><li>Скачайте и установите <a href="/ca.cer">локальный сертификат Nexus</a> (<a href="/ca.pem">PEM</a>) на устройство с браузером.</li>
<li>iPhone/iPad: откройте загрузку, затем «Настройки» › «Загруженный профиль» › «Установить». Включите сертификат в «Настройки» › «Основные» › «Об этом устройстве» › «Доверие сертификатам». На Android установите его как CA-сертификат в настройках безопасности. На компьютере добавьте его в доверенные корневые сертификаты пользователя.</li>
<li>Сверьте отпечаток с разделом Nexus Web на компьютере:<br><code>{fingerprint}</code></li>
<li><a class="button" href="{https}">Перейти к Nexus Web по HTTPS</a> и введите одноразовый код с компьютера.</li></ol>
<p>Не пропускайте предупреждения о сертификате. Если имя или отпечаток отличается, остановитесь и проверьте адрес в Nexus.</p>{other_ru}</section>
</main></body></html>"##))
}

async fn bootstrap_css() -> Response {
    static_response("text/css; charset=utf-8", "no-store", include_bytes!("bootstrap.css").as_slice())
}

async fn ca_der(State(state): State<Arc<AppState>>) -> Response {
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/x-x509-ca-cert")
        .header(header::CONTENT_DISPOSITION, "attachment; filename=\"Nexus-Web-Local-CA.cer\"")
        .header(header::CACHE_CONTROL, "no-store")
        .body(Body::from(state.ca.certificate_der.clone()))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

async fn ca_pem(State(state): State<Arc<AppState>>) -> Response {
    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/x-pem-file")
        .header(header::CONTENT_DISPOSITION, "attachment; filename=\"Nexus-Web-Local-CA.pem\"")
        .header(header::CACHE_CONTROL, "no-store")
        .body(Body::from(pem::encode(&pem::Pem::new("CERTIFICATE", state.ca.certificate_der.clone()))))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

fn static_response(content_type: &'static str, cache: &'static str, bytes: &'static [u8]) -> Response {
    Response::builder().status(StatusCode::OK).header(header::CONTENT_TYPE, content_type).header(header::CACHE_CONTROL, cache).body(Body::from(bytes)).unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

async fn not_found(request: Request<Body>) -> Response {
    if request.uri().path().starts_with("/api/") {
        api_error(StatusCode::NOT_FOUND, "not_found", "This Nexus Web function is not available.").into_response()
    } else {
        StatusCode::NOT_FOUND.into_response()
    }
}

fn web_error(error: WebError) -> Response {
    match error {
        WebError::InvalidArgument(message) => api_error(StatusCode::BAD_REQUEST, "invalid", &message).into_response(),
        WebError::Rejected(message) => api_error(StatusCode::UNAUTHORIZED, "revoked", &message).into_response(),
        WebError::Io(_) => api_error(StatusCode::INTERNAL_SERVER_ERROR, "storage", "Nexus Web could not save its state.").into_response(),
    }
}

fn api_error(status: StatusCode, code: &str, message: &str) -> Response {
    (status, Json(json!({ "error": { "code": code, "message": message } }))).into_response()
}

fn validate_config(config: &WebConfig) -> Result<(), WebError> {
    if config.device_name.trim().is_empty() || config.device_name.len() > 64 {
        return Err(WebError::InvalidArgument("The device name must be 1 to 64 UTF-8 bytes.".into()));
    }
    if config.https_port != 0 && config.bootstrap_port != 0 && config.https_port == config.bootstrap_port {
        return Err(WebError::InvalidArgument("HTTPS and bootstrap need different ports.".into()));
    }
    if !config.bind.is_unspecified() && !config.bind.is_loopback() {
        return Err(WebError::InvalidArgument("Nexus Web listens on the LAN or on loopback for tests, not on one arbitrary address.".into()));
    }
    Ok(())
}

fn advertise(state: &Arc<AppState>) -> Result<(mdns_sd::ServiceDaemon, String), WebError> {
    let daemon = mdns_sd::ServiceDaemon::new().map_err(|error| WebError::Io(format!("Nexus Web discovery could not start: {error}")))?;
    let instance = state.hostname.trim_end_matches('.').to_string();
    let addresses = state.addresses.iter().filter(|address| address.is_ipv4()).map(ToString::to_string).collect::<Vec<_>>().join(",");
    if addresses.is_empty() {
        return Err(WebError::Io("Nexus Web has no LAN address to advertise. Connect this computer to a network or use loopback for a local test.".into()));
    }
    let txt = [
        ("version", API_VERSION),
        ("name", state.config.device_name.as_str()),
        ("platform", state.config.platform.as_str()),
        ("ca", &state.ca.fingerprint()[..16]),
        ("bootstrap", &state.bootstrap_port.to_string()),
    ];
    let info = mdns_sd::ServiceInfo::new(SERVICE_TYPE, &instance, &state.hostname, addresses, state.https_port, &txt[..])
        .map_err(|error| WebError::Io(error.to_string()))?;
    let fullname = info.get_fullname().to_string();
    daemon.register(info).map_err(|error| WebError::Io(error.to_string()))?;
    Ok((daemon, fullname))
}

/// Names the machine already answers to besides the Nexus mDNS name: the system hostname (for example
/// a Tailscale MagicDNS name when the VPN overrides it) and, on macOS, `<LocalHostName>.local`.
fn system_host_aliases(canonical: &str) -> Vec<String> {
    let mut aliases = Vec::new();
    let mut add = |value: &str| {
        let name = value.trim().trim_end_matches('.').to_ascii_lowercase();
        if name.is_empty() || name.len() > 253 || name.eq_ignore_ascii_case(canonical.trim_end_matches('.')) || name == "localhost" {
            return;
        }
        if name.chars().all(|character| character.is_ascii_alphanumeric() || character == '-' || character == '.') && !aliases.contains(&name) {
            aliases.push(name);
        }
    };
    if let Some(text) = system_hostname() {
        add(&text);
    }
    #[cfg(target_os = "macos")]
    if let Ok(output) = std::process::Command::new("scutil").args(["--get", "LocalHostName"]).output() {
        if let Ok(text) = String::from_utf8(output.stdout) {
            add(&format!("{}.local", text.trim()));
        }
    }
    aliases
}

/// The machine's own hostname without starting a console program, which stalls the window for seconds on Windows.
fn system_hostname() -> Option<String> {
    #[cfg(windows)]
    {
        return std::env::var("COMPUTERNAME").ok().filter(|name| !name.trim().is_empty());
    }
    #[cfg(not(windows))]
    {
        let output = std::process::Command::new("hostname").output().ok()?;
        String::from_utf8(output.stdout).ok()
    }
}

fn unique_hostname(name: &str, ca_fingerprint: &str) -> String {
    let mut slug = name.chars().filter_map(|character| {
        let character = character.to_ascii_lowercase();
        if character.is_ascii_alphanumeric() || character == '-' { Some(character) } else { None }
    }).collect::<String>();
    slug = slug.trim_matches('-').chars().take(24).collect();
    if slug.is_empty() {
        slug = "computer".into();
    }
    let suffix = &ca_fingerprint[..8.min(ca_fingerprint.len())];
    format!("nexus-{slug}-{suffix}.local.")
}

fn new_pair_code() -> PairCode {
    loop {
        let bytes = nexus_protocol::random_bytes::<8>();
        let value = u64::from_be_bytes(bytes[..8].try_into().expect("eight random bytes"));
        // Rejection avoids modulo bias over the eight decimal digits.
        if value < u64::MAX - (u64::MAX % 100_000_000) {
            return PairCode { digits: format!("{:08}", value % 100_000_000), expires_unix: unix_now() + PAIR_CODE_LIFETIME };
        }
    }
}

fn display_code(code: &str) -> String {
    if code.len() == 8 { format!("{} {}", &code[..4], &code[4..]) } else { code.to_string() }
}

fn qr_svg(value: &str) -> Result<String, WebError> {
    let code = QrCode::new(value.as_bytes()).map_err(|error| WebError::Io(error.to_string()))?;
    Ok(code.render::<svg::Color<'_>>().min_dimensions(240, 240).max_dimensions(360, 360).quiet_zone(true).build())
}

fn qr_matrix(value: &str) -> Vec<String> {
    QrCode::new(value.as_bytes())
        .map(|code| code.to_debug_str('1', '0').lines().map(str::to_string).collect())
        .unwrap_or_default()
}

fn split_host_port(value: &str) -> Option<(String, u16)> {
    if value.len() > 255 || value.contains('/') || value.contains('@') || value.contains(char::is_whitespace) {
        return None;
    }
    let value = value.trim_end_matches('.');
    let (host, port): (&str, &str) = if let Some(rest) = value.strip_prefix('[') {
        rest.split_once("]:")?
    } else {
        value.rsplit_once(':')?
    };
    if host.is_empty() || port.is_empty() || port.starts_with('+') {
        return None;
    }
    let port = port.parse().ok()?;
    Some((host.trim_end_matches('.').to_string(), port))
}

fn host_for_url(host: String) -> String {
    host.trim_end_matches('.').to_string()
}

/// The address the browser used: `Host` in HTTP/1.1, `:authority` in HTTP/2.
fn request_host(request: &Request<Body>) -> Option<String> {
    if let Some(host) = request.headers().get(header::HOST).and_then(|value| value.to_str().ok()) {
        return Some(host.to_string());
    }
    request.uri().authority().map(|authority| authority.as_str().to_string())
}

fn host_matches(host: Option<&str>, hostname: &str, aliases: &[String], addresses: &[IpAddr], port: u16) -> bool {
    host.and_then(split_host_port).is_some_and(|(name, supplied_port)| {
        supplied_port == port && (name.eq_ignore_ascii_case(hostname.trim_end_matches('.'))
            || aliases.iter().any(|alias| name.eq_ignore_ascii_case(alias.trim_end_matches('.')))
            || name.eq_ignore_ascii_case("localhost")
            || addresses.iter().any(|address| address.to_string().eq_ignore_ascii_case(&name)))
    })
}

fn format_url(scheme: &str, address: IpAddr, port: u16) -> String {
    match address {
        IpAddr::V4(address) => format!("{scheme}://{address}:{port}/"),
        IpAddr::V6(address) => format!("{scheme}://[{address}]:{port}/"),
    }
}

fn html_escape(value: &str) -> String {
    value.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;").replace('\'', "&#39;")
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::Ipv4Addr;
    use crate::media::media_binary;
    use crate::screen::parse_screen_binary;
    use futures_util::SinkExt;
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;
    use tokio_tungstenite::tungstenite::Message as WsMessage;

    type TestSocket = tokio_tungstenite::WebSocketStream<tokio_rustls::client::TlsStream<tokio::net::TcpStream>>;

    async fn connect_wss(port: u16, path: &str, cookie: &str, origin: &str, certificate: &[u8]) -> Result<TestSocket, String> {
        let url = format!("wss://127.0.0.1:{port}{path}");
        let mut request = url.into_client_request().map_err(|error| error.to_string())?;
        if !cookie.is_empty() {
            request.headers_mut().insert("cookie", HeaderValue::from_str(cookie).map_err(|error| error.to_string())?);
        }
        if !origin.is_empty() {
            request.headers_mut().insert("origin", HeaderValue::from_str(origin).map_err(|error| error.to_string())?);
        }
        let mut roots = rustls::RootCertStore::empty();
        roots.add(rustls::pki_types::CertificateDer::from(certificate.to_vec())).map_err(|error| error.to_string())?;
        let config = rustls::ClientConfig::builder().with_root_certificates(roots).with_no_client_auth();
        let connector = tokio_rustls::TlsConnector::from(Arc::new(config));
        let tcp = tokio::net::TcpStream::connect(("127.0.0.1", port)).await.map_err(|error| error.to_string())?;
        let name = rustls::pki_types::ServerName::try_from("127.0.0.1").map_err(|error| error.to_string())?;
        let tls = connector.connect(name, tcp).await.map_err(|error| error.to_string())?;
        let (socket, _) = tokio_tungstenite::client_async(request, tls).await.map_err(|error| error.to_string())?;
        Ok(socket)
    }

    #[test]
    fn host_parser_rejects_rebinding_shapes() {
        assert_eq!(split_host_port("nexus.local:47624"), Some(("nexus.local".into(), 47624)));
        assert_eq!(split_host_port("127.0.0.1:1"), Some(("127.0.0.1".into(), 1)));
        assert_eq!(split_host_port("[::1]:443"), Some(("::1".into(), 443)));
        for bad in ["nexus.local", "nexus.local:abc", "evil.test@nexus.local:443", "nexus.local:443/path", "nexus.local:443 evil"] {
            assert!(split_host_port(bad).is_none(), "accepted {bad}");
        }
    }

    #[test]
    fn http2_authority_replaces_the_host_header() {
        let addresses = [IpAddr::V4(Ipv4Addr::new(192, 168, 1, 5))];
        // HTTP/2 sends no Host header; the address is the request's authority.
        let h2 = Request::builder().uri("https://nexus-test.local:47624/api/v1/info").body(Body::empty()).unwrap();
        assert_eq!(request_host(&h2).as_deref(), Some("nexus-test.local:47624"));
        assert!(host_matches(request_host(&h2).as_deref(), "nexus-test.local.", &["macbook-pro.tail1234.ts.net".into()], &addresses, 47624));
        // HTTP/1.1 keeps the Host header.
        let h1 = Request::builder().uri("/api/v1/info").header(header::HOST, "192.168.1.5:47624").body(Body::empty()).unwrap();
        assert!(host_matches(request_host(&h1).as_deref(), "nexus-test.local.", &["macbook-pro.tail1234.ts.net".into()], &addresses, 47624));
        let attacker = Request::builder().uri("https://attacker.invalid:47624/").body(Body::empty()).unwrap();
        assert!(!host_matches(request_host(&attacker).as_deref(), "nexus-test.local.", &["macbook-pro.tail1234.ts.net".into()], &addresses, 47624));
        let wrong_port = Request::builder().uri("https://nexus-test.local:47625/").body(Body::empty()).unwrap();
        assert!(!host_matches(request_host(&wrong_port).as_deref(), "nexus-test.local.", &["macbook-pro.tail1234.ts.net".into()], &addresses, 47624));
    }

    #[test]
    fn only_notification_feature_messages_reach_the_browser() {
        let id = Uuid::nil();
        match server_event(&NexusEvent::FeatureReceived {
            device_id: id,
            feature: "notifications".into(),
            json: r#"{"kind":"post","id":"n1","title":"Hi","body":"There"}"#.into(),
        }).unwrap() {
            ServerEvent::Notification { device_id, json, .. } => {
                assert_eq!(device_id, id);
                assert!(json.contains("\"title\":\"Hi\""));
            }
            other => panic!("unexpected {other:?}"),
        }
        assert!(server_event(&NexusEvent::FeatureReceived { device_id: id, feature: "contacts".into(), json: "{}".into() }).is_none());
        match server_event(&NexusEvent::FeatureReceived { device_id: id, feature: "notifications".into(), json: "x".repeat(MAX_WEB_NOTIFICATION + 10) }).unwrap() {
            ServerEvent::Notification { json, .. } => assert_eq!(json.len(), MAX_WEB_NOTIFICATION),
            other => panic!("unexpected {other:?}"),
        }
    }

    #[test]
    fn clipboard_section_follows_its_permission() {
        let mut permissions = Permissions::default();
        assert_eq!(sections_for(&permissions), vec!["overview", "devices", "settings"]);
        permissions.clipboard = true;
        assert_eq!(sections_for(&permissions), vec!["overview", "devices", "clipboard", "settings"]);
        permissions.handoff = true;
        assert_eq!(sections_for(&permissions), vec!["overview", "devices", "clipboard", "handoff", "settings"]);
        permissions.device_control = true;
        assert_eq!(sections_for(&permissions), vec!["overview", "devices", "clipboard", "handoff", "control", "settings"]);
    }

    #[test]
    fn clipboard_events_reach_browsers_bounded_and_only_clipboard() {
        match server_event(&NexusEvent::ClipboardReceived { device_id: Uuid::nil(), text: "hello".into() }).unwrap() {
            ServerEvent::Clipboard { text, bytes, .. } => {
                assert_eq!(text.as_deref(), Some("hello"));
                assert_eq!(bytes, 5);
            }
            other => panic!("unexpected {other:?}"),
        }
        match server_event(&NexusEvent::ClipboardReceived { device_id: Uuid::nil(), text: "x".repeat(MAX_WEB_CLIPBOARD + 1) }).unwrap() {
            ServerEvent::Clipboard { text, bytes, .. } => {
                assert!(text.is_none());
                assert_eq!(bytes, MAX_WEB_CLIPBOARD + 1);
            }
            other => panic!("unexpected {other:?}"),
        }
        assert!(server_event(&NexusEvent::DeviceLost { device_id: Uuid::nil() }).is_none());
    }

    #[test]
    fn transfers_map_to_browser_events() {
        let id = Uuid::new_v4();
        match server_event(&NexusEvent::TransferProgress {
            device_id: Uuid::nil(),
            transfer_id: id,
            name: "report.pdf".into(),
            bytes_done: 10,
            bytes_total: 20,
            speed_bps: 5,
            eta_ms: 2_000,
        }).unwrap() {
            ServerEvent::TransferProgress { transfer_id, name, done, total, speed, eta, .. } => {
                assert_eq!(transfer_id, id);
                assert_eq!(name, "report.pdf");
                assert_eq!((done, total, speed, eta), (10, 20, 5, 2_000));
            }
            other => panic!("unexpected {other:?}"),
        }
        match server_event(&NexusEvent::TransferCompleted { transfer_id: id, sha256: "ab".into(), paths: vec!["/secret/path".into()] }).unwrap() {
            ServerEvent::TransferCompleted { transfer_id, sha256, .. } => {
                assert_eq!(transfer_id, id);
                assert_eq!(sha256, "ab");
            }
            other => panic!("unexpected {other:?}"),
        }
    }

    #[test]
    fn annexb_splits_and_avcc_prefixes() {
        let stream = [0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 1, 0x68, 4, 5, 0, 0, 1, 0x65, 6, 7, 0, 0];
        let units = annexb_units(&stream);
        assert_eq!(units.len(), 3);
        assert_eq!(units[0], &[0x67, 1, 2, 3]);
        assert_eq!(nal_kind(units[0]), 7);
        assert_eq!(nal_kind(units[1]), 8);
        assert_eq!(units[2], &[0x65, 6, 7]);
        assert_eq!(codec_string(units[0]), "avc1.010203");
        let description = avcc_description(units[0], units[1]);
        assert_eq!(&description[..6], &[1, 1, 2, 3, 0xff, 0xe1]);
        assert_eq!(&description[6..8], &(4u16).to_be_bytes());
        let prefixed = avcc(&[units[2]]);
        assert_eq!(&prefixed[..4], &(3u32).to_be_bytes());
        assert_eq!(&prefixed[4..], units[2]);
    }

    #[test]
    fn handoff_takes_links_of_known_schemes_and_short_text() {
        let link = HandoffRequest { device_id: Uuid::nil(), url: None, text: Some("https://example.com/page".into()) };
        let payload = handoff_payload(&link).unwrap();
        assert_eq!(payload["feature"], "handoff");
        assert_eq!(payload["kind"], "open");
        assert_eq!(payload["url"], "https://example.com/page");
        let bare = HandoffRequest { device_id: Uuid::nil(), url: None, text: Some("example.com".into()) };
        assert_eq!(handoff_payload(&bare).unwrap()["url"], "https://example.com");
        let bad = HandoffRequest { device_id: Uuid::nil(), url: None, text: Some("javascript:alert(1)".into()) };
        // A scheme that is not opened becomes text on the other device's clipboard, never a tab.
        let payload = handoff_payload(&bad).unwrap();
        assert!(payload["url"].is_null());
        assert_eq!(payload["text"], "javascript:alert(1)");
        let text = HandoffRequest { device_id: Uuid::nil(), url: None, text: Some("hello there".into()) };
        assert_eq!(handoff_payload(&text).unwrap()["text"], "hello there");
        let empty = HandoffRequest { device_id: Uuid::nil(), url: None, text: Some(" ".into()) };
        assert!(handoff_payload(&empty).is_none());
    }

    #[test]
    fn pair_codes_are_eight_digits_and_displayed_in_two_groups() {
        let code = new_pair_code();
        assert_eq!(code.digits.len(), 8);
        assert!(code.digits.bytes().all(|byte| byte.is_ascii_digit()));
        assert_eq!(display_code(&code.digits).len(), 9);
    }

    #[test]
    fn failure_budget_locks_and_success_clears() {
        let source = IpAddr::V4(Ipv4Addr::LOCALHOST);
        let mut failures = PairFailures::default();
        for _ in 0..PAIR_FAILURES {
            failures.failed(source);
        }
        assert!(failures.check(source).is_err());
        failures.succeeded(source);
        assert!(failures.check(source).is_ok());
    }

    #[test]
    fn web_screen_input_and_media_work_over_real_https() {
        let dir = std::env::temp_dir().join(format!("nexus-web-media-{}", Uuid::new_v4()));
        let device_id = Uuid::new_v4();
        let mut config = WebConfig::new(dir.clone(), device_id, "Test Mac".into(), "macos".into());
        config.bind = IpAddr::V4(Ipv4Addr::LOCALHOST);
        config.https_port = 0;
        config.bootstrap_port = 0;
        config.advertise = false;
        let (events_tx, mut events_rx) = tokio::sync::mpsc::unbounded_channel::<(String, String)>();
        let screen_tx = events_tx.clone();
        config.host_screen = Some(Arc::new(move |json: &str| { let _ = screen_tx.send(("screen".into(), json.to_string())); }));
        let input_tx = events_tx.clone();
        config.host_input = Some(Arc::new(move |json: &str| { let _ = input_tx.send(("input".into(), json.to_string())); }));
        let media_tx = events_tx.clone();
        let busy = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let media_busy = Arc::clone(&busy);
        config.host_media = Some(Arc::new(move |json: &str| {
            if media_busy.load(Ordering::Relaxed) { return Err("The camera is already in use.".into()); }
            let _ = media_tx.send(("media".into(), json.to_string()));
            Ok(())
        }));
        let sound_tx = events_tx.clone();
        config.host_sound = Some(Arc::new(move |action: &str| { let _ = sound_tx.send(("sound".into(), action.to_string())); }));
        let (pcm_tx, mut pcm_rx) = tokio::sync::mpsc::unbounded_channel::<(u64, Vec<u8>)>();
        config.host_microphone = Some(Arc::new(move |timestamp: u64, data: &[u8]| { let _ = pcm_tx.send((timestamp, data.to_vec())); }));
        let (camera_tx, mut camera_rx) = tokio::sync::mpsc::unbounded_channel::<(u64, bool, u16, u16, Vec<u8>)>();
        config.host_camera_frame = Some(Arc::new(move |timestamp: u64, keyframe: bool, width: u16, height: u16, data: &[u8]| {
            let _ = camera_tx.send((timestamp, keyframe, width, height, data.to_vec()));
        }));
        let server = WebServer::start(config).unwrap();
        let status = server.status();
        let port = status.https_port;
        let base = format!("https://127.0.0.1:{port}");
        let certificate = server.certificate_der();
        let runtime = Runtime::new().unwrap();
        runtime.block_on(async {
            let client = reqwest::Client::builder().add_root_certificate(reqwest::Certificate::from_der(&certificate).unwrap()).cookie_store(true).build().unwrap();
            let paired = client.post(format!("{base}/api/v1/pair"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"code": status.pairing_code, "name": "iPad"})).send().await.unwrap();
            let cookie = paired.headers().get_all(header::SET_COOKIE).iter().filter_map(|value| value.to_str().ok()).filter_map(|value| value.split(';').next()).collect::<Vec<_>>().join("; ");
            let paired = paired.json::<Value>().await.unwrap();
            let id: Uuid = paired["browser"]["deviceId"].as_str().unwrap().parse().unwrap();
            let origin = base.clone();
            // A foreign Origin cannot open the screen socket.
            assert!(connect_wss(port, "/api/v1/screen", &cookie, "https://attacker.invalid", &certificate).await.is_err());
            // Without permission the socket is refused.
            assert!(connect_wss(port, "/api/v1/screen", &cookie, &origin, &certificate).await.is_err());
            server.set_permission(id, "screen", true).unwrap();
            server.set_permission(id, "remote-input", true).unwrap();
            server.set_permission(id, "media", true).unwrap();
            let mut screen = connect_wss(port, "/api/v1/screen", &cookie, &origin, &certificate).await.unwrap();
            screen.send(WsMessage::Text(r#"{"kind":"control","action":"start","screen":true,"input":true,"width":1920,"height":1080,"fps":60}"#.into())).await.unwrap();
            let mut started_screen = false;
            let mut started_input = false;
            for _ in 0..6 {
                let Ok(Some((kind, text))) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await else { break; };
                if kind == "screen" && text.contains("\"start\"") { started_screen = true; }
                if kind == "input" && text.contains("\"start\"") { started_input = true; }
                if started_screen && started_input { break; }
            }
            assert!(started_screen && started_input, "start reaches screen and input handlers");
            screen.send(WsMessage::Text(r#"{"kind":"pointer","action":"move","x":-1.5,"y":2.5,"modifiers":["shift"]}"#.into())).await.unwrap();
            let (kind, text) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
            assert_eq!(kind, "input");
            let input: Value = serde_json::from_str(&text).unwrap();
            assert_eq!(input["x"], 0.0);
            assert_eq!(input["y"], 1.0);
            assert_eq!(input["modifiers"][0], "shift");
            // Screen frames arrive as avcC config then AVCC frame.
            let annex = [0u8, 0, 0, 1, 0x67, 0x42, 0, 0x1f, 0, 0, 0, 1, 0x68, 1, 2, 0, 0, 0, 1, 0x65, 9, 8, 7];
            server.screen_frame(&annex, 123_456, true, 1920, 1080, 60).unwrap();
            let mut got_config = false;
            let mut got_frame = false;
            for _ in 0..4 {
                let Ok(Some(Ok(message))) = tokio::time::timeout(Duration::from_secs(2), screen.next()).await else { break; };
                if let WsMessage::Binary(bytes) = message {
                    let (kind, timestamp, flags, width, height, payload) = parse_screen_binary(&bytes).unwrap();
                    if kind == 1 {
                        assert_eq!(&payload[..6], &[1, 0x42, 0, 0x1f, 0xff, 0xe1]);
                        assert_eq!((width, height), (1920, 1080));
                        got_config = true;
                    } else if kind == 2 {
                        assert_eq!((timestamp, flags & 1, width, height), (123_456, 1, 1920, 1080));
                        assert_eq!(&payload[..4], &4u32.to_be_bytes());
                        got_frame = true;
                    }
                }
                if got_config && got_frame { break; }
            }
            assert!(got_config && got_frame, "screen config and frame reach the browser");
            // Idle input releases held keys after two seconds.
            let release_deadline = tokio::time::Instant::now() + Duration::from_secs(3);
            let mut released = false;
            while tokio::time::Instant::now() < release_deadline {
                if let Ok(Some((kind, text))) = tokio::time::timeout(Duration::from_millis(500), events_rx.recv()).await {
                    if kind == "input" && text.contains("\"release\"") { released = true; break; }
                }
            }
            assert!(released, "idle input is released");
            // Taking the permission away stops screen and input at once.
            server.set_permission(id, "remote-input", false).unwrap();
            server.set_permission(id, "screen", false).unwrap();
            screen.send(WsMessage::Text(r#"{"kind":"pointer","action":"move","x":0.5,"y":0.5}"#.into())).await.ok();
            let _ = screen.close(None).await;
            tokio::time::sleep(Duration::from_millis(100)).await;
            while events_rx.try_recv().is_ok() {}

            // Media socket: ready, browser upload, busy 409, sound blocks.
            let mut media = connect_wss(port, "/api/v1/media", &cookie, &origin, &certificate).await.unwrap();
            let ready = tokio::time::timeout(Duration::from_secs(2), media.next()).await.unwrap().unwrap().unwrap();
            let WsMessage::Text(ready) = ready else { panic!("expected ready text"); };
            let ready: Value = serde_json::from_str(&ready).unwrap();
            assert_eq!(ready["state"], "ready");
            assert_eq!(ready["sampleRate"], 48000);
            assert_eq!(ready["channels"], 1);
            media.send(WsMessage::Text(r#"{"type":"media","action":"start","camera":true,"microphone":true,"width":1920,"height":1080}"#.into())).await.unwrap();
            let (kind, text) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
            assert_eq!(kind, "media");
            assert_eq!(serde_json::from_str::<Value>(&text).unwrap()["camera"], true);
            // A second source is busy with 409.
            let conflict = client.post(format!("{base}/api/v1/media/source"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"camera": true, "microphone": false})).send().await.unwrap();
            assert_eq!(conflict.status(), StatusCode::CONFLICT);
            assert_eq!(conflict.json::<Value>().await.unwrap()["error"]["code"], "media_busy");
            // Browser microphone PCM reaches the app handler.
            let mut audio_packet = media_binary(MEDIA_AUDIO, 42, 0, &vec![0u8; 1920]);
            media.send(WsMessage::Binary(audio_packet.clone().into())).await.unwrap();
            let (timestamp, pcm) = tokio::time::timeout(Duration::from_secs(2), pcm_rx.recv()).await.unwrap().unwrap();
            assert_eq!(timestamp, 42);
            assert_eq!(pcm.len(), 1920);
            // Browser camera: avcC config then AVCC keyframe arrives as Annex-B.
            let description = avcc_description(&[0x67, 0x42, 0, 0x1f, 1], &[0x68, 1, 2]);
            media.send(WsMessage::Binary(media_binary(MEDIA_CONFIG, 0, 0, &description).into())).await.unwrap();
            let frame_payload = [0u8, 0, 0, 3, 0x65, 9, 8];
            media.send(WsMessage::Binary(media_binary(MEDIA_FRAME, 77, 1, &frame_payload).into())).await.unwrap();
            let (timestamp, keyframe, width, height, annex) = tokio::time::timeout(Duration::from_secs(2), camera_rx.recv()).await.unwrap().unwrap();
            assert_eq!((timestamp, keyframe, width, height), (77, true, 1920, 1080));
            assert!(annex.windows(5).any(|window| window == [0, 0, 0, 1, 0x67]));
            assert!(annex.windows(5).any(|window| window == [0, 0, 0, 1, 0x65]));
            // Computer sound goes to the listening browser, stereo Int16 after the header.
            media.send(WsMessage::Text(r#"{"type":"media","action":"sound","start":true}"#.into())).await.unwrap();
            let (kind, action) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
            assert_eq!((kind.as_str(), action.as_str()), ("sound", "start"));
            let sound = vec![7u8; 1920];
            server.sound_audio(99, &sound).unwrap();
            let mut got_sound = false;
            for _ in 0..4 {
                let Ok(Some(Ok(message))) = tokio::time::timeout(Duration::from_secs(2), media.next()).await else { break; };
                if let WsMessage::Binary(bytes) = message {
                    let (kind, timestamp, _, payload) = parse_media_binary(&bytes).unwrap();
                    if kind == MEDIA_AUDIO { assert_eq!((timestamp, payload.len()), (99, 1920)); got_sound = true; break; }
                }
            }
            assert!(got_sound, "sound block reaches the browser");
            // Muting the computer at its source reaches the app and can be undone.
            media.send(WsMessage::Text(r#"{"type":"media","action":"sound","start":true,"mute":true}"#.into())).await.unwrap();
            let (kind, action) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
            assert_eq!((kind.as_str(), action.as_str()), ("sound", "mute"));
            media.send(WsMessage::Text(r#"{"type":"media","action":"sound","start":true,"mute":false}"#.into())).await.unwrap();
            let (kind, action) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
            assert_eq!((kind.as_str(), action.as_str()), ("sound", "unmute"));
            media.send(WsMessage::Text(r#"{"type":"media","action":"sound","start":false}"#.into())).await.unwrap();
            let (kind, action) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
            assert_eq!((kind.as_str(), action.as_str()), ("sound", "stop"));
            media.send(WsMessage::Text(r#"{"type":"media","action":"stop"}"#.into())).await.unwrap();
            let (_kind, _) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
            // A busy app handler rejects with 409.
            busy.store(true, Ordering::Relaxed);
            let busy_response = client.post(format!("{base}/api/v1/media/source"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"camera": true, "microphone": false})).send().await.unwrap();
            assert_eq!(busy_response.status(), StatusCode::CONFLICT);
            busy.store(false, Ordering::Relaxed);
            // Closing the media socket releases a source the browser started.
            media.send(WsMessage::Text(r#"{"type":"media","action":"start","camera":false,"microphone":true}"#.into())).await.unwrap();
            loop {
                let (kind, text) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await.unwrap().unwrap();
                if kind == "media" && text.contains("\"microphone\":true") { break; }
            }
            media.close(None).await.ok();
            let mut stopped = false;
            for _ in 0..4 {
                if let Ok(Some((kind, text))) = tokio::time::timeout(Duration::from_secs(2), events_rx.recv()).await {
                    if kind == "media" && text.contains("\"camera\":false") { stopped = true; break; }
                }
            }
            assert!(stopped, "closing the socket stops the browser source");
            let _ = audio_packet.drain(..);
        });
        drop(runtime);
        server_stop(server);
        std::fs::remove_dir_all(&dir).unwrap();
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        nexus_core::discard_device_key(&format!("web-ca-{device_id}"));
    }

    #[test]
    fn browser_device_receives_deliveries_and_is_a_target() {
        let dir = std::env::temp_dir().join(format!("nexus-web-deliver-{}", Uuid::new_v4()));
        let device_id = Uuid::new_v4();
        let mut config = WebConfig::new(dir.clone(), device_id, "Test Mac".into(), "macos".into());
        config.bind = IpAddr::V4(Ipv4Addr::LOCALHOST);
        config.https_port = 0;
        config.bootstrap_port = 0;
        config.advertise = false;
        let server = WebServer::start(config).unwrap();
        let status = server.status();
        let port = status.https_port;
        let base = format!("https://127.0.0.1:{port}");
        let certificate = server.certificate_der();
        let runtime = Runtime::new().unwrap();
        runtime.block_on(async {
            let client = reqwest::Client::builder().add_root_certificate(reqwest::Certificate::from_der(&certificate).unwrap()).cookie_store(true).build().unwrap();
            let paired = client.post(format!("{base}/api/v1/pair"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"code": status.pairing_code, "name": "iPad"})).send().await.unwrap();
            let cookie = paired.headers().get_all(header::SET_COOKIE).iter().filter_map(|value| value.to_str().ok()).filter_map(|value| value.split(';').next()).collect::<Vec<_>>().join("; ");
            let paired = paired.json::<Value>().await.unwrap();
            let id: Uuid = paired["browser"]["deviceId"].as_str().unwrap().parse().unwrap();
            server.set_permission(id, "clipboard", true).unwrap();
            server.set_permission(id, "files", true).unwrap();
            server.set_permission(id, "handoff", true).unwrap();
            let devices = client.get(format!("{base}/api/v1/clipboard/devices"))
                .header(header::ORIGIN, base.as_str()).send().await.unwrap().json::<Value>().await.unwrap();
            assert!(devices["devices"].as_array().unwrap().iter().any(|item| item["deviceId"] == id.to_string() && item["browser"] == true));
            let mut events = connect_wss(port, "/api/v1/events", &cookie, &base, &certificate).await.unwrap();
            // The initial state arrives first, then deliveries targeted at this browser.
            let _ = tokio::time::timeout(Duration::from_secs(2), events.next()).await.unwrap().unwrap().unwrap();
            assert!(server.status().browsers.iter().any(|browser| browser.device_id == id && browser.connected), "an open events socket marks the browser connected");
            server.deliver_clipboard(id, device_id, "hello browser").unwrap();
            let mut received = Value::Null;
            for _ in 0..8 {
                let message = tokio::time::timeout(Duration::from_secs(2), events.next()).await.expect("clipboard timeout").expect("socket closed").expect("socket error");
                if let WsMessage::Text(text) = message {
                    let value: Value = serde_json::from_str(&text).unwrap();
                    if value["kind"] == "clipboard" { received = value; break; }
                }
            }
            assert_eq!(received["kind"], "clipboard", "clipboard delivery");
            assert_eq!(received["text"], "hello browser");
            assert_eq!(received["deviceId"], device_id.to_string());
            let source = dir.join("source.txt");
            std::fs::write(&source, b"file for browser").unwrap();
            let (file_id, sha, bytes) = server.deliver_file(id, device_id, &source).unwrap();
            assert_eq!(bytes, 16);
            assert_eq!(sha.len(), 64);
            let mut received = Value::Null;
            for _ in 0..8 {
                let message = tokio::time::timeout(Duration::from_secs(2), events.next()).await.expect("file timeout").expect("socket closed").expect("socket error");
                if let WsMessage::Text(text) = message {
                    let value: Value = serde_json::from_str(&text).unwrap();
                    if value["kind"] == "file" { received = value; break; }
                }
            }
            assert_eq!(received["kind"], "file", "file delivery");
            assert_eq!(received["id"], file_id.to_string());
            assert_eq!(received["name"], "source.txt");
            let download = client.get(format!("{base}/api/v1/files/inbox/{file_id}"))
                .header(header::ORIGIN, base.as_str()).send().await.unwrap();
            assert_eq!(download.status(), StatusCode::OK);
            assert_eq!(download.bytes().await.unwrap().as_ref(), b"file for browser");
            server.set_permission(id, "notifications", true).unwrap();
            assert!(server.deliver_feature(id, device_id, "notifications", r#"{"kind":"post","id":"from-computer"}"#).is_err());
            server.publish_phone_notification(device_id, r#"{"feature":"notifications","kind":"post","id":"ancs-1","app":"Messages","title":"Hello","body":"From iPhone","time":1,"reply":false}"#).unwrap();
            let mut notification = Value::Null;
            for _ in 0..8 {
                let message = tokio::time::timeout(Duration::from_secs(2), events.next()).await.expect("notification timeout").expect("socket closed").expect("socket error");
                if let WsMessage::Text(text) = message {
                    let value: Value = serde_json::from_str(&text).unwrap();
                    if value["kind"] == "notification" { notification = value; break; }
                }
            }
            assert_eq!(notification["deviceId"], device_id.to_string());
            assert!(notification["json"].as_str().unwrap().contains("ancs-1"));
            server.deliver_handoff(id, device_id, r#"{"feature":"handoff","kind":"open","url":"https://example.com"}"#).unwrap();
            let mut received = Value::Null;
            for _ in 0..8 {
                let message = tokio::time::timeout(Duration::from_secs(2), events.next()).await.expect("handoff timeout").expect("socket closed").expect("socket error");
                if let WsMessage::Text(text) = message {
                    let value: Value = serde_json::from_str(&text).unwrap();
                    if value["kind"] == "handoff" { received = value; break; }
                }
            }
            assert_eq!(received["kind"], "handoff", "handoff delivery");
            assert_eq!(received["url"], "https://example.com");
        });
        drop(runtime);
        server_stop(server);
        std::fs::remove_dir_all(&dir).unwrap();
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        nexus_core::discard_device_key(&format!("web-ca-{device_id}"));
    }

    fn server_stop(mut server: WebServer) {
        server.stop();
    }

    #[test]
    fn real_https_pairing_reconnect_disconnect_and_revoke() {
        let dir = std::env::temp_dir().join(format!("nexus-web-server-{}", Uuid::new_v4()));
        let device_id = Uuid::new_v4();
        let mut config = WebConfig::new(dir.clone(), device_id, "Test Mac".into(), "macos".into());
        config.bind = IpAddr::V4(Ipv4Addr::LOCALHOST);
        config.https_port = 0;
        config.bootstrap_port = 0;
        config.advertise = false;
        let written = Arc::new(Mutex::new(Vec::<String>::new()));
        let sink = Arc::clone(&written);
        config.host_clipboard = Some(Arc::new(move |text: &str| sink.lock().unwrap().push(text.to_string())));
        let images = Arc::new(Mutex::new(Vec::<Vec<u8>>::new()));
        let image_sink = Arc::clone(&images);
        config.host_image = Some(Arc::new(move |bytes: &[u8]| image_sink.lock().unwrap().push(bytes.to_vec())));
        let commands = Arc::new(Mutex::new(Vec::<(String, String)>::new()));
        let command_sink = Arc::clone(&commands);
        config.host_feature = Some(Arc::new(move |feature: &str, json: &str| command_sink.lock().unwrap().push((feature.to_string(), json.to_string()))));
        config.save_dir = Some(dir.join("saved"));
        std::fs::create_dir_all(dir.join("saved")).unwrap();
        let mut server = WebServer::start(config).unwrap();
        let status = server.status();
        let port = status.url.rsplit(':').next().and_then(|part| part.trim_end_matches('/').parse::<u16>().ok()).unwrap();
        let base = format!("https://127.0.0.1:{port}");
        let bootstrap = format!("http://127.0.0.1:{}", status.bootstrap_url.rsplit(':').next().and_then(|part| part.trim_end_matches('/').parse::<u16>().ok()).unwrap());
        let certificate = reqwest::Certificate::from_der(&server.certificate_der()).unwrap();
        let runtime = Runtime::new().unwrap();
        runtime.block_on(async {
            let client = reqwest::Client::builder().add_root_certificate(certificate).cookie_store(true).build().unwrap();
            let page = client.get(format!("{base}/")).send().await.unwrap();
            assert_eq!(page.status(), StatusCode::OK);
            assert!(page.headers().contains_key(header::CONTENT_SECURITY_POLICY));
            let precache = client.get(format!("{base}/precache.json")).send().await.unwrap();
            assert_eq!(precache.status(), StatusCode::OK);
            let precache = precache.json::<Vec<String>>().await.unwrap();
            assert!(precache.iter().any(|path| path == "/"));
            assert!(precache.iter().any(|path| path.starts_with("assets/")));
            let worker = client.get(format!("{base}/sw.js")).send().await.unwrap();
            assert_eq!(worker.status(), StatusCode::OK);
            let denied = client.get(format!("{base}/api/v1/session")).send().await.unwrap();
            assert_eq!(denied.status(), StatusCode::UNAUTHORIZED);
            let bad_host = client.get(format!("{base}/api/v1/info")).header(header::HOST, "attacker.invalid").send().await.unwrap();
            assert_eq!(bad_host.status(), StatusCode::MISDIRECTED_REQUEST);
            let info = client.get(format!("{base}/api/v1/info")).send().await.unwrap();
            assert_eq!(info.status(), StatusCode::OK);
            let info = info.json::<Value>().await.unwrap();
            assert!(info["urls"].as_array().unwrap().iter().any(|url| url.as_str().unwrap().starts_with("https://")));
            assert!(info["bootstrapUrls"].as_array().unwrap().iter().any(|url| url.as_str().unwrap().starts_with("http://")));
            assert!(!info.to_string().contains(&status.pairing_code));
            let bad_origin = client.post(format!("{base}/api/v1/pair"))
                .header(header::ORIGIN, "https://attacker.invalid")
                .json(&json!({"code": status.pairing_code, "name": "iPad"})).send().await.unwrap();
            assert_eq!(bad_origin.status(), StatusCode::FORBIDDEN);
            let paired = client.post(format!("{base}/api/v1/pair"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"code": status.pairing_code, "name": "Test iPad"})).send().await.unwrap();
            assert_eq!(paired.status(), StatusCode::OK, "{}", paired.text().await.unwrap_or_default());
            let paired = paired.json::<Value>().await.unwrap();
            let credential = paired["credential"].as_str().unwrap().to_string();
            assert!(!base.contains(&credential));
            assert_eq!(paired["state"]["host"]["name"], "Test Mac");
            assert!(paired["state"]["browser"]["connected"].as_bool().is_some());
            let session = client.get(format!("{base}/api/v1/session")).send().await.unwrap();
            assert_eq!(session.status(), StatusCode::OK);
            let session = session.json::<Value>().await.unwrap();
            assert_eq!(session["browser"]["name"], "Test iPad");
            assert_eq!(session["permissions"]["remoteInput"], false);
            let browsers = client.get(format!("{base}/api/v1/browsers")).send().await.unwrap();
            assert_eq!(browsers.status(), StatusCode::OK);
            let browsers = browsers.json::<Value>().await.unwrap();
            assert_eq!(browsers["browsers"].as_array().unwrap().len(), 1);
            assert_eq!(browsers["browsers"][0]["name"], "Test iPad");
            assert_eq!(browsers["browsers"][0]["platform"], "web");
            assert_eq!(browsers["browsers"][0]["current"], true);
            assert!(browsers["browsers"][0]["connected"].as_bool().is_some());
            let repeated = client.post(format!("{base}/api/v1/pair"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"code": status.pairing_code, "name": "Another browser"})).send().await.unwrap();
            assert_eq!(repeated.status(), StatusCode::UNAUTHORIZED);
            let id: Uuid = paired["browser"]["deviceId"].as_str().unwrap().parse().unwrap();
            server.set_permission(id, "remote-input", true).unwrap();
            assert!(server.status().browsers[0].permissions.remote_input);
            server.set_permission(id, "clipboard", true).unwrap();
            let devices = client.get(format!("{base}/api/v1/clipboard/devices")).send().await.unwrap();
            assert_eq!(devices.status(), StatusCode::OK);
            let devices = devices.json::<Value>().await.unwrap();
            assert_eq!(devices["devices"][0]["deviceId"], device_id.to_string());
            assert_eq!(devices["devices"][0]["host"], true);
            let to_host = client.post(format!("{base}/api/v1/clipboard"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"deviceId": device_id, "text": "hello from the browser"})).send().await.unwrap();
            assert_eq!(to_host.status(), StatusCode::NO_CONTENT);
            assert_eq!(written.lock().unwrap().as_slice(), ["hello from the browser"]);
            let unreachable = client.post(format!("{base}/api/v1/clipboard"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"deviceId": Uuid::new_v4(), "text": "x"})).send().await.unwrap();
            assert_eq!(unreachable.status(), StatusCode::SERVICE_UNAVAILABLE);
            let image_sent = client.post(format!("{base}/api/v1/clipboard/image?device={device_id}"))
                .header(header::ORIGIN, base.as_str())
                .header(header::CONTENT_TYPE, "image/png")
                .body(b"\x89PNG\r\n\x1a\n test".to_vec()).send().await.unwrap();
            assert_eq!(image_sent.status(), StatusCode::NO_CONTENT);
            assert_eq!(images.lock().unwrap().as_slice(), [b"\x89PNG\r\n\x1a\n test".to_vec()]);
            let not_png = client.post(format!("{base}/api/v1/clipboard/image?device={device_id}"))
                .header(header::ORIGIN, base.as_str())
                .header(header::CONTENT_TYPE, "image/png")
                .body(b"not a png".to_vec()).send().await.unwrap();
            assert_eq!(not_png.status(), StatusCode::BAD_REQUEST);
            // An image from a device is kept by a hard link, so it survives the app removing the original.
            let image_path = dir.join("photo.png");
            std::fs::write(&image_path, b"png-bytes").unwrap();
            let web_sink = server.event_sink();
            web_sink.keep_image(Uuid::new_v4(), &image_path.to_string_lossy());
            std::fs::remove_file(&image_path).unwrap();
            let image_id = {
                let kept = server.state.received_images.lock().unwrap();
                assert_eq!(kept.len(), 1);
                let (id, path) = kept.iter().next().unwrap();
                assert!(path.exists());
                *id
            };
            let fetched = client.get(format!("{base}/api/v1/clipboard/images/{image_id}")).send().await.unwrap();
            assert_eq!(fetched.status(), StatusCode::OK);
            assert_eq!(fetched.bytes().await.unwrap().as_ref(), b"png-bytes");
            let no_image = client.get(format!("{base}/api/v1/clipboard/images/{}", Uuid::new_v4())).send().await.unwrap();
            assert_eq!(no_image.status(), StatusCode::NOT_FOUND);
            server.set_permission(id, "device-control", true).unwrap();
            let command = client.post(format!("{base}/api/v1/device/command"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"action": "lock"})).send().await.unwrap();
            assert_eq!(command.status(), StatusCode::NO_CONTENT);
            let volume = client.post(format!("{base}/api/v1/device/command"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"action": "set-volume", "value": 0.5})).send().await.unwrap();
            assert_eq!(volume.status(), StatusCode::NO_CONTENT);
            let unknown_action = client.post(format!("{base}/api/v1/device/command"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"action": "format-disk"})).send().await.unwrap();
            assert_eq!(unknown_action.status(), StatusCode::BAD_REQUEST);
            let bad_volume = client.post(format!("{base}/api/v1/device/command"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"action": "set-volume", "value": 2.0})).send().await.unwrap();
            assert_eq!(bad_volume.status(), StatusCode::BAD_REQUEST);
            {
                let sent_commands = commands.lock().unwrap();
                assert_eq!(sent_commands.len(), 2);
                assert_eq!(sent_commands[0].0, "device-control");
                let lock: Value = serde_json::from_str(&sent_commands[0].1).unwrap();
                assert_eq!(lock["action"], "lock");
                assert_eq!(lock["kind"], "command");
                let volume: Value = serde_json::from_str(&sent_commands[1].1).unwrap();
                assert_eq!(volume["value"], 0.5);
            }
            // The Control page reads and refreshes the computer's real volume state.
            let initial_state = client.get(format!("{base}/api/v1/device/state")).send().await.unwrap();
            assert_eq!(initial_state.status(), StatusCode::OK);
            assert_eq!(initial_state.json::<Value>().await.unwrap()["volume"], Value::Null);
            let request_state = client.post(format!("{base}/api/v1/device/state"))
                .header(header::ORIGIN, base.as_str()).send().await.unwrap();
            assert_eq!(request_state.status(), StatusCode::NO_CONTENT);
            assert_eq!(commands.lock().unwrap().len(), 3);
            assert_eq!(serde_json::from_str::<Value>(&commands.lock().unwrap()[2].1).unwrap()["kind"], "state-request");
            server.publish_device_state(r#"{"feature":"device-control","kind":"state","volume":0.35,"muted":true,"actions":["lock","mute"]}"#).unwrap();
            let refreshed = client.get(format!("{base}/api/v1/device/state")).send().await.unwrap().json::<Value>().await.unwrap();
            assert_eq!(refreshed["volume"], 0.35);
            assert_eq!(refreshed["muted"], true);
            assert_eq!(refreshed["actions"][0], "lock");
            server.set_permission(id, "files", true).unwrap();
            // A file goes up in slices; asking again continues at the saved offset.
            let created = client.post(format!("{base}/api/v1/uploads"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"name": "note.txt", "size": 10, "device": device_id})).send().await.unwrap();
            assert_eq!(created.status(), StatusCode::OK);
            let created = created.json::<Value>().await.unwrap();
            let upload_id = created["uploadId"].as_str().unwrap().to_string();
            assert_eq!(created["offset"], 0);
            let first = client.put(format!("{base}/api/v1/uploads/{upload_id}"))
                .header(header::ORIGIN, base.as_str())
                .header("x-offset", 0)
                .body("hello").send().await.unwrap();
            assert_eq!(first.status(), StatusCode::OK);
            let stale = client.put(format!("{base}/api/v1/uploads/{upload_id}"))
                .header(header::ORIGIN, base.as_str())
                .header("x-offset", 0)
                .body("x").send().await.unwrap();
            assert_eq!(stale.status(), StatusCode::CONFLICT);
            let resumed = client.post(format!("{base}/api/v1/uploads"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"name": "note.txt", "size": 10, "device": device_id})).send().await.unwrap();
            let resumed = resumed.json::<Value>().await.unwrap();
            assert_eq!(resumed["uploadId"], upload_id.as_str());
            assert_eq!(resumed["offset"], 5);
            let second = client.put(format!("{base}/api/v1/uploads/{upload_id}"))
                .header(header::ORIGIN, base.as_str())
                .header("x-offset", 5)
                .body(" file").send().await.unwrap();
            assert_eq!(second.status(), StatusCode::OK);
            let finished = client.post(format!("{base}/api/v1/uploads/{upload_id}/finish"))
                .header(header::ORIGIN, base.as_str()).send().await.unwrap();
            assert_eq!(finished.status(), StatusCode::OK);
            let finished = finished.json::<Value>().await.unwrap();
            assert_eq!(finished["saved"], true);
            assert_eq!(finished["bytes"], 10);
            assert_eq!(finished["sha256"], hex::encode(Sha256::digest(b"hello file")));
            assert_eq!(std::fs::read_to_string(dir.join("saved/note.txt")).unwrap(), "hello file");
            // A second file with the same name gets its own name.
            let created = client.post(format!("{base}/api/v1/uploads"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"name": "note.txt", "size": 11, "device": device_id})).send().await.unwrap();
            let upload_id = created.json::<Value>().await.unwrap()["uploadId"].as_str().unwrap().to_string();
            let second_copy = client.put(format!("{base}/api/v1/uploads/{upload_id}"))
                .header(header::ORIGIN, base.as_str())
                .header("x-offset", 0)
                .body("second copy").send().await.unwrap();
            assert_eq!(second_copy.status(), StatusCode::OK);
            let finished = client.post(format!("{base}/api/v1/uploads/{upload_id}/finish"))
                .header(header::ORIGIN, base.as_str()).send().await.unwrap();
            assert_eq!(finished.status(), StatusCode::OK);
            assert_eq!(std::fs::read_to_string(dir.join("saved/note (1).txt")).unwrap(), "second copy");
            let nameless = client.post(format!("{base}/api/v1/uploads"))
                .header(header::ORIGIN, base.as_str())
                .json(&json!({"name": " ", "size": 1, "device": device_id})).send().await.unwrap();
            assert_eq!(nameless.status(), StatusCode::BAD_REQUEST);
            // A file the core saved can be downloaded; a path outside the save folder cannot.
            let sink = server.event_sink();
            let download_id = Uuid::new_v4();
            sink.publish(&NexusEvent::TransferCompleted {
                transfer_id: download_id,
                sha256: "ab".into(),
                paths: vec![dir.join("saved/note.txt").to_string_lossy().to_string()],
            });
            let download = client.get(format!("{base}/api/v1/files/received/{download_id}")).send().await.unwrap();
            assert_eq!(download.status(), StatusCode::OK);
            assert_eq!(download.text().await.unwrap(), "hello file");
            let outside_path = dir.join("outside.txt");
            std::fs::write(&outside_path, b"outside").unwrap();
            let outside_id = Uuid::new_v4();
            sink.publish(&NexusEvent::TransferCompleted { transfer_id: outside_id, sha256: "ab".into(), paths: vec![outside_path.to_string_lossy().to_string()] });
            let outside = client.get(format!("{base}/api/v1/files/received/{outside_id}")).send().await.unwrap();
            assert_eq!(outside.status(), StatusCode::FORBIDDEN);
            let unknown = client.get(format!("{base}/api/v1/files/received/{}", Uuid::new_v4())).send().await.unwrap();
            assert_eq!(unknown.status(), StatusCode::NOT_FOUND);
            server.disconnect(id).unwrap();
            let closed = client.get(format!("{base}/api/v1/session")).send().await.unwrap();
            assert_eq!(closed.status(), StatusCode::UNAUTHORIZED);
            let reopened = client.post(format!("{base}/api/v1/sessions"))
                .header(header::ORIGIN, base.as_str())
                .header(header::AUTHORIZATION, format!("Bearer {credential}"))
                .send().await.unwrap();
            assert_eq!(reopened.status(), StatusCode::OK);
            server.revoke(id).unwrap();
            let revoked = client.post(format!("{base}/api/v1/sessions"))
                .header(header::ORIGIN, base.as_str())
                .header(header::AUTHORIZATION, format!("Bearer {credential}"))
                .send().await.unwrap();
            assert_eq!(revoked.status(), StatusCode::UNAUTHORIZED);
            let bootstrap_page = reqwest::Client::new().get(format!("{bootstrap}/")).send().await.unwrap();
            assert_eq!(bootstrap_page.status(), StatusCode::OK);
            let text = bootstrap_page.text().await.unwrap();
            assert!(!text.contains(&status.pairing_code));
            assert!(!text.contains(&credential));
            assert!(text.contains("src=\"/favicon.svg\""));
            assert!(text.contains("rel=\"icon\""));
            let bootstrap_icon = reqwest::Client::new().get(format!("{bootstrap}/favicon.svg")).send().await.unwrap();
            assert_eq!(bootstrap_icon.status(), StatusCode::OK);
            assert!(bootstrap_icon.text().await.unwrap().contains("<svg"));
            let bootstrap_api = reqwest::Client::new().get(format!("{bootstrap}/api/v1/session")).send().await.unwrap();
            assert_eq!(bootstrap_api.status(), StatusCode::NOT_FOUND);
        });
        drop(runtime);
        server.stop();
        std::fs::remove_dir_all(&dir).unwrap();
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        nexus_core::discard_device_key(&format!("web-ca-{device_id}"));
    }
}
