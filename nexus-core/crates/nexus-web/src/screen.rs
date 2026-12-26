use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Instant;

use serde_json::{json, Value};

/// The largest compressed H.264 frame one browser may receive.
pub const MAX_SCREEN_FRAME: usize = 4 * 1024 * 1024;
/// How many frames wait for one browser; the oldest is dropped when the tab falls behind.
pub const SCREEN_QUEUE_FRAMES: usize = 4;
/// The binary header of a screen message: kind, timestamp, flags, width, height, length.
pub const SCREEN_HEADER: usize = 18;
pub const SCREEN_CONFIG: u8 = 1;
pub const SCREEN_FRAME: u8 = 2;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScreenConfig {
    pub codec: String,
    pub description: Vec<u8>,
    pub width: u16,
    pub height: u16,
    pub fps: u16,
}

#[derive(Debug)]
pub struct ScreenFrame {
    pub timestamp_us: u64,
    pub keyframe: bool,
    pub width: u16,
    pub height: u16,
    pub data: Vec<u8>,
}

pub struct ScreenSession {
    config_dirty: AtomicBool,
    frames: Mutex<VecDeque<Arc<ScreenFrame>>>,
    errors: Mutex<VecDeque<String>>,
    pub input: AtomicBool,
    pub notify: tokio::sync::Notify,
    pub dropped: AtomicU64,
    pub sent: AtomicU64,
    pub active: AtomicBool,
    pub last_quality: Mutex<(u16, u16, u16)>,
}

impl ScreenSession {
    fn new() -> Self {
        Self {
            config_dirty: AtomicBool::new(true),
            frames: Mutex::new(VecDeque::with_capacity(SCREEN_QUEUE_FRAMES)),
            errors: Mutex::new(VecDeque::new()),
            input: AtomicBool::new(false),
            notify: tokio::sync::Notify::new(),
            dropped: AtomicU64::new(0),
            sent: AtomicU64::new(0),
            active: AtomicBool::new(false),
            last_quality: Mutex::new((1920, 1080, 60)),
        }
    }

    pub fn set_quality(&self, width: u16, height: u16, fps: u16) {
        *self.last_quality.lock().unwrap_or_else(PoisonError::into_inner) = (width, height, fps);
    }

    pub fn take_config_flag(&self) -> bool {
        self.config_dirty.swap(false, Ordering::AcqRel)
    }

    pub fn mark_config_dirty(&self) {
        self.frames.lock().unwrap_or_else(PoisonError::into_inner).clear();
        self.config_dirty.store(true, Ordering::Release);
    }

    pub fn drain_errors(&self) -> Vec<String> {
        self.errors.lock().unwrap_or_else(PoisonError::into_inner).drain(..).collect()
    }

    pub fn push_frame(&self, frame: Arc<ScreenFrame>) {
        let mut queue = self.frames.lock().unwrap_or_else(PoisonError::into_inner);
        if queue.len() >= SCREEN_QUEUE_FRAMES {
            queue.pop_front();
            self.dropped.fetch_add(1, Ordering::Relaxed);
        }
        queue.push_back(frame);
        drop(queue);
        self.notify.notify_one();
    }

    pub fn pop_frame(&self) -> Option<Arc<ScreenFrame>> {
        let mut queue = self.frames.lock().unwrap_or_else(PoisonError::into_inner);
        queue.pop_front()
    }

    #[allow(dead_code)]
    pub fn queued(&self) -> usize {
        self.frames.lock().unwrap_or_else(PoisonError::into_inner).len()
    }
}

pub struct ScreenHub {
    sessions: Mutex<HashMap<u64, Arc<ScreenSession>>>,
    next_id: AtomicU64,
    latest_config: Mutex<Option<ScreenConfig>>,
    frames: AtomicU64,
    dropped: AtomicU64,
    last_fps: Mutex<(u32, Instant)>,
}

impl Default for ScreenHub {
    fn default() -> Self {
        Self {
            sessions: Mutex::new(HashMap::new()),
            next_id: AtomicU64::new(1),
            latest_config: Mutex::new(None),
            frames: AtomicU64::new(0),
            dropped: AtomicU64::new(0),
            last_fps: Mutex::new((0, Instant::now())),
        }
    }
}

