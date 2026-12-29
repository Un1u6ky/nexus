//! Stable C ABI. Rust types do not cross this boundary.
//! Callbacks run on a dedicated thread and must not keep the event pointers.
//!
//! # Safety
//!
//! What every export expects of its pointers:
//! - `core` comes from `nexus_core_create` and was not given to `nexus_core_destroy` yet;
//! - a `*const c_char` is a NUL-terminated UTF-8 string that stays valid for the call;
//! - a byte pointer with a length points to at least that many readable bytes; an `out_` pointer to writable
//!   memory of its type (`nexus_find_seal` and `nexus_agree*` write the length their documentation names);
//! - a string or list the core hands out is freed once, with `nexus_string_free`, `nexus_string_list_free`,
//!   or `nexus_peer_list_free`.
//!
//! NULL is allowed wherever the export says so, and otherwise gives `NEXUS_INVALID_ARGUMENT`. A panic inside the
//! core never crosses into the app: the export returns its failure value instead.
// Wire bodies and C calls carry many plain fields, and each platform branch under `cfg` ends in its own `return`.
#![allow(clippy::too_many_arguments)]

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};
use std::path::PathBuf;
use std::ptr;
use std::sync::mpsc::{self, Sender};
use std::sync::{Mutex, PoisonError};
use std::thread::JoinHandle;

use nexus_core::{MediaNotice, NexusError, NexusEvent, NexusNode, NodeConfig, SightSource};

mod direct;
mod pointer;
mod update;
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
mod web;
use std::sync::Arc;
use uuid::Uuid;

pub const NEXUS_OK: i32 = 0;
pub const NEXUS_NOT_IMPLEMENTED: i32 = 1;
pub const NEXUS_UNSUPPORTED: i32 = 2;
pub const NEXUS_PERMISSION_REQUIRED: i32 = 3;
pub const NEXUS_INVALID_ARGUMENT: i32 = 4;
pub const NEXUS_IO: i32 = 5;
pub const NEXUS_PROTOCOL: i32 = 6;

pub const NEXUS_EVENT_DEVICE_FOUND: i32 = 1;
pub const NEXUS_EVENT_TRANSFER_PROGRESS: i32 = 2;
pub const NEXUS_EVENT_TRANSFER_COMPLETED: i32 = 3;
pub const NEXUS_EVENT_TRANSFER_FAILED: i32 = 4;
pub const NEXUS_EVENT_PAIRING_REQUESTED: i32 = 5;
pub const NEXUS_EVENT_ERROR: i32 = 6;
pub const NEXUS_EVENT_OTHER: i32 = 7;
pub const NEXUS_EVENT_TRANSFER_REQUESTED: i32 = 8;
pub const NEXUS_EVENT_DEVICE_LOST: i32 = 9;
pub const NEXUS_EVENT_TRUST_CHANGED: i32 = 10;
pub const NEXUS_EVENT_PAIRING_COMPLETED: i32 = 11;
pub const NEXUS_EVENT_TRANSFER_CANCELLED: i32 = 12;
pub const NEXUS_EVENT_CLIPBOARD: i32 = 13;
pub const NEXUS_EVENT_CLIPBOARD_IMAGE: i32 = 14;
pub const NEXUS_EVENT_DEVICE_STATUS_REQUEST: i32 = 15;
pub const NEXUS_EVENT_DEVICE_STATUS: i32 = 16;
/// Files dragged over with Shared pointer are stored. transfer_id is the drag, message the paths, one per line.
pub const NEXUS_EVENT_DRAG_FILES: i32 = 17;
/// A Find device packet came over the LAN. message is the 155-byte packet in hex, for `nexus_find_open`.
pub const NEXUS_EVENT_FIND: i32 = 18;
/// A feature message from a trusted device. name is the feature, message the JSON (see protocol.md).
pub const NEXUS_EVENT_FEATURE: i32 = 19;
/// This device asked to pair. `message` is the code the other screen shows too.
pub const NEXUS_EVENT_PAIRING_CODE: i32 = 20;
/// A pairing ended without trust. Hide the code.
pub const NEXUS_EVENT_PAIRING_REJECTED: i32 = 21;
/// A browser asked for the screen (start, stop, keyframe, quality, stats). `message` is JSON.
pub const NEXUS_EVENT_WEB_SCREEN: i32 = 22;
/// A browser sent remote input. `message` is the validated JSON (see Nexus Web).
pub const NEXUS_EVENT_WEB_INPUT: i32 = 23;
/// A browser asked to start or stop its camera and microphone as this computer's source.
pub const NEXUS_EVENT_WEB_MEDIA: i32 = 25;
/// A browser asked to start or stop the computer's sound stream. `message` is `start` or `stop`.
pub const NEXUS_EVENT_WEB_SOUND: i32 = 26;

#[repr(C)]
pub struct NexusResult {
    pub status: i32,
    pub message: *mut c_char,
}

#[repr(C)]
pub struct NexusUuid {
    pub bytes: [u8; 16],
}

#[repr(C)]
pub struct NexusEventC {
    pub kind: i32,
    pub device_id: NexusUuid,
    pub transfer_id: NexusUuid,
    pub name: *const c_char,
    pub platform: *const c_char,
    pub fingerprint: *const c_char,
    pub sha256: *const c_char,
    pub message: *const c_char,
    pub bytes_done: u64,
    pub bytes_total: u64,
    pub speed_bytes_per_second: u64,
    pub eta_ms: i64,
    pub model: *const c_char,
    pub system_name: *const c_char,
    pub battery_state: *const c_char,
    pub battery_percent: i32,
}

#[repr(C)]
pub struct NexusStringList {
    pub items: *mut *mut c_char,
    pub count: usize,
}

#[repr(C)]
pub struct NexusPeer {
    pub device_id: NexusUuid,
    pub name: *mut c_char,
    pub platform: *mut c_char,
    pub host: *mut c_char,
    pub port: u16,
    pub fingerprint: *mut c_char,
    pub capabilities: *mut c_char,
    pub trust: i32,
    pub online: i32,
    pub bluetooth: i32,
    pub lan: i32,
}

#[repr(C)]
pub struct NexusPeerList {
    pub items: *mut NexusPeer,
    pub count: usize,
}

pub type NexusEventCallback = Option<unsafe extern "C" fn(*const NexusEventC, *mut c_void)>;

struct Callback {
    function: unsafe extern "C" fn(*const NexusEventC, *mut c_void),
    user_data: *mut c_void,
}

unsafe impl Send for Callback {}

struct Worker {
    tx: Sender<NexusEvent>,
    handle: JoinHandle<()>,
}

struct MediaCallback {
    function: unsafe extern "C" fn(*const NexusMediaC, *mut c_void),
    user_data: *mut c_void,
}

unsafe impl Send for MediaCallback {}

struct MediaWorker {
    handle: JoinHandle<()>,
}

pub const NEXUS_MEDIA_OPENED: i32 = 1;
pub const NEXUS_MEDIA_READY: i32 = 2;
pub const NEXUS_MEDIA_VIDEO: i32 = 3;
pub const NEXUS_MEDIA_AUDIO: i32 = 4;
pub const NEXUS_MEDIA_STOPPED: i32 = 5;
pub const NEXUS_MEDIA_KEYFRAME: i32 = 6;
/// A computer started playing its sound here. sample_rate and channels say the PCM format.
pub const NEXUS_MEDIA_STREAM_OPENED: i32 = 7;
/// One block of that sound: Int16 PCM, interleaved.
pub const NEXUS_MEDIA_STREAM_AUDIO: i32 = 8;
/// The sound stream ended on either end. bytes is the reason.
pub const NEXUS_MEDIA_STREAM_STOPPED: i32 = 9;

#[repr(C)]
pub struct NexusMediaC {
    pub kind: i32,
    pub flags: u32,
    pub timestamp_us: u64,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub sample_rate: u32,
    pub channels: u32,
    pub bytes: *const u8,
    pub len: usize,
}

pub type NexusMediaCallback = Option<unsafe extern "C" fn(*const NexusMediaC, *mut c_void)>;

pub struct NexusCore {
    node: Arc<NexusNode>,
    /// Fans the node's events and media out to the app callbacks and the open browser sessions.
    bridge: Arc<BridgeHub>,
    worker: Mutex<Option<Worker>>,
    media_worker: Mutex<Option<MediaWorker>>,
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    web: Mutex<Option<nexus_web::WebServer>>,
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
#[derive(Clone, Copy)]
pub(crate) struct PolicyCallback {
    pub(crate) function: unsafe extern "C" fn(*mut c_void, i32, *const NexusUuid) -> i32,
    pub(crate) context: *mut c_void,
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
unsafe impl Send for PolicyCallback {}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
unsafe impl Sync for PolicyCallback {}

/// The node keeps one event hook and one media hook for the life of the core; the consumers
/// (the app callbacks, Nexus Web) come and go. The web queue is bounded in `nexus-web`.
#[derive(Default)]
struct BridgeHub {
    event_callback: Mutex<Option<Sender<NexusEvent>>>,
    media_callback: Mutex<Option<std::sync::mpsc::SyncSender<MediaNotice>>>,
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    web: Mutex<Option<nexus_web::WebEventSink>>,
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    web_policy: Mutex<Option<PolicyCallback>>,
}

impl BridgeHub {
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    fn publish_app_event(&self, event: NexusEvent) {
        let callback = self.event_callback.lock().unwrap_or_else(PoisonError::into_inner).clone();
        if let Some(sender) = callback {
            let _ = sender.send(event);
        }
    }

