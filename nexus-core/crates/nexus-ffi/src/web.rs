//! Nexus Web through the C ABI: the desktop app switches the local server on and off, reads its
//! status as JSON, and manages the browsers that were paired with this computer.
//!
//! The server runs only on macOS, Windows, and Linux. iPhone and Android build this crate without
//! `nexus-web`, so every export here has the desktop `cfg` and the header marks them accordingly.

use std::os::raw::c_char;
use std::sync::{Arc, PoisonError};

use nexus_core::{MediaNotice, NexusError, NexusEvent};
use nexus_web::{WebConfig, WebPreferences, WebServer, WebStatus};
use serde_json::{json, Value};

use crate::{c_str, cstring, fail, guard, ok, uuid_from, NexusCore, NexusResult, NexusUuid, PolicyCallback};

impl NexusCore {
    fn web_preferences(&self) -> WebPreferences {
        WebPreferences::load(self.node.data_dir())
    }

    fn web_status_json(&self) -> String {
        let preferred = self.web_preferences().enabled;
        let status = self
            .web
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .map(WebServer::status)
            .unwrap_or_else(WebStatus::disabled);
        let mut value = serde_json::to_value(status).unwrap_or_else(|_| json!({}));
        if let Value::Object(fields) = &mut value {
            fields.insert("preferred".into(), Value::Bool(preferred));
        }
        value.to_string()
    }