impl ScreenHub {
    pub fn register(&self) -> (u64, Arc<ScreenSession>) {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let session = Arc::new(ScreenSession::new());
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).insert(id, Arc::clone(&session));
        (id, session)
    }

    pub fn unregister(&self, id: u64) {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).remove(&id);
    }

    pub fn viewers(&self) -> usize {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).len()
    }

    pub fn sessions(&self) -> Vec<Arc<ScreenSession>> {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).values().cloned().collect()
    }

    /// An error belongs to current viewers or input clients. Never replay it on a later connection.
    pub fn push_error(&self, text: String, input: bool) {
        for session in self.sessions() {
            let active = if input { &session.input } else { &session.active };
            if !active.load(Ordering::Acquire) { continue; }
            let mut errors = session.errors.lock().unwrap_or_else(PoisonError::into_inner);
            if errors.len() >= 16 {
                errors.pop_front();
            }
            errors.push_back(text.clone());
            drop(errors);
            session.notify.notify_one();
        }
    }

    pub fn active_viewers(&self) -> usize {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).values().filter(|session| session.active.load(Ordering::Relaxed)).count()
    }

    pub fn latest_config(&self) -> Option<ScreenConfig> {
        self.latest_config.lock().unwrap_or_else(PoisonError::into_inner).clone()
    }

    /// Stores a new decoder description and wakes every viewer. Returns true when it differs from the last one.
    pub fn publish_config(&self, config: ScreenConfig) -> bool {
        let mut latest = self.latest_config.lock().unwrap_or_else(PoisonError::into_inner);
        if latest.as_ref() == Some(&config) {
            return false;
        }
        *latest = Some(config);
        drop(latest);
        let sessions = self.sessions.lock().unwrap_or_else(PoisonError::into_inner);
        for session in sessions.values() {
            session.mark_config_dirty();
            session.notify.notify_one();
        }
        true
    }

    /// Copies the compressed frame into every viewer's bounded queue.
    pub fn publish_frame(&self, frame: Arc<ScreenFrame>) -> usize {
        self.frames.fetch_add(1, Ordering::Relaxed);
        if let Ok(mut fps) = self.last_fps.lock() {
            let now = Instant::now();
            if now.duration_since(fps.1) >= std::time::Duration::from_secs(1) {
                fps.0 = 0;
                fps.1 = now;
            }
            fps.0 += 1;
        }
        let sessions = self.sessions.lock().unwrap_or_else(PoisonError::into_inner);
        let mut queued = 0;
        for session in sessions.values() {
            if session.active.load(Ordering::Relaxed) {
                session.push_frame(Arc::clone(&frame));
                queued += 1;
            }
        }
        queued
    }

    pub fn frames_sent(&self) -> u64 {
        self.frames.load(Ordering::Relaxed)
    }

    pub fn dropped_frames(&self) -> u64 {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).values().map(|session| session.dropped.load(Ordering::Relaxed)).sum::<u64>().max(self.dropped.load(Ordering::Relaxed))
    }

    pub fn fps(&self) -> u32 {
        let fps = self.last_fps.lock().unwrap_or_else(PoisonError::into_inner);
        if fps.1.elapsed() > std::time::Duration::from_secs(2) { 0 } else { fps.0 }
    }
}

pub fn screen_binary(kind: u8, timestamp_us: u64, keyframe: bool, width: u16, height: u16, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(SCREEN_HEADER + payload.len());
    out.push(kind);
    out.extend_from_slice(&timestamp_us.to_be_bytes());
    out.push(if keyframe { 1 } else { 0 });
    out.extend_from_slice(&width.to_be_bytes());
    out.extend_from_slice(&height.to_be_bytes());
    out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    out.extend_from_slice(payload);
    out
}

pub fn screen_config_binary(config: &ScreenConfig) -> Vec<u8> {
    screen_binary(SCREEN_CONFIG, 0, false, config.width, config.height, &config.description)
}

pub fn screen_frame_binary(frame: &ScreenFrame) -> Vec<u8> {
    screen_binary(SCREEN_FRAME, frame.timestamp_us, frame.keyframe, frame.width, frame.height, &frame.data)
}

/// Parses one screen binary message. Public for tests and the framing contract.
#[allow(dead_code)]
pub fn parse_screen_binary(data: &[u8]) -> Result<(u8, u64, u8, u16, u16, &[u8]), &'static str> {
    if data.len() < SCREEN_HEADER {
        return Err("short screen header");
    }
    let kind = data[0];
    let timestamp = u64::from_be_bytes(data[1..9].try_into().map_err(|_| "timestamp")?);
    let flags = data[9];
    let width = u16::from_be_bytes([data[10], data[11]]);
    let height = u16::from_be_bytes([data[12], data[13]]);
    let len = u32::from_be_bytes(data[14..18].try_into().map_err(|_| "length")?) as usize;
    if data.len() != SCREEN_HEADER + len {
        return Err("length does not match");
    }
    Ok((kind, timestamp, flags, width, height, &data[SCREEN_HEADER..]))
}

/// The allowed screen quality steps: 720p, 1080p, 1440p, 4K and 30, 60, 120 fps.
pub fn quality_step(width: u16, height: u16, fps: u16) -> (u16, u16, u16) {
    let size = if width >= 3000 || height >= 2000 { (3840, 2160) } else if width >= 2000 || height >= 1400 { (2560, 1440) } else if width >= 1700 || height >= 1000 { (1920, 1080) } else { (1280, 720) };
    let rate = if fps >= 90 { 120 } else if fps >= 45 { 60 } else { 30 };
    (size.0, size.1, rate)
}