    fn publish_event(&self, event: NexusEvent) {
        // Web gets the event first: it may hard-link a clipboard image before the app removes the original.
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        {
            let web = self.web.lock().unwrap_or_else(PoisonError::into_inner).clone();
            if let Some(sink) = web {
                sink.publish(&event);
            }
        }
        let callback = self.event_callback.lock().unwrap_or_else(PoisonError::into_inner).clone();
        if let Some(sender) = callback {
            let _ = sender.send(event);
        }
    }

    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    fn web_allows(&self, kind: nexus_web::WebPolicyKind, device: Uuid) -> bool {
        let callback = *self.web_policy.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(callback) = callback else {
            return true;
        };
        let uuid = NexusUuid { bytes: device.into_bytes() };
        (unsafe { (callback.function)(callback.context, kind as i32, &uuid) }) != 0
    }

    /// Sends a media notice only to the app, not back to browsers (browser camera and microphone uploads).
    fn publish_media_app(&self, notice: MediaNotice) {
        let callback = self.media_callback.lock().unwrap_or_else(PoisonError::into_inner).clone();
        if let Some(sender) = callback {
            match sender.try_send(notice) {
                Ok(()) => {}
                Err(std::sync::mpsc::TrySendError::Full(notice)) => {
                    if matches!(notice, MediaNotice::Stopped { .. } | MediaNotice::Opened { .. } | MediaNotice::Ready { .. } | MediaNotice::KeyframeWanted | MediaNotice::StreamOpened { .. } | MediaNotice::StreamStopped { .. }) {
                        let _ = sender.send(notice);
                    }
                }
                Err(std::sync::mpsc::TrySendError::Disconnected(_)) => {}
            }
        }
    }

