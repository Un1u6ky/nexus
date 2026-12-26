//! Feature messages: one NXS1 frame type (`FEATURE_MESSAGE`) carries the JSON of every feature in the
//! catalog that is not files, clipboard, camera, or microphone. The body always names its `feature`
//! and its `kind`. The schema lives here so every platform gets the same checks: a message that does
//! not fit its schema is not sent and not delivered.

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::error::ProtocolError;

mod phone;

/// Capability names that may appear in `feature`. The sender and the receiver both announce it.
pub const FEATURE_NAMES: &[&str] = &[
    "handoff",
    "notifications",
    "calls",
    "messages",
    "device-control",
    "media-control",
    "presence",
    "photos",
    "contacts",
    "calendar",
    "quiet-mode",
    "remote-input",
    // Desktop-to-desktop Nexus Web camera/microphone relay (the capability already named `camera`).
    "camera",
];

const MAX_ID: usize = 128;
const MAX_TEXT: usize = 60_000;
const MAX_PAGE: u32 = 200;
/// A thumbnail JPEG in base64. 40 000 bytes of JPEG fit with room for the rest of the frame.
const MAX_THUMB_B64: usize = 53_400;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FeatureEnvelope {
    pub feature: String,
    pub kind: String,
}

impl FeatureEnvelope {
    /// Old peers validate the kind before dispatch. Keep legacy messages usable
    /// without negotiating the extended phone schemas.
    pub fn extension(&self) -> Option<&'static str> {
        match (self.feature.as_str(), self.kind.as_str()) {
            (_, "error") | ("calls", "dial") | ("messages", "compose") => None,
            ("calls", _) => Some("calls-remote"),
            ("messages", _) => Some("messages-sync"),
            _ => None,
        }
    }
}

fn parse<T: DeserializeOwned>(bytes: &[u8]) -> Result<T, ProtocolError> {
    serde_json::from_slice(bytes).map_err(|_| ProtocolError::Malformed)
}

fn ensure(ok: bool) -> Result<(), ProtocolError> {
    if ok {
        Ok(())
    } else {
        Err(ProtocolError::Malformed)
    }
}

fn short(text: &str, max: usize) -> bool {
    text.len() <= max
}