    fn web_start(&self, https_port: u16, bootstrap_port: u16, advertise: bool) -> Result<(), NexusError> {
        let mut slot = self.web.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        if slot.is_some() {
            return Ok(());
        }
        let identity = self.node.identity();
        let saved = self.web_preferences();
        let mut config = WebConfig::new(
            self.node.data_dir().to_path_buf(),
            identity.device_id,
            identity.device_name,
            identity.platform,
        );
        config.capabilities = identity.capabilities;
        config.node = Some(Arc::clone(&self.node));
        config.save_dir = Some(self.node.save_dir());
        // The host is a clipboard target too: its text goes into this computer's clipboard through the app,
        // which also shares it with the devices when clipboard sync is on.
        let bridge = Arc::clone(&self.bridge);
        let host_id = identity.device_id;
        config.host_clipboard = Some(Arc::new(move |text: &str| {
            bridge.publish_event(NexusEvent::ClipboardReceived { device_id: host_id, text: text.to_string() });
        }));
        // An image goes to the app the way a device's image does: a file in clipboard-in and an event.
        let bridge = Arc::clone(&self.bridge);
        let clipboard_dir = self.node.data_dir().join("clipboard-in");
        config.host_image = Some(Arc::new(move |bytes: &[u8]| {
            let _ = std::fs::create_dir_all(&clipboard_dir);
            let path = clipboard_dir.join(format!("web-{}.png", uuid::Uuid::new_v4()));
            if std::fs::write(&path, bytes).is_ok() {
                bridge.publish_event(NexusEvent::ClipboardImageReceived { device_id: host_id, path: path.to_string_lossy().into_owned() });
            }
        }));
        // Device control takes the same path as a trusted phone's command, so the app's own checks stay in force.
        let bridge = Arc::clone(&self.bridge);
        config.host_feature = Some(Arc::new(move |feature: &str, json: &str| {
            bridge.publish_event(NexusEvent::FeatureReceived { device_id: host_id, feature: feature.to_string(), json: json.to_string() });
        }));
        // Browser screen, input, and media activity reaches the app as dedicated events.
        let bridge = Arc::clone(&self.bridge);
        config.host_screen = Some(Arc::new(move |json: &str| {
            bridge.publish_event(NexusEvent::WebScreen { json: json.to_string() });
        }));
        let bridge = Arc::clone(&self.bridge);
        config.host_input = Some(Arc::new(move |json: &str| {
            bridge.publish_event(NexusEvent::WebInput { json: json.to_string() });
        }));
        let bridge = Arc::clone(&self.bridge);
        let node = Arc::clone(&self.node);
        config.host_media = Some(Arc::new(move |json: &str| {
            if let Ok(value) = serde_json::from_str::<Value>(json) {
                let starting = value.get("camera").and_then(Value::as_bool) == Some(true)
                    || value.get("microphone").and_then(Value::as_bool) == Some(true);
                if starting && node.media_busy() {
                    return Err("The camera or microphone is already in use by another device.".into());
                }
            }
            bridge.publish_event(NexusEvent::WebMedia { json: json.to_string() });
            Ok(())
        }));
        let bridge = Arc::clone(&self.bridge);
        config.host_sound = Some(Arc::new(move |action: &str| {
            bridge.publish_event(NexusEvent::WebSound { action: action.to_string() });
        }));
        // PCM and camera frames from the browser are the same notices a phone's media produces.
        let bridge = Arc::clone(&self.bridge);
        config.host_microphone = Some(Arc::new(move |timestamp_us: u64, data: &[u8]| {
            if data.is_empty() || data.len() > 64 * 1024 {
                return;
            }
            bridge.publish_media_app(MediaNotice::Audio { timestamp_us, bytes: data.to_vec() });
        }));
        let bridge = Arc::clone(&self.bridge);
        config.host_camera_frame = Some(Arc::new(move |timestamp_us: u64, keyframe: bool, _width: u16, _height: u16, data: &[u8]| {
            if data.is_empty() || data.len() > 2 * 1024 * 1024 {
                return;
            }
            bridge.publish_media_app(MediaNotice::Video { timestamp_us, keyframe, bytes: data.to_vec() });
        }));
        if https_port != 0 {
            config.https_port = https_port;
        } else if saved.https_port != 0 {
            config.https_port = saved.https_port;
        }
        if bootstrap_port != 0 {
            config.bootstrap_port = bootstrap_port;
        } else if saved.bootstrap_port != 0 {
            config.bootstrap_port = saved.bootstrap_port;
        }
        config.advertise = advertise;
        // The app owns per-device clipboard/notification permissions and the global clipboard switch.
        let policy_bridge = Arc::downgrade(&self.bridge);
        config.policy = Some(Arc::new(move |kind, device| {
            policy_bridge.upgrade().is_some_and(|bridge| bridge.web_allows(kind, device))
        }));
        let server = WebServer::start(config).map_err(web_error)?;
        let status = server.status();
        let preferences = WebPreferences {
            enabled: true,
            https_port: status.https_port,
            bootstrap_port: status.bootstrap_port,
        };
        if let Err(error) = preferences.save(self.node.data_dir()) {
            let mut server = server;
            server.stop();
            return Err(NexusError::Io(error.to_string()));
        }
        *self.bridge.web.lock().unwrap_or_else(PoisonError::into_inner) = Some(server.event_sink());
        *slot = Some(server);
        Ok(())
    }

    fn web_stop(&self) -> Result<(), NexusError> {
        let taken = self.web.lock().unwrap_or_else(std::sync::PoisonError::into_inner).take();
        self.bridge.web.lock().unwrap_or_else(PoisonError::into_inner).take();
        let mut preferences = self.web_preferences();
        preferences.enabled = false;
        if let Some(mut server) = taken {
            let status = server.status();
            preferences.https_port = status.https_port;
            preferences.bootstrap_port = status.bootstrap_port;
            server.stop();
        }
        preferences.save(self.node.data_dir()).map_err(|error| NexusError::Io(error.to_string()))
    }

    fn web_with_server<T>(&self, body: impl FnOnce(&WebServer) -> Result<T, NexusError>) -> Result<T, NexusError> {
        let guard = self.web.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        match guard.as_ref() {
            Some(server) => body(server),
            None => Err(NexusError::InvalidArgument("Nexus Web is off.".into())),
        }
    }
}