    /// The app's media queue drops stale frames when it is full, as it always did; start and stop
    /// notices wait instead, so the state is never lost.
    fn publish_media(&self, notice: MediaNotice) {
        self.publish_media_app(notice);
    }
}

/// What an export returns when the core panicked inside it. A panic must not cross into C, Swift, C#, or Kotlin:
/// since Rust 1.81 it ends the whole app there. Most exports used to have no such guard.
trait Panicked {
    fn panicked() -> Self;
}

/// What the app is told when the core stopped on an internal error and the call did nothing.
pub const INTERNAL_ERROR: &str = "Nexus hit an internal error.";

impl Panicked for NexusResult {
    fn panicked() -> Self {
        fail(NexusError::Io(INTERNAL_ERROR.into()))
    }
}

impl Panicked for () {
    fn panicked() -> Self {}
}

impl Panicked for u16 {
    fn panicked() -> Self {
        0
    }
}

impl Panicked for c_int {
    fn panicked() -> Self {
        NEXUS_IO
    }
}

impl<T> Panicked for *mut T {
    fn panicked() -> Self {
        ptr::null_mut()
    }
}

/// Runs the body of an export, and turns a panic inside it into the export's failure value.
fn guard<T: Panicked>(body: impl FnOnce() -> T) -> T {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(body)).unwrap_or_else(|_| T::panicked())
}

fn ok() -> NexusResult {
    NexusResult {
        status: NEXUS_OK,
        message: ptr::null_mut(),
    }
}

fn fail(err: NexusError) -> NexusResult {
    let status = match err {
        NexusError::NotImplemented => NEXUS_NOT_IMPLEMENTED,
        NexusError::Unsupported => NEXUS_UNSUPPORTED,
        NexusError::PermissionRequired { .. } => NEXUS_PERMISSION_REQUIRED,
        NexusError::InvalidArgument(_) => NEXUS_INVALID_ARGUMENT,
        NexusError::Protocol(_) => NEXUS_PROTOCOL,
        _ => NEXUS_IO,
    };
    let message = cstring(&err.to_string());
    NexusResult {
        status,
        message: message.into_raw(),
    }
}

fn from_result(value: Result<(), NexusError>) -> NexusResult {
    match value {
        Ok(()) => ok(),
        Err(err) => fail(err),
    }
}

unsafe fn c_str<'a>(ptr: *const c_char) -> Result<&'a str, NexusError> {
    if ptr.is_null() {
        return Err(NexusError::InvalidArgument("null string".into()));
    }
    CStr::from_ptr(ptr)
        .to_str()
        .map_err(|_| NexusError::InvalidArgument("string is not utf-8".into()))
}

fn uuid_of(id: Uuid) -> NexusUuid {
    NexusUuid { bytes: *id.as_bytes() }
}

fn uuid_from(id: &NexusUuid) -> Uuid {
    Uuid::from_bytes(id.bytes)
}

fn empty() -> CString {
    CString::new("").unwrap()
}

/// A C string of `value`. A NUL character cannot travel in one, and a copied text or a name with one inside
/// used to arrive empty; now only the NUL characters are left out.
fn cstring(value: &str) -> CString {
    CString::new(value).unwrap_or_else(|_| CString::new(value.replace('\0', "")).unwrap_or_else(|_| empty()))
}

/// Hands a list to C as a boxed slice, so its capacity is its length and `from_raw_parts(items, count, count)` or
/// `Box::from_raw` gets back exactly what was allocated. A `Vec` from `collect()` can keep a larger allocation.
fn into_c_list<T>(items: Vec<T>) -> (*mut T, usize) {
    let boxed = items.into_boxed_slice();
    let count = boxed.len();
    (Box::into_raw(boxed) as *mut T, count)
}

/// The list `nexus_capabilities` hands out; `nexus_string_list_free` takes it back. Kept apart from the core so
/// Miri can check the pair.
fn string_list(names: Vec<String>) -> NexusStringList {
    let items: Vec<*mut c_char> = names.iter().map(|name| cstring(name).into_raw()).collect();
    let (items, count) = into_c_list(items);
    NexusStringList { items, count }
}

/// The list `nexus_discover` hands out, one trust value per peer; `nexus_peer_list_free` takes it back.
fn peer_list(peers: &[nexus_core::PeerInfo], trusts: &[c_int]) -> NexusPeerList {
    let items: Vec<NexusPeer> = peers
        .iter()
        .zip(trusts.iter().copied())
        .map(|(peer, trust)| NexusPeer {
            device_id: uuid_of(peer.device_id),
            name: cstring(&peer.name).into_raw(),
            platform: cstring(&peer.platform).into_raw(),
            host: cstring(&peer.host).into_raw(),
            port: peer.port,
            fingerprint: cstring(&peer.fingerprint).into_raw(),
            capabilities: cstring(&peer.capabilities.join(",")).into_raw(),
            trust,
            online: 1,
            bluetooth: c_int::from(peer.bluetooth),
            lan: c_int::from(peer.lan),
        })
        .collect();
    let (items, count) = into_c_list(items);
    NexusPeerList { items, count }
}

fn event_kind(event: &NexusEvent) -> i32 {
    match event {
        NexusEvent::DeviceFound { .. } => NEXUS_EVENT_DEVICE_FOUND,
        NexusEvent::TransferProgress { .. } => NEXUS_EVENT_TRANSFER_PROGRESS,
        NexusEvent::TransferCompleted { .. } => NEXUS_EVENT_TRANSFER_COMPLETED,
        NexusEvent::TransferFailed { .. } => NEXUS_EVENT_TRANSFER_FAILED,
        NexusEvent::PairingRequested { .. } => NEXUS_EVENT_PAIRING_REQUESTED,
        NexusEvent::Error { .. } => NEXUS_EVENT_ERROR,
        NexusEvent::TransferRequested { .. } => NEXUS_EVENT_TRANSFER_REQUESTED,
        NexusEvent::DeviceLost { .. } => NEXUS_EVENT_DEVICE_LOST,
        NexusEvent::TrustChanged { .. } => NEXUS_EVENT_TRUST_CHANGED,
        NexusEvent::PairingCompleted { .. } => NEXUS_EVENT_PAIRING_COMPLETED,
        NexusEvent::PairingCode { .. } => NEXUS_EVENT_PAIRING_CODE,
        NexusEvent::PairingRejected { .. } => NEXUS_EVENT_PAIRING_REJECTED,
        NexusEvent::TransferCancelled { .. } => NEXUS_EVENT_TRANSFER_CANCELLED,
        NexusEvent::ClipboardReceived { .. } => NEXUS_EVENT_CLIPBOARD,
        NexusEvent::ClipboardImageReceived { .. } => NEXUS_EVENT_CLIPBOARD_IMAGE,
        NexusEvent::DeviceStatusRequested { .. } => NEXUS_EVENT_DEVICE_STATUS_REQUEST,
        NexusEvent::DeviceStatus { .. } => NEXUS_EVENT_DEVICE_STATUS,
        NexusEvent::DragFilesReady { .. } => NEXUS_EVENT_DRAG_FILES,
        NexusEvent::FindReceived { .. } => NEXUS_EVENT_FIND,
        NexusEvent::FeatureReceived { .. } => NEXUS_EVENT_FEATURE,
        NexusEvent::WebScreen { .. } => NEXUS_EVENT_WEB_SCREEN,
        NexusEvent::WebInput { .. } => NEXUS_EVENT_WEB_INPUT,
        NexusEvent::WebMedia { .. } => NEXUS_EVENT_WEB_MEDIA,
        NexusEvent::WebSound { .. } => NEXUS_EVENT_WEB_SOUND,
        _ => NEXUS_EVENT_OTHER,
    }
}

fn deliver(callback: &Callback, event: NexusEvent) {
    let (device, transfer, name, platform, fingerprint, sha, message, done, total, speed, eta) = match &event {
        NexusEvent::DeviceFound { device_id, name, platform } => {
            (*device_id, Uuid::nil(), name.clone(), platform.clone(), String::new(), String::new(), String::new(), 0, 0, 0, -1)
        }
        NexusEvent::TransferProgress { device_id, transfer_id, name, bytes_done, bytes_total, speed_bps, eta_ms } => {
            (*device_id, *transfer_id, name.clone(), String::new(), String::new(), String::new(), String::new(), *bytes_done, *bytes_total, *speed_bps, *eta_ms)
        }
        NexusEvent::TransferCompleted { transfer_id, sha256, paths } => {
            (Uuid::nil(), *transfer_id, String::new(), String::new(), String::new(), sha256.clone(), paths.join("\n"), 0, 0, 0, -1)
        }
        NexusEvent::TransferFailed { transfer_id, message } => {
            (Uuid::nil(), *transfer_id, String::new(), String::new(), String::new(), String::new(), message.clone(), 0, 0, 0, -1)
        }
        NexusEvent::TransferRequested { device_id, device_name, transfer_id, name, bytes } => {
            (*device_id, *transfer_id, name.clone(), String::new(), String::new(), String::new(), device_name.clone(), 0, *bytes, 0, -1)
        }
        NexusEvent::TransferCancelled { transfer_id } => {
            (Uuid::nil(), *transfer_id, String::new(), String::new(), String::new(), String::new(), String::new(), 0, 0, 0, -1)
        }
        NexusEvent::PairingRequested { device_id, name, platform, fingerprint, code } => {
            (*device_id, Uuid::nil(), name.clone(), platform.clone(), fingerprint.clone(), String::new(), code.clone(), 0, 0, 0, -1)
        }
        NexusEvent::PairingCode { device_id, name, platform, code } => {
            (*device_id, Uuid::nil(), name.clone(), platform.clone(), String::new(), String::new(), code.clone(), 0, 0, 0, -1)
        }
        NexusEvent::PairingCompleted { device_id } | NexusEvent::PairingRejected { device_id } | NexusEvent::DeviceLost { device_id } => {
            (*device_id, Uuid::nil(), String::new(), String::new(), String::new(), String::new(), String::new(), 0, 0, 0, -1)
        }
        NexusEvent::TrustChanged { device_id, state } => {
            (*device_id, Uuid::nil(), String::new(), String::new(), String::new(), String::new(), state.clone(), 0, 0, 0, -1)
        }
        NexusEvent::Error { message } => (Uuid::nil(), Uuid::nil(), String::new(), String::new(), String::new(), String::new(), message.clone(), 0, 0, 0, -1),
        NexusEvent::ClipboardReceived { device_id, text } => {
            (*device_id, Uuid::nil(), String::new(), String::new(), String::new(), String::new(), text.clone(), 0, 0, 0, -1)
        }
        NexusEvent::ClipboardImageReceived { device_id, path } => {
            (*device_id, Uuid::nil(), String::new(), String::new(), String::new(), String::new(), path.clone(), 0, 0, 0, -1)
        }
        NexusEvent::DeviceStatusRequested { device_id } => {
            (*device_id, Uuid::nil(), String::new(), String::new(), String::new(), String::new(), String::new(), 0, 0, 0, -1)
        }
        NexusEvent::DeviceStatus { device_id, .. } => {
            (*device_id, Uuid::nil(), String::new(), String::new(), String::new(), String::new(), String::new(), 0, 0, 0, -1)
        }
        NexusEvent::FindReceived { device_id, packet } => {
            (*device_id, Uuid::nil(), String::new(), String::new(), String::new(), String::new(), packet.iter().map(|byte| format!("{byte:02x}")).collect::<String>(), 0, 0, 0, -1)
        }
        NexusEvent::FeatureReceived { device_id, feature, json } => {
            (*device_id, Uuid::nil(), feature.clone(), String::new(), String::new(), String::new(), json.clone(), 0, 0, 0, -1)
        }
        NexusEvent::WebScreen { json } | NexusEvent::WebInput { json } | NexusEvent::WebMedia { json } => {
            (Uuid::nil(), Uuid::nil(), String::new(), String::new(), String::new(), String::new(), json.clone(), 0, 0, 0, -1)
        }
        NexusEvent::WebSound { action } => {
            (Uuid::nil(), Uuid::nil(), String::new(), String::new(), String::new(), String::new(), action.clone(), 0, 0, 0, -1)
        }
        NexusEvent::DragFilesReady { device_id, drag_id, paths } => {
            (*device_id, *drag_id, String::new(), String::new(), String::new(), String::new(), paths.join("\n"), 0, 0, 0, -1)
        }
        _ => (Uuid::nil(), Uuid::nil(), String::new(), String::new(), String::new(), String::new(), String::new(), 0, 0, 0, -1),
    };
    let (model, system_name, battery_state, battery_percent) = match &event {
        NexusEvent::DeviceStatus { model, system, battery_state, battery_percent, .. } => {
            (model.clone(), system.clone(), battery_state.clone(), battery_percent.map(i32::from).unwrap_or(-1))
        }
        _ => (String::new(), String::new(), String::new(), -1),
    };
    let name = cstring(&name);
    let platform = cstring(&platform);
    let fingerprint = cstring(&fingerprint);
    let sha = cstring(&sha);
    let message = cstring(&message);
    let model = cstring(&model);
    let system_name = cstring(&system_name);
    let battery_state = cstring(&battery_state);
    let c_event = NexusEventC {
        kind: event_kind(&event),
        device_id: uuid_of(device),
        transfer_id: uuid_of(transfer),
        name: name.as_ptr(),
        platform: platform.as_ptr(),
        fingerprint: fingerprint.as_ptr(),
        sha256: sha.as_ptr(),
        message: message.as_ptr(),
        bytes_done: done,
        bytes_total: total,
        speed_bytes_per_second: speed,
        eta_ms: eta,
        model: model.as_ptr(),
        system_name: system_name.as_ptr(),
        battery_state: battery_state.as_ptr(),
        battery_percent,
    };
    unsafe { (callback.function)(&c_event, callback.user_data) };
}

impl NexusCore {
    fn clear_callback(&self) {
        self.bridge.event_callback.lock().unwrap_or_else(PoisonError::into_inner).take();
        if let Some(worker) = self.worker.lock().unwrap_or_else(PoisonError::into_inner).take() {
            drop(worker.tx);
            let _ = worker.handle.join();
        }
    }
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_core_create(
    data_dir: *const c_char,
    device_name: *const c_char,
    save_dir: *const c_char,
    auto_accept_pairing: c_int,
    auto_accept_files: c_int,
    loopback_only: c_int,
) -> *mut NexusCore {
    guard(|| {
        let created = std::panic::catch_unwind(|| {
            let data_dir = c_str(data_dir)?;
            let device_name = c_str(device_name)?;
            let mut config = NodeConfig::new(PathBuf::from(data_dir), device_name);
            if !save_dir.is_null() {
                config.save_dir = PathBuf::from(c_str(save_dir)?);
            }
            config.auto_accept_pairing = auto_accept_pairing != 0;
            config.auto_accept_files = auto_accept_files != 0;
            config.loopback_only = loopback_only != 0;
            // The app gets each event through its callback; the core keeps no copy of them.
            config.keep_history = false;
            let node = NexusNode::open(config)?;
            let bridge = Arc::new(BridgeHub::default());
            let hook = Arc::clone(&bridge);
            let media_hook = Arc::clone(&bridge);
            node.set_event_hook(Some(Arc::new(move |event| hook.publish_event(event))));
            node.set_media_hook(Some(Arc::new(move |notice| media_hook.publish_media(notice))));
            Ok::<Box<NexusCore>, NexusError>(Box::new(NexusCore {
                node: Arc::new(node),
                bridge,
                worker: Mutex::new(None),
                media_worker: Mutex::new(None),
                #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
                web: Mutex::new(None),
            }))
        });
        match created {
            Ok(Ok(core)) => Box::into_raw(core),
            _ => ptr::null_mut(),
        }
    })
}

impl Drop for NexusCore {
    fn drop(&mut self) {
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        {
            // Break the bridge/web/node reference cycle before the fields drop, and stop the server so the
            // node's own Drop stops the runtime and closes its listening sockets.
            self.bridge.web.lock().unwrap_or_else(PoisonError::into_inner).take();
            let _ = self.web.lock().unwrap_or_else(PoisonError::into_inner).take();
            self.bridge.web_policy.lock().unwrap_or_else(PoisonError::into_inner).take();
        }
    }
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_core_destroy(core: *mut NexusCore) {
    guard(|| {
        if core.is_null() {
            return;
        }
        let _ = std::panic::catch_unwind(|| {
            let core = Box::from_raw(core);
            core.clear_callback();
            core.clear_media_callback();
            drop(core);
        });
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_listen_port(core: *mut NexusCore, port: u16) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        (*core).node.set_listen_port(port);
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_core_start(core: *mut NexusCore, out_port: *mut u16) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match std::panic::catch_unwind(|| (*core).node.start()) {
            Ok(Ok(port)) => {
                if !out_port.is_null() {
                    *out_port = port;
                }
                ok()
            }
            Ok(Err(err)) => fail(err),
            Err(_) => fail(NexusError::Io("panic".into())),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_core_stop(core: *mut NexusCore) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        (*core).node.stop();
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_core_listening_port(core: *const NexusCore) -> u16 {
    guard(|| {
        if core.is_null() {
            0
        } else {
            (*core).node.listening_port()
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_service_port(core: *mut NexusCore, port: u16) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match std::panic::catch_unwind(|| (*core).node.set_service_port(port)) {
            Ok(Ok(())) => ok(),
            Ok(Err(err)) => fail(err),
            Err(_) => fail(NexusError::Io("panic".into())),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_event_callback(core: *mut NexusCore, callback: NexusEventCallback, user_data: *mut c_void) {
    guard(|| {
        if core.is_null() {
            return;
        }
        let core = &*core;
        core.clear_callback();
        let Some(function) = callback else {
            return;
        };
        let (tx, rx) = mpsc::channel();
        *core.bridge.event_callback.lock().unwrap_or_else(PoisonError::into_inner) = Some(tx.clone());
        let callback = Callback { function, user_data };
        let handle = std::thread::spawn(move || {
            while let Ok(event) = rx.recv() {
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| deliver(&callback, event)));
            }
        });
        *core.worker.lock().unwrap_or_else(PoisonError::into_inner) = Some(Worker { tx, handle });
    })
}

fn deliver_media(callback: &MediaCallback, notice: MediaNotice) {
    let function = callback.function;
    let user_data = callback.user_data;
    let (kind, flags, timestamp_us, width, height, fps, sample_rate, channels, bytes) = match notice {
        MediaNotice::Opened { device_id, video, audio, max_width, max_height, max_fps } => {
            (NEXUS_MEDIA_OPENED, u32::from(video) | (u32::from(audio) << 1), 0, max_width, max_height, max_fps, 0, 0, device_id.as_bytes().to_vec())
        }
        MediaNotice::Ready { width, height, fps, sample_rate, channels } => {
            (NEXUS_MEDIA_READY, 0, 0, width, height, fps, sample_rate, channels, Vec::new())
        }
        MediaNotice::Video { timestamp_us, keyframe, bytes } => {
            (NEXUS_MEDIA_VIDEO, u32::from(keyframe), timestamp_us, 0, 0, 0, 0, 0, bytes)
        }
        MediaNotice::Audio { timestamp_us, bytes } => (NEXUS_MEDIA_AUDIO, 0, timestamp_us, 0, 0, 0, 0, 0, bytes),
        MediaNotice::Stopped { reason } => (NEXUS_MEDIA_STOPPED, 0, 0, 0, 0, 0, 0, 0, reason.into_bytes()),
        MediaNotice::KeyframeWanted => (NEXUS_MEDIA_KEYFRAME, 0, 0, 0, 0, 0, 0, 0, Vec::new()),
        MediaNotice::StreamOpened { device_id, sample_rate, channels } => {
            (NEXUS_MEDIA_STREAM_OPENED, 0, 0, 0, 0, 0, sample_rate, channels, device_id.as_bytes().to_vec())
        }
        MediaNotice::StreamAudio { timestamp_us, bytes } => (NEXUS_MEDIA_STREAM_AUDIO, 0, timestamp_us, 0, 0, 0, 0, 0, bytes),
        MediaNotice::StreamStopped { reason } => (NEXUS_MEDIA_STREAM_STOPPED, 0, 0, 0, 0, 0, 0, 0, reason.into_bytes()),
    };
    let event = NexusMediaC {
        kind,
        flags,
        timestamp_us,
        width,
        height,
        fps,
        sample_rate,
        channels,
        bytes: bytes.as_ptr(),
        len: bytes.len(),
    };
    unsafe { function(&event, user_data) };
}

impl NexusCore {
    fn clear_media_callback(&self) {
        self.bridge.media_callback.lock().unwrap_or_else(PoisonError::into_inner).take();
        if let Some(worker) = self.media_worker.lock().unwrap_or_else(PoisonError::into_inner).take() {
            let _ = worker.handle.join();
        }
    }
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_media_callback(core: *mut NexusCore, callback: NexusMediaCallback, user_data: *mut c_void) {
    guard(|| {
        if core.is_null() {
            return;
        }
        let core = &*core;
        core.clear_media_callback();
        let Some(function) = callback else {
            return;
        };
        let (tx, rx) = std::sync::mpsc::sync_channel(8);
        *core.bridge.media_callback.lock().unwrap_or_else(PoisonError::into_inner) = Some(tx);
        let callback = MediaCallback { function, user_data };
        let handle = std::thread::spawn(move || {
            while let Ok(notice) = rx.recv() {
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| deliver_media(&callback, notice)));
            }
        });
        *core.media_worker.lock().unwrap_or_else(PoisonError::into_inner) = Some(MediaWorker { handle });
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_media_open(
    core: *mut NexusCore,
    host: *const c_char,
    port: u16,
    video: c_int,
    audio: c_int,
    max_width: u16,
    max_height: u16,
    max_fps: u16,
) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        let host = match c_str(host) {
            Ok(host) => host.to_string(),
            Err(err) => return fail(err),
        };
        from_result((*core).node.open_media(&host, port, video != 0, audio != 0, max_width, max_height, max_fps))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_media_ready(
    core: *mut NexusCore,
    width: u16,
    height: u16,
    fps: u16,
    sample_rate: u32,
    channels: u16,
) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        from_result((*core).node.media_ready(width, height, fps, sample_rate, channels))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_media_send(
    core: *mut NexusCore,
    video: c_int,
    flags: u16,
    timestamp_us: u64,
    bytes: *const u8,
    len: usize,
) -> NexusResult {
    guard(|| {
        if core.is_null() || (len > 0 && bytes.is_null()) {
            return fail(NexusError::InvalidArgument("null media".into()));
        }
        let data = if len == 0 {
            Vec::new()
        } else {
            std::slice::from_raw_parts(bytes, len).to_vec()
        };
        from_result((*core).node.send_media(video != 0, timestamp_us, flags, data))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_media_stop(core: *mut NexusCore) {
    guard(|| {
        nexus_media_stop_reason(core, std::ptr::null());
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_media_stop_reason(core: *mut NexusCore, reason: *const c_char) {
    guard(|| {
        if core.is_null() {
            return;
        }
        let text = if reason.is_null() {
            "stop".to_string()
        } else {
            match CStr::from_ptr(reason).to_str() {
                Ok(value) if !value.is_empty() => value.to_string(),
                _ => "stop".to_string(),
            }
        };
        (*core).node.stop_media_with(&text);
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_string_free(value: *mut c_char) {
    guard(|| {
        if !value.is_null() {
            drop(CString::from_raw(value));
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_string_list_free(list: NexusStringList) {
    guard(|| {
        if list.items.is_null() || list.count == 0 {
            return;
        }
        let items = Box::from_raw(std::ptr::slice_from_raw_parts_mut(list.items, list.count));
        for item in items.iter().copied() {
            if !item.is_null() {
                drop(CString::from_raw(item));
            }
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_connect(core: *mut NexusCore, host: *const c_char, port: u16, out_id: *mut NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || out_id.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        match c_str(host).and_then(|host| (*core).node.connect(host, port)) {
            Ok(id) => {
                *out_id = uuid_of(id);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_send_file(core: *mut NexusCore, peer: *const NexusUuid, path: *const c_char, out_sha256: *mut *mut c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let path = match c_str(path) {
            Ok(path) => path,
            Err(err) => return fail(err),
        };
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if let Some(result) = (*core).web_deliver_file(uuid_from(&*peer), std::path::Path::new(path)) {
            return match result {
                Ok(hash) => {
                    if !out_sha256.is_null() {
                        *out_sha256 = cstring(&hash).into_raw();
                    }
                    ok()
                }
                Err(err) => fail(err),
            };
        }
        match (*core).node.send_file(uuid_from(&*peer), std::path::Path::new(path)) {
            Ok(hash) => {
                if !out_sha256.is_null() {
                    *out_sha256 = cstring(&hash).into_raw();
                }
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// Sends files dragged across the screen edge with Shared pointer. paths holds count C strings.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_send_drag(core: *mut NexusCore, peer: *const NexusUuid, drag_id: *const NexusUuid, paths: *const *const c_char, count: usize) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() || drag_id.is_null() || paths.is_null() || count == 0 {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let mut list = Vec::with_capacity(count);
        for index in 0..count {
            match c_str(*paths.add(index)) {
                Ok(path) => list.push(std::path::PathBuf::from(path)),
                Err(err) => return fail(err),
            }
        }
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if let Some(result) = (*core).web_deliver_drag(uuid_from(&*peer), &list) {
            return match result {
                Ok(()) => ok(),
                Err(err) => fail(err),
            };
        }
        match (*core).node.send_drag(uuid_from(&*peer), uuid_from(&*drag_id), &list) {
            Ok(_) => ok(),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_send_clipboard(core: *mut NexusCore, peer: *const NexusUuid, text: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let text = match c_str(text) {
            Ok(text) => text,
            Err(err) => return fail(err),
        };
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if let Some(result) = (*core).web_deliver_clipboard(uuid_from(&*peer), text) {
            return match result {
                Ok(()) => ok(),
                Err(err) => fail(err),
            };
        }
        match (*core).node.send_clipboard(uuid_from(&*peer), text) {
            Ok(()) => ok(),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_request_device_status(core: *mut NexusCore, peer: *const NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if (*core).web_is_browser(uuid_from(&*peer)) {
            return ok();
        }
        match (*core).node.request_device_status(uuid_from(&*peer)) {
            Ok(()) => ok(),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_reply_device_status(
    core: *mut NexusCore,
    peer: *const NexusUuid,
    model: *const c_char,
    system: *const c_char,
    percent: c_int,
    state: *const c_char,
) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let model = match c_str(model) {
            Ok(model) => model,
            Err(err) => return fail(err),
        };
        let system = match c_str(system) {
            Ok(system) => system,
            Err(err) => return fail(err),
        };
        let state = match c_str(state) {
            Ok(state) => state,
            Err(err) => return fail(err),
        };
        let battery_percent = if percent < 0 { None } else { u8::try_from(percent).ok() };
        match (*core).node.reply_device_status(uuid_from(&*peer), model, system, battery_percent, state) {
            Ok(()) => ok(),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_send_clipboard_image(
    core: *mut NexusCore,
    peer: *const NexusUuid,
    bytes: *const u8,
    len: usize,
) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() || (bytes.is_null() && len != 0) {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let data = if len == 0 { &[] } else { std::slice::from_raw_parts(bytes, len) };
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if let Some(result) = (*core).web_deliver_clipboard_image(uuid_from(&*peer), data) {
            return match result {
                Ok(()) => ok(),
                Err(err) => fail(err),
            };
        }
        match (*core).node.send_clipboard_image(uuid_from(&*peer), data) {
            Ok(()) => ok(),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_capabilities(core: *mut NexusCore, names: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let text = match c_str(names) {
            Ok(text) => text,
            Err(err) => return fail(err),
        };
        let mut capabilities = Vec::new();
        for name in text.split(',').map(str::trim).filter(|name| !name.is_empty()) {
            let Some(capability) = nexus_core::parse_capability(name) else {
                return fail(NexusError::InvalidArgument(format!("unknown capability {name}")));
            };
            if !capabilities.contains(&capability) {
                capabilities.push(capability);
            }
        }
        if capabilities.is_empty() {
            return fail(NexusError::InvalidArgument("capabilities are empty".into()));
        }
        (*core).node.set_capabilities(capabilities);
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_cancel(core: *mut NexusCore) {
    guard(|| {
        if !core.is_null() {
            (*core).node.cancel();
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_ping(core: *mut NexusCore, peer: *const NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if (*core).web_is_browser(uuid_from(&*peer)) {
            return ok();
        }
        from_result((*core).node.ping(uuid_from(&*peer)))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_decide_pairing(core: *mut NexusCore, device: *const NexusUuid, accept: c_int) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        from_result((*core).node.decide_pairing(uuid_from(&*device), accept != 0))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_device_public_key(core: *mut NexusCore, out_key: *mut u8) -> NexusResult {
    guard(|| {
        if core.is_null() || out_key.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let key = (*core).node.public_key_bytes();
        std::ptr::copy_nonoverlapping(key.as_ptr(), out_key, key.len());
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_find_seal(core: *mut NexusCore, play: i32, out_packet: *mut u8, out_len: usize) -> NexusResult {
    guard(|| {
        if core.is_null() || out_packet.is_null() || out_len < nexus_core::FIND_PACKET_LEN {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        match (*core).node.seal_find(play != 0) {
            Ok(packet) => {
                std::ptr::copy_nonoverlapping(packet.as_ptr(), out_packet, packet.len());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_find_open(core: *mut NexusCore, packet: *const u8, len: usize, out_play: *mut i32) -> NexusResult {
    guard(|| {
        if core.is_null() || packet.is_null() || out_play.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let bytes = std::slice::from_raw_parts(packet, len);
        match (*core).node.open_find(bytes) {
            Ok(play) => {
                *out_play = i32::from(play);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// Like `nexus_find_open`, and also writes the trusted device that sealed the packet into `out_sender`.
/// The device that stops a ring sends its stop back to that device, so the Find button there resets.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_find_open_from(
    core: *mut NexusCore,
    packet: *const u8,
    len: usize,
    out_play: *mut i32,
    out_sender: *mut NexusUuid,
) -> NexusResult {
    guard(|| {
        if core.is_null() || packet.is_null() || out_play.is_null() || out_sender.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let bytes = std::slice::from_raw_parts(packet, len);
        match (*core).node.open_find_from(bytes) {
            Ok((play, sender)) => {
                *out_play = i32::from(play);
                *out_sender = uuid_of(sender);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// Sends a sealed Find device packet over the LAN session to peer. Bluetooth stays the app's own path.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_find_send(core: *mut NexusCore, peer: *const NexusUuid, packet: *const u8, len: usize) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() || packet.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let bytes = std::slice::from_raw_parts(packet, len);
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if (*core).web_is_browser(uuid_from(&*peer)) {
            return ok();
        }
        match (*core).node.send_find(uuid_from(&*peer), bytes) {
            Ok(()) => ok(),
            Err(err) => fail(err),
        }
    })
}

/// iPhone: the keychain access group for the device key, normally the app group the app shares with its
/// broadcast extension. Call it before `nexus_core_create`. NULL or "" keeps the app's own group.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_keychain_group(group: *const c_char) {
    guard(|| {
        let value = if group.is_null() { None } else { CStr::from_ptr(group).to_str().ok().map(str::to_string) };
        nexus_core::set_keychain_group(value);
    })
}

/// Hands bytes back from a key store call. `sink` is the value the core passed in.
pub type NexusKeyBytes = unsafe extern "C" fn(sink: *mut c_void, bytes: *const u8, len: usize);

/// One key store call: seal (key in, blob out) or open (blob in, key out). Returns 0 when it gave bytes through `put`.
pub type NexusKeyStoreCall = unsafe extern "C" fn(
    context: *mut c_void,
    account: *const c_char,
    bytes: *const u8,
    len: usize,
    sink: *mut c_void,
    put: NexusKeyBytes,
) -> c_int;

struct ForeignKeyStore {
    name: String,
    seal: NexusKeyStoreCall,
    open: NexusKeyStoreCall,
    context: usize,
}

impl ForeignKeyStore {
    fn call(&self, run: NexusKeyStoreCall, account: &str, bytes: &[u8]) -> Option<Vec<u8>> {
        unsafe extern "C" fn put(sink: *mut c_void, bytes: *const u8, len: usize) {
            let out = &mut *(sink as *mut Vec<u8>);
            out.clear();
            if !bytes.is_null() && len > 0 {
                out.extend_from_slice(std::slice::from_raw_parts(bytes, len));
            }
        }
        let account = CString::new(account).ok()?;
        let mut out: Vec<u8> = Vec::new();
        let status = unsafe {
            run(
                self.context as *mut c_void,
                account.as_ptr(),
                bytes.as_ptr(),
                bytes.len(),
                &mut out as *mut Vec<u8> as *mut c_void,
                put,
            )
        };
        (status == 0 && !out.is_empty()).then_some(out)
    }
}

impl nexus_core::KeyStore for ForeignKeyStore {
    fn name(&self) -> &str {
        &self.name
    }
    fn seal(&self, account: &str, key: &[u8]) -> Option<Vec<u8>> {
        self.call(self.seal, account, key)
    }
    fn open(&self, account: &str, blob: &[u8]) -> Option<Vec<u8>> {
        self.call(self.open, account, blob)
    }
}

/// Android and Linux: the app's key store for the device key (Android Keystore, the Secret Service).
/// Call it before `nexus_core_create`. A NULL name or call removes it. Windows, Mac, and iPhone ignore it.
/// The calls may run on any thread and must give their bytes through `put` before they return.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_key_store(
    name: *const c_char,
    seal: Option<NexusKeyStoreCall>,
    open: Option<NexusKeyStoreCall>,
    context: *mut c_void,
) {
    guard(|| {
        let name = if name.is_null() { None } else { CStr::from_ptr(name).to_str().ok().map(str::to_string) };
        let store = match (name.filter(|value| !value.is_empty() && value != "keychain"), seal, open) {
            (Some(name), Some(seal), Some(open)) => {
                Some(std::sync::Arc::new(ForeignKeyStore { name, seal, open, context: context as usize }) as std::sync::Arc<dyn nexus_core::KeyStore>)
            }
            _ => None,
        };
        nexus_core::set_key_store(store);
    })
}

/// Forgets this device for Settings › Uninstall Nexus: the device key (keychain on Mac and iPhone; DPAPI on
/// Windows, inside identity.json), identity.json, and the trust list in `data_dir`. Destroy every core opened
/// on `data_dir` first. A key sealed by the app's own store (`nexus_set_key_store`) is the app's to remove.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_forget_identity(data_dir: *const c_char) -> NexusResult {
    guard(|| match c_str(data_dir) {
        Ok(dir) if !dir.is_empty() => from_result(nexus_core::IdentityStore::forget(std::path::Path::new(dir))),
        Ok(_) => fail(NexusError::InvalidArgument("empty data directory".into())),
        Err(err) => fail(err),
    })
}

/// Sends one feature message (UTF-8 JSON, see protocol.md) to a trusted peer that announced the feature.
/// Returns at once: the core reuses or opens the session in the background.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_send_feature(core: *mut NexusCore, peer: *const NexusUuid, json: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let json = match c_str(json) {
            Ok(json) => json.to_string(),
            Err(err) => return fail(err),
        };
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        {
            let peer_id = uuid_from(&*peer);
            if peer_id == (*core).node.identity().device_id {
                if let Some(result) = (*core).web_publish_device_state(&json) {
                    return from_result(result);
                }
            }
            if let Some(result) = (*core).web_deliver_feature(peer_id, &json) {
                return from_result(result);
            }
        }
        from_result((*core).node.send_feature(uuid_from(&*peer), &json))
    })
}

/// Writes one remote-input event on an open session. Call from a non-runtime worker thread.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_write_input(core: *mut NexusCore, peer: *const NexusUuid, json: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let json = match c_str(json) {
            Ok(json) => json.to_string(),
            Err(err) => return fail(err),
        };
        from_result((*core).node.write_input(uuid_from(&*peer), &json))
    })
}

/// Writes a handoff on an open trusted session and waits for the write.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_write_handoff(core: *mut NexusCore, peer: *const NexusUuid, json: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let json = match c_str(json) {
            Ok(json) => json.to_string(),
            Err(err) => return fail(err),
        };
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if let Some(result) = (*core).web_deliver_feature(uuid_from(&*peer), &json) {
            return from_result(result);
        }
        from_result((*core).node.write_handoff(uuid_from(&*peer), &json))
    })
}

/// Plays this computer's sound on a phone at host:port. PCM Int16, interleaved, 44100 or 48000 Hz, 1 or 2 channels.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_stream_open(core: *mut NexusCore, host: *const c_char, port: u16, sample_rate: u32, channels: u16) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        let host = match c_str(host) {
            Ok(host) => host.to_string(),
            Err(err) => return fail(err),
        };
        from_result((*core).node.open_stream(&host, port, sample_rate, channels))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_stream_send(core: *mut NexusCore, timestamp_us: u64, bytes: *const u8, len: usize) -> NexusResult {
    guard(|| {
        if core.is_null() || bytes.is_null() || len == 0 {
            return fail(NexusError::InvalidArgument("null sound".into()));
        }
        let data = std::slice::from_raw_parts(bytes, len).to_vec();
        from_result((*core).node.send_stream(timestamp_us, data))
    })
}

/// Ends the sound stream, on the computer or on the phone.
///
/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_stream_stop(core: *mut NexusCore) {
    guard(|| {
        if core.is_null() {
            return;
        }
        (*core).node.stop_stream();
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_agree(core: *mut NexusCore, peer: *const u8, peer_len: usize, out_key: *mut u8) -> NexusResult {
    guard(|| {
        if core.is_null() || peer.is_null() || out_key.is_null() || peer_len != 65 {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let peer = std::slice::from_raw_parts(peer, peer_len);
        match (*core).node.agree(peer) {
            Ok(key) => {
                std::ptr::copy_nonoverlapping(key.as_ptr(), out_key, key.len());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_agree_device(core: *mut NexusCore, device: *const NexusUuid, out_key: *mut u8) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() || out_key.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        match (*core).node.agree_device(uuid_from(&*device)) {
            Ok(key) => {
                std::ptr::copy_nonoverlapping(key.as_ptr(), out_key, key.len());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_agree_trusted(core: *mut NexusCore, device: *const NexusUuid, peer: *const u8, peer_len: usize, out_key: *mut u8) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() || peer.is_null() || out_key.is_null() || peer_len != 65 {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let peer = std::slice::from_raw_parts(peer, peer_len);
        match (*core).node.agree_trusted(uuid_from(&*device), peer) {
            Ok(key) => {
                std::ptr::copy_nonoverlapping(key.as_ptr(), out_key, key.len());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_udp_key(core: *mut NexusCore, device: *const NexusUuid, context: *const u8, context_len: usize, out_key: *mut u8) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() || context.is_null() || out_key.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let context = std::slice::from_raw_parts(context, context_len);
        match (*core).node.udp_key(uuid_from(&*device), context) {
            Ok(key) => {
                std::ptr::copy_nonoverlapping(key.as_ptr(), out_key, key.len());
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_identity_text(core: *mut NexusCore, out_text: *mut *mut c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || out_text.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let id = (*core).node.identity();
        let text = format!("{}\t{}\t{}", id.device_id, id.device_name, id.public_key_fingerprint);
        *out_text = cstring(&text).into_raw();
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_capabilities(core: *mut NexusCore, out_list: *mut NexusStringList) -> NexusResult {
    guard(|| {
        if core.is_null() || out_list.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        *out_list = string_list((*core).node.capabilities());
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_trusted_text(core: *mut NexusCore, out_text: *mut *mut c_char) -> NexusResult {
    guard(|| {
        if core.is_null() || out_text.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let mut lines = Vec::new();
        for record in (*core).node.trusted() {
            let state = match record.state {
                nexus_core::TrustState::Trusted => "trusted",
                nexus_core::TrustState::Blocked => "blocked",
            };
            lines.push(format!(
                "{}\t{}\t{}\t{state}\t{}",
                record.device_id, record.name, record.public_key_fingerprint, record.platform
            ));
        }
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        for browser in (*core).web_browsers() {
            lines.push(format!(
                "{}\t{}\tweb:{}\ttrusted\tweb",
                browser.device_id, browser.name, browser.device_id
            ));
        }
        *out_text = cstring(&lines.join("\n")).into_raw();
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_call_feature(core: *mut NexusCore, name: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match c_str(name) {
            Ok(name) => from_result((*core).node.invoke_feature(name)),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_remove_trust(core: *mut NexusCore, device: *const NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let id = uuid_from(&*device);
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if let Some(result) = (*core).web_forget_browser(id) {
            return from_result(result);
        }
        from_result((*core).node.remove_trust(id))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_block(core: *mut NexusCore, device: *const NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let id = uuid_from(&*device);
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if let Some(result) = (*core).web_forget_browser(id) {
            return from_result(result);
        }
        from_result((*core).node.block(id))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_refresh_discovery(core: *mut NexusCore) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match std::panic::catch_unwind(|| (*core).node.refresh_discovery()) {
            Ok(Ok(())) => ok(),
            Ok(Err(err)) => fail(err),
            Err(_) => fail(NexusError::Io("panic".into())),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_discover(core: *mut NexusCore, out_list: *mut NexusPeerList) -> NexusResult {
    guard(|| {
        if core.is_null() || out_list.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        match (*core).node.discover() {
            Ok(peers) => {
                #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
                let (peers, trusts) = {
                    let mut peers = peers;
                    let mut trusts: Vec<c_int> = peers
                        .iter()
                        .map(|peer| match (*core).node.trust_label(peer.device_id, &peer.fingerprint).as_str() {
                            "trusted" => 1,
                            "blocked" => 2,
                            _ => 0,
                        })
                        .collect();
                    let (web_peers, web_trusts) = (*core).web_peer_list();
                    peers.extend(web_peers);
                    trusts.extend(web_trusts);
                    (peers, trusts)
                };
                #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
                let trusts: Vec<c_int> = peers
                    .iter()
                    .map(|peer| match (*core).node.trust_label(peer.device_id, &peer.fingerprint).as_str() {
                        "trusted" => 1,
                        "blocked" => 2,
                        _ => 0,
                    })
                    .collect();
                *out_list = peer_list(&peers, &trusts);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_peer_list_free(list: NexusPeerList) {
    guard(|| {
        if list.items.is_null() || list.count == 0 {
            return;
        }
        let items = Box::from_raw(std::ptr::slice_from_raw_parts_mut(list.items, list.count));
        for item in items.iter() {
            nexus_string_free(item.name);
            nexus_string_free(item.platform);
            nexus_string_free(item.host);
            nexus_string_free(item.fingerprint);
            nexus_string_free(item.capabilities);
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_decide_transfer(core: *mut NexusCore, transfer: *const NexusUuid, accept: c_int) -> NexusResult {
    guard(|| {
        if core.is_null() || transfer.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        from_result((*core).node.decide_transfer(uuid_from(&*transfer), accept != 0))
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_rename(core: *mut NexusCore, name: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match c_str(name) {
            Ok(name) => from_result((*core).node.rename(name)),
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_note_nearby(
    core: *mut NexusCore,
    device: *const NexusUuid,
    name: *const c_char,
    platform: *const c_char,
    fingerprint: *const c_char,
) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let name = match c_str(name) {
            Ok(value) => value.to_string(),
            Err(err) => return fail(err),
        };
        let platform = match c_str(platform) {
            Ok(value) => value.to_string(),
            Err(err) => return fail(err),
        };
        let fingerprint = if fingerprint.is_null() {
            String::new()
        } else {
            match c_str(fingerprint) {
                Ok(value) => value.to_string(),
                Err(err) => return fail(err),
            }
        };
        (*core).node.note_nearby(uuid_from(&*device), &name, &platform, &fingerprint);
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_presence_id(core: *mut NexusCore, out_id: *mut NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || out_id.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        *out_id = uuid_of((*core).node.presence_id());
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_resolve_presence(core: *mut NexusCore, seen: *const NexusUuid, out_id: *mut NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || seen.is_null() || out_id.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        *out_id = uuid_of((*core).node.resolve_presence(uuid_from(&*seen)));
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_connect_device(core: *mut NexusCore, device: *const NexusUuid, out_id: *mut NexusUuid) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() || out_id.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let id = uuid_from(&*device);
        #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
        if (*core).web_is_browser(id) {
            *out_id = uuid_of(id);
            return ok();
        }
        match (*core).node.connect_device(id) {
            Ok(id) => {
                *out_id = uuid_of(id);
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_note_nearby_at(
    core: *mut NexusCore,
    device: *const NexusUuid,
    name: *const c_char,
    platform: *const c_char,
    fingerprint: *const c_char,
    hosts: *const c_char,
    listen_port: u16,
    source: i32,
) -> NexusResult {
    guard(|| {
        if core.is_null() || device.is_null() {
            return fail(NexusError::InvalidArgument("null argument".into()));
        }
        let name = match c_str(name) {
            Ok(value) => value.to_string(),
            Err(err) => return fail(err),
        };
        let platform = match c_str(platform) {
            Ok(value) => value.to_string(),
            Err(err) => return fail(err),
        };
        let fingerprint = if fingerprint.is_null() {
            String::new()
        } else {
            match c_str(fingerprint) {
                Ok(value) => value.to_string(),
                Err(err) => return fail(err),
            }
        };
        let hosts = if hosts.is_null() {
            String::new()
        } else {
            match c_str(hosts) {
                Ok(value) => value.to_string(),
                Err(err) => return fail(err),
            }
        };
        let source = match SightSource::from_code(source) {
            Ok(source) => source,
            Err(err) => return fail(err),
        };
        (*core).node.note_observed(uuid_from(&*device), &name, &platform, &fingerprint, &hosts, listen_port, source);
        ok()
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_cancel_transfer(core: *mut NexusCore, transfer: *const NexusUuid) {
    guard(|| {
        if !core.is_null() && !transfer.is_null() {
            (*core).node.cancel_transfer(uuid_from(&*transfer));
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_set_save_dir(core: *mut NexusCore, path: *const c_char) -> NexusResult {
    guard(|| {
        if core.is_null() {
            return fail(NexusError::InvalidArgument("null core".into()));
        }
        match c_str(path) {
            Ok(path) => {
                (*core).node.set_save_dir(std::path::PathBuf::from(path));
                ok()
            }
            Err(err) => fail(err),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    #[test]
    fn media_open_callbacks_include_the_initiating_device() {
        unsafe extern "C" fn collect(event: *const NexusMediaC, output: *mut c_void) {
            let event = &*event;
            let events = &mut *output.cast::<Vec<(i32, Vec<u8>)>>();
            events.push((event.kind, std::slice::from_raw_parts(event.bytes, event.len).to_vec()));
        }

        let camera = Uuid::from_u128(1);
        let sound = Uuid::from_u128(2);
        let mut events: Vec<(i32, Vec<u8>)> = Vec::new();
        let callback = MediaCallback {
            function: collect,
            user_data: (&mut events as *mut Vec<(i32, Vec<u8>)>).cast(),
        };
        deliver_media(&callback, MediaNotice::Opened {
            device_id: camera, video: true, audio: true, max_width: 1920, max_height: 1080, max_fps: 60,
        });
        deliver_media(&callback, MediaNotice::StreamOpened { device_id: sound, sample_rate: 48000, channels: 2 });

        assert_eq!(events, [
            (NEXUS_MEDIA_OPENED, camera.as_bytes().to_vec()),
            (NEXUS_MEDIA_STREAM_OPENED, sound.as_bytes().to_vec()),
        ]);
    }

    #[test]
    fn c_layout_matches_the_csharp_wrapper() {
        assert_eq!(std::mem::offset_of!(NexusResult, message), 8);
        assert_eq!(std::mem::size_of::<NexusEventC>(), 144);
        assert_eq!(std::mem::offset_of!(NexusEventC, name), 40);
        assert_eq!(std::mem::offset_of!(NexusEventC, bytes_done), 80);
        assert_eq!(std::mem::offset_of!(NexusEventC, model), 112);
        assert_eq!(std::mem::offset_of!(NexusEventC, battery_percent), 136);
        assert_eq!(std::mem::size_of::<NexusPeer>(), 80);
        assert_eq!(std::mem::offset_of!(NexusPeer, port), 40);
        assert_eq!(std::mem::offset_of!(NexusPeer, fingerprint), 48);
        assert_eq!(std::mem::offset_of!(NexusPeer, bluetooth), 72);
        assert_eq!(std::mem::offset_of!(NexusPeer, lan), 76);
        assert_eq!(std::mem::size_of::<direct::NexusQuality>(), 36);
        assert_eq!(std::mem::offset_of!(direct::NexusQuality, rtt_ms), 24);
        assert_eq!(std::mem::offset_of!(direct::NexusQuality, resume_failures), 32);
    }

    #[test]
    fn quality_snapshot_crosses_the_c_abi() {
        unsafe {
            let (dir_a, a) = temp("ffi-quality-a");
            let (dir_b, b) = temp("ffi-quality-b");
            let mut port = 0u16;
            assert_eq!(nexus_core_start(b, &mut port).status, NEXUS_OK);
            let mut id = NexusUuid { bytes: [0; 16] };
            let host = CString::new("127.0.0.1").unwrap();
            assert_eq!(nexus_connect(a, host.as_ptr(), port, &mut id).status, NEXUS_OK);
            let mut quality = direct::NexusQuality::default();
            assert_eq!(direct::nexus_quality(a, &id, &mut quality).status, NEXUS_OK);
            assert_eq!(quality.session, 1);
            assert_eq!(quality.rtt_ms, -1);
            assert_eq!(quality.resumes, 0);
            assert_eq!(direct::nexus_quality_measure(a, &id, &mut quality).status, NEXUS_OK);
            assert_eq!(quality.session, 1);
            assert!(quality.rtt_ms >= 0, "rtt {}", quality.rtt_ms);
            let bad = direct::nexus_quality(a, ptr::null(), &mut quality);
            assert_eq!(bad.status, NEXUS_INVALID_ARGUMENT);
            nexus_string_free(bad.message);
            nexus_core_stop(b);
            finish(a);
            finish(b);
            let _ = std::fs::remove_dir_all(dir_a);
            let _ = std::fs::remove_dir_all(dir_b);
        }
    }

    /// Destroys a test core and takes its device key out of the keychain.
    unsafe fn finish(core: *mut NexusCore) {
        let id = (*core).node.identity().device_id.to_string();
        nexus_core_destroy(core);
        nexus_core::discard_device_key(&id);
    }

    unsafe fn temp(name: &str) -> (PathBuf, *mut NexusCore) {
        let dir = std::env::temp_dir().join(format!("nexus-ffi-{name}-{}", Uuid::new_v4()));
        std::fs::create_dir_all(dir.join("in")).unwrap();
        let data = CString::new(dir.to_str().unwrap()).unwrap();
        let device = CString::new(name).unwrap();
        let save = CString::new(dir.join("in").to_str().unwrap()).unwrap();
        let core = nexus_core_create(data.as_ptr(), device.as_ptr(), save.as_ptr(), 1, 1, 1);
        assert!(!core.is_null());
        (dir, core)
    }

    // The `miri_` tests touch no core, socket, or keychain, so `cargo +nightly miri test -p nexus-ffi miri_` runs
    // them: Miri reports a use after free, a double free, a leak, or a read past the end of what C was given.
    #[test]
    fn miri_a_string_list_comes_back_whole() {
        let names = vec!["file-transfer".to_string(), String::new(), "a\0b".to_string(), "буфер".to_string()];
        let list = string_list(names);
        assert_eq!(list.count, 4);
        unsafe {
            let items = std::slice::from_raw_parts(list.items, list.count);
            let read: Vec<&str> = items.iter().map(|item| CStr::from_ptr(*item).to_str().unwrap()).collect();
            assert_eq!(read, ["file-transfer", "", "ab", "буфер"]);
            nexus_string_list_free(list);
            nexus_string_list_free(string_list(Vec::new()));
            nexus_string_list_free(NexusStringList { items: ptr::null_mut(), count: 0 });
            nexus_string_free(ptr::null_mut());
        }
    }

    #[test]
    fn miri_a_peer_list_comes_back_whole() {
        let peer = |index: u128, bluetooth: bool| nexus_core::PeerInfo {
            device_id: Uuid::from_u128(index),
            name: format!("Mac {index}"),
            platform: "macos".into(),
            fingerprint: "ab".repeat(32),
            capabilities: vec!["file-transfer".into(), "clipboard-sync".into()],
            common: Vec::new(),
            host: "192.168.1.10".into(),
            port: 47620,
            endpoints: Vec::new(),
            bluetooth,
            lan: !bluetooth,
        };
        let peers = [peer(1, false), peer(2, true), peer(3, false)];
        let list = peer_list(&peers, &[1, 0, 2]);
        assert_eq!(list.count, 3);
        unsafe {
            let items = std::slice::from_raw_parts(list.items, list.count);
            assert_eq!(CStr::from_ptr(items[1].name).to_str().unwrap(), "Mac 2");
            assert_eq!(CStr::from_ptr(items[0].capabilities).to_str().unwrap(), "file-transfer,clipboard-sync");
            assert_eq!((items[0].trust, items[1].trust, items[2].trust), (1, 0, 2));
            assert_eq!((items[1].bluetooth, items[1].lan), (1, 0));
            nexus_peer_list_free(list);
            nexus_peer_list_free(peer_list(&[], &[]));
            nexus_peer_list_free(NexusPeerList { items: ptr::null_mut(), count: 0 });
        }
    }

    #[test]
    fn miri_a_pointer_packet_goes_through_c_and_back() {
        let id = [7u8; 16];
        let mut packet = [0u8; 40];
        unsafe {
            assert_eq!(pointer::nexus_pointer_encode(3, id.as_ptr(), 10, 20, 1920, 1080, 1, 1, -120, packet.as_mut_ptr()), NEXUS_OK);
            let (mut kind, mut x, mut y, mut width, mut height, mut down, mut scroll) = (0, 0, 0, 0, 0, 0, 0);
            let mut out_id = [0u8; 16];
            let mut button = 0u8;
            let mut decode = |len: usize| {
                pointer::nexus_pointer_decode(
                    packet.as_ptr(), len, &mut kind, out_id.as_mut_ptr(), &mut x, &mut y, &mut width, &mut height, &mut button, &mut down, &mut scroll,
                )
            };
            assert_eq!(decode(packet.len()), NEXUS_OK);
            // A short packet is refused without reading past the bytes C handed in.
            assert_eq!(decode(33), NEXUS_PROTOCOL);
            assert_eq!(decode(0), NEXUS_PROTOCOL);
            assert_eq!((kind, x, y, width, height, button, down, scroll), (3, 10, 20, 1920, 1080, 1, 1, -120));
            assert_eq!(out_id, id);
            assert_eq!(pointer::nexus_pointer_encode(3, ptr::null(), 0, 0, 0, 0, 0, 0, 0, packet.as_mut_ptr()), NEXUS_INVALID_ARGUMENT);
        }
    }

    #[test]
    fn a_nul_inside_a_text_is_left_out_not_the_whole_text() {
        assert_eq!(cstring("a\0b").to_str().unwrap(), "ab");
        assert_eq!(cstring("plain").to_str().unwrap(), "plain");
    }

    #[test]
    fn a_list_goes_to_c_with_its_exact_size() {
        let names: Vec<String> = (0..17).map(|index| format!("name-{index}")).collect();
        let items: Vec<*mut c_char> = names.iter().map(|name| cstring(name).into_raw()).collect();
        let (items, count) = into_c_list(items);
        assert_eq!(count, 17);
        unsafe { nexus_string_list_free(NexusStringList { items, count }) };
    }

    #[test]
    fn a_panic_inside_an_export_becomes_an_error() {
        let result: NexusResult = guard(|| panic!("inside the core"));
        assert_eq!(result.status, NEXUS_IO);
        unsafe {
            assert_eq!(CStr::from_ptr(result.message).to_str().unwrap(), INTERNAL_ERROR);
            nexus_string_free(result.message);
        }
        let port: u16 = guard(|| panic!("inside the core"));
        assert_eq!(port, 0);
    }

    #[test]
    fn create_destroy_string_and_stub() {
        unsafe {
            let (dir, core) = temp("solo");
            let mut text = ptr::null_mut();
            let identity = nexus_identity_text(core, &mut text);
            assert_eq!(identity.status, NEXUS_OK);
            assert!(!text.is_null());
            nexus_string_free(text);

            let mut list = NexusStringList { items: ptr::null_mut(), count: 0 };
            let caps = nexus_capabilities(core, &mut list);
            assert_eq!(caps.status, NEXUS_OK);
            assert_eq!(list.count, 1);
            let name = CStr::from_ptr(*list.items).to_str().unwrap();
            assert_eq!(name, "file-transfer");
            nexus_string_list_free(list);

            let feature = CString::new("activity-handoff").unwrap();
            let stub = nexus_call_feature(core, feature.as_ptr());
            assert_eq!(stub.status, NEXUS_UNSUPPORTED);
            assert!(!stub.message.is_null());
            nexus_string_free(stub.message);
            finish(core);
            let _ = std::fs::remove_dir_all(dir);
        }
    }

    #[test]
    fn two_cores_report_discovery_and_progress() {
        unsafe {
            let (dir_a, a) = temp("ffi-a");
            let (dir_b, b) = temp("ffi-b");
            let mut port = 0u16;
            assert_eq!(nexus_core_start(b, &mut port).status, NEXUS_OK);
            let seen = Arc::new(Mutex::new(Vec::new()));
            let seen_cb = Arc::clone(&seen);
            unsafe extern "C" fn on_event(event: *const NexusEventC, user: *mut c_void) {
                let seen = &*(user as *const Mutex<Vec<i32>>);
                seen.lock().unwrap().push((*event).kind);
            }
            let user = Arc::as_ptr(&seen_cb) as *mut c_void;
            nexus_set_event_callback(a, Some(on_event), user);
            let mut id = NexusUuid { bytes: [0; 16] };
            let host = CString::new("127.0.0.1").unwrap();
            assert_eq!(nexus_connect(a, host.as_ptr(), port, &mut id).status, NEXUS_OK);
            let file = dir_a.join("note.txt");
            std::fs::write(&file, b"ffi-bytes").unwrap();
            let path = CString::new(file.to_str().unwrap()).unwrap();
            let mut sha = ptr::null_mut();
            let sent = nexus_send_file(a, &id, path.as_ptr(), &mut sha);
            assert_eq!(sent.status, NEXUS_OK, "{}", CStr::from_ptr(sent.message).to_string_lossy());
            let saved = std::fs::read(dir_b.join("in").join("note.txt")).unwrap();
            assert_eq!(saved, b"ffi-bytes");
            nexus_string_free(sha);
            let start = std::time::Instant::now();
            loop {
                let kinds = seen.lock().unwrap().clone();
                if kinds.contains(&NEXUS_EVENT_DEVICE_FOUND) && kinds.contains(&NEXUS_EVENT_TRANSFER_PROGRESS) {
                    break;
                }
                if start.elapsed() > std::time::Duration::from_secs(2) {
                    panic!("events: {kinds:?}");
                }
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            nexus_set_event_callback(a, None, ptr::null_mut());
            nexus_core_stop(b);
            finish(a);
            finish(b);
            let _ = std::fs::remove_dir_all(dir_a);
            let _ = std::fs::remove_dir_all(dir_b);
        }
    }
}
