use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use tokio::sync::Notify;

/// The largest PCM block a browser may upload in one call (64 KiB).
pub const MAX_MEDIA_AUDIO: usize = 64 * 1024;
/// The largest compressed camera frame a browser may upload (2 MiB).
pub const MAX_MEDIA_VIDEO: usize = 2 * 1024 * 1024;
/// The outgoing queue limit per browser media session.
pub const MEDIA_QUEUE_LIMIT: usize = 256;
/// Video frames waiting for one browser; older frames are dropped first.
#[allow(dead_code)]
pub const MEDIA_VIDEO_LIMIT: usize = 4;
pub const MEDIA_HEADER: usize = 14;
pub const MEDIA_AUDIO: u8 = 1;
pub const MEDIA_CONFIG: u8 = 2;
pub const MEDIA_FRAME: u8 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaCategory {
    Service,
    Audio,
    Video,
}

#[derive(Debug, Clone)]
pub struct MediaItem {
    pub category: MediaCategory,
    pub text: Option<String>,
    pub binary: Option<Vec<u8>>,
}

pub struct MediaSession {
    queue: Mutex<VecDeque<MediaItem>>,
    pub notify: Notify,
    lagged: AtomicBool,
    pub sound: AtomicBool,
    pub dropped_video: AtomicU64,
    pub dropped_audio: AtomicU64,
    pub sent: AtomicU64,
}

impl MediaSession {
    fn new() -> Self {
        Self {
            queue: Mutex::new(VecDeque::new()),
            notify: Notify::new(),
            lagged: AtomicBool::new(false),
            sound: AtomicBool::new(false),
            dropped_video: AtomicU64::new(0),
            dropped_audio: AtomicU64::new(0),
            sent: AtomicU64::new(0),
        }
    }

    pub fn push_text(&self, text: String) {
        let mut queue = self.queue.lock().unwrap_or_else(PoisonError::into_inner);
        if queue.len() >= MEDIA_QUEUE_LIMIT {
            if !remove_oldest(&mut queue, MediaCategory::Video) && !remove_oldest(&mut queue, MediaCategory::Audio) {
                queue.pop_front();
            }
            if queue.len() >= MEDIA_QUEUE_LIMIT {
                self.lagged.store(true, Ordering::Release);
            }
        }
        queue.push_back(MediaItem { category: MediaCategory::Service, text: Some(text), binary: None });
        drop(queue);
        self.notify.notify_one();
    }

    pub fn push_audio(&self, data: Vec<u8>) {
        let mut queue = self.queue.lock().unwrap_or_else(PoisonError::into_inner);
        if queue.len() >= MEDIA_QUEUE_LIMIT {
            if !remove_oldest(&mut queue, MediaCategory::Video) {
                self.dropped_audio.fetch_add(1, Ordering::Relaxed);
                if let Some(position) = queue.iter().position(|item| item.category == MediaCategory::Audio) {
                    queue.remove(position);
                } else {
                    queue.pop_front();
                }
            }
            self.lagged.store(true, Ordering::Release);
        }
        queue.push_back(MediaItem { category: MediaCategory::Audio, text: None, binary: Some(data) });
        drop(queue);
        self.notify.notify_one();
    }

    #[allow(dead_code)]
    pub fn push_video(&self, data: Vec<u8>) {
        let mut queue = self.queue.lock().unwrap_or_else(PoisonError::into_inner);
        let video_count = queue.iter().filter(|item| item.category == MediaCategory::Video).count();
        if video_count >= MEDIA_VIDEO_LIMIT {
            if let Some(position) = queue.iter().position(|item| item.category == MediaCategory::Video) {
                queue.remove(position);
                self.dropped_video.fetch_add(1, Ordering::Relaxed);
            }
        }
        if queue.len() >= MEDIA_QUEUE_LIMIT {
            if !remove_oldest(&mut queue, MediaCategory::Video) && !remove_oldest(&mut queue, MediaCategory::Audio) {
                queue.pop_front();
            }
            self.lagged.store(true, Ordering::Release);
        }
        queue.push_back(MediaItem { category: MediaCategory::Video, text: None, binary: Some(data) });
        drop(queue);
        self.notify.notify_one();
    }

    /// Returns the queued items and whether the tab fell behind and needs `ready` again.
    pub fn drain(&self) -> (Vec<MediaItem>, bool) {
        let mut queue = self.queue.lock().unwrap_or_else(PoisonError::into_inner);
        let items = queue.drain(..).collect();
        let lagged = self.lagged.swap(false, Ordering::AcqRel);
        (items, lagged)
    }

    #[allow(dead_code)]
    pub fn queued(&self) -> usize {
        self.queue.lock().unwrap_or_else(PoisonError::into_inner).len()
    }