impl NexusCore {
    pub(crate) fn web_browsers(&self) -> Vec<nexus_web::BrowserInfo> {
        let guard = self.web.lock().unwrap_or_else(PoisonError::into_inner);
        guard.as_ref().map(WebServer::browsers).unwrap_or_default()
    }

    pub(crate) fn web_is_browser(&self, id: uuid::Uuid) -> bool {
        let guard = self.web.lock().unwrap_or_else(PoisonError::into_inner);
        guard.as_ref().is_some_and(|server| server.is_browser(id))
    }

    /// Connected paired browsers as virtual peers for the desktop device list. They are trusted devices
    /// served by Nexus Web: the app sends files, clipboard and handoff through the matching FFI calls,
    /// which route them to the browser instead of opening an NXS1 connection.
    pub(crate) fn web_peer_list(&self) -> (Vec<nexus_core::PeerInfo>, Vec<std::os::raw::c_int>) {
        let guard = self.web.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(server) = guard.as_ref() else {
            return (Vec::new(), Vec::new());
        };
        let port = server.status().https_port;
        let mut peers = Vec::new();
        let mut trusts = Vec::new();
        for browser in server.browsers() {
            if !browser.connected && browser.active_sessions == 0 {
                continue;
            }
            let permissions = &browser.permissions;
            let mut capabilities = Vec::new();
            if permissions.files {
                capabilities.push("file-transfer".to_string());
            }
            if permissions.clipboard {
                capabilities.push("clipboard".to_string());
            }
            if permissions.handoff {
                capabilities.push("handoff".to_string());
            }
            peers.push(nexus_core::PeerInfo {
                device_id: browser.device_id,
                name: browser.name,
                platform: "web".into(),
                fingerprint: format!("web:{}", browser.device_id),
                capabilities,
                common: Vec::new(),
                host: "127.0.0.1".into(),
                port,
                endpoints: Vec::new(),
                bluetooth: false,
                lan: true,
            });
            trusts.push(1);
        }
        (peers, trusts)
    }

    fn web_browser_call<T>(&self, target: uuid::Uuid, call: impl FnOnce(&WebServer) -> Result<T, nexus_web::WebError>) -> Option<Result<T, NexusError>> {
        let guard = self.web.lock().unwrap_or_else(PoisonError::into_inner);
        let server = guard.as_ref()?;
        if !server.is_browser(target) {
            return None;
        }
        Some(call(server).map_err(web_error))
    }

    pub(crate) fn web_deliver_clipboard(&self, target: uuid::Uuid, text: &str) -> Option<Result<(), NexusError>> {
        let from = self.node.identity().device_id;
        self.web_browser_call(target, |server| server.deliver_clipboard(target, from, text))
    }

    pub(crate) fn web_deliver_clipboard_image(&self, target: uuid::Uuid, bytes: &[u8]) -> Option<Result<(), NexusError>> {
        let from = self.node.identity().device_id;
        self.web_browser_call(target, |server| server.deliver_clipboard_image(target, from, bytes).map(|_| ()))
    }

    pub(crate) fn web_deliver_file(&self, target: uuid::Uuid, path: &std::path::Path) -> Option<Result<String, NexusError>> {
        let from = self.node.identity().device_id;
        let result = self.web_browser_call(target, |server| {
            if !path.is_file() {
                return Err(nexus_web::WebError::InvalidArgument("Only a file can be sent to a browser device.".into()));
            }
            let name = path.file_name().and_then(|name| name.to_str()).unwrap_or("file");
            let (id, sha, bytes) = server.deliver_file(target, from, path)?;
            let _ = id;
            Ok((sha, bytes, name.to_string()))
        });
        match result {
            None => None,
            Some(Err(error)) => Some(Err(error)),
            Some(Ok((sha, bytes, name))) => {
                let transfer_id = uuid::Uuid::new_v4();
                let host_id = self.node.identity().device_id;
                self.bridge.publish_app_event(NexusEvent::TransferProgress {
                    device_id: target,
                    transfer_id,
                    name: name.clone(),
                    bytes_done: bytes,
                    bytes_total: bytes,
                    speed_bps: 0,
                    eta_ms: 0,
                });
                self.bridge.publish_app_event(NexusEvent::TransferCompleted { transfer_id, sha256: sha.clone(), paths: Vec::new() });
                let _ = host_id;
                Some(Ok(sha))
            }
        }
    }

