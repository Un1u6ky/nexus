use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum NexusEvent {
    DeviceFound {
        device_id: Uuid,
        name: String,
        platform: String,
    },
    DeviceUpdated {
        device_id: Uuid,
        name: String,
    },
    DeviceLost {
        device_id: Uuid,
    },
    /// Another device asks to pair. `code` is the six digits its screen shows too.
    PairingRequested {
        device_id: Uuid,
        name: String,
        platform: String,
        fingerprint: String,
        code: String,
    },
    /// This device asked to pair and the other side is asking its person. Show `code` until the pairing ends.
    PairingCode {
        device_id: Uuid,
        name: String,
        platform: String,
        code: String,
    },
    PairingCompleted {
        device_id: Uuid,
    },
    PairingRejected {
        device_id: Uuid,
    },
    CapabilityChanged {
        device_id: Uuid,
        common: Vec<String>,
    },
    TrustChanged {
        device_id: Uuid,
        state: String,
    },
    TransferRequested {
        device_id: Uuid,
        /// The sender's name as it said in its HELLO. A device never confirmed here may not be in the list.
        device_name: String,
        transfer_id: Uuid,
        name: String,
        bytes: u64,
    },
    TransferStarted {
        transfer_id: Uuid,
        name: String,
    },
    TransferProgress {
        /// The device on the other end, so a transfer it sent without asking still has its name.
        device_id: Uuid,
        transfer_id: Uuid,
        name: String,
        bytes_done: u64,
        bytes_total: u64,
        speed_bps: u64,
        eta_ms: i64,
    },
    TransferCompleted {
        transfer_id: Uuid,
        sha256: String,
        /// Where a received transfer was saved: one path per top-level file or folder. Empty for a sent one.
        paths: Vec<String>,
    },
    TransferFailed {
        transfer_id: Uuid,
        message: String,
    },
    TransferCancelled {
        transfer_id: Uuid,
    },
    /// Files dragged over with Shared pointer are stored and can be dropped. The paths are the dragged items.
    DragFilesReady {
        device_id: Uuid,
        drag_id: Uuid,
        paths: Vec<String>,
    },
    Error {
        message: String,
    },
    ClipboardReceived {
        device_id: Uuid,
        text: String,
    },
    ClipboardImageReceived {
        device_id: Uuid,
        path: String,
    },
    DeviceStatusRequested {
        device_id: Uuid,
    },
    /// A Find device packet came over the LAN session. The app opens it like one from Bluetooth.
    FindReceived {
        device_id: Uuid,
        packet: Vec<u8>,
    },
    DeviceStatus {
        device_id: Uuid,
        model: String,
        system: String,
        battery_state: String,
        battery_percent: Option<u8>,
    },
    /// A feature message from a trusted device that announced the feature. `json` already fits its schema.
    FeatureReceived {
        device_id: Uuid,
        feature: String,
        json: String,
    },
    /// A browser sent a validated remote-input message (or start/stop/release controls). Nexus Web only.
    WebInput {
        json: String,
    },
    /// A browser asked to accept or stop its camera/microphone as this computer's source. Nexus Web only.
    WebMedia {
        json: String,
    },
    /// A browser asked to start or stop the computer's sound stream. `action` is `start` or `stop`.
    WebSound {
        action: String,
    },
    /// A browser asked for the screen: start, stop, keyframe, quality, or receiver stats. Nexus Web only.
    WebScreen {
        json: String,
    },
}
