//! Additional schemas negotiated by calls-remote and messages-sync.
use super::{ensure, id, number_allowed, parse, short, FeatureEnvelope, ProtocolError, MAX_PAGE};
use serde::Deserialize;

const ACTIONS: &[&str] = &[
    "answer", "decline", "end", "hold", "resume", "mute", "keypad",
];

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Direction {
    Incoming,
    Outgoing,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Delivery {
    Sent,
    Delivered,
    Failed,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Call {
    call_id: String,
    state: String,
    #[serde(rename = "direction")]
    _direction: Direction,
    number: String,
    name: Option<String>,
    app: Option<String>,
    since: u64,
    actions: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Command {
    request_id: String,
    call_id: String,
    action: String,
    value: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Query {
    request_id: String,
    cursor: Option<String>,
    before: Option<String>,
    thread_id: Option<String>,
    limit: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Page<T> {
    request_id: String,
    cursor: Option<String>,
    thread_id: Option<String>,
    #[serde(rename = "reset")]
    _reset: Option<bool>,
    items: Vec<T>,
}

#[derive(Deserialize)]
struct Entry {
    id: String,
    number: String,
    name: Option<String>,
    #[serde(rename = "direction")]
    _direction: Direction,
    #[serde(rename = "missed")]
    _missed: bool,
    time: u64,
    duration: u32,
    sim: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Thread {
    thread_id: String,
    address: String,
    name: Option<String>,
    body: String,
    time: u64,
    unread: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Sms {
    message_id: String,
    address: String,
    body: String,
    time: u64,
    #[serde(rename = "direction")]
    _direction: Direction,
    #[serde(rename = "state")]
    _state: Option<Delivery>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Incoming {
    thread_id: String,
    message: Sms,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Send {
    request_id: String,
    thread_id: Option<String>,
    recipients: Vec<String>,
    body: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Reply {
    request_id: Option<String>,
    ok: Option<bool>,
    error: Option<String>,
    state: Option<Delivery>,
    message_id: Option<String>,
}

#[derive(Deserialize)]
struct Change {
    scope: String,
}

fn label(s: &Option<String>) -> bool {
    s.as_deref().is_none_or(|s| short(s, 256))
}

// Keep dates within the range of the desktop date/time APIs.
fn timestamp(ms: u64) -> bool {
    ms <= 253_402_300_799_999
}

fn caller(number: &str) -> bool {
    number.is_empty() || number_allowed(number)
}

fn sms(item: &Sms) -> bool {
    // SMS senders include alphanumeric service names. They are never dial targets.
    id(&item.message_id) && id(&item.address) && short(&item.body, 4096) && timestamp(item.time)
}

fn page<T: serde::de::DeserializeOwned>(
    bytes: &[u8],
    thread: bool,
    valid: impl Fn(&T) -> bool,
) -> Result<(), ProtocolError> {
    let p: Page<T> = parse(bytes)?;
    ensure(
        id(&p.request_id)
            && p.cursor.as_deref().is_none_or(id)
            && p.thread_id.as_deref().map_or(!thread, |s| thread && id(s))
            && p.items.len() <= MAX_PAGE as usize
            && p.items.iter().all(valid),
    )
}

pub(super) fn check(envelope: &FeatureEnvelope, bytes: &[u8]) -> Result<(), ProtocolError> {
    let kind = envelope.kind.as_str();
    match (envelope.feature.as_str(), kind) {
        ("calls", "state-request") => Ok(()),
        ("calls", "state" | "ringing" | "ended") => {
            let c: Call = parse(bytes)?;
            ensure(
                id(&c.call_id)
                    && matches!(
                        c.state.as_str(),
                        "idle" | "ringing" | "dialing" | "active" | "held" | "ended"
                    )
                    && (kind == "state" || kind == c.state)
                    && caller(&c.number)
                    && label(&c.name)
                    && label(&c.app)
                    && timestamp(c.since)
                    && c.actions.len() <= ACTIONS.len()
                    && c.actions.iter().all(|a| ACTIONS.contains(&a.as_str())),
            )
        }
        ("calls", "command") => {
            let c: Command = parse(bytes)?;
            ensure(id(&c.request_id) && id(&c.call_id))?;
            ensure(match (c.action.as_str(), c.value.as_deref()) {
                ("keypad", Some(key)) => key.len() == 1 && "0123456789*#ABCD".contains(key),
                ("mute", Some("true" | "false")) => true,
                ("dial", Some(number)) => number_allowed(number),
                ("keypad", _) => false,
                (action, None) => ACTIONS.contains(&action),
                _ => false,
            })
        }
        ("calls", "history-request") | ("messages", "threads-request" | "thread-request") => {
            let q: Query = parse(bytes)?;
            ensure(id(&q.request_id) && (1..=MAX_PAGE).contains(&q.limit))?;
            if kind == "thread-request" {
                ensure(
                    q.thread_id.as_deref().is_some_and(id)
                        && q.before.as_deref().is_none_or(id)
                        && q.cursor.is_none(),
                )
            } else {
                ensure(
                    q.cursor.as_deref().is_none_or(id)
                        && q.before.is_none()
                        && q.thread_id.is_none(),
                )
            }
        }
        ("calls", "history") => page(bytes, false, |e: &Entry| {
            id(&e.id)
                && caller(&e.number)
                && label(&e.name)
                && label(&e.sim)
                && timestamp(e.time)
                && e.duration <= i32::MAX as u32
        }),
        ("messages", "threads") => page(bytes, false, |t: &Thread| {
            id(&t.thread_id)
                && id(&t.address)
                && label(&t.name)
                && short(&t.body, 4096)
                && timestamp(t.time)
                && t.unread <= i32::MAX as u32
        }),
        ("messages", "thread") => page(bytes, true, sms),
        ("messages", "incoming") => {
            let item: Incoming = parse(bytes)?;
            ensure(
                id(&item.thread_id)
                    && matches!(item.message._direction, Direction::Incoming)
                    && sms(&item.message),
            )
        }
        ("messages", "send") => {
            let s: Send = parse(bytes)?;
            ensure(
                id(&s.request_id)
                    && s.thread_id.as_deref().is_none_or(id)
                    && s.recipients.len() == 1
                    && number_allowed(&s.recipients[0])
                    && !s.body.trim().is_empty()
                    && short(&s.body, 4096),
            )
        }
        ("calls", "result") | ("messages", "result" | "status") => {
            let r: Reply = parse(bytes)?;
            ensure(
                r.error
                    .as_deref()
                    .is_none_or(|s| !s.is_empty() && short(s, 512)),
            )?;
            if let Some(ok) = r.ok {
                ensure(
                    kind == "result"
                        && r.request_id.as_deref().is_some_and(id)
                        && r.state.is_none()
                        && r.message_id.is_none()
                        && ok == r.error.is_none(),
                )
            } else {
                ensure(
                    envelope.feature == "messages"
                        && r.message_id.as_deref().is_some_and(id)
                        && r.request_id.as_deref().is_none_or(id)
                        && r.state.is_some()
                        && (r.error.is_none() || matches!(r.state, Some(Delivery::Failed))),
                )
            }
        }
        (feature, "changed") => {
            let c: Change = parse(bytes)?;
            ensure(matches!(
                (feature, c.scope.as_str()),
                ("calls", "history" | "calls") | ("messages", "threads")
            ))
        }
        _ => Err(ProtocolError::Malformed),
    }
}