    pub(crate) fn web_deliver_drag(&self, target: uuid::Uuid, paths: &[std::path::PathBuf]) -> Option<Result<(), NexusError>> {
        let guard = self.web.lock().unwrap_or_else(PoisonError::into_inner);
        let server = guard.as_ref()?;
        if !server.is_browser(target) {
            return None;
        }
        let from = self.node.identity().device_id;
        for path in paths {
            if let Err(error) = server.deliver_file(target, from, path) {
                return Some(Err(web_error(error)));
            }
        }
        Some(Ok(()))
    }

    pub(crate) fn web_deliver_feature(&self, target: uuid::Uuid, json: &str) -> Option<Result<(), NexusError>> {
        let from = self.node.identity().device_id;
        let feature = serde_json::from_str::<Value>(json).ok()
            .and_then(|value| value.get("feature").and_then(Value::as_str).map(str::to_string))?;
        self.web_browser_call(target, |server| server.deliver_feature(target, from, &feature, json))
    }

    pub(crate) fn web_forget_browser(&self, target: uuid::Uuid) -> Option<Result<(), NexusError>> {
        self.web_browser_call(target, |server| server.revoke(target))
    }

    /// Passes the controlled computer's volume and mute state back to browsers. The native feature hub
    /// answers browser-originated `device-control` / `media-control` requests by sending a `state` message to
    /// this device's own id; with Nexus Web running that answer belongs to the browser, not to NXS1.
    pub(crate) fn web_publish_device_state(&self, json: &str) -> Option<Result<(), NexusError>> {
        let value: Value = serde_json::from_str(json).ok()?;
        let feature = value.get("feature").and_then(Value::as_str)?;
        let kind = value.get("kind").and_then(Value::as_str)?;
        if !matches!(feature, "device-control" | "media-control") || kind != "state" {
            return None;
        }
        let guard = self.web.lock().unwrap_or_else(PoisonError::into_inner);
        let server = guard.as_ref()?;
        Some(server.publish_device_state(json).map_err(web_error))
    }
}

fn web_error(error: nexus_web::WebError) -> NexusError {
    match error {
        nexus_web::WebError::InvalidArgument(message) | nexus_web::WebError::Rejected(message) => NexusError::InvalidArgument(message),
        nexus_web::WebError::Io(message) => NexusError::Io(message),
    }
}

fn permission_name(name: &str) -> Result<&str, NexusError> {
    if nexus_web::PERMISSION_NAMES.contains(&name) {
        Ok(name)
    } else {
        Err(NexusError::InvalidArgument(format!("unknown Nexus Web permission {name}")))
    }
}

/// Installs the app's clipboard and notification policy. `kind` 1 is clipboard (global switch and the
/// per-device Shared clipboard permission), 2 is notifications (per-device permission); `device` is the
/// other device's 16 UUID bytes, and the callback returns nonzero when allowed. A null callback allows all.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_set_policy(core: *mut NexusCore, callback: Option<unsafe extern "C" fn(*mut std::ffi::c_void, i32, *const NexusUuid) -> i32>, user_data: *mut std::ffi::c_void) {
    guard(|| {
        if core.is_null() {
            return;
        }
        let policy = callback.map(|function| PolicyCallback { function, context: user_data });
        let core = &*core;
        *core.bridge.web_policy.lock().unwrap_or_else(std::sync::PoisonError::into_inner) = policy;
    })
}