    #[allow(dead_code)]
    pub fn queued_video(&self) -> usize {
        self.queue.lock().unwrap_or_else(PoisonError::into_inner).iter().filter(|item| item.category == MediaCategory::Video).count()
    }
}

fn remove_oldest(queue: &mut VecDeque<MediaItem>, category: MediaCategory) -> bool {
    if let Some(position) = queue.iter().position(|item| item.category == category) {
        queue.remove(position);
        true
    } else {
        false
    }
}

pub struct MediaHub {
    sessions: Mutex<HashMap<u64, Arc<MediaSession>>>,
    next_id: AtomicU64,
    audio_blocks: AtomicU64,
    video_frames: AtomicU64,
    sound_sessions: Mutex<HashMap<u64, bool>>,
}

impl Default for MediaHub {
    fn default() -> Self {
        Self {
            sessions: Mutex::new(HashMap::new()),
            next_id: AtomicU64::new(1),
            audio_blocks: AtomicU64::new(0),
            video_frames: AtomicU64::new(0),
            sound_sessions: Mutex::new(HashMap::new()),
        }
    }
}

impl MediaHub {
    pub fn register(&self) -> (u64, Arc<MediaSession>) {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let session = Arc::new(MediaSession::new());
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).insert(id, Arc::clone(&session));
        (id, session)
    }

    pub fn unregister(&self, id: u64) {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).remove(&id);
        self.sound_sessions.lock().unwrap_or_else(PoisonError::into_inner).remove(&id);
    }

    #[allow(dead_code)]
    pub fn session(&self, id: u64) -> Option<Arc<MediaSession>> {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).get(&id).cloned()
    }

    pub fn sessions(&self) -> Vec<Arc<MediaSession>> {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).values().cloned().collect()
    }

    /// Marks one session as listening to the computer's sound. Returns true when it is the first listener.
    pub fn listen_sound(&self, id: u64, listen: bool) -> bool {
        let mut sound = self.sound_sessions.lock().unwrap_or_else(PoisonError::into_inner);
        if listen {
            let first = sound.is_empty();
            sound.entry(id).or_insert(false);
            if let Some(session) = self.sessions.lock().unwrap_or_else(PoisonError::into_inner).get(&id) {
                session.sound.store(true, Ordering::Relaxed);
            }
            first
        } else {
            sound.remove(&id);
            if let Some(session) = self.sessions.lock().unwrap_or_else(PoisonError::into_inner).get(&id) {
                session.sound.store(false, Ordering::Relaxed);
            }
            sound.is_empty()
        }
    }

    /// Remembers whether one listening session asked to mute the computer at its source.
    /// Returns true when any remaining listener wants the computer muted.
    pub fn set_sound_mute(&self, id: u64, mute: bool) -> bool {
        let mut sound = self.sound_sessions.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(value) = sound.get_mut(&id) {
            *value = mute;
        }
        sound.values().any(|mute| *mute)
    }

    /// True when at least one listener asked to mute the computer at its source.
    pub fn sound_muted(&self) -> bool {
        self.sound_sessions.lock().unwrap_or_else(PoisonError::into_inner).values().any(|mute| *mute)
    }

    /// Removes every sound listener on a permission loss or server stop. Returns true if there were any.
    pub fn clear_sound(&self) -> bool {
        let mut sound = self.sound_sessions.lock().unwrap_or_else(PoisonError::into_inner);
        let had = !sound.is_empty();
        for id in sound.drain().map(|(id, _)| id) {
            if let Some(session) = self.sessions.lock().unwrap_or_else(PoisonError::into_inner).get(&id) {
                session.sound.store(false, Ordering::Relaxed);
            }
        }
        had
    }

    pub fn sound_listeners(&self) -> usize {
        self.sound_sessions.lock().unwrap_or_else(PoisonError::into_inner).len()
    }

    /// Copies one 48 kHz stereo Int16 block into every listener's queue. Returns how many sessions got it.
    pub fn publish_sound(&self, timestamp_us: u64, data: &[u8]) -> usize {
        if data.is_empty() || data.len() > 1024 * 1024 {
            return 0;
        }
        let message = Arc::new(media_binary(MEDIA_AUDIO, timestamp_us, 0, data));
        let sessions = self.sessions.lock().unwrap_or_else(PoisonError::into_inner).values().cloned().collect::<Vec<_>>();
        let mut listeners = 0;
        for session in sessions {
            if session.sound.load(Ordering::Relaxed) {
                session.push_audio(message.as_ref().clone());
                listeners += 1;
            }
        }
        if listeners > 0 {
            self.audio_blocks.fetch_add(1, Ordering::Relaxed);
        }
        listeners
    }

    /// Sends a text media state to every open media session.
    pub fn broadcast_text(&self, text: &str) {
        for session in self.sessions() {
            session.push_text(text.to_string());
        }
    }

    pub fn note_audio(&self) {
        self.audio_blocks.fetch_add(1, Ordering::Relaxed);
    }

    pub fn note_video(&self) {
        self.video_frames.fetch_add(1, Ordering::Relaxed);
    }

    pub fn audio_blocks(&self) -> u64 {
        self.audio_blocks.load(Ordering::Relaxed)
    }

    pub fn video_frames(&self) -> u64 {
        self.video_frames.load(Ordering::Relaxed)
    }

    pub fn dropped_video(&self) -> u64 {
        self.sessions.lock().unwrap_or_else(PoisonError::into_inner).values().map(|session| session.dropped_video.load(Ordering::Relaxed)).sum()
    }
}