/// The control JSON a browser sends when it changes the screen.
pub fn screen_control(value: &Value) -> Option<Value> {
    let kind = value.get("kind")?.as_str()?;
    let action = match kind {
        "stats" => "stats", // Older installed shells sent statistics without a control envelope.
        "control" => value.get("action")?.as_str()?,
        _ => return None,
    };
    match action {
        "start" => {
            let width = value.get("width").and_then(Value::as_u64).unwrap_or(1920) as u16;
            let height = value.get("height").and_then(Value::as_u64).unwrap_or(1080) as u16;
            let fps = value.get("fps").and_then(Value::as_u64).unwrap_or(60) as u16;
            let (width, height, fps) = quality_step(width, height, fps);
            Some(json!({"kind": "control", "action": "start", "width": width, "height": height, "fps": fps}))
        }
        "stop" | "keyframe" | "refresh" => {
            let action = if action == "refresh" { "keyframe" } else { action };
            Some(json!({"kind": "control", "action": action}))
        }
        "quality" => {
            let width = value.get("width").and_then(Value::as_u64).unwrap_or(1920) as u16;
            let height = value.get("height").and_then(Value::as_u64).unwrap_or(1080) as u16;
            let fps = value.get("fps").and_then(Value::as_u64).unwrap_or(60) as u16;
            let (width, height, fps) = quality_step(width, height, fps);
            Some(json!({"kind": "control", "action": "quality", "width": width, "height": height, "fps": fps}))
        }
        "stats" => {
            let dropped = value.get("dropped").and_then(Value::as_u64).unwrap_or(0);
            let latency = value.get("latencyMs").and_then(Value::as_f64).unwrap_or(0.0).clamp(0.0, 600_000.0);
            let queue = value.get("queue").and_then(Value::as_u64).unwrap_or(0);
            Some(json!({"kind": "control", "action": "stats", "dropped": dropped, "latencyMs": latency, "queue": queue}))
        }
        _ => None,
    }
}

/// A small fixed-window limiter: 300 input messages a second on one browser session.
pub struct RateLimit {
    limit: u32,
    window_start: Instant,
    count: u32,
}

impl RateLimit {
    pub fn new(limit: u32) -> Self {
        Self { limit, window_start: Instant::now(), count: 0 }
    }

    pub fn allow(&mut self, now: Instant) -> bool {
        if now.duration_since(self.window_start) >= std::time::Duration::from_secs(1) {
            self.window_start = now;
            self.count = 0;
        }
        if self.count >= self.limit {
            return false;
        }
        self.count += 1;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn failures_only_reach_matching_active_sessions() {
        let hub = ScreenHub::default();
        hub.push_error("old".into(), false);
        let (_, viewer) = hub.register();
        let (_, both) = hub.register();
        let (_, trackpad) = hub.register();
        viewer.active.store(true, Ordering::Release);
        both.active.store(true, Ordering::Release);
        both.input.store(true, Ordering::Release);
        trackpad.input.store(true, Ordering::Release);
        hub.push_error("input".into(), true);
        hub.push_error("screen".into(), false);
        assert_eq!(viewer.drain_errors(), ["screen"]);
        assert_eq!(both.drain_errors(), ["input", "screen"]);
        assert_eq!(trackpad.drain_errors(), ["input"]);
        assert!(hub.register().1.drain_errors().is_empty());
    }

    #[test]
    fn binary_header_round_trips() {
        let bytes = screen_binary(SCREEN_FRAME, 123_456, true, 1920, 1080, &[1, 2, 3]);
        assert_eq!(bytes.len(), SCREEN_HEADER + 3);
        let (kind, timestamp, flags, width, height, payload) = parse_screen_binary(&bytes).unwrap();
        assert_eq!((kind, timestamp, flags, width, height, payload), (SCREEN_FRAME, 123_456, 1, 1920, 1080, &[1u8, 2, 3][..]));
        assert!(parse_screen_binary(&bytes[..SCREEN_HEADER - 1]).is_err());
        assert!(parse_screen_binary(&bytes[..bytes.len() - 1]).is_err());
    }

    #[test]
    fn quality_steps_are_limited_to_the_offered_sizes_and_rates() {
        assert_eq!(quality_step(1920, 1080, 60), (1920, 1080, 60));
        assert_eq!(quality_step(3840, 2160, 144), (3840, 2160, 120));
        assert_eq!(quality_step(1280, 720, 24), (1280, 720, 30));
    }

    #[test]
    fn session_queue_keeps_four_newest_frames() {
        let hub = ScreenHub::default();
        let (_id, session) = hub.register();
        session.active.store(true, Ordering::Relaxed);
        for index in 0..6u64 {
            hub.publish_frame(Arc::new(ScreenFrame { timestamp_us: index, keyframe: false, width: 1920, height: 1080, data: vec![index as u8] }));
        }
        assert_eq!(session.queued(), 4);
        let timestamps: Vec<u64> = std::iter::from_fn(|| session.pop_frame()).map(|frame| frame.timestamp_us).collect();
        assert_eq!(timestamps, vec![2, 3, 4, 5]);
        assert_eq!(hub.dropped_frames(), 2);
    }

    #[test]
    fn rate_limit_allows_three_hundred_a_second() {
        let start = Instant::now();
        let mut limit = RateLimit::new(300);
        for _ in 0..300 {
            assert!(limit.allow(start));
        }
        assert!(!limit.allow(start));
        assert!(limit.allow(start + std::time::Duration::from_secs(2)));
    }
}