/// Starts the local Nexus Web server. `https_port` or `bootstrap_port` 0 keeps the saved or default port.
/// `advertise` publishes `_nexus-web._tcp` on the LAN. The server stays off until this call or
/// `nexus_web_autostart` runs; the choice is saved in the node's `web/` folder.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_start(core: *mut NexusCore, https_port: u16, bootstrap_port: u16, advertise: i32) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match (*core).web_start(https_port, bootstrap_port, advertise != 0) {
            Ok(()) => ok(),
            Err(error) => fail(error),
        }
    })
}

/// Sends one compressed H.264 Annex-B screen frame (at most 4 MB) to Nexus Web browser viewers.
/// `timestamp_us` is microseconds since the Unix epoch; `data` is only read during this call.
/// Returns NEXUS_INVALID_ARGUMENT when Nexus Web is off or the frame is too large or empty, and
/// NEXUS_IO when the frame could not be queued.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_screen_frame(
    core: *mut NexusCore,
    data: *const u8,
    len: usize,
    timestamp_us: u64,
    keyframe: i32,
    width: u16,
    height: u16,
    fps: u16,
) -> NexusResult {
    guard(|| {
        if core.is_null() || (len != 0 && data.is_null()) {
            return fail(NexusError::InvalidArgument("null screen frame".into()));
        }
        if len == 0 || len > 4 * 1024 * 1024 || width == 0 || height == 0 {
            return fail(NexusError::InvalidArgument("The screen frame is empty or larger than 4 MB.".into()));
        }
        let bytes = std::slice::from_raw_parts(data, len);
        let core = &*core;
        let guard = core.web.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(server) = guard.as_ref() else {
            return fail(NexusError::InvalidArgument("Nexus Web is off.".into()));
        };
        match server.screen_frame(bytes, timestamp_us, keyframe != 0, width, height, fps) {
            Ok(()) => ok(),
            Err(nexus_web::WebError::InvalidArgument(message)) => fail(NexusError::InvalidArgument(message)),
            Err(nexus_web::WebError::Io(message)) | Err(nexus_web::WebError::Rejected(message)) => fail(NexusError::Io(message)),
        }
    })
}

/// One PCM block of the browser microphone, Int16 mono 48 kHz (at most 64 KB).
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_microphone(core: *mut NexusCore, timestamp_us: u64, data: *const u8, len: usize) -> NexusResult {
    guard(|| {
        if core.is_null() || data.is_null() || len == 0 {
            return fail(NexusError::InvalidArgument("null microphone block".into()));
        }
        if len > 64 * 1024 || !len.is_multiple_of(2) {
            return fail(NexusError::InvalidArgument("The microphone block is empty or larger than 64 KB.".into()));
        }
        let core = &*core;
        if core.web.lock().unwrap_or_else(PoisonError::into_inner).is_none() {
            return fail(NexusError::InvalidArgument("Nexus Web is off.".into()));
        }
        let bytes = std::slice::from_raw_parts(data, len);
        core.bridge.publish_media_app(MediaNotice::Audio { timestamp_us, bytes: bytes.to_vec() });
        ok()
    })
}

/// One compressed H.264 Annex-B frame of the browser camera (at most 2 MB, 1080p).
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_camera_frame(
    core: *mut NexusCore,
    timestamp_us: u64,
    keyframe: i32,
    width: u16,
    height: u16,
    data: *const u8,
    len: usize,
) -> NexusResult {
    guard(|| {
        if core.is_null() || data.is_null() || len == 0 {
            return fail(NexusError::InvalidArgument("null camera frame".into()));
        }
        if len > 2 * 1024 * 1024 || width == 0 || height == 0 || width > 1920 || height > 1080 {
            return fail(NexusError::InvalidArgument("The camera frame is larger than 2 MB or above 1080p.".into()));
        }
        let core = &*core;
        if core.web.lock().unwrap_or_else(PoisonError::into_inner).is_none() {
            return fail(NexusError::InvalidArgument("Nexus Web is off.".into()));
        }
        let bytes = std::slice::from_raw_parts(data, len);
        core.bridge.publish_media_app(MediaNotice::Video { timestamp_us, keyframe: keyframe != 0, bytes: bytes.to_vec() });
        ok()
    })
}