fn id(text: &str) -> bool {
    !text.is_empty() && text.len() <= MAX_ID && !text.chars().any(char::is_control)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct HandoffOpen {
    url: Option<String>,
    text: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct NotificationPost {
    id: String,
    app: String,
    title: String,
    #[serde(default)]
    body: String,
    #[allow(dead_code)]
    time: u64,
    /// The phone can answer this notification with text (an Android reply action).
    #[serde(default)]
    #[allow(dead_code)]
    reply: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct NotificationDismiss {
    id: String,
}

/// A computer answers a phone's notification: the phone fills the app's own reply field with the text.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct NotificationReply {
    id: String,
    text: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CallDial {
    request_id: Option<String>,
    number: String,
    #[serde(default)]
    name: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MessageCompose {
    request_id: Option<String>,
    #[serde(default)]
    recipients: Vec<String>,
    #[serde(default)]
    body: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Command {
    action: String,
    #[serde(default)]
    value: Option<f64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ControlState {
    #[serde(default)]
    volume: Option<f64>,
    #[serde(default)]
    #[allow(dead_code)]
    muted: Option<bool>,
    #[serde(default)]
    actions: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PresenceState {
    state: String,
    #[allow(dead_code)]
    since: u64,
    /// Where a computer keeps the receiver next to its screen for the shared pointer, and when that was chosen
    /// (seconds since 1970). Optional: an older core skips unknown fields, so the message still passes there.
    pointer_side: Option<String>,
    #[allow(dead_code)]
    pointer_stamp: Option<u64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ListRequest {
    request_id: String,
    #[serde(default)]
    #[allow(dead_code)]
    offset: u32,
    limit: u32,
    #[serde(default)]
    query: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PageReply {
    request_id: String,
    #[allow(dead_code)]
    total: u32,
    #[allow(dead_code)]
    offset: u32,
    items: Vec<serde_json::Value>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PhotoItem {
    id: String,
    #[allow(dead_code)]
    created: u64,
    kind: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdsRequest {
    request_id: String,
    ids: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Thumb {
    request_id: String,
    id: String,
    jpeg: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Contact {
    id: String,
    name: String,
    #[serde(default)]
    phones: Vec<Labelled>,
    #[serde(default)]
    emails: Vec<Labelled>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Labelled {
    #[serde(default)]
    label: String,
    value: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CalendarRequest {
    request_id: String,
    from: u64,
    to: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CalendarReply {
    request_id: String,
    items: Vec<CalendarEvent>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CalendarEvent {
    id: String,
    title: String,
    start: u64,
    end: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ErrorReply {
    #[serde(default)]
    request_id: Option<String>,
    reason: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct QuietState {
    #[allow(dead_code)]
    on: bool,
    #[allow(dead_code)]
    since: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InputMove {
    dx: f32,
    dy: f32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InputButton {
    button: String,
    #[allow(dead_code)]
    down: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InputClick {
    button: String,
    count: u8,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InputText {
    text: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InputKey {
    key: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct InputState {
    #[allow(dead_code)]
    magnify: Option<bool>,
    #[allow(dead_code)]
    spaces: Option<bool>,
    #[allow(dead_code)]
    window_switcher: Option<bool>,
    #[allow(dead_code)]
    enabled: bool,
    #[serde(default)]
    actions: Vec<String>,
}

/// The largest pointer step or scroll in one message, in phone points. The phone adds up what it saw in
/// one sixtieth of a second, so a real swipe stays far below it.
const MAX_INPUT_STEP: f32 = 4000.0;
/// The most text one `text` message types: a pasted paragraph, not a document.
const MAX_INPUT_TEXT: usize = 1024;
const INPUT_BUTTONS: &[&str] = &["left", "right", "middle"];
/// Only Enter and Backspace: no shortcuts, no Control-Alt-Delete.
const INPUT_KEYS: &[&str] = &["enter", "backspace"];
const INPUT_ACTIONS: &[&str] = &["move", "button", "click", "scroll", "text", "key"];

fn step(value: f32) -> bool {
    value.is_finite() && value.abs() <= MAX_INPUT_STEP
}

fn url_allowed(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    url.len() <= 8 * 1024
        && !url.chars().any(char::is_control)
        && ["http://", "https://", "mailto:", "tel:", "sms:"].iter().any(|scheme| lower.starts_with(scheme))
}

fn number_allowed(number: &str) -> bool {
    let digits = number.chars().filter(|ch| ch.is_ascii_digit()).count();
    !number.is_empty()
        && number.len() <= 64
        && digits > 0
        && number.chars().all(|ch| ch.is_ascii_digit() || " +-().*#,;".contains(ch))
}

const CONTROL_ACTIONS: &[&str] = &["lock", "sleep", "display-sleep", "shutdown", "volume-up", "volume-down", "mute", "set-volume"];
const MEDIA_ACTIONS: &[&str] = &["play-pause", "next", "previous"];

fn check_list(bytes: &[u8]) -> Result<(), ProtocolError> {
    let body: ListRequest = parse(bytes)?;
    ensure(id(&body.request_id) && body.limit >= 1 && body.limit <= MAX_PAGE && body.query.as_deref().is_none_or(|q| short(q, 256)))
}

fn check_error(bytes: &[u8]) -> Result<(), ProtocolError> {
    let body: ErrorReply = parse(bytes)?;
    ensure(body.request_id.as_deref().is_none_or(id) && !body.reason.is_empty() && short(&body.reason, 512))
}

/// Checks a feature message against its schema and returns its envelope.
pub fn check_feature(bytes: &[u8]) -> Result<FeatureEnvelope, ProtocolError> {
    if bytes.len() > crate::MAX_CONTROL as usize {
        return Err(ProtocolError::TooLarge);
    }
    let envelope: FeatureEnvelope = parse(bytes)?;
    ensure(FEATURE_NAMES.contains(&envelope.feature.as_str()))?;
    if envelope.kind == "error" {
        check_error(bytes)?;
        return Ok(envelope);
    }
    match (envelope.feature.as_str(), envelope.kind.as_str()) {
        ("handoff", "open") => {
            let body: HandoffOpen = parse(bytes)?;
            match (body.url, body.text) {
                (Some(url), None) => ensure(url_allowed(&url))?,
                (None, Some(text)) => ensure(!text.is_empty() && short(&text, MAX_TEXT))?,
                _ => return Err(ProtocolError::Malformed),
            }
        }
        ("notifications", "post") => {
            let body: NotificationPost = parse(bytes)?;
            ensure(id(&body.id) && short(&body.app, 128) && !body.title.is_empty() && short(&body.title, 256) && short(&body.body, 4096))?;
        }
        ("notifications", "dismiss") => {
            let body: NotificationDismiss = parse(bytes)?;
            ensure(id(&body.id))?;
        }
        ("notifications", "reply") => {
            let body: NotificationReply = parse(bytes)?;
            ensure(id(&body.id) && !body.text.trim().is_empty() && short(&body.text, 4096))?;
        }
        ("calls", "dial") => {
            let body: CallDial = parse(bytes)?;
            ensure(body.request_id.as_deref().is_none_or(id) && number_allowed(&body.number) && body.name.as_deref().is_none_or(|n| short(n, 128)))?;
        }
        ("messages", "compose") => {
            let body: MessageCompose = parse(bytes)?;
            ensure(
                body.request_id.as_deref().is_none_or(id)
                    && body.recipients.len() <= 20
                    && body.recipients.iter().all(|r| number_allowed(r) || (r.contains('@') && short(r, 128)))
                    && short(&body.body, 4096)
                    && (!body.recipients.is_empty() || !body.body.is_empty()),
            )?;
        }
        ("calls" | "messages", _) => phone::check(&envelope, bytes)?,
        ("device-control", "command") => {
            let body: Command = parse(bytes)?;
            ensure(CONTROL_ACTIONS.contains(&body.action.as_str()))?;
            if body.action == "set-volume" {
                ensure(body.value.is_some_and(|v| (0.0..=1.0).contains(&v)))?;
            }
        }
        ("device-control", "state-request") => {}
        ("device-control", "state") => {
            let body: ControlState = parse(bytes)?;
            ensure(
                body.volume.is_none_or(|v| (0.0..=1.0).contains(&v))
                    && body.actions.iter().all(|a| CONTROL_ACTIONS.contains(&a.as_str()) || MEDIA_ACTIONS.contains(&a.as_str())),
            )?;
        }
        ("media-control", "command") => {
            let body: Command = parse(bytes)?;
            ensure(MEDIA_ACTIONS.contains(&body.action.as_str()))?;
        }
        ("presence", "state") => {
            let body: PresenceState = parse(bytes)?;
            ensure(["active", "idle", "locked", "background"].contains(&body.state.as_str()))?;
            ensure(body.pointer_side.as_deref().is_none_or(|side| ["automatic", "left", "right"].contains(&side)))?;
        }
        ("quiet-mode", "state") => {
            let _: QuietState = parse(bytes)?;
        }
        ("quiet-mode", "state-request") => {}
        ("remote-input", "move" | "scroll") => {
            let body: InputMove = parse(bytes)?;
            ensure(step(body.dx) && step(body.dy))?;
        }
        ("remote-input", "button") => {
            let body: InputButton = parse(bytes)?;
            ensure(INPUT_BUTTONS.contains(&body.button.as_str()))?;
        }
        ("remote-input", "click") => {
            let body: InputClick = parse(bytes)?;
            ensure(INPUT_BUTTONS.contains(&body.button.as_str()) && (1..=2).contains(&body.count))?;
        }
        ("remote-input", "text") => {
            let body: InputText = parse(bytes)?;
            ensure(!body.text.is_empty() && short(&body.text, MAX_INPUT_TEXT) && !body.text.chars().any(char::is_control))?;
        }
        ("remote-input", "magnify") => {
            #[derive(Deserialize)]
            struct Magnify {
                scale: f32,
            }
            let body: Magnify = parse(bytes)?;
            ensure((0.5..=2.0).contains(&body.scale))?;
        }
        ("remote-input", "magnify-end") => {}
        ("remote-input", "zoom") => {
            #[derive(Deserialize)]
            struct Zoom {
                #[allow(dead_code)]
                increase: bool,
            }
            let _: Zoom = parse(bytes)?;
        }
        ("remote-input", "space") => {
            #[derive(Deserialize)]
            struct Space { direction: String }
            let body: Space = parse(bytes)?;
            ensure(matches!(body.direction.as_str(), "previous" | "next"))?;
        }
        ("remote-input", "window-switch") => {
            #[derive(Deserialize)]
            struct WindowSwitch {
                action: String,
            }
            let body: WindowSwitch = parse(bytes)?;
            ensure(matches!(body.action.as_str(), "next" | "previous" | "hold" | "commit" | "cancel"))?;
        }
        ("remote-input", "key") => {
            let body: InputKey = parse(bytes)?;
            ensure(INPUT_KEYS.contains(&body.key.as_str()))?;
        }
        ("remote-input", "state") => {
            let body: InputState = parse(bytes)?;
            ensure(body.actions.len() <= INPUT_ACTIONS.len() && body.actions.iter().all(|a| INPUT_ACTIONS.contains(&a.as_str())))?;
        }
        ("remote-input", "state-request" | "release") => {}
        ("camera", "web-open") => {
            #[derive(Deserialize)]
            #[serde(rename_all = "camelCase")]
            struct WebMediaOpen {
                #[serde(default)]
                camera: bool,
                #[serde(default)]
                microphone: bool,
            }
            let body: WebMediaOpen = parse(bytes)?;
            ensure(body.camera || body.microphone)?;
        }
        ("camera", "web-stop") => {}
        ("photos" | "contacts", "list") => check_list(bytes)?,
        ("photos", "items") => {
            let body: PageReply = parse(bytes)?;
            ensure(id(&body.request_id) && body.items.len() <= MAX_PAGE as usize)?;
            for item in body.items {
                let item: PhotoItem = serde_json::from_value(item).map_err(|_| ProtocolError::Malformed)?;
                ensure(id(&item.id) && ["photo", "video", "live"].contains(&item.kind.as_str()))?;
            }
        }
        ("photos", "thumbs") | ("photos", "fetch") => {
            let body: IdsRequest = parse(bytes)?;
            ensure(id(&body.request_id) && !body.ids.is_empty() && body.ids.len() <= 60 && body.ids.iter().all(|i| id(i)))?;
        }
        ("photos", "thumb") => {
            let body: Thumb = parse(bytes)?;
            ensure(id(&body.request_id) && id(&body.id) && !body.jpeg.is_empty() && body.jpeg.len() <= MAX_THUMB_B64)?;
        }
        ("contacts", "items") => {
            let body: PageReply = parse(bytes)?;
            ensure(id(&body.request_id) && body.items.len() <= MAX_PAGE as usize)?;
            for item in body.items {
                let item: Contact = serde_json::from_value(item).map_err(|_| ProtocolError::Malformed)?;
                ensure(
                    id(&item.id)
                        && short(&item.name, 256)
                        && item.phones.len() <= 16
                        && item.emails.len() <= 16
                        && item.phones.iter().chain(item.emails.iter()).all(|l| short(&l.label, 64) && !l.value.is_empty() && short(&l.value, 256)),
                )?;
            }
        }
        ("calendar", "list") => {
            let body: CalendarRequest = parse(bytes)?;
            ensure(id(&body.request_id) && body.to > body.from && body.to - body.from <= 62 * 24 * 3600)?;
        }
        ("calendar", "items") => {
            let body: CalendarReply = parse(bytes)?;
            ensure(id(&body.request_id) && body.items.len() <= 500)?;
            for item in body.items {
                ensure(id(&item.id) && short(&item.title, 512) && item.end >= item.start)?;
            }
        }
        _ => return Err(ProtocolError::Malformed),
    }
    Ok(envelope)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{decode_message, encode_message, try_decode, ProtocolMessage};

    fn round(json: &str) -> ProtocolMessage {
        let bytes = encode_message(&ProtocolMessage::Feature(json.as_bytes().to_vec())).expect("encode");
        let (frame, _) = try_decode(&bytes).expect("decode").expect("frame");
        decode_message(&frame).expect("message")
    }

    #[test]
    fn every_feature_round_trips() {
        let samples = [
            r#"{"feature":"handoff","kind":"open","url":"https://example.com/a?b=1"}"#,
            r#"{"feature":"handoff","kind":"open","text":"hello"}"#,
            r#"{"feature":"notifications","kind":"post","id":"n1","app":"Nexus","title":"Build","body":"done","time":1}"#,
            r#"{"feature":"notifications","kind":"dismiss","id":"n1"}"#,
            r#"{"feature":"notifications","kind":"post","id":"n2","app":"Chat","title":"Anna","body":"Hi","time":1,"reply":true}"#,
            r#"{"feature":"notifications","kind":"reply","id":"n2","text":"On my way"}"#,
            r#"{"feature":"calls","kind":"dial","number":"+31 (20) 555-0100","name":"Anna"}"#,
            r#"{"feature":"messages","kind":"compose","recipients":["+31205550100"],"body":"On my way"}"#,
            r#"{"feature":"calls","kind":"dial","requestId":"r","number":"+31205550100"}"#,
            r#"{"feature":"calls","kind":"state","callId":"c","state":"ringing","direction":"incoming","number":"","name":"Anna","app":"Phone","since":1,"actions":["answer","decline"]}"#,
            r#"{"feature":"calls","kind":"command","requestId":"r","callId":"c","action":"keypad","value":"*"}"#,
            r#"{"feature":"calls","kind":"result","requestId":"r","ok":false,"error":"unavailable"}"#,
            r#"{"feature":"calls","kind":"history-request","requestId":"r","limit":200}"#,
            r#"{"feature":"calls","kind":"history","requestId":"r","cursor":"1:2","items":[{"id":"3:4","number":"123","direction":"outgoing","missed":false,"time":10,"duration":5}]}"#,
            r#"{"feature":"calls","kind":"changed","scope":"history"}"#,
            r#"{"feature":"calls","kind":"state-request"}"#,
            r#"{"feature":"messages","kind":"threads-request","requestId":"r","limit":100}"#,
            r#"{"feature":"messages","kind":"threads","requestId":"r","items":[{"threadId":"7","address":"123","body":"Hi","time":10,"unread":2}]}"#,
            r#"{"feature":"messages","kind":"thread-request","requestId":"r","threadId":"7","before":"10:3","limit":100}"#,
            r#"{"feature":"messages","kind":"thread","requestId":"r","threadId":"7","items":[{"messageId":"4","address":"123","body":"Hi","time":11,"direction":"incoming"}]}"#,
            r#"{"feature":"messages","kind":"incoming","threadId":"7","message":{"messageId":"5","address":"123","body":"Yo","time":12,"direction":"incoming"}}"#,
            r#"{"feature":"messages","kind":"send","requestId":"r","recipients":["+3120"],"body":"Hi"}"#,
            r#"{"feature":"messages","kind":"status","requestId":"r","messageId":"r","state":"delivered"}"#,
            r#"{"feature":"device-control","kind":"command","action":"set-volume","value":0.5}"#,
            r#"{"feature":"device-control","kind":"command","action":"shutdown"}"#,
            r#"{"feature":"device-control","kind":"state-request"}"#,
            r#"{"feature":"device-control","kind":"state","volume":0.25,"muted":false,"actions":["lock","play-pause"]}"#,
            r#"{"feature":"media-control","kind":"command","action":"next"}"#,
            r#"{"feature":"presence","kind":"state","state":"locked","since":5}"#,
            r#"{"feature":"presence","kind":"state","state":"active","since":5,"pointerSide":"left","pointerStamp":1796000000}"#,
            r#"{"feature":"photos","kind":"list","requestId":"r","offset":0,"limit":200}"#,
            r#"{"feature":"photos","kind":"items","requestId":"r","total":1,"offset":0,"items":[{"id":"A/L0/001","created":1,"kind":"photo","w":4032,"h":3024}]}"#,
            r#"{"feature":"photos","kind":"thumbs","requestId":"r","ids":["A/L0/001"]}"#,
            r#"{"feature":"photos","kind":"thumb","requestId":"r","id":"A/L0/001","jpeg":"/9j/4AAQ"}"#,
            r#"{"feature":"photos","kind":"fetch","requestId":"r","ids":["A/L0/001"]}"#,
            r#"{"feature":"contacts","kind":"list","requestId":"r","offset":0,"limit":50,"query":"an"}"#,
            r#"{"feature":"contacts","kind":"items","requestId":"r","total":1,"offset":0,"items":[{"id":"c","name":"Anna","phones":[{"label":"mobile","value":"+3120"}],"emails":[]}]}"#,
            r#"{"feature":"calendar","kind":"list","requestId":"r","from":0,"to":86400}"#,
            r#"{"feature":"calendar","kind":"items","requestId":"r","items":[{"id":"e","title":"Lunch","start":10,"end":20,"allDay":false}]}"#,
            r#"{"feature":"contacts","kind":"error","requestId":"r","reason":"disabled"}"#,
            r#"{"feature":"quiet-mode","kind":"state","on":true,"since":5}"#,
            r#"{"feature":"quiet-mode","kind":"state-request"}"#,
            r#"{"feature":"remote-input","kind":"move","dx":12.5,"dy":-3}"#,
            r#"{"feature":"remote-input","kind":"button","button":"middle","down":true}"#,
            r#"{"feature":"remote-input","kind":"click","button":"left","count":2}"#,
            r#"{"feature":"remote-input","kind":"scroll","dx":0,"dy":-40}"#,
            r#"{"feature":"remote-input","kind":"text","text":"Привет, world"}"#,
            r#"{"feature":"remote-input","kind":"magnify","scale":1.25}"#,
            r#"{"feature":"remote-input","kind":"magnify-end"}"#,
            r#"{"feature":"remote-input","kind":"zoom","increase":true}"#,
            r#"{"feature":"remote-input","kind":"state","enabled":true,"actions":["move"],"magnify":true}"#,
            r#"{"feature":"remote-input","kind":"space","direction":"next"}"#,
            r#"{"feature":"remote-input","kind":"space","direction":"previous"}"#,
            r#"{"feature":"remote-input","kind":"state","enabled":true,"windowSwitcher":true}"#,
            r#"{"feature":"remote-input","kind":"window-switch","action":"next"}"#,
            r#"{"feature":"remote-input","kind":"window-switch","action":"previous"}"#,
            r#"{"feature":"remote-input","kind":"window-switch","action":"hold"}"#,
            r#"{"feature":"remote-input","kind":"window-switch","action":"commit"}"#,
            r#"{"feature":"remote-input","kind":"window-switch","action":"cancel"}"#,
            r#"{"feature":"remote-input","kind":"key","key":"backspace"}"#,
            r#"{"feature":"remote-input","kind":"state-request"}"#,
            r#"{"feature":"remote-input","kind":"state","enabled":true,"actions":["move","text"]}"#,
            r#"{"feature":"remote-input","kind":"release"}"#,
            r#"{"feature":"remote-input","kind":"error","reason":"disabled"}"#,
            r#"{"feature":"camera","kind":"web-open","camera":true,"microphone":true}"#,
            r#"{"feature":"camera","kind":"web-stop"}"#,
        ];
        for sample in samples {
            assert_eq!(round(sample), ProtocolMessage::Feature(sample.as_bytes().to_vec()), "{sample}");
        }
    }

    #[test]
    fn a_message_outside_its_schema_is_refused() {
        let bad = [
            r#"{"feature":"handoff","kind":"open","url":"file:///etc/passwd"}"#,
            r#"{"feature":"handoff","kind":"open","url":"javascript:alert(1)"}"#,
            r#"{"feature":"handoff","kind":"open"}"#,
            r#"{"feature":"calls","kind":"dial","number":"abc"}"#,
            r#"{"feature":"calls","kind":"state","callId":"c","state":"unknown","direction":"incoming","number":"","since":1,"actions":[]}"#,
            r#"{"feature":"calls","kind":"command","requestId":"r","callId":"c","action":"answer","value":"yes"}"#,
            r#"{"feature":"calls","kind":"command","requestId":"r","callId":"c","action":"keypad","value":"**"}"#,
            r#"{"feature":"calls","kind":"result","requestId":"r","ok":true,"error":"no"}"#,
            r#"{"feature":"calls","kind":"history-request","requestId":"r","limit":201}"#,
            r#"{"feature":"calls","kind":"history","requestId":"r","items":[{"id":"i","number":"1","direction":"sideways","missed":false,"time":1,"duration":0}]}"#,
            r#"{"feature":"calls","kind":"ringing","callId":"c","state":"active","direction":"incoming","number":"","since":1,"actions":[]}"#,
            r#"{"feature":"calls","kind":"changed","scope":"threads"}"#,
            r#"{"feature":"messages","kind":"incoming","threadId":"7","message":{"messageId":"5","address":"123","body":"Yo","time":12,"direction":"outgoing"}}"#,
            r#"{"feature":"messages","kind":"send","requestId":"r","recipients":["1","2"],"body":"Hi"}"#,
            r#"{"feature":"messages","kind":"send","requestId":"r","recipients":["1"],"body":"  "}"#,
            r#"{"feature":"messages","kind":"status","requestId":"r","messageId":"r","state":"delivered","error":"x"}"#,
            r#"{"feature":"messages","kind":"thread-request","requestId":"r","threadId":"7","cursor":"1:2","limit":10}"#,
            r#"{"feature":"notifications","kind":"reply","id":"n2","text":"  "}"#,
            r#"{"feature":"notifications","kind":"reply","text":"hi"}"#,
            r#"{"feature":"device-control","kind":"command","action":"reboot"}"#,
            r#"{"feature":"device-control","kind":"command","action":"set-volume","value":3}"#,
            r#"{"feature":"photos","kind":"list","requestId":"r","limit":5000}"#,
            r#"{"feature":"unknown","kind":"x"}"#,
            r#"{"feature":"presence","kind":"state","state":"asleep","since":1}"#,
            r#"{"feature":"presence","kind":"state","state":"active","since":1,"pointerSide":"up","pointerStamp":1}"#,
            r#"{"feature":"quiet-mode","kind":"state","on":"yes","since":1}"#,
            r#"{"feature":"remote-input","kind":"move","dx":99999,"dy":0}"#,
            r#"{"feature":"remote-input","kind":"move","dx":1}"#,
            r#"{"feature":"remote-input","kind":"button","button":"back","down":true}"#,
            r#"{"feature":"remote-input","kind":"click","button":"left","count":3}"#,
            r#"{"feature":"remote-input","kind":"text","text":""}"#,
            r#"{"feature":"remote-input","kind":"text","text":"a\u0003b"}"#,
            r#"{"feature":"remote-input","kind":"magnify","scale":0.1}"#,
            r#"{"feature":"remote-input","kind":"magnify","scale":3}"#,
            r#"{"feature":"remote-input","kind":"magnify"}"#,
            r#"{"feature":"remote-input","kind":"zoom","increase":"true"}"#,
            r#"{"feature":"remote-input","kind":"zoom"}"#,
            r#"{"feature":"remote-input","kind":"space","direction":"up"}"#,
            r#"{"feature":"remote-input","kind":"space"}"#,
            r#"{"feature":"remote-input","kind":"window-switch"}"#,
            r#"{"feature":"remote-input","kind":"window-switch","action":"enter"}"#,
            r#"{"feature":"remote-input","kind":"state","enabled":true,"windowSwitcher":"true"}"#,
            r#"{"feature":"remote-input","kind":"key","key":"delete"}"#,
            r#"{"feature":"remote-input","kind":"key","key":"ctrl+alt+delete"}"#,
            r#"{"feature":"remote-input","kind":"state","enabled":true,"actions":["shutdown"]}"#,
            r#"{"feature":"remote-input","kind":"wiggle"}"#,
            r#"not json"#,
        ];
        for sample in bad {
            assert!(check_feature(sample.as_bytes()).is_err(), "{sample}");
            assert!(encode_message(&ProtocolMessage::Feature(sample.as_bytes().to_vec())).is_err(), "{sample}");
        }
    }

    #[test]
    fn phone_extensions_need_their_own_capability() {
        let old = check_feature(br#"{"feature":"calls","kind":"dial","number":"123"}"#).unwrap();
        assert_eq!(old.extension(), None);
        let old_reply = check_feature(br#"{"feature":"messages","kind":"result","requestId":"r","ok":true}"#).unwrap();
        assert_eq!(old_reply.extension(), Some("messages-sync"));
        let command = check_feature(br#"{"feature":"calls","kind":"command","requestId":"r","callId":"c","action":"end"}"#).unwrap();
        assert_eq!(command.extension(), Some("calls-remote"));
        let long = format!(r#"{{"feature":"messages","kind":"send","requestId":"r","recipients":["1"],"body":"{}"}}"#, "a".repeat(4097));
        assert!(check_feature(long.as_bytes()).is_err());
    }

    #[test]
    fn remote_input_text_has_a_limit() {
        let long = format!(r#"{{"feature":"remote-input","kind":"text","text":"{}"}}"#, "a".repeat(MAX_INPUT_TEXT + 1));
        assert!(check_feature(long.as_bytes()).is_err());
        let fits = format!(r#"{{"feature":"remote-input","kind":"text","text":"{}"}}"#, "a".repeat(MAX_INPUT_TEXT));
        assert!(check_feature(fits.as_bytes()).is_ok());
    }

    #[test]
    fn a_stream_open_round_trips() {
        let open = ProtocolMessage::StreamOpen(crate::StreamOpenBody { version: 1, sample_rate: 48_000, channels: 2 });
        let bytes = encode_message(&open).expect("encode");
        let (frame, _) = try_decode(&bytes).expect("decode").expect("frame");
        assert_eq!(decode_message(&frame).expect("message"), open);
    }
}