pub fn media_binary(kind: u8, timestamp_us: u64, flags: u8, payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(MEDIA_HEADER + payload.len());
    out.push(kind);
    out.extend_from_slice(&timestamp_us.to_be_bytes());
    out.push(flags);
    out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    out.extend_from_slice(payload);
    out
}

/// One parsed binary message: kind, timestamp, flags, payload.
pub fn parse_media_binary(data: &[u8]) -> Result<(u8, u64, u8, &[u8]), &'static str> {
    if data.len() < MEDIA_HEADER {
        return Err("short media header");
    }
    let kind = data[0];
    let timestamp = u64::from_be_bytes(data[1..9].try_into().map_err(|_| "timestamp")?);
    let flags = data[9];
    let len = u32::from_be_bytes(data[10..14].try_into().map_err(|_| "length")?) as usize;
    if data.len() != MEDIA_HEADER + len {
        return Err("length does not match");
    }
    Ok((kind, timestamp, flags, &data[MEDIA_HEADER..]))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_binary_header_round_trips() {
        let bytes = media_binary(MEDIA_FRAME, 99, 1, &[7, 8, 9]);
        assert_eq!(parse_media_binary(&bytes).unwrap(), (MEDIA_FRAME, 99, 1, &[7u8, 8, 9][..]));
        assert!(parse_media_binary(&bytes[..10]).is_err());
        assert!(parse_media_binary(&bytes[..bytes.len() - 1]).is_err());
    }

    #[test]
    fn video_queue_drops_oldest_frames_but_keeps_audio_and_service() {
        let hub = MediaHub::default();
        let (id, session) = hub.register();
        hub.listen_sound(id, true);
        session.push_text("{\"type\":\"media\",\"state\":\"ready\"}".into());
        for _ in 0..8 {
            session.push_audio(vec![1, 2, 3, 4]);
        }
        for index in 0..10 {
            session.push_video(vec![index]);
        }
        assert_eq!(session.queued_video(), 4);
        assert_eq!(session.dropped_video.load(Ordering::Relaxed), 6);
        let items = session.drain().0;
        assert_eq!(items.iter().filter(|item| item.category == MediaCategory::Service).count(), 1);
        assert_eq!(items.iter().filter(|item| item.category == MediaCategory::Audio).count(), 8);
        let videos: Vec<u8> = items.iter().filter(|item| item.category == MediaCategory::Video).map(|item| item.binary.as_ref().unwrap()[0]).collect();
        assert_eq!(videos, vec![6, 7, 8, 9]);
    }

    #[test]
    fn queue_limit_marks_lagged_and_ready_returns() {
        let hub = MediaHub::default();
        let (id, session) = hub.register();
        hub.listen_sound(id, true);
        for block in 0..state_limit() {
            session.push_audio(vec![block as u8; 16]);
        }
        assert!(!session.drain().1, "exactly the limit is not a lag");
        for block in 0..state_limit() + 5 {
            session.push_audio(vec![block as u8; 16]);
        }
        let (items, lagged) = session.drain();
        assert!(lagged);
        assert_eq!(items.len(), MEDIA_QUEUE_LIMIT);
    }

    fn state_limit() -> usize {
        MEDIA_QUEUE_LIMIT
    }

    #[test]
    fn sound_goes_only_to_listeners() {
        let hub = MediaHub::default();
        let (one, first) = hub.register();
        let (_two, second) = hub.register();
        hub.listen_sound(one, true);
        assert_eq!(hub.publish_sound(5, &[0, 1, 2, 3]), 1);
        assert_eq!(first.drain().0.len(), 1);
        assert!(second.drain().0.is_empty());
        assert!(hub.listen_sound(one, false));
        assert_eq!(hub.publish_sound(6, &[0, 1]), 0);
    }
}