/// One block of this computer's system sound, Int16 stereo 48 kHz, for browsers listening to it.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_sound_audio(core: *mut NexusCore, timestamp_us: u64, data: *const u8, len: usize) -> NexusResult {
    guard(|| {
        if core.is_null() || data.is_null() || len == 0 {
            return fail(NexusError::InvalidArgument("null sound block".into()));
        }
        if len > 1024 * 1024 || !len.is_multiple_of(2) {
            return fail(NexusError::InvalidArgument("The sound block is not Int16 PCM or is larger than 1 MB.".into()));
        }
        let bytes = std::slice::from_raw_parts(data, len);
        let core = &*core;
        let guard = core.web.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(server) = guard.as_ref() else {
            return fail(NexusError::InvalidArgument("Nexus Web is off.".into()));
        };
        match server.sound_audio(timestamp_us, bytes) {
            Ok(()) => ok(),
            Err(nexus_web::WebError::InvalidArgument(message)) => fail(NexusError::InvalidArgument(message)),
            Err(nexus_web::WebError::Io(message)) | Err(nexus_web::WebError::Rejected(message)) => fail(NexusError::Io(message)),
        }
    })
}

/// Stops the browser camera/microphone source and browser sound capture when the person presses Stop in
/// the native Nexus Web panel.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_stop_browser_media(core: *mut NexusCore) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        let core = &*core;
        let guard = core.web.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(server) = guard.as_ref() else {
            return fail(NexusError::InvalidArgument("Nexus Web is off.".into()));
        };
        server.stop_browser_media();
        ok()
    })
}

/// Tells connected browsers that the app could not start the screen or remote input. `code` is one of
/// permission, session, core, too_many, no_accessibility, no_screen_recording, media_busy, no_encoder, no_capture.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_report_error(core: *mut NexusCore, code: *const c_char, message: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        let code = c_str(code).unwrap_or("core");
        let message = c_str(message).unwrap_or("");
        let core = &*core;
        let guard = core.web.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(server) = guard.as_ref() else {
            return fail(NexusError::InvalidArgument("Nexus Web is off.".into()));
        };
        server.report_error(code, message);
        ok()
    })
}

/// Starts Nexus Web only when the person left it on. The desktop app calls this once after launch.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_autostart(core: *mut NexusCore) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        let preferences = (*core).web_preferences();
        if !preferences.enabled {
            return ok();
        }
        match (*core).web_start(preferences.https_port, preferences.bootstrap_port, true) {
            Ok(()) => ok(),
            Err(error) => fail(error),
        }
    })
}

/// Stops the server, closes its sessions, and remembers that Nexus Web is off.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_stop(core: *mut NexusCore) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match (*core).web_stop() {
            Ok(()) => ok(),
            Err(error) => fail(error),
        }
    })
}

/// The server state as UTF-8 JSON: `enabled`, `preferred`, `url`, `urls`, `bootstrapUrl`, `httpsPort`,
/// `bootstrapPort`, `pairingCode`, `pairingCodeExpiresUnix`, `qrSvg`, `qrMatrix`, `certificateFingerprint`,
/// `hostname`, and `browsers` with their permissions. Free it with `nexus_string_free`.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_status(core: *mut NexusCore) -> *mut c_char {
    guard(|| {
        if core.is_null() {
            return std::ptr::null_mut();
        }
        cstring(&(*core).web_status_json()).into_raw()
    })
}

/// Replaces the one-time pairing code and returns the new status JSON. Free it with `nexus_string_free`.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_rotate_code(core: *mut NexusCore) -> *mut c_char {
    guard(|| {
        if core.is_null() {
            return std::ptr::null_mut();
        }
        if (*core).web_with_server(|server| {
            server.rotate_pairing_code();
            Ok(())
        }).is_err() {
            return std::ptr::null_mut();
        }
        cstring(&(*core).web_status_json()).into_raw()
    })
}

/// Grants or removes one permission for a paired browser. `name` is one of
/// device-info, files, clipboard, handoff, screen, remote-input, media, notifications, device-control.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_set_permission(core: *mut NexusCore, device: *const NexusUuid, name: *const c_char, allowed: i32) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let name = match c_str(name).and_then(permission_name) {
            Ok(name) => name,
            Err(error) => return fail(error),
        };
        let id = uuid_from(&*device);
        match (*core).web_with_server(|server| server.set_permission(id, name, allowed != 0).map_err(web_error)) {
            Ok(()) => ok(),
            Err(error) => fail(error),
        }
    })
}

/// Closes every open session of a paired browser and keeps its trust, so the person can reconnect.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_disconnect(core: *mut NexusCore, device: *const NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let id = uuid_from(&*device);
        match (*core).web_with_server(|server| server.disconnect(id).map_err(web_error)) {
            Ok(()) => ok(),
            Err(error) => fail(error),
        }
    })
}

/// Removes a paired browser for good: its sessions end and its saved credential stops working.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_revoke(core: *mut NexusCore, device: *const NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let id = uuid_from(&*device);
        match (*core).web_with_server(|server| server.revoke(id).map_err(web_error)) {
            Ok(()) => ok(),
            Err(error) => fail(error),
        }
    })
}

/// Forwards one phone notification the desktop app received outside the core (iPhone ANCS on Windows
/// and Linux) to Nexus Web browsers that allow notifications. `json` is the notifications feature
/// envelope (post, dismiss, or error) for the phone `device`; a zero UUID when the iPhone is unknown.
/// Returns OK when Nexus Web is off or the phone's notifications are turned off for the browser.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_web_publish_phone_notification(core: *mut NexusCore, device: *const NexusUuid, json: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let json = match c_str(json) {
            Ok(json) if !json.is_empty() => json,
            Ok(_) => return fail(NexusError::InvalidArgument("empty phone notification".into())),
            Err(error) => return fail(error),
        };
        let core = &*core;
        let guard = core.web.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(server) = guard.as_ref() else {
            return ok();
        };
        match server.publish_phone_notification(uuid_from(&*device), json) {
            Ok(()) => ok(),
            Err(error) => fail(web_error(error)),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{event_kind, NEXUS_EVENT_WEB_INPUT, NEXUS_EVENT_WEB_MEDIA, NEXUS_EVENT_WEB_SCREEN, NEXUS_EVENT_WEB_SOUND};

    #[test]
    fn web_event_kinds_use_the_declared_numbers() {
        assert_eq!(NEXUS_EVENT_WEB_SCREEN, 22);
        assert_eq!(NEXUS_EVENT_WEB_INPUT, 23);
        assert_eq!(NEXUS_EVENT_WEB_MEDIA, 25);
        assert_eq!(NEXUS_EVENT_WEB_SOUND, 26);
        assert_eq!(event_kind(&NexusEvent::WebScreen { json: "{}".into() }), NEXUS_EVENT_WEB_SCREEN);
        assert_eq!(event_kind(&NexusEvent::WebInput { json: "{}".into() }), NEXUS_EVENT_WEB_INPUT);
        assert_eq!(event_kind(&NexusEvent::WebMedia { json: "{}".into() }), NEXUS_EVENT_WEB_MEDIA);
        assert_eq!(event_kind(&NexusEvent::WebSound { action: "start".into() }), NEXUS_EVENT_WEB_SOUND);
    }
}
