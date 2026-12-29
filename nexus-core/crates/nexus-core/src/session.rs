use std::collections::{HashMap, HashSet, VecDeque};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use base64::Engine;
use nexus_protocol::{
    canonical_hello, canonical_pair_request, canonical_pair_response, decode_message, encode_message, fingerprint,
    random_bytes, sign_p256, verify_p256, BlockVisibility, CapabilitiesBody, ErrorBody, FileChunk, FileMetadataBody,
    ClipboardImageChunk, ClipboardTextBody, DeviceStatusBody, DeviceStatusRequestBody, FileTransferCompleteBody, FileTransferRequestBody, HelloBody, MediaAssembler,
    MediaOpenBody, MediaReadyBody, MediaSample, MediaStopBody, PairCodeBody, PairRequestBody, PairResponseBody, PingBody,
    PresenceKeyBody, pair_code, pair_commitment,
    ProtocolMessage, PublicKeyBytes, PROTOCOL_VERSION,
};
use nexus_transfer::{
    bundle_hash, collect_tree, hash_file, place_file, sanitize_relative, ChunkWriter, OutgoingItem, CHUNK, MAX_FILES,
};
use nexus_transport::{read_frame, TlsLink, TlsTransport, HANDSHAKE_TIMEOUT, PAIR_TIMEOUT};
use tokio::sync::{mpsc, oneshot};
use uuid::Uuid;

use crate::capability::{capability_names, intersection, signed_bits_of_names, Capability};
use crate::error::NexusError;
use crate::events::NexusEvent;
use crate::identity::Identity;
use crate::node::{material_of, PeerInfo};
use crate::trust::{TrustDecision, TrustStore};

const MAX_FILE_BYTES: u64 = 100 * 1024 * 1024 * 1024;

pub type PairingWaits = Arc<Mutex<std::collections::HashMap<Uuid, (String, Vec<oneshot::Sender<bool>>, u64)>>>;

pub struct Shared {
    pub identity: Arc<Identity>,
    pub trust: Arc<Mutex<TrustStore>>,
    pub trust_path: PathBuf,
    pub save_dir: Arc<Mutex<PathBuf>>,
    /// Where files dragged over with Shared pointer wait to be dropped, one folder per drag.
    pub drag_dir: PathBuf,
    /// Where a photo copied on another device waits until the app puts it on this clipboard.
    pub clip_dir: PathBuf,
    pub display_name: Arc<Mutex<String>>,
    pub auto_accept_pairing: bool,
    pub auto_accept_files: bool,
    pub emit: Arc<dyn Fn(NexusEvent) + Send + Sync>,
    /// Called after a trusted device asked to be forgotten and its record was removed.
    pub revoked: Arc<dyn Fn(Uuid, bool) + Send + Sync>,
    pub presence_ids: Arc<dyn Fn() -> (Uuid, Uuid) + Send + Sync>,
    /// Every connection from one device that waits for the person's answer. One answer settles them all.
    /// Who waits for a pairing answer, per device: the key fingerprint asked about and every waiting connection.
    pub pairing_wait: PairingWaits,
    /// This device's current presence key. It changes when a device is removed or blocked.
    pub presence_key: Arc<std::sync::RwLock<[u8; nexus_protocol::PRESENCE_KEY_LEN]>>,
    /// Devices whose pairing the person refused, with the key and when. Asked again only after `PAIR_REFUSED_FOR`.
    pub pair_refused: Arc<Mutex<std::collections::HashMap<Uuid, (String, std::time::Instant)>>>,
    pub file_wait: Arc<Mutex<std::collections::HashMap<Uuid, oneshot::Sender<bool>>>>,
    pub peers: Arc<Mutex<std::collections::HashMap<Uuid, PeerInfo>>>,
    /// Raised by each "cancel everything". A transfer stops when it moved on after the transfer started:
    /// before, it was a flag that stayed set, and every later transfer was cancelled until a restart.
    pub cancel: Arc<AtomicU64>,
    pub cancelled: Arc<Mutex<HashSet<Uuid>>>,
    /// Wakes a transfer that is sitting in a socket read so Cancel is seen immediately.
    pub cancel_wake: Arc<tokio::sync::Notify>,
    /// Commands that arrived while a file was being received and must run after it.
    pub later: Arc<Mutex<HashMap<Uuid, VecDeque<Command>>>>,
    pub presence: Arc<Mutex<HashMap<Uuid, u32>>>,
    pub break_link: Arc<AtomicBool>,
    pub advertised: Arc<Mutex<Vec<Capability>>>,
    pub links: Arc<Mutex<HashMap<Uuid, mpsc::UnboundedSender<Command>>>>,
    pub publish_link: Arc<dyn Fn(Uuid, mpsc::UnboundedSender<Command>) -> mpsc::UnboundedSender<Command> + Send + Sync>,
    /// Interrupted resumable transfers waiting for a second connection, with a token per wait.
    pub resume_wait: Arc<Mutex<HashMap<Uuid, ResumeWait>>>,
    /// Completed and failed automatic resumes per peer, for connection diagnostics.
    pub resume_stats: Arc<Mutex<HashMap<Uuid, ResumeStats>>>,
    /// Last measured ping round-trip per peer; cleared when its session changes.
    pub ping_rtt: Arc<Mutex<HashMap<Uuid, i32>>>,
    /// The photo each device is sending to this clipboard. One per device: a new one replaces the unfinished one.
    pub clipboard_images: Arc<Mutex<HashMap<Uuid, ClipboardImagePart>>>,
    pub clipboard_texts: Arc<Mutex<HashMap<Uuid, ClipboardTextPart>>>,
    pub media: Arc<Mutex<Option<MediaSlot>>>,
    pub media_emit: Arc<dyn Fn(MediaNotice) + Send + Sync>,
    pub media_generation: Arc<AtomicU64>,
    /// The sound stream from a computer to a phone, on either end. One per process.
    pub stream: Arc<Mutex<Option<StreamSlot>>>,
    pub stream_generation: Arc<AtomicU64>,
}

pub struct StreamSlot {
    pub tx: mpsc::UnboundedSender<StreamOut>,
    pub backlog: Arc<Backlog>,
}

/// How many sample bytes may wait for one camera or sound connection. A stalled Wi-Fi link used to keep every
/// frame the phone captured in memory until the system closed the app.
pub const MAX_MEDIA_BACKLOG: usize = 4 * 1024 * 1024;

/// The sample bytes waiting in one media queue. A sample that does not fit is dropped before it is queued.
#[derive(Default)]
pub struct Backlog {
    bytes: std::sync::atomic::AtomicUsize,
    lost: AtomicBool,
}

impl Backlog {
    /// Whether `len` more bytes may wait. A refused sample is remembered, so the video waits for a keyframe.
    pub fn admit(&self, len: usize) -> bool {
        let mut queued = self.bytes.load(Ordering::Acquire);
        loop {
            if queued.saturating_add(len) > MAX_MEDIA_BACKLOG {
                self.lost.store(true, Ordering::Release);
                return false;
            }
            match self.bytes.compare_exchange_weak(queued, queued + len, Ordering::AcqRel, Ordering::Acquire) {
                Ok(_) => return true,
                Err(now) => queued = now,
            }
        }
    }

    /// A queued sample of `len` bytes left the queue.
    pub fn taken(&self, len: usize) {
        let mut queued = self.bytes.load(Ordering::Acquire);
        loop {
            match self.bytes.compare_exchange_weak(queued, queued.saturating_sub(len), Ordering::AcqRel, Ordering::Acquire) {
                Ok(_) => return,
                Err(now) => queued = now,
            }
        }
    }

    /// Whether a sample was refused since the last call.
    pub fn take_lost(&self) -> bool {
        self.lost.swap(false, Ordering::AcqRel)
    }

    #[cfg(test)]
    pub fn queued(&self) -> usize {
        self.bytes.load(Ordering::Acquire)
    }
}

pub enum StreamOut {
    Audio { timestamp_us: u64, data: Vec<u8> },
    Stop { reason: String },
}

pub struct MediaSlot {
    pub tx: mpsc::UnboundedSender<MediaOut>,
    pub backlog: Arc<Backlog>,
}

pub enum MediaOut {
    Ready(MediaReadyBody),
    Sample { video: bool, timestamp_us: u64, flags: u16, data: Vec<u8>, queued: std::time::Instant },
    Stop { reason: String },
}

#[derive(Debug, Clone)]
pub enum MediaNotice {
    Opened { device_id: Uuid, video: bool, audio: bool, max_width: u32, max_height: u32, max_fps: u32 },
    Ready { width: u32, height: u32, fps: u32, sample_rate: u32, channels: u32 },
    Video { timestamp_us: u64, keyframe: bool, bytes: Vec<u8> },
    Audio { timestamp_us: u64, bytes: Vec<u8> },
    Stopped { reason: String },
    /// The phone dropped stale video and needs a keyframe from its encoder to start the picture again.
    KeyframeWanted,
    /// A computer started playing its sound on this device.
    StreamOpened { device_id: Uuid, sample_rate: u32, channels: u32 },
    StreamAudio { timestamp_us: u64, bytes: Vec<u8> },
    /// The sound stream ended, on either end.
    StreamStopped { reason: String },
}

pub(crate) struct ClipboardImagePart {
    id: Uuid,
    total: u64,
    data: Vec<u8>,
}

pub(crate) struct ClipboardTextPart {
    total: u64,
    data: String,
}

pub enum Command {
    SendFile {
        paths: Vec<PathBuf>,
        drag: Option<Uuid>,
        ack: oneshot::Sender<Result<String, NexusError>>,
    },
    SendClipboard {
        text: String,
        ack: oneshot::Sender<Result<(), NexusError>>,
    },
    SendClipboardImage {
        bytes: Vec<u8>,
        ack: oneshot::Sender<Result<(), NexusError>>,
    },
    Ping {
        ack: oneshot::Sender<Result<(), NexusError>>,
    },
    RequestDeviceStatus {
        ack: oneshot::Sender<Result<(), NexusError>>,
    },
    SendFind {
        packet: Vec<u8>,
        ack: oneshot::Sender<Result<(), NexusError>>,
    },
    SendFeature {
        json: Vec<u8>,
        ack: oneshot::Sender<Result<(), NexusError>>,
    },
    ReplyDeviceStatus {
        model: String,
        system: String,
        battery_percent: Option<u8>,
        battery_state: String,
        ack: oneshot::Sender<Result<(), NexusError>>,
    },
    /// Hands a trusted device this device's new presence key over the open session.
    SendPresence {
        key: [u8; nexus_protocol::PRESENCE_KEY_LEN],
    },
    Revoke(Uuid),
    Close,
}

pub(crate) struct VerifiedPeer {
    revocation_sync: bool,
    block_visibility: bool,
    trust_revision: u64,
    was_trusted: bool,
    pub(crate) info: PeerInfo,
    public_key: PublicKeyBytes,
    /// On an incoming connection: what the device announced before it, to put back if this one turns out to be
    /// a camera or sound connection from a helper that announces less.
    announced: Option<(Vec<String>, Vec<String>)>,
    /// A device that is not trusted, let in only to send files: every transfer asks the person here, and nothing
    /// else it sends is taken.
    guest: bool,
}

/// How a handshake ended: the device is trusted, let in for files only, or turned away.
enum Admission {
    Trusted,
    Guest,
    Refused,
}

/// What a device that did not take files from an unconfirmed one says. An older Nexus there only knows pairing.
pub const FILES_REFUSED: &str = "That device did not take the files. Update Nexus on it, or confirm it on the Devices tab.";

#[allow(clippy::too_many_arguments)]
pub async fn client_session(
    mut link: TlsLink,
    tls_fp: [u8; 32],
    shared: Arc<Shared>,
    mut commands: mpsc::UnboundedReceiver<Command>,
    host: String,
    port: u16,
    expect: Option<Uuid>,
    ready: oneshot::Sender<Result<Uuid, NexusError>>,
) {
    let peer = match handshake(&mut link, tls_fp, &shared, true, expect, false).await {
        Ok(peer) => peer,
        Err(err) => {
            report_handshake_error(&shared, &err);
            let _ = ready.send(Err(err));
            return;
        }
    };
    remember(&shared, &peer, &host, port);
    retain(&shared, peer.info.device_id);
    let _ = ready.send(Ok(peer.info.device_id));
    run_session(&mut link, &shared, &peer, &mut commands, true, false).await;
    let live = shared
        .links
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .get(&peer.info.device_id)
        .is_some_and(|tx| !tx.is_closed());
    if !live {
        shared
            .ping_rtt
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&peer.info.device_id);
    }
    release(&shared, peer.info.device_id);
}

pub async fn server_session(mut link: TlsLink, tls_fp: [u8; 32], shared: Arc<Shared>) {
    let peer = match handshake(&mut link, tls_fp, &shared, false, None, false).await {
        Ok(peer) => peer,
        Err(err) => {
            report_handshake_error(&shared, &err);
            return;
        }
    };
    // What this device announced before this connection. A camera or sound connection may come from a
    // helper process of the same device that announces less (the iPhone's broadcast extension), and it
    // must not shrink what the device's own app announced.
    let mut peer = peer;
    let announced = shared
        .peers
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .get(&peer.info.device_id)
        .map(|record| (record.capabilities.clone(), record.common.clone()));
    peer.announced = announced.clone();
    remember(&shared, &peer, "incoming", 0);
    retain(&shared, peer.info.device_id);
    // The file command channel is published immediately when this device has none,
    // so a file can start as soon as the peer is visible. A second connection does
    // not replace that channel until it proves it is another file session.
    let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel();
    // A guest only sends files here: nothing goes back to it over this connection.
    let published = !peer.guest && {
        let mut links = shared.links.lock().unwrap_or_else(PoisonError::into_inner);
        match links.entry(peer.info.device_id) {
            std::collections::hash_map::Entry::Occupied(_) => false,
            std::collections::hash_map::Entry::Vacant(slot) => {
                slot.insert(cmd_tx.clone());
                true
            }
        }
    };
    let first = recv_for(&mut link, Duration::from_millis(80)).await;
    match first {
        Ok(Some(ProtocolMessage::MediaOpen(open))) => {
            if published {
                unpublish_link(&shared, peer.info.device_id, &cmd_tx);
            }
            keep_announced(&shared, peer.info.device_id, announced);
            media_server(&mut link, &shared, &peer, open).await;
        }
        Ok(Some(ProtocolMessage::StreamOpen(open))) => {
            if published {
                unpublish_link(&shared, peer.info.device_id, &cmd_tx);
            }
            keep_announced(&shared, peer.info.device_id, announced);
            stream_server(&mut link, &shared, &peer, open).await;
        }
        Ok(Some(message)) => {
            if !published && !peer.guest {
                (shared.publish_link)(peer.info.device_id, cmd_tx.clone());
            }
            file_server(&mut link, &shared, &peer, &cmd_tx, &mut cmd_rx, Some(message)).await;
        }
        Ok(None) => {
            // Silence is no proof of a file session: a camera or sound connection over a slow link speaks later.
            // It takes the channel only from a session that has ended, never from the device's live one.
            if !published && !peer.guest {
                let mut links = shared.links.lock().unwrap_or_else(PoisonError::into_inner);
                if links.get(&peer.info.device_id).is_none_or(|current| current.is_closed()) {
                    links.insert(peer.info.device_id, cmd_tx.clone());
                }
            }
            file_server(&mut link, &shared, &peer, &cmd_tx, &mut cmd_rx, None).await;
        }
        Err(err) => {
            if published {
                unpublish_link(&shared, peer.info.device_id, &cmd_tx);
            }
            let text = err.to_string();
            if !quiet_disconnect(&text) {
                (shared.emit)(NexusEvent::Error { message: text });
            }
        }
    }
    release(&shared, peer.info.device_id);
}

fn unpublish_link(shared: &Shared, id: Uuid, tx: &mpsc::UnboundedSender<Command>) {
    let removed = {
        let mut links = shared.links.lock().unwrap_or_else(PoisonError::into_inner);
        if links.get(&id).is_some_and(|current| current.same_channel(tx)) {
            links.remove(&id);
            true
        } else {
            false
        }
    };
    if removed {
        shared
            .ping_rtt
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&id);
    }
}

async fn file_server(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    cmd_tx: &mpsc::UnboundedSender<Command>,
    cmd_rx: &mut mpsc::UnboundedReceiver<Command>,
    first: Option<ProtocolMessage>,
) {
    if let Some(message) = first {
        if handle_server_message(link, shared, peer, message, cmd_rx).await.is_err() {
            drop_link(shared, peer.info.device_id, cmd_tx);
            return;
        }
        let mut lane = Lane { image: None, file: None, waiting: VecDeque::new(), prefer_file: true };
        if play_later(link, shared, peer, &mut lane).await || finish_lane(link, shared, peer, &mut lane).await {
            drop_link(shared, peer.info.device_id, cmd_tx);
            return;
        }
    }
    run_session(link, shared, peer, cmd_rx, false, true).await;
    drop_link(shared, peer.info.device_id, cmd_tx);
}

pub async fn media_client_session(
    mut link: TlsLink,
    tls_fp: [u8; 32],
    shared: Arc<Shared>,
    host: String,
    port: u16,
    open: MediaOpenBody,
    generation: u64,
) {
    link.low_latency();
    let peer = match handshake(&mut link, tls_fp, &shared, true, None, false).await {
        Ok(peer) => peer,
        Err(err) => {
            if shared.media_generation.load(Ordering::SeqCst) == generation {
                (shared.emit)(NexusEvent::Error { message: err.to_string() });
                (shared.media_emit)(MediaNotice::Stopped { reason: "stop".into() });
            }
            return;
        }
    };
    remember(&shared, &peer, &host, port);
    retain(&shared, peer.info.device_id);
    if shared.media_generation.load(Ordering::SeqCst) != generation {
        release(&shared, peer.info.device_id);
        return;
    }
    let (tx, mut rx) = mpsc::unbounded_channel();
    install_media(&shared, tx.clone(), Arc::new(Backlog::default()));
    if shared.media_generation.load(Ordering::SeqCst) != generation {
        clear_media(&shared, &tx);
        release(&shared, peer.info.device_id);
        return;
    }
    if send_msg(&mut link, ProtocolMessage::MediaOpen(open)).await.is_err() {
        clear_media(&shared, &tx);
        release(&shared, peer.info.device_id);
        if shared.media_generation.load(Ordering::SeqCst) == generation {
            (shared.media_emit)(MediaNotice::Stopped { reason: "stop".into() });
        }
        return;
    }
    let mut video = MediaAssembler::default();
    let mut audio = MediaAssembler::default();
    let mut stop_reason = String::from("stop");
    loop {
        tokio::select! {
            cmd = rx.recv() => {
                match cmd {
                    Some(MediaOut::Stop { reason }) => {
                        stop_reason = reason.clone();
                        let _ = send_msg(&mut link, ProtocolMessage::MediaStop(MediaStopBody { reason })).await;
                        break;
                    }
                    None => break,
                    Some(MediaOut::Ready(_)) | Some(MediaOut::Sample { .. }) => {}
                }
            }
            incoming = recv(&mut link) => {
                // A new outgoing request or an incoming camera request can replace this session.
                // Discard late camera and microphone data from the superseded socket.
                if shared.media_generation.load(Ordering::SeqCst) != generation
                    || !shared.media.lock().unwrap_or_else(PoisonError::into_inner)
                        .as_ref().is_some_and(|current| current.tx.same_channel(&tx))
                {
                    break;
                }
                match incoming {
                    Ok(ProtocolMessage::MediaReady(body)) => {
                        (shared.media_emit)(MediaNotice::Ready {
                            width: body.width as u32,
                            height: body.height as u32,
                            fps: body.fps as u32,
                            sample_rate: body.sample_rate,
                            channels: body.channels as u32,
                        });
                    }
                    Ok(ProtocolMessage::MediaVideo(sample)) => {
                        if let Some((timestamp_us, flags, picture)) = video.push(sample) {
                            (shared.media_emit)(MediaNotice::Video {
                                timestamp_us,
                                keyframe: flags & nexus_protocol::MEDIA_KEYFRAME != 0,
                                bytes: picture,
                            });
                        }
                    }
                    Ok(ProtocolMessage::MediaAudio(sample)) => {
                        if let Some((timestamp_us, _, bytes)) = audio.push(sample) {
                            (shared.media_emit)(MediaNotice::Audio { timestamp_us, bytes });
                        }
                    }
                    Ok(ProtocolMessage::MediaStop(body)) => {
                        stop_reason = body.reason;
                        break;
                    }
                    Ok(_) => {}
                    Err(_) => break,
                }
            }
        }
    }
    let current = clear_media(&shared, &tx);
    release(&shared, peer.info.device_id);
    if current && shared.media_generation.load(Ordering::SeqCst) == generation {
        (shared.media_emit)(MediaNotice::Stopped { reason: stop_reason });
    }
}

async fn media_server(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, open: MediaOpenBody) {
    link.low_latency();
    // The camera and the microphone go only to a trusted computer, never to one that may only send a file.
    if !peer_trusted(shared, peer) {
        let _ = send_msg(link, ProtocolMessage::MediaStop(MediaStopBody { reason: "Confirm this computer on the phone first.".into() })).await;
        return;
    }
    if open.version != 1 {
        let _ = send_msg(link, ProtocolMessage::MediaStop(MediaStopBody { reason: "The phone did not accept the camera session.".into() })).await;
        if shared.media.lock().unwrap_or_else(PoisonError::into_inner).is_none() {
            (shared.media_emit)(MediaNotice::Stopped { reason: "stop".into() });
        }
        return;
    }
    let (tx, mut rx) = mpsc::unbounded_channel();
    let backlog = Arc::new(Backlog::default());
    install_media(shared, tx.clone(), Arc::clone(&backlog));
    (shared.media_emit)(MediaNotice::Opened {
        device_id: peer.info.device_id,
        video: open.video,
        audio: open.audio,
        max_width: open.max_width as u32,
        max_height: open.max_height as u32,
        max_fps: open.max_fps as u32,
    });
    let mut stop_reason = String::from("stop");
    let mut skipping = false;
    let mut keyframe_asked: Option<std::time::Instant> = None;
    let mut next_send: Option<std::time::Instant> = None;
    loop {
        tokio::select! {
            cmd = rx.recv() => {
                if let Some(MediaOut::Sample { data, .. }) = &cmd {
                    backlog.taken(data.len());
                }
                // Video the queue had no room for is gone, and the frames after it refer back to it.
                if backlog.take_lost() {
                    skipping = true;
                }
                let stop = match cmd {
                    Some(MediaOut::Ready(body)) => send_msg(link, ProtocolMessage::MediaReady(body)).await.is_err(),
                    Some(MediaOut::Sample { video: true, flags, queued, .. })
                        if !keep_video(flags & nexus_protocol::MEDIA_KEYFRAME != 0, queued.elapsed(), &mut skipping) =>
                    {
                        if keyframe_asked.is_none_or(|asked| asked.elapsed() >= KEYFRAME_RETRY) {
                            keyframe_asked = Some(std::time::Instant::now());
                            (shared.media_emit)(MediaNotice::KeyframeWanted);
                        }
                        false
                    }
                    Some(MediaOut::Sample { video, timestamp_us, flags, data, .. }) => {
                        // A frame too large to send is dropped; the session goes on.
                        let Ok(parts) = MediaSample::split(timestamp_us, flags, &data) else { continue };
                        if video && flags & nexus_protocol::MEDIA_KEYFRAME != 0 {
                            keyframe_asked = None;
                        }
                        let mut failed = false;
                        for part in parts {
                            if video {
                                let wait = pace_video(&mut next_send, std::time::Instant::now(), part.data.len());
                                if !wait.is_zero() {
                                    tokio::time::sleep(wait).await;
                                }
                            }
                            let message = if video {
                                ProtocolMessage::MediaVideo(part)
                            } else {
                                ProtocolMessage::MediaAudio(part)
                            };
                            if send_msg(link, message).await.is_err() {
                                failed = true;
                                break;
                            }
                        }
                        failed
                    }
                    Some(MediaOut::Stop { reason }) => {
                        stop_reason = reason.clone();
                        let _ = send_msg(link, ProtocolMessage::MediaStop(MediaStopBody { reason })).await;
                        true
                    }
                    None => true,
                };
                if stop {
                    break;
                }
            }
            incoming = recv(link) => {
                match incoming {
                    Ok(ProtocolMessage::MediaStop(body)) => {
                        stop_reason = body.reason;
                        break;
                    }
                    Ok(_) => {}
                    Err(_) => break,
                }
            }
        }
    }
    if clear_media(shared, &tx) {
        (shared.media_emit)(MediaNotice::Stopped { reason: stop_reason });
    }
}

pub(crate) fn install_stream(shared: &Shared, tx: mpsc::UnboundedSender<StreamOut>, backlog: Arc<Backlog>) {
    let mut slot = shared.stream.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(old) = slot.replace(StreamSlot { tx, backlog }) {
        let _ = old.tx.send(StreamOut::Stop { reason: "replaced".into() });
    }
}

fn clear_stream(shared: &Shared, tx: &mpsc::UnboundedSender<StreamOut>) -> bool {
    let mut slot = shared.stream.lock().unwrap_or_else(PoisonError::into_inner);
    if slot.as_ref().is_some_and(|current| current.tx.same_channel(tx)) {
        *slot = None;
        true
    } else {
        false
    }
}

/// Tests hold the stream's first message back this long, as a slow phone Wi-Fi link does.
#[cfg(test)]
pub(crate) static LATE_STREAM_OPEN_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

fn stream_accepts(open: &nexus_protocol::StreamOpenBody) -> bool {
    open.version == 1 && matches!(open.sample_rate, 44_100 | 48_000) && (1..=2).contains(&open.channels)
}

/// The computer end: it plays its own sound on a phone that announced `media-streaming`.
/// The slot was installed by the node before connecting, so samples queue while the handshake runs.
#[allow(clippy::too_many_arguments)]
pub async fn stream_client_session(
    mut link: TlsLink,
    tls_fp: [u8; 32],
    shared: Arc<Shared>,
    host: String,
    port: u16,
    open: nexus_protocol::StreamOpenBody,
    generation: u64,
    tx: mpsc::UnboundedSender<StreamOut>,
    mut rx: mpsc::UnboundedReceiver<StreamOut>,
    backlog: Arc<Backlog>,
) {
    link.low_latency();
    let current = |shared: &Shared| shared.stream_generation.load(Ordering::SeqCst) == generation;
    let peer = match handshake(&mut link, tls_fp, &shared, true, None, false).await {
        Ok(peer) => peer,
        Err(err) => {
            if clear_stream(&shared, &tx) && current(&shared) {
                (shared.media_emit)(MediaNotice::StreamStopped { reason: err.to_string() });
            }
            return;
        }
    };
    remember(&shared, &peer, &host, port);
    retain(&shared, peer.info.device_id);
    if !feature_shared(&shared, &peer, "media-streaming") {
        release(&shared, peer.info.device_id);
        if clear_stream(&shared, &tx) && current(&shared) {
            (shared.media_emit)(MediaNotice::StreamStopped { reason: "This device does not play sound from computers.".into() });
        }
        return;
    }
    #[cfg(test)]
    {
        let late = LATE_STREAM_OPEN_MS.load(Ordering::SeqCst);
        if late > 0 {
            tokio::time::sleep(Duration::from_millis(late)).await;
        }
    }
    let mut reason = String::from("stop");
    if send_msg(&mut link, ProtocolMessage::StreamOpen(open)).await.is_err() {
        reason = "The device did not answer.".into();
    } else {
        loop {
            tokio::select! {
                out = rx.recv() => match out {
                    Some(StreamOut::Audio { timestamp_us, data }) => {
                        backlog.taken(data.len());
                        let Ok(parts) = MediaSample::split(timestamp_us, 0, &data) else { continue };
                        let mut failed = false;
                        for part in parts {
                            if send_msg(&mut link, ProtocolMessage::StreamAudio(part)).await.is_err() {
                                failed = true;
                                break;
                            }
                        }
                        if failed {
                            reason = "The device went away.".into();
                            break;
                        }
                    }
                    Some(StreamOut::Stop { reason: why }) => {
                        let _ = send_msg(&mut link, ProtocolMessage::StreamStop(MediaStopBody { reason: why.clone() })).await;
                        reason = why;
                        break;
                    }
                    None => break,
                },
                incoming = recv(&mut link) => match incoming {
                    Ok(ProtocolMessage::StreamStop(body)) => {
                        reason = body.reason;
                        break;
                    }
                    Ok(_) => {}
                    Err(_) => {
                        reason = "The device went away.".into();
                        break;
                    }
                },
            }
        }
    }
    release(&shared, peer.info.device_id);
    if clear_stream(&shared, &tx) && current(&shared) {
        (shared.media_emit)(MediaNotice::StreamStopped { reason });
    }
}

/// The phone end: a trusted computer plays its sound here. Samples go to the app as `StreamAudio`.
async fn stream_server(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, open: nexus_protocol::StreamOpenBody) {
    link.low_latency();
    let trusted = shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint) == TrustDecision::Trusted;
    if !trusted || !feature_shared(shared, peer, "media-streaming") || !stream_accepts(&open) {
        let _ = send_msg(link, ProtocolMessage::StreamStop(MediaStopBody { reason: "This device does not play this sound.".into() })).await;
        return;
    }
    let (tx, mut rx) = mpsc::unbounded_channel();
    install_stream(shared, tx.clone(), Arc::new(Backlog::default()));
    (shared.media_emit)(MediaNotice::StreamOpened { device_id: peer.info.device_id, sample_rate: open.sample_rate, channels: open.channels as u32 });
    let mut assembler = MediaAssembler::default();
    let mut reason = String::from("stop");
    loop {
        tokio::select! {
            out = rx.recv() => match out {
                Some(StreamOut::Stop { reason: why }) => {
                    let _ = send_msg(link, ProtocolMessage::StreamStop(MediaStopBody { reason: why.clone() })).await;
                    reason = why;
                    break;
                }
                Some(StreamOut::Audio { .. }) => {}
                None => break,
            },
            incoming = recv(link) => match incoming {
                Ok(ProtocolMessage::StreamAudio(sample)) => {
                    if let Some((timestamp_us, _, bytes)) = assembler.push(sample) {
                        (shared.media_emit)(MediaNotice::StreamAudio { timestamp_us, bytes });
                    }
                }
                Ok(ProtocolMessage::StreamStop(body)) => {
                    reason = body.reason;
                    break;
                }
                Ok(_) => {}
                Err(_) => {
                    reason = "The computer went away.".into();
                    break;
                }
            },
        }
    }
    if clear_stream(shared, &tx) {
        (shared.media_emit)(MediaNotice::StreamStopped { reason });
    }
}

/// A video frame that waited this long behind a stalled link is old news to the viewer.
const STALE_VIDEO: Duration = Duration::from_millis(500);

/// Whether a queued video frame still goes out. Once one is stale, every frame up to the next keyframe
/// is dropped too, because those frames refer back to the dropped one. The phones send a keyframe
/// every two seconds, so a slow link shows a short skip instead of a delay that keeps growing.
fn keep_video(keyframe: bool, waited: Duration, skipping: &mut bool) -> bool {
    if keyframe {
        *skipping = false;
        return true;
    }
    if *skipping || waited > STALE_VIDEO {
        *skipping = true;
        return false;
    }
    true
}

/// How often the phone is asked again while it still has not sent the keyframe.
const KEYFRAME_RETRY: Duration = Duration::from_secs(1);

/// The rate video leaves the phone at. A normal frame fits well inside one frame time and is not held;
/// a keyframe several parts long is spread over a few milliseconds instead of filling the Wi-Fi queue at once.
const VIDEO_PACE_BITS_PER_SECOND: u64 = 80_000_000;

/// How long to wait before the next video part so the stream stays at VIDEO_PACE_BITS_PER_SECOND.
/// The schedule carries over between frames, so a frame right after a keyframe waits its turn too.
fn pace_video(next: &mut Option<std::time::Instant>, now: std::time::Instant, bytes: usize) -> Duration {
    let start = match *next {
        Some(at) if at > now => at,
        _ => now,
    };
    let span = Duration::from_nanos((bytes as u64).saturating_mul(8).saturating_mul(1_000_000_000) / VIDEO_PACE_BITS_PER_SECOND);
    *next = Some(start + span);
    start - now
}

fn install_media(shared: &Shared, tx: mpsc::UnboundedSender<MediaOut>, backlog: Arc<Backlog>) {
    let mut slot = shared.media.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(old) = slot.replace(MediaSlot { tx, backlog }) {
        let _ = old.tx.send(MediaOut::Stop { reason: "stop".into() });
    }
}

fn clear_media(shared: &Shared, tx: &mpsc::UnboundedSender<MediaOut>) -> bool {
    let mut slot = shared.media.lock().unwrap_or_else(PoisonError::into_inner);
    if slot.as_ref().is_some_and(|current| current.tx.same_channel(tx)) {
        *slot = None;
        true
    } else {
        false
    }
}

fn report_handshake_error(shared: &Shared, err: &NexusError) {
    match err {
        NexusError::Cancelled | NexusError::Rejected => {}
        NexusError::Io(message) if quiet_disconnect(message) => {}
        _ => (shared.emit)(NexusEvent::Error { message: err.to_string() }),
    }
}

fn quiet_disconnect(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    lower == "timeout"
        || lower.contains("connection closed")
        || lower.contains("close_notify")
        || lower.contains("unexpected eof")
        || lower.contains("connection reset")
        || lower.contains("forcibly closed")
        || lower.contains("broken pipe")
        || lower.contains("os error 32")
        || lower.contains("os error 54")
        || lower.contains("os error 104")
        || lower.contains("os error 10054")
        || lower.contains("os error 10053")
}

/// The other side closed the socket while a file was moving. That is a cancel
/// from the receiver, not a failed send.
fn peer_went_away(err: &NexusError) -> bool {
    let NexusError::Io(message) = err else {
        return false;
    };
    let lower = message.to_ascii_lowercase();
    lower.contains("broken pipe")
        || lower.contains("connection reset")
        || lower.contains("connection abort")
        || lower.contains("forcibly closed")
        || lower.contains("os error 32")
        || lower.contains("os error 54")
        || lower.contains("os error 104")
        || lower.contains("os error 10054")
        || lower.contains("os error 10053")
}

fn drop_link(shared: &Shared, id: Uuid, ours: &mpsc::UnboundedSender<Command>) {
    let removed = {
        let mut links = shared.links.lock().unwrap_or_else(PoisonError::into_inner);
        if links.get(&id).is_some_and(|current| current.same_channel(ours)) {
            links.remove(&id);
            true
        } else {
            false
        }
    };
    if removed {
        shared
            .ping_rtt
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&id);
    }
}

struct Lane {
    image: Option<ImageSend>,
    file: Option<FileSend>,
    waiting: VecDeque<Command>,
    prefer_file: bool,
}

struct ImageSend {
    id: Uuid,
    bytes: Vec<u8>,
    offset: usize,
    ack: oneshot::Sender<Result<(), NexusError>>,
}

impl Lane {
    fn busy(&self) -> bool {
        self.image.is_some() || self.file.is_some()
    }

    fn take_ready(&mut self) -> Option<Command> {
        let index = self.waiting.iter().position(|command| match command {
            Command::SendClipboardImage { .. } => self.image.is_none(),
            Command::SendFile { .. } => self.file.is_none(),
            Command::SendClipboard { .. } | Command::Ping { .. } | Command::RequestDeviceStatus { .. } | Command::ReplyDeviceStatus { .. } | Command::SendFind { .. } | Command::SendFeature { .. } | Command::SendPresence { .. } | Command::Revoke(_) | Command::Close => true,
        })?;
        self.waiting.remove(index)
    }

    fn abandon(&mut self, err: NexusError) {
        if let Some(image) = self.image.take() {
            let _ = image.ack.send(Err(err.clone()));
        }
        if let Some(file) = self.file.take() {
            if let Some(ack) = file.ack {
                let _ = ack.send(Err(err.clone()));
            }
        }
        while let Some(command) = self.waiting.pop_front() {
            fail_command(command, err.clone());
        }
    }
}

fn fail_command(command: Command, err: NexusError) {
    match command {
        Command::SendFile { ack, .. } => {
            let _ = ack.send(Err(err));
        }
        Command::SendClipboard { ack, .. } => {
            let _ = ack.send(Err(err));
        }
        Command::SendClipboardImage { ack, .. } => {
            let _ = ack.send(Err(err));
        }
        Command::Ping { ack } | Command::RequestDeviceStatus { ack } | Command::ReplyDeviceStatus { ack, .. } | Command::SendFind { ack, .. } | Command::SendFeature { ack, .. } => {
            let _ = ack.send(Err(err));
        }
        Command::SendPresence { .. } | Command::Revoke(_) | Command::Close => {}
    }
}

async fn run_session(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    commands: &mut mpsc::UnboundedReceiver<Command>,
    exit_when_commands_end: bool,
    report_incoming: bool,
) {
    let mut lane = Lane {
        image: None,
        file: None,
        waiting: VecDeque::new(),
        prefer_file: true,
    };
    let mut open = true;
    loop {
        if let Some(command) = lane.take_ready() {
            if handle_command(link, shared, peer, &mut lane, command).await {
                break;
            }
            continue;
        }
        if lane.busy() {
            tokio::select! {
                biased;
                command = commands.recv(), if open => {
                    match command {
                        Some(command) => {
                            if handle_command(link, shared, peer, &mut lane, command).await {
                                break;
                            }
                        }
                        None => {
                            open = false;
                            if exit_when_commands_end {
                                break;
                            }
                        }
                    }
                }
                _ = std::future::ready(()) => {
                    if step_lane(link, shared, peer, &mut lane).await {
                        break;
                    }
                }
            }
        } else if open {
            tokio::select! {
                command = commands.recv() => {
                    match command {
                        Some(command) => {
                            if handle_command(link, shared, peer, &mut lane, command).await {
                                break;
                            }
                        }
                        None => {
                            open = false;
                            if exit_when_commands_end {
                                break;
                            }
                        }
                    }
                }
                incoming = recv_idle(link) => {
                    if !note_incoming(link, shared, peer, incoming, report_incoming, commands).await {
                        break;
                    }
                    if play_later(link, shared, peer, &mut lane).await {
                        break;
                    }
                }
            }
        } else {
            match recv_idle(link).await {
                Ok(message) => {
                    if handle_server_message(link, shared, peer, message, commands).await.is_err() {
                        break;
                    }
                    if play_later(link, shared, peer, &mut lane).await {
                        break;
                    }
                }
                Err(err) => {
                    if report_incoming {
                        let text = err.to_string();
                        if !quiet_disconnect(&text) {
                            (shared.emit)(NexusEvent::Error { message: text });
                        }
                    }
                    break;
                }
            }
        }
    }
    lane.abandon(NexusError::Io("connection closed".into()));
}

async fn note_incoming(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    incoming: Result<ProtocolMessage, NexusError>,
    report_incoming: bool,
    commands: &mut mpsc::UnboundedReceiver<Command>,
) -> bool {
    match incoming {
        Ok(message) => handle_server_message(link, shared, peer, message, commands).await.is_ok(),
        Err(err) => {
            if report_incoming {
                let text = err.to_string();
                if !quiet_disconnect(&text) {
                    (shared.emit)(NexusEvent::Error { message: text });
                }
            }
            false
        }
    }
}

async fn handle_command(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, lane: &mut Lane, command: Command) -> bool {
    match command {
        Command::SendFile { paths, drag, ack } => {
            if lane.file.is_some() {
                lane.waiting.push_back(Command::SendFile { paths, drag, ack });
                return false;
            }
            let mut plan = match plan_file(shared, &paths, drag).await {
                Ok(plan) => plan,
                Err(err) => {
                    let broken = link_closed(&err);
                    let _ = ack.send(Err(err));
                    return broken;
                }
            };
            // The persistent session does not reconnect itself; a fresh connection resumes.
            plan.resumable = false;
            match begin_file(link, shared, peer, &mut plan, drag, false).await {
                Ok(mut file) => {
                    file.ack = Some(ack);
                    lane.file = Some(file);
                    false
                }
                Err(err) => {
                    let broken = link_closed(&err);
                    let _ = ack.send(Err(err));
                    broken
                }
            }
        }
        Command::SendClipboard { text, ack } => {
            let result = push_clipboard(link, shared, peer, &text).await;
            let broken = result.as_ref().err().is_some_and(link_closed);
            let _ = ack.send(result);
            broken
        }
        Command::SendClipboardImage { bytes, ack } => {
            if lane.image.is_some() {
                lane.waiting.push_back(Command::SendClipboardImage { bytes, ack });
                return false;
            }
            if bytes.is_empty() || bytes.len() > MAX_CLIPBOARD_IMAGE {
                let _ = ack.send(Err(NexusError::InvalidArgument("clipboard photo is empty or too large".into())));
                return false;
            }
            if !peer.info.common.iter().any(|item| item == "clipboard") {
                let _ = ack.send(Err(NexusError::InvalidArgument("clipboard is not in the common set".into())));
                return false;
            }
            lane.image = Some(ImageSend { id: Uuid::new_v4(), bytes, offset: 0, ack });
            false
        }
        Command::Ping { ack } => {
            let result = ping(link).await;
            let broken = result.as_ref().err().is_some_and(link_closed);
            let _ = ack.send(result);
            broken
        }
        Command::RequestDeviceStatus { ack } => {
            let result = send_msg(link, ProtocolMessage::DeviceStatusRequest(DeviceStatusRequestBody {})).await;
            let broken = result.as_ref().err().is_some_and(link_closed);
            let _ = ack.send(result);
            broken
        }
        Command::SendFind { packet, ack } => {
            let result = push_find(link, peer, packet).await;
            let broken = result.as_ref().err().is_some_and(link_closed);
            let _ = ack.send(result);
            broken
        }
        Command::SendFeature { json, ack } => {
            let result = push_feature(link, shared, peer, json).await;
            let broken = result.as_ref().err().is_some_and(link_closed);
            let _ = ack.send(result);
            broken
        }
        Command::ReplyDeviceStatus { model, system, battery_percent, battery_state, ack } => {
            let result = send_msg(
                link,
                ProtocolMessage::DeviceStatus(DeviceStatusBody {
                    model,
                    system,
                    battery_percent,
                    battery_state,
                }),
            )
            .await;
            let broken = result.as_ref().err().is_some_and(link_closed);
            let _ = ack.send(result);
            broken
        }
        Command::SendPresence { key } => push_presence(link, shared, peer, &key).await.err().is_some_and(|err| link_closed(&err)),
        Command::Revoke(request) => {
            let _ = deliver_revocation(link, shared, peer, request).await;
            true
        }
        Command::Close => true,
    }
}

async fn step_lane(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, lane: &mut Lane) -> bool {
    let run_file = lane.file.is_some() && (lane.prefer_file || lane.image.is_none());
    if run_file {
        lane.prefer_file = false;
        let sending = lane.file.as_mut().expect("file");
        match step_file(link, shared, peer, sending).await {
            Ok(None) => false,
            Ok(Some(seal)) => {
                if let Some(file) = lane.file.take() {
                    if let Some(ack) = file.ack {
                        let _ = ack.send(Ok(seal));
                    }
                }
                false
            }
            Err(err) => {
                let broken = link_closed(&err);
                if let Some(file) = lane.file.take() {
                    send_failed(shared, file.transfer_id, &err);
                    if let Some(ack) = file.ack {
                        let _ = ack.send(Err(err));
                    }
                }
                broken
            }
        }
    } else if lane.image.is_some() {
        lane.prefer_file = lane.file.is_some();
        let image = lane.image.as_mut().expect("image");
        match step_image(link, shared, peer, image).await {
            Ok(false) => false,
            Ok(true) => {
                if let Some(image) = lane.image.take() {
                    let _ = image.ack.send(Ok(()));
                }
                false
            }
            Err(err) => {
                let broken = link_closed(&err) || matches!(err, NexusError::Protocol(_));
                if let Some(image) = lane.image.take() {
                    let _ = image.ack.send(Err(err));
                }
                broken
            }
        }
    } else {
        false
    }
}

async fn step_image(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, image: &mut ImageSend) -> Result<bool, NexusError> {
    drain_session(link, shared, peer).await?;
    if image.offset >= image.bytes.len() {
        return Ok(true);
    }
    let mut burst = Vec::with_capacity(IMAGE_BURST + nexus_protocol::MAX_CHUNK_DATA as usize);
    image.offset = take_image_burst(&mut burst, image.id, image.bytes.len() as u64, &image.bytes, image.offset, IMAGE_BURST)?;
    link.write_raw(&burst).await.map_err(|e| NexusError::Io(e.to_string()))?;
    Ok(image.offset >= image.bytes.len())
}

fn link_closed(err: &NexusError) -> bool {
    matches!(err, NexusError::Io(message) if message.contains("connection closed"))
}

async fn push_clipboard(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, text: &str) -> Result<(), NexusError> {
    if !peer.info.common.iter().any(|item| item == "clipboard") {
        return Err(NexusError::InvalidArgument("clipboard is not in the common set".into()));
    }
    if text.is_empty() || text.len() > MAX_CLIPBOARD_TEXT {
        return Err(NexusError::InvalidArgument("clipboard text is empty or too long".into()));
    }
    drain_session(link, shared, peer).await?;
    let mut offset = 0usize;
    while offset < text.len() {
        let mut burst = Vec::new();
        let next = take_text_burst(&mut burst, text, offset, TEXT_BURST)?;
        if next == offset {
            return Err(NexusError::InvalidArgument("clipboard text is empty or too long".into()));
        }
        link.write_raw(&burst).await.map_err(|e| NexusError::Io(e.to_string()))?;
        offset = next;
        if offset < text.len() {
            drain_session(link, shared, peer).await?;
        }
    }
    Ok(())
}

pub const MAX_CLIPBOARD_TEXT: usize = 200 * 1024 * 1024;
const TEXT_BURST: usize = 1024 * 1024;

#[cfg(test)]
fn clipboard_frames(text: &str) -> Result<Vec<Vec<u8>>, NexusError> {
    if text.is_empty() || text.len() > MAX_CLIPBOARD_TEXT {
        return Err(NexusError::InvalidArgument("clipboard text is empty or too long".into()));
    }
    let mut frames = Vec::new();
    let mut offset = 0usize;
    while offset < text.len() {
        let (end, frame) = next_text_frame(text, offset)?;
        frames.push(frame);
        offset = end;
    }
    Ok(frames)
}

fn take_text_burst(out: &mut Vec<u8>, text: &str, offset: usize, limit: usize) -> Result<usize, NexusError> {
    let mut next = offset;
    while next < text.len() && out.len() < limit {
        let (end, frame) = next_text_frame(text, next)?;
        if !out.is_empty() && out.len() + frame.len() > limit {
            break;
        }
        out.extend_from_slice(&frame);
        next = end;
    }
    Ok(next)
}

fn next_text_frame(text: &str, offset: usize) -> Result<(usize, Vec<u8>), NexusError> {
    let total = text.len() as u64;
    let room = (nexus_protocol::MAX_CONTROL as usize).saturating_sub(128).max(1);
    let mut end = floor_char(text, (offset + room).min(text.len()));
    if end <= offset {
        end = offset + text[offset..].chars().next().map(|ch| ch.len_utf8()).unwrap_or(0);
    }
    loop {
        let whole = offset == 0 && end == text.len();
        let frame = encode_message(&ProtocolMessage::ClipboardText(ClipboardTextBody {
            text: text[offset..end].to_string(),
            offset: if whole { None } else { Some(offset as u64) },
            total: if whole { None } else { Some(total) },
        }));
        match frame {
            Ok(frame) => return Ok((end, frame)),
            Err(nexus_protocol::ProtocolError::TooLarge) => {
                let span = end - offset;
                if span <= 1 {
                    return Err(NexusError::InvalidArgument("clipboard text is empty or too long".into()));
                }
                let next = floor_char(text, offset + span / 2);
                if next <= offset {
                    return Err(NexusError::InvalidArgument("clipboard text is empty or too long".into()));
                }
                end = next;
            }
            Err(err) => return Err(NexusError::Protocol(err.to_string())),
        }
    }
}

fn floor_char(text: &str, mut index: usize) -> usize {
    if index > text.len() {
        index = text.len();
    }
    while index > 0 && !text.is_char_boundary(index) {
        index -= 1;
    }
    index
}

pub const MAX_CLIPBOARD_IMAGE: usize = 200 * 1024 * 1024;
const IMAGE_BURST: usize = 1024 * 1024;

fn take_image_burst(out: &mut Vec<u8>, id: Uuid, total: u64, bytes: &[u8], offset: usize, limit: usize) -> Result<usize, NexusError> {
    let mut next = offset;
    while next < bytes.len() && out.len() < limit {
        let end = (next + nexus_protocol::MAX_CHUNK_DATA as usize).min(bytes.len());
        let frame = encode_message(&ProtocolMessage::ClipboardImage(ClipboardImageChunk {
            id,
            offset: next as u64,
            total,
            data: bytes[next..end].to_vec(),
        }))
        .map_err(|e| NexusError::Protocol(e.to_string()))?;
        if !out.is_empty() && out.len() + frame.len() > limit {
            break;
        }
        out.extend_from_slice(&frame);
        next = end;
    }
    Ok(next)
}

async fn drain_session(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer) -> Result<(), NexusError> {
    let (_, mut commands) = mpsc::unbounded_channel();
    loop {
        match recv_for(link, Duration::from_millis(0)).await? {
            Some(message) => handle_server_message(link, shared, peer, message, &mut commands).await?,
            None => return Ok(()),
        }
    }
}

async fn finish_lane(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, lane: &mut Lane) -> bool {
    while lane.busy() {
        if step_lane(link, shared, peer, lane).await {
            return true;
        }
    }
    false
}

fn absorb_clipboard_text(parts: &mut HashMap<Uuid, ClipboardTextPart>, device: Uuid, body: ClipboardTextBody) -> Option<String> {
    let (Some(offset), Some(total)) = (body.offset, body.total) else {
        parts.remove(&device);
        if body.offset.is_some() || body.total.is_some() || body.text.is_empty() {
            return None;
        }
        return Some(body.text);
    };
    if total == 0 || total > MAX_CLIPBOARD_TEXT as u64 || body.text.is_empty() {
        parts.remove(&device);
        return None;
    }
    if offset == 0 {
        parts.insert(device, ClipboardTextPart { total, data: String::new() });
    }
    let part = parts.get_mut(&device)?;
    if part.total != total || offset != part.data.len() as u64 {
        parts.remove(&device);
        return None;
    }
    if part.data.len() as u64 + body.text.len() as u64 > part.total {
        parts.remove(&device);
        return None;
    }
    part.data.push_str(&body.text);
    if part.data.len() as u64 == part.total {
        return parts.remove(&device).map(|part| part.data);
    }
    None
}

/// Adds one chunk of the photo `device` is sending. A device sends one photo at a time: the first chunk of a new
/// photo drops the unfinished one, and a chunk of any other photo is ignored. Each photo used to be kept under
/// the id the sender chose, so one device could hold up to 200 MB per id.
fn absorb_clipboard_image(parts: &mut HashMap<Uuid, ClipboardImagePart>, device: Uuid, chunk: ClipboardImageChunk) -> Option<Vec<u8>> {
    if chunk.total == 0 || chunk.total > MAX_CLIPBOARD_IMAGE as u64 || chunk.data.is_empty() {
        parts.remove(&device);
        return None;
    }
    if chunk.offset == 0 {
        parts.insert(device, ClipboardImagePart { id: chunk.id, total: chunk.total, data: Vec::new() });
    }
    let part = parts.get_mut(&device)?;
    if part.id != chunk.id {
        return None;
    }
    if part.total != chunk.total || chunk.offset as usize != part.data.len() {
        parts.remove(&device);
        return None;
    }
    if part.data.len() as u64 + chunk.data.len() as u64 > part.total {
        parts.remove(&device);
        return None;
    }
    part.data.extend_from_slice(&chunk.data);
    if part.data.len() as u64 == part.total {
        return parts.remove(&device).map(|part| part.data);
    }
    None
}

/// The clipboard reassembly as a session runs it, for `fuzz/`: text and photo pieces from any number of devices.
#[cfg(feature = "fuzz")]
#[derive(Default)]
pub struct ClipboardReassembly {
    text: HashMap<Uuid, ClipboardTextPart>,
    image: HashMap<Uuid, ClipboardImagePart>,
}

#[cfg(feature = "fuzz")]
impl ClipboardReassembly {
    pub fn text(&mut self, device: Uuid, body: ClipboardTextBody) -> Option<String> {
        let whole = absorb_clipboard_text(&mut self.text, device, body);
        assert!(whole.as_ref().is_none_or(|text| !text.is_empty() && text.len() <= MAX_CLIPBOARD_TEXT));
        assert!(self.text.values().all(|part| part.data.len() as u64 <= part.total));
        whole
    }

    pub fn image(&mut self, device: Uuid, chunk: ClipboardImageChunk) -> Option<Vec<u8>> {
        let whole = absorb_clipboard_image(&mut self.image, device, chunk);
        assert!(whole.as_ref().is_none_or(|bytes| !bytes.is_empty() && bytes.len() <= MAX_CLIPBOARD_IMAGE));
        assert!(self.image.values().all(|part| part.data.len() as u64 <= part.total));
        whole
    }
}

/// The file extension that matches the photo's bytes. The apps send PNG; a `.jpg` name used to hide that.
fn image_extension(bytes: &[u8]) -> &'static str {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        "png"
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        "jpg"
    } else if bytes.starts_with(b"GIF8") {
        "gif"
    } else if bytes.starts_with(b"II*\0") || bytes.starts_with(b"MM\0*") {
        "tiff"
    } else if bytes.len() > 12 && &bytes[4..8] == b"ftyp" && matches!(&bytes[8..12], b"heic" | b"heix" | b"mif1") {
        "heic"
    } else {
        "img"
    }
}

/// Writes the photo where the app picks it up. It goes to the app's own data, not the download folder:
/// an app with clipboard sync turned off leaves the file, and the core clears that folder at the next start.
fn publish_clipboard_image(shared: &Shared, device: Uuid, bytes: &[u8]) {
    let dir = shared.clip_dir.clone();
    if blocking(|| fs::create_dir_all(&dir)).is_err() {
        return;
    }
    let path = dir.join(format!("nexus-clipboard-{}.{}", Uuid::new_v4(), image_extension(bytes)));
    if blocking(|| fs::write(&path, bytes)).is_err() {
        return;
    }
    (shared.emit)(NexusEvent::ClipboardImageReceived {
        device_id: device,
        path: path.to_string_lossy().into_owned(),
    });
}

#[allow(clippy::too_many_arguments)]
pub async fn transfer_session(
    mut link: TlsLink,
    tls_fp: [u8; 32],
    shared: Arc<Shared>,
    host: String,
    port: u16,
    addr: SocketAddr,
    paths: Vec<PathBuf>,
    drag: Option<Uuid>,
    expect: Option<Uuid>,
) -> Result<String, NexusError> {
    let mut peer = handshake(&mut link, tls_fp, &shared, true, expect, true).await?;
    remember(&shared, &peer, &host, port);
    retain(&shared, peer.info.device_id);
    let peer_id = peer.info.device_id;
    let mut plan: Option<FilePlan> = None;
    let mut retries = 0usize;
    let delays = [
        Duration::from_millis(250),
        Duration::from_secs(1),
        Duration::from_secs(3),
    ];
    let result = loop {
        match send_attempt(&mut link, &shared, &peer, &paths, drag, &mut plan, retries > 0).await {
            Ok(seal) => break Ok(seal),
            Err(err) => {
                let can_retry = retries < delays.len()
                    && plan.as_ref().is_some_and(|p| {
                        p.started
                            && p.resumable
                            && !stop_requested(&shared, p.transfer_id, p.epoch)
                    })
                    && resume_error_waiting(&err);
                if !can_retry {
                    break Err(finish_send_error(&shared, plan.as_ref(), err));
                }
                let (transfer_id, epoch) = plan.as_ref().map(|p| (p.transfer_id, p.epoch)).unwrap_or_default();
                tokio::time::sleep(delays[retries]).await;
                if stop_requested(&shared, transfer_id, epoch) {
                    (shared.emit)(NexusEvent::TransferCancelled { transfer_id });
                    break Err(NexusError::Cancelled);
                }
                retries += 1;
                let tls = TlsTransport::new(material_of(&shared.identity));
                let (next_link, fp) = match tls.connect(addr).await {
                    Ok(pair) => pair,
                    Err(err) => {
                        break Err(finish_send_error(&shared, plan.as_ref(), NexusError::Io(err.to_string())));
                    }
                };
                link = next_link;
                match handshake(&mut link, fp, &shared, true, Some(peer_id), true).await {
                    Ok(next_peer) if next_peer.info.device_id == peer_id => {
                        peer = next_peer;
                        remember(&shared, &peer, &host, port);
                    }
                    Ok(_) => break Err(finish_send_error(&shared, plan.as_ref(), NexusError::Rejected)),
                    Err(err) => break Err(finish_send_error(&shared, plan.as_ref(), err)),
                }
            }
        }
    };
    if retries > 0 {
        note_resume(&shared.resume_stats, peer_id, result.is_ok());
    }
    release(&shared, peer_id);
    result
}

fn retain(shared: &Shared, id: Uuid) {
    *shared.presence.lock().unwrap_or_else(PoisonError::into_inner).entry(id).or_insert(0) += 1;
}

fn release(shared: &Shared, id: Uuid) {
    let mut presence = shared.presence.lock().unwrap_or_else(PoisonError::into_inner);
    let left = presence.get_mut(&id).map(|count| {
        *count = count.saturating_sub(1);
        *count
    }).unwrap_or(0);
    if left == 0 {
        presence.remove(&id);
        drop(presence);
        shared.peers.lock().unwrap_or_else(PoisonError::into_inner).remove(&id);
        (shared.emit)(NexusEvent::DeviceLost { device_id: id });
    }
}

/// Puts back the capabilities a device announced before a camera or sound connection replaced them.
fn keep_announced(shared: &Shared, id: Uuid, announced: Option<(Vec<String>, Vec<String>)>) {
    let Some((capabilities, common)) = announced else {
        return;
    };
    let changed = {
        let mut map = shared.peers.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(record) = map.get_mut(&id) else {
            return;
        };
        let changed = record.common != common;
        record.capabilities = capabilities;
        record.common = common.clone();
        changed
    };
    if changed {
        (shared.emit)(NexusEvent::CapabilityChanged { device_id: id, common });
    }
}

fn remember(shared: &Shared, peer: &VerifiedPeer, host: &str, port: u16) {
    let mut map = shared.peers.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(existing) = map.get_mut(&peer.info.device_id) {
        existing.name = peer.info.name.clone();
        existing.platform = peer.info.platform.clone();
        existing.fingerprint = peer.info.fingerprint.clone();
        existing.capabilities = peer.info.capabilities.clone();
        existing.common = peer.info.common.clone();
        if !host.is_empty() && host != "incoming" {
            existing.host = host.to_string();
            existing.port = port;
        }
        return;
    }
    let mut info = peer.info.clone();
    if host.is_empty() || host == "incoming" {
        info.host.clear();
        info.port = 0;
    } else {
        info.host = host.to_string();
        info.port = port;
    }
    map.insert(info.device_id, info);
}

/// What a connection to a known device reports when another device answered at its address.
pub const OTHER_DEVICE: &str = "Another device answered at this address.";

/// Whether `err` is a connection that reached another device than the one asked for. Nothing was sent on it.
pub fn is_other_device(err: &NexusError) -> bool {
    matches!(err, NexusError::Protocol(message) if message == OTHER_DEVICE)
}

/// A connection made to reach `expected` goes on only with that device. A device this side keeps a record of
/// (trusted or blocked) must answer with its own id and the key it paired with; anything else is another device
/// at that address. An id with no record is the rotating id of a device not paired yet: the pairing decides.
fn check_expected(shared: &Shared, remote: &VerifiedPeer, expected: Uuid) -> Result<(), NexusError> {
    let trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
    if trust.stored(expected) == TrustDecision::Unknown {
        return Ok(());
    }
    if remote.info.device_id == expected && trust.evaluate(expected, &remote.info.fingerprint) == TrustDecision::Trusted {
        return Ok(());
    }
    Err(NexusError::Protocol(OTHER_DEVICE.into()))
}

/// `files_only` is for a client that only sends files: to a device it does not trust it asks for no pairing.
async fn handshake(link: &mut TlsLink, tls_fp: [u8; 32], shared: &Shared, client: bool, expect: Option<Uuid>, files_only: bool) -> Result<VerifiedPeer, NexusError> {
    bound_handshake(link, tls_fp, shared, client, expect, files_only, None).await
}

#[derive(Clone, Copy)]
pub(crate) enum DirectTarget {
    Radio(Uuid), // rotating id, possibly not yet recognized
    Refresh { seen: Uuid, peer: Uuid, revision: u64 },
    Wifi(Uuid),  // trusted device id
}

#[derive(Clone, Copy)]
struct DirectBinding {
    local: [u8; 16],
    remote: [u8; 16],
    target: DirectTarget,
}

/// The two signed HELLO nonces come from the TLS exporter on Direct. A radio
/// pairing uses the advertised ids, Wi-Fi uses a secret from that BLE exchange.
pub(crate) async fn direct_handshake(
    link: &mut TlsLink, tls_fp: [u8; 32], shared: &Shared, client: bool, target: DirectTarget, context: &[u8],
) -> Result<VerifiedPeer, NexusError> {
    let binding = link.direct_exporter(context).map_err(|_| NexusError::Rejected)?;
    let mut first = [0; 16];
    let mut second = [0; 16];
    first.copy_from_slice(&binding[..16]);
    second.copy_from_slice(&binding[16..]);
    let (local, remote) = if client { (first, second) } else { (second, first) };
    let trusted = match target {
        DirectTarget::Wifi(id) => Some(id),
        DirectTarget::Radio(_) | DirectTarget::Refresh { .. } => None,
    };
    let binding = DirectBinding { local, remote, target };
    let peer = bound_handshake(link, tls_fp, shared, client, trusted, false, Some(binding)).await?;
    if peer.guest || !peer_trusted(shared, &peer) {
        return Err(NexusError::Rejected);
    }
    Ok(peer)
}

pub(crate) async fn run_direct(
    mut link: TlsLink, shared: Arc<Shared>, peer: VerifiedPeer, mut commands: mpsc::UnboundedReceiver<Command>,
    cleanup: impl FnOnce(),
) {
    let id = peer.info.device_id;
    remember(&shared, &peer, "incoming", 0);
    retain(&shared, id);
    run_session(&mut link, &shared, &peer, &mut commands, true, true).await;
    // Unpublish the direct route before release reports the device lost, so whoever
    // hears of the loss already sees no direct session.
    cleanup();
    release(&shared, id);
}

fn direct_refresh_target(shared: &Shared, peer: &VerifiedPeer, target: DirectTarget) -> Result<Option<Uuid>, NexusError> {
    let trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
    let id = peer.info.device_id;
    match target {
        DirectTarget::Wifi(expected) => {
            if expected != id || trust.evaluate(id, &peer.info.fingerprint) != TrustDecision::Trusted {
                return Err(NexusError::Rejected);
            }
        }
        DirectTarget::Radio(seen) | DirectTarget::Refresh { seen, .. } => {
            if let DirectTarget::Refresh { peer: expected, revision, .. } = target {
                if !peer.was_trusted || expected != id || peer.trust_revision != revision {
                    return Err(NexusError::Rejected);
                }
            }
            let known = trust.resolve_presence(seen.as_bytes());
            if trust.hidden(id) || known.is_some_and(|expected| expected != id) {
                return Err(NexusError::Rejected);
            }
            if peer.was_trusted {
                check_radio_trust(&trust, peer)?;
                return Ok(Some(seen));
            }
            if known.is_some() || trust.stored(id) != TrustDecision::Unknown {
                return Err(NexusError::Rejected);
            }
        }
    }
    Ok(None)
}

async fn bound_handshake(
    link: &mut TlsLink, tls_fp: [u8; 32], shared: &Shared, client: bool, expect: Option<Uuid>,
    files_only: bool, binding: Option<DirectBinding>,
) -> Result<VerifiedPeer, NexusError> {
    if client {
        send_msg(link, ProtocolMessage::Hello(hello(shared, binding.map(|b| b.local))?)).await?;
    }
    let remote = expect_hello(link, tls_fp, shared, binding.map(|b| b.remote)).await?;
    let refresh = match binding {
        Some(b) => direct_refresh_target(shared, &remote, b.target)?,
        None => None,
    };
    if !client {
        send_msg(link, ProtocolMessage::Hello(hello(shared, binding.map(|b| b.local))?)).await?;
    }
    if let Some(seen) = refresh {
        refresh_radio_presence(link, shared, &remote, seen, client).await?;
        return Ok(remote);
    }
    let peer = if client {
        if let Some(expected) = expect {
            check_expected(shared, &remote, expected)?;
        }
        if let Some((request, _)) = pending_revocation(shared, &remote) {
            deliver_revocation(link, shared, &remote, request).await?;
            return Err(NexusError::Cancelled);
        }
        send_msg(link, ProtocolMessage::Capabilities(capabilities(shared))).await?;
        let remote_caps = expect_capabilities(link, shared, &remote).await?;
        finish_peer(shared, remote, remote_caps)
    } else {
        let remote_caps = expect_capabilities(link, shared, &remote).await?;
        if let Some((request, _)) = pending_revocation(shared, &remote) {
            deliver_revocation(link, shared, &remote, request).await?;
            return Err(NexusError::Cancelled);
        }
        send_msg(link, ProtocolMessage::Capabilities(capabilities(shared))).await?;
        finish_peer(shared, remote, remote_caps)
    };
    if shared.trust.lock().unwrap_or_else(PoisonError::into_inner).hidden(peer.info.device_id) {
        return Err(NexusError::Cancelled);
    }
    (shared.emit)(NexusEvent::DeviceFound {
        device_id: peer.info.device_id,
        name: peer.info.name.clone(),
        platform: peer.info.platform.clone(),
    });
    (shared.emit)(NexusEvent::CapabilityChanged {
        device_id: peer.info.device_id,
        common: peer.info.common.clone(),
    });
    match decide_pair(link, shared, &peer, client, files_only).await? {
        Admission::Trusted => {
            (shared.emit)(NexusEvent::PairingCompleted { device_id: peer.info.device_id });
            Ok(peer)
        }
        Admission::Guest => Ok(VerifiedPeer { guest: true, ..peer }),
        Admission::Refused => {
            (shared.emit)(NexusEvent::PairingRejected { device_id: peer.info.device_id });
            Err(NexusError::Rejected)
        }
    }
}

fn check_radio_trust(trust: &TrustStore, peer: &VerifiedPeer) -> Result<(), NexusError> {
    let id = peer.info.device_id;
    if trust.revision(id) != peer.trust_revision || trust.evaluate(id, &peer.info.fingerprint) != TrustDecision::Trusted {
        return Err(NexusError::Rejected);
    }
    Ok(())
}

/// Only mutually trusted radios take this branch. First contact sends CAPABILITIES
/// instead, so asymmetric trust fails before either side sends a key or asks to pair.
async fn refresh_radio_presence(
    link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, seen: Uuid, client: bool,
) -> Result<(), NexusError> {
    const REFRESH: &str = "NXS-PRESENCE-REFRESH-v1";
    let ready = PingBody { nonce: REFRESH.into() };
    if client {
        send_msg(link, ProtocolMessage::Ping(ready)).await?;
        if !matches!(recv_handshake(link).await?, ProtocolMessage::Pong(p) if p.nonce == REFRESH) {
            return Err(NexusError::Rejected);
        }
    } else {
        if !matches!(recv_handshake(link).await?, ProtocolMessage::Ping(p) if p.nonce == REFRESH) {
            return Err(NexusError::Rejected);
        }
        send_msg(link, ProtocolMessage::Pong(ready)).await?;
    }
    let local = || -> Result<ProtocolMessage, NexusError> {
        let trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
        check_radio_trust(&trust, peer)?;
        Ok(ProtocolMessage::PresenceKey(PresenceKeyBody { key: b64(&current_presence(shared)) }))
    };
    if client {
        send_msg(link, local()?).await?;
    }
    let ProtocolMessage::PresenceKey(body) = recv_handshake(link).await? else {
        return Err(NexusError::Rejected);
    };
    let key = decode_array::<32>(&body.key)?;
    if !nexus_protocol::presence_matches(&key, seen.as_bytes()) {
        return Err(NexusError::Rejected);
    }
    {
        let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
        check_radio_trust(&trust, peer)?;
        trust.saved_change(&shared.trust_path, |next| {
            next.set_presence_key(peer.info.device_id, &peer.info.fingerprint, &key)
        })?;
    }
    if !client {
        send_msg(link, local()?).await?;
    }
    Ok(())
}

fn finish_peer(shared: &Shared, mut peer: VerifiedPeer, remote_caps: Vec<String>) -> VerifiedPeer {
    // A device blocked while it only had a rotating id is known here by its name and system: the block moves
    // onto its real id and key, and the pairing question or file that follows is refused.
    {
        let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
        if trust.adopt_blocked(peer.info.device_id, &peer.info.fingerprint, &peer.info.name, &peer.info.platform) {
            let _ = trust.save(&shared.trust_path);
        }
    }
    let local = capability_names(&shared.advertised.lock().unwrap_or_else(PoisonError::into_inner));
    peer.info.capabilities = remote_caps.clone();
    peer.info.common = intersection(&local, &remote_caps);
    peer
}

async fn decide_pair(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, client: bool, files_only: bool) -> Result<Admission, NexusError> {
    let admitted = |yes: bool| if yes { Admission::Trusted } else { Admission::Refused };
    if client {
        let local = shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint);
        // A device blocked here is not asked to pair, whatever it would answer.
        if local == TrustDecision::Blocked {
            return Ok(Admission::Refused);
        }
        let nonce: [u8; 16] = random_bytes();
        let code_nonce: [u8; 16] = random_bytes();
        {
            let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
            trust.remember_nonce(&hex::encode(nonce))?;
        }
        let message = canonical_pair_request(shared.identity.device_id, &nonce);
        let signature = sign_p256(&shared.identity.signing, &message);
        // Files to a device that is not trusted here go without pairing: no commitment, so an older device that
        // only knows pairing refuses at once instead of showing a pairing code, and nothing gets trusted.
        if files_only && local == TrustDecision::Unknown && !shared.auto_accept_pairing {
            send_msg(
                link,
                ProtocolMessage::PairRequest(PairRequestBody {
                    device_id: shared.identity.device_id,
                    nonce: b64(&nonce),
                    signature: b64(&signature),
                    commitment: String::new(),
                    files_only: true,
                }),
            )
            .await?;
            let ProtocolMessage::PairResponse(body) = answer_or_refusal(link, &mut None, &mut false).await? else {
                return Err(NexusError::Protocol("expected pair response".into()));
            };
            verify_pair_response(peer, &body, &nonce)?;
            // An older device that trusts this one says accepted; it then takes the files as from a trusted one.
            if body.guest || body.accepted {
                return Ok(Admission::Guest);
            }
            return Err(NexusError::InvalidArgument(FILES_REFUSED.into()));
        }
        send_msg(
            link,
            ProtocolMessage::PairRequest(PairRequestBody {
                device_id: shared.identity.device_id,
                nonce: b64(&nonce),
                signature: b64(&signature),
                commitment: b64(&pair_commitment(&code_nonce)),
                files_only: false,
            }),
        )
        .await?;
        let mut showed_code = false;
        let outcome = client_pair_answer(link, shared, peer, &nonce, &code_nonce, &mut showed_code).await;
        // The code on this screen goes away when the other side answers, refuses, or the link fails.
        if showed_code && !matches!(outcome, Ok(true)) {
            (shared.emit)(NexusEvent::PairingRejected { device_id: peer.info.device_id });
        }
        return outcome.map(admitted);
    }

    let ProtocolMessage::PairRequest(body) = recv_handshake(link).await? else {
        return Err(NexusError::Protocol("expected pair request".into()));
    };
    if body.device_id != peer.info.device_id {
        return Err(NexusError::Protocol("pair device mismatch".into()));
    }
    let nonce = decode_array::<16>(&body.nonce)?;
    let signature = decode_array::<64>(&body.signature)?;
    verify_p256(&peer.public_key, &canonical_pair_request(body.device_id, &nonce), &signature)
        .map_err(|e| NexusError::Protocol(e.to_string()))?;
    {
        let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
        trust.remember_nonce(&body.nonce)?;
    }
    let decision = shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint);
    // A device that only sends files is let in untrusted, without a pairing question: each transfer asks instead.
    // Trust does not change here, so a trusted device that asks this way is let in the same way.
    if body.files_only && decision != TrustDecision::Blocked && !shared.auto_accept_pairing {
        let message = canonical_pair_response(shared.identity.device_id, false, &nonce);
        let signature = sign_p256(&shared.identity.signing, &message);
        send_msg(
            link,
            ProtocolMessage::PairResponse(PairResponseBody {
                device_id: shared.identity.device_id,
                accepted: false,
                nonce: body.nonce,
                signature: b64(&signature),
                presence: String::new(),
                guest: true,
            }),
        )
        .await?;
        return Ok(Admission::Guest);
    }
    let accepted = match decision {
        TrustDecision::Blocked => false,
        TrustDecision::Trusted => true,
        TrustDecision::Unknown if shared.auto_accept_pairing => true,
        // A client without a commitment cannot show the code, so the person would have nothing to compare.
        TrustDecision::Unknown if body.commitment.is_empty() => false,
        TrustDecision::Unknown if recently_refused(shared, peer) => false,
        TrustDecision::Unknown => {
            let (tx, rx) = oneshot::channel();
            // A second connection from the same device (a retry, the camera or a file) used to replace the
            // first waiter, which then read as a refusal. Now it joins the question already on screen.
            // A connection with another key under the same device id is refused: the answer would trust that key too.
            match join_wait(shared, peer, tx) {
                None => false,
                Some(first) => {
                    if first {
                        let code = server_pair_code(link, shared, peer, &body.commitment).await;
                        let code = match code {
                            Ok(code) => code,
                            Err(err) => {
                                drop_waiters(shared, peer);
                                return Err(err);
                            }
                        };
                        (shared.emit)(NexusEvent::PairingRequested {
                            device_id: peer.info.device_id,
                            name: peer.info.name.clone(),
                            platform: peer.info.platform.clone(),
                            fingerprint: peer.info.fingerprint.clone(),
                            code,
                        });
                    }
                    match tokio::time::timeout(PAIR_TIMEOUT, rx).await {
                        Ok(Ok(value)) => value,
                        _ => false,
                    }
                }
            }
        }
    };
    let message = canonical_pair_response(shared.identity.device_id, accepted, &nonce);
    let signature = sign_p256(&shared.identity.signing, &message);
    send_msg(
        link,
        ProtocolMessage::PairResponse(PairResponseBody {
            device_id: shared.identity.device_id,
            accepted,
            nonce: body.nonce,
            signature: b64(&signature),
            presence: if accepted { b64(&current_presence(shared)) } else { String::new() },
            guest: false,
        }),
    )
    .await?;
    if accepted {
        if body.commitment.is_empty() {
            store_trust(shared, peer)?;
        } else {
            // A client that knows presence keys answers with its own once its own person allowed the pairing
            // too, so wait as long as a person may take. Trust is kept only after that answer: a client that
            // refused closes the connection and is not trusted here.
            let answer = match tokio::time::timeout(PAIR_TIMEOUT + HANDSHAKE_TIMEOUT, recv_idle(link)).await {
                Ok(result) => result,
                Err(_) => Err(NexusError::Timeout),
            };
            match answer {
                Ok(ProtocolMessage::PresenceKey(key)) => {
                    store_trust(shared, peer)?;
                    store_presence(shared, peer, &key.key);
                }
                _ => {
                    (shared.emit)(NexusEvent::PairingRejected { device_id: peer.info.device_id });
                    return Err(NexusError::Rejected);
                }
            }
        }
    }
    Ok(admitted(accepted))
}

/// Adds a waiter for the person's answer about `peer`. `Some(true)` for the first waiter, which shows the question.
/// `None` when another key under the same device id is being asked about: that answer would trust this key too.
fn join_wait(shared: &Shared, peer: &VerifiedPeer, tx: oneshot::Sender<bool>) -> Option<bool> {
    let mut wait = shared.pairing_wait.lock().unwrap_or_else(PoisonError::into_inner);
    if reuse_pairing_approval(shared, peer) {
        let _ = tx.send(true);
        return Some(false);
    }
    let entry = wait.entry(peer.info.device_id)
        .or_insert_with(|| (peer.info.fingerprint.clone(), Vec::new(), peer.trust_revision));
    entry.1.retain(|waiter| !waiter.is_closed());
    if entry.1.is_empty() {
        entry.0 = peer.info.fingerprint.clone();
        entry.2 = peer.trust_revision;
    }
    if entry.0 == peer.info.fingerprint && entry.2 == peer.trust_revision {
        entry.1.push(tx);
        Some(entry.1.len() == 1)
    } else {
        None
    }
}

/// Joins a question about `peer` that another connection already put on screen. False when there is none.
fn join_open_question(shared: &Shared, peer: &VerifiedPeer, tx: oneshot::Sender<bool>) -> Result<(), oneshot::Sender<bool>> {
    let mut wait = shared.pairing_wait.lock().unwrap_or_else(PoisonError::into_inner);
    if reuse_pairing_approval(shared, peer) {
        let _ = tx.send(true);
        return Ok(());
    }
    match wait.get_mut(&peer.info.device_id) {
        Some(entry) if entry.0 == peer.info.fingerprint && entry.2 == peer.trust_revision
            && entry.1.iter().any(|waiter| !waiter.is_closed()) => {
            entry.1.push(tx);
            Ok(())
        }
        _ => Err(tx),
    }
}

fn reuse_pairing_approval(shared: &Shared, peer: &VerifiedPeer) -> bool {
    shared.trust.lock().unwrap_or_else(PoisonError::into_inner)
        .pairing_approved(peer.info.device_id, &peer.info.fingerprint, peer.trust_revision)
}

/// Waits for the other device's next frame. A refusal by this device's own person ends the wait at once;
/// an approval is kept in `allowed` and the wait goes on.
async fn answer_or_refusal(
    link: &mut TlsLink,
    decision: &mut Option<oneshot::Receiver<bool>>,
    allowed: &mut bool,
) -> Result<ProtocolMessage, NexusError> {
    loop {
        let read = tokio::time::timeout(PAIR_TIMEOUT + HANDSHAKE_TIMEOUT, recv_idle(link));
        let Some(rx) = decision.as_mut() else {
            return match read.await {
                Ok(result) => result,
                Err(_) => Err(NexusError::Timeout),
            };
        };
        tokio::select! {
            result = read => {
                return match result {
                    Ok(result) => result,
                    Err(_) => Err(NexusError::Timeout),
                };
            }
            answer = rx => {
                *decision = None;
                if !answer.unwrap_or(false) {
                    return Err(NexusError::Rejected);
                }
                *allowed = true;
            }
        }
    }
}

/// The client half after its pair request: an optional code exchange, then the answer.
async fn client_pair_answer(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    nonce: &[u8; 16],
    code_nonce: &[u8; 16],
    showed_code: &mut bool,
) -> Result<bool, NexusError> {
    // A device that is new here is trusted only when this device's own person allows it too, after comparing
    // the code on both screens. The other side saying yes is not enough: anyone can answer at an address.
    let local = shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint);
    let ask_here = local == TrustDecision::Unknown && !shared.auto_accept_pairing;
    let mut decision: Option<oneshot::Receiver<bool>> = None;
    let mut allowed = false;
    // The other side may be waiting for a person to answer, so wait as long as it does.
    let mut response = answer_or_refusal(link, &mut decision, &mut allowed).await?;
    if let ProtocolMessage::PairCode(server) = &response {
        let server_nonce = decode_array::<16>(&server.nonce)?;
        send_msg(link, ProtocolMessage::PairCode(PairCodeBody { nonce: b64(code_nonce) })).await?;
        let code = pair_code(&shared.identity.public_key, &peer.public_key, code_nonce, &server_nonce);
        *showed_code = true;
        if ask_here {
            let (tx, rx) = oneshot::channel();
            match join_wait(shared, peer, tx) {
                None => return Ok(false),
                Some(first) => {
                    if first {
                        (shared.emit)(NexusEvent::PairingRequested {
                            device_id: peer.info.device_id,
                            name: peer.info.name.clone(),
                            platform: peer.info.platform.clone(),
                            fingerprint: peer.info.fingerprint.clone(),
                            code,
                        });
                    }
                    decision = Some(rx);
                }
            }
        } else {
            (shared.emit)(NexusEvent::PairingCode {
                device_id: peer.info.device_id,
                name: peer.info.name.clone(),
                platform: peer.info.platform.clone(),
                code,
            });
        }
        response = answer_or_refusal(link, &mut decision, &mut allowed).await?;
    }
    let ProtocolMessage::PairResponse(body) = response else {
        return Err(NexusError::Protocol("expected pair response".into()));
    };
    verify_pair_response(peer, &body, nonce)?;
    if !body.accepted {
        return Ok(false);
    }
    if ask_here && !allowed {
        if decision.is_none() {
            // No code came: the other device already trusts this one. Another connection may have the question
            // on screen; its answer counts here too.
            let (tx, rx) = oneshot::channel();
            if join_open_question(shared, peer, tx).is_ok() {
                decision = Some(rx);
            }
        }
        let Some(rx) = decision.take() else {
            forget_one_sided(link, shared, &body).await;
            return Ok(false);
        };
        allowed = matches!(tokio::time::timeout(PAIR_TIMEOUT, rx).await, Ok(Ok(true)));
        if !allowed {
            return Ok(false);
        }
    }
    if !body.presence.is_empty() {
        send_msg(link, ProtocolMessage::PresenceKey(PresenceKeyBody { key: b64(&current_presence(shared)) })).await?;
    }
    store_trust(shared, peer)?;
    if !body.presence.is_empty() {
        store_presence(shared, peer, &body.presence);
    }
    Ok(true)
}

/// The other device trusts this one from an earlier pairing that this device no longer keeps (it was removed
/// here, or this is an attacker who accepts everyone). Finish its handshake without the real presence key, then
/// ask it to forget this device, so the next attempt asks both people again with a code.
async fn forget_one_sided(link: &mut TlsLink, shared: &Shared, body: &PairResponseBody) {
    if !body.presence.is_empty() {
        let filler: [u8; nexus_protocol::PRESENCE_KEY_LEN] = random_bytes();
        let _ = send_msg(link, ProtocolMessage::PresenceKey(PresenceKeyBody { key: b64(&filler) })).await;
    }
    let _ = send_msg(link, ProtocolMessage::TrustRevoke(nexus_protocol::TrustRevokeBody {
        device_id: shared.identity.device_id, request: None, visibility: None,
    })).await;
}

/// The server half of the code exchange: its nonce goes out only after the client committed to its own.
async fn server_pair_code(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, commitment: &str) -> Result<String, NexusError> {
    let commitment = decode_array::<32>(commitment)?;
    let server_nonce: [u8; 16] = random_bytes();
    send_msg(link, ProtocolMessage::PairCode(PairCodeBody { nonce: b64(&server_nonce) })).await?;
    let ProtocolMessage::PairCode(body) = recv_handshake(link).await? else {
        return Err(NexusError::Protocol("expected pair code".into()));
    };
    let client_nonce = decode_array::<16>(&body.nonce)?;
    if pair_commitment(&client_nonce) != commitment {
        return Err(NexusError::Protocol("pair code commitment mismatch".into()));
    }
    Ok(pair_code(&peer.public_key, &shared.identity.public_key, &client_nonce, &server_nonce))
}

/// How long a refused device is turned away without a new question.
pub(crate) const PAIR_REFUSED_FOR: Duration = Duration::from_secs(60);

fn recently_refused(shared: &Shared, peer: &VerifiedPeer) -> bool {
    let mut refused = shared.pair_refused.lock().unwrap_or_else(PoisonError::into_inner);
    refused.retain(|_, (_, at)| at.elapsed() < PAIR_REFUSED_FOR);
    refused.get(&peer.info.device_id).is_some_and(|(fingerprint, _)| *fingerprint == peer.info.fingerprint)
}

fn drop_waiters(shared: &Shared, peer: &VerifiedPeer) {
    let mut wait = shared.pairing_wait.lock().unwrap_or_else(PoisonError::into_inner);
    if wait.get(&peer.info.device_id).is_some_and(|entry| entry.0 == peer.info.fingerprint) {
        wait.remove(&peer.info.device_id);
    }
}

/// A copy of this device's presence key, so no lock is held across an await.
fn current_presence(shared: &Shared) -> [u8; nexus_protocol::PRESENCE_KEY_LEN] {
    *shared.presence_key.read().unwrap_or_else(PoisonError::into_inner)
}

/// Sends the new presence key, only to a device this one still trusts.
async fn push_presence(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, key: &[u8; nexus_protocol::PRESENCE_KEY_LEN]) -> Result<(), NexusError> {
    let trusted = shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint) == TrustDecision::Trusted;
    if !trusted {
        return Ok(());
    }
    send_msg(link, ProtocolMessage::PresenceKey(PresenceKeyBody { key: b64(key) })).await
}

fn store_presence(shared: &Shared, peer: &VerifiedPeer, key: &str) {
    let Ok(key) = decode_array::<32>(key) else {
        return;
    };
    let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
    if trust.set_presence_key(peer.info.device_id, &peer.info.fingerprint, &key) {
        let _ = trust.save(&shared.trust_path);
    }
}

fn store_trust(shared: &Shared, peer: &VerifiedPeer) -> Result<(), NexusError> {
    let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
    if trust.revision(peer.info.device_id) != peer.trust_revision
        || trust.stored(peer.info.device_id) == TrustDecision::Blocked || trust.hidden(peer.info.device_id) {
        return Err(NexusError::Rejected);
    }
    trust.trust_key(peer.info.device_id, peer.info.fingerprint.clone(), peer.info.name.clone(), &peer.info.platform, Some(&peer.public_key));
    let _ = trust.save(&shared.trust_path);
    drop(trust);
    (shared.emit)(NexusEvent::TrustChanged {
        device_id: peer.info.device_id,
        state: "trusted".into(),
    });
    Ok(())
}

fn hello(shared: &Shared, nonce: Option<[u8; 16]>) -> Result<HelloBody, NexusError> {
    let identity = &shared.identity;
    let nonce = nonce.unwrap_or_else(random_bytes);
    let names = capability_names(&shared.advertised.lock().unwrap_or_else(PoisonError::into_inner));
    let bits = signed_bits_of_names(&names);
    let display_name = shared.display_name.lock().unwrap_or_else(PoisonError::into_inner).clone();
    let message = canonical_hello(
        identity.device_id,
        &display_name,
        identity.platform as u8,
        identity.protocol_version,
        bits,
        &identity.public_key,
        &nonce,
        &identity.cert_fingerprint,
    )
    .map_err(|e| NexusError::Protocol(e.to_string()))?;
    let signature = sign_p256(&identity.signing, &message);
    Ok(HelloBody {
        revocation_sync: true,
        block_visibility: true,
        device_id: identity.device_id,
        device_name: display_name,
        platform: identity.platform.as_str().into(),
        platform_version: identity.platform_version.clone(),
        protocol_version: identity.protocol_version,
        capabilities: names,
        public_key: b64(&identity.public_key),
        nonce: b64(&nonce),
        certificate_fingerprint: hex::encode(identity.cert_fingerprint),
        signature: b64(&signature),
    })
}

fn capabilities(shared: &Shared) -> CapabilitiesBody {
    CapabilitiesBody {
        device_id: shared.identity.device_id,
        capabilities: capability_names(&shared.advertised.lock().unwrap_or_else(PoisonError::into_inner)),
    }
}

async fn expect_hello(link: &mut TlsLink, tls_fp: [u8; 32], shared: &Shared, expected_nonce: Option<[u8; 16]>) -> Result<VerifiedPeer, NexusError> {
    let ProtocolMessage::Hello(body) = recv_handshake(link).await? else {
        return Err(NexusError::Protocol("expected hello".into()));
    };
    if body.protocol_version != PROTOCOL_VERSION {
        return Err(NexusError::Protocol("protocol version".into()));
    }
    let public_key = decode_array::<65>(&body.public_key)?;
    let nonce = decode_array::<16>(&body.nonce)?;
    let signature = decode_array::<64>(&body.signature)?;
    if expected_nonce.is_some_and(|expected| expected != nonce) { return Err(NexusError::Rejected); }
    let cert_fp = decode_hex32(&body.certificate_fingerprint)?;
    if cert_fp != tls_fp {
        return Err(NexusError::Protocol("certificate fingerprint mismatch".into()));
    }
    let platform = crate::identity::Platform::parse(&body.platform);
    let bits = signed_bits_of_names(&body.capabilities);
    let message = canonical_hello(
        body.device_id,
        &body.device_name,
        platform as u8,
        body.protocol_version,
        bits,
        &public_key,
        &nonce,
        &cert_fp,
    )
    .map_err(|e| NexusError::Protocol(e.to_string()))?;
    verify_p256(&public_key, &message, &signature).map_err(|e| NexusError::Protocol(e.to_string()))?;
    let fp = hex::encode(fingerprint(&public_key));
    let trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
    Ok(VerifiedPeer {
        revocation_sync: body.revocation_sync,
        block_visibility: body.block_visibility,
        trust_revision: trust.revision(body.device_id),
        was_trusted: trust.evaluate(body.device_id, &fp) == TrustDecision::Trusted,
        info: PeerInfo {
            device_id: body.device_id,
            name: body.device_name,
            platform: body.platform,
            fingerprint: fp,
            capabilities: body.capabilities,
            common: Vec::new(),
            host: String::new(),
            port: 0,
            endpoints: Vec::new(),
            bluetooth: false,
            lan: false,
        },
        public_key,
        announced: None,
        guest: false,
    })
}

async fn receive_revocation(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, body: nexus_protocol::TrustRevokeBody, peer_trusted_after_pairing: bool) -> Result<(), NexusError> {
    if body.device_id != peer.info.device_id {
        return Err(NexusError::Rejected);
    }
    let removed = {
        let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
        let trusted = trust.evaluate(peer.info.device_id, &peer.info.fingerprint) == TrustDecision::Trusted;
        let current = trust.revision(peer.info.device_id) == peer.trust_revision;
        if let Some(visibility) = body.visibility {
            if current && body.request.is_some() && (!trusted || peer.was_trusted || peer_trusted_after_pairing)
                && trust.visibility_changed(peer.info.device_id, &peer.info.fingerprint, visibility) {
                trust.saved_change(&shared.trust_path, |store| store.apply_visibility(peer.info.device_id, &peer.info.fingerprint, visibility))?
            } else {
                false
            }
        } else {
            let remove = trusted && current && (body.request.is_none() || peer.was_trusted || peer_trusted_after_pairing);
            if remove {
                trust.saved_change(&shared.trust_path, |store| store.remove(peer.info.device_id))?;
            }
            remove
        }
    };
    if removed {
        (shared.revoked)(peer.info.device_id, body.visibility.is_some());
    }
    if let Some(request) = body.request {
        send_msg(link, ProtocolMessage::Pong(PingBody { nonce: request.to_string() })).await?;
    }
    Ok(())
}

fn pending_revocation(shared: &Shared, peer: &VerifiedPeer) -> Option<(Uuid, Option<BlockVisibility>)> {
    if !peer.revocation_sync {
        return None;
    }
    let announcements = (shared.presence_ids)();
    shared.trust.lock().unwrap_or_else(PoisonError::into_inner)
        .pending_for(peer.info.device_id, &peer.info.fingerprint, announcements)
        .filter(|(_, visibility)| visibility.is_none() || peer.block_visibility)
}

async fn deliver_revocation(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, request: Uuid) -> Result<(), NexusError> {
    if !peer.revocation_sync {
        let announcements = (shared.presence_ids)();
        if shared.trust.lock().unwrap_or_else(PoisonError::into_inner)
            .pending_for(peer.info.device_id, &peer.info.fingerprint, announcements) != Some((request, None)) {
            return Err(NexusError::Cancelled);
        }
        return send_msg(link, ProtocolMessage::TrustRevoke(nexus_protocol::TrustRevokeBody {
            device_id: shared.identity.device_id, request: None, visibility: None,
        })).await;
    }
    let Some((_, visibility)) = pending_revocation(shared, peer).filter(|(id, _)| *id == request) else {
        return Err(NexusError::Cancelled);
    };
    let body = nexus_protocol::TrustRevokeBody { device_id: shared.identity.device_id, request: Some(request), visibility };
    send_msg(link, ProtocolMessage::TrustRevoke(body)).await?;
    match recv_handshake(link).await? {
        ProtocolMessage::Pong(body) if body.nonce == request.to_string() => {
            let mut trust = shared.trust.lock().unwrap_or_else(PoisonError::into_inner);
            trust.saved_change(&shared.trust_path, |store| store.acknowledge(peer.info.device_id, request, visibility))?;
            Ok(())
        }
        _ => Err(NexusError::Rejected),
    }
}

/// A delivery connection can only revoke the pairing pinned to the discovered device.
pub async fn revoke_session(mut link: TlsLink, fp: [u8; 32], shared: &Shared, device: Uuid) -> Result<(), NexusError> {
    send_msg(&mut link, ProtocolMessage::Hello(hello(shared, None)?)).await?;
    let peer = expect_hello(&mut link, fp, shared, None).await?;
    if peer.info.device_id != device {
        return Err(NexusError::Rejected);
    }
    let (request, _) = pending_revocation(shared, &peer).ok_or(NexusError::Cancelled)?;
    deliver_revocation(&mut link, shared, &peer, request).await
}

async fn expect_capabilities(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer) -> Result<Vec<String>, NexusError> {
    let device_id = peer.info.device_id;
    let message = recv_handshake(link).await?;
    if let ProtocolMessage::TrustRevoke(body) = message {
        receive_revocation(link, shared, peer, body, false).await?;
        return Err(NexusError::Cancelled);
    }
    let ProtocolMessage::Capabilities(body) = message else {
        return Err(NexusError::Protocol("expected capabilities".into()));
    };
    if body.device_id != device_id {
        return Err(NexusError::Protocol("capabilities device mismatch".into()));
    }
    Ok(body.capabilities)
}

fn verify_pair_response(peer: &VerifiedPeer, body: &PairResponseBody, nonce: &[u8; 16]) -> Result<(), NexusError> {
    let public_key = &peer.public_key;
    if body.device_id != peer.info.device_id {
        return Err(NexusError::Protocol("pair device mismatch".into()));
    }
    if decode_array::<16>(&body.nonce)? != *nonce {
        return Err(NexusError::Protocol("pair nonce mismatch".into()));
    }
    let signature = decode_array::<64>(&body.signature)?;
    let message = canonical_pair_response(body.device_id, body.accepted, nonce);
    verify_p256(public_key, &message, &signature).map_err(|e| NexusError::Protocol(e.to_string()))
}

/// Sends a signed Find device packet. A peer that did not announce `find-device` would not know the frame.
async fn push_find(link: &mut TlsLink, peer: &VerifiedPeer, packet: Vec<u8>) -> Result<(), NexusError> {
    if packet.len() != nexus_protocol::FIND_PACKET_LEN {
        return Err(NexusError::InvalidArgument("find packet has the wrong size".into()));
    }
    if !peer.info.capabilities.iter().any(|item| item == "find-device") {
        return Err(NexusError::Unsupported);
    }
    send_msg(link, ProtocolMessage::Find(packet)).await
}

/// Whether this side and the peer both announced `feature`, so the peer's core knows the frame.
fn feature_shared(shared: &Shared, peer: &VerifiedPeer, feature: &str) -> bool {
    let local = shared.advertised.lock().unwrap_or_else(PoisonError::into_inner).iter().any(|cap| cap.wire_name() == feature);
    local && peer.info.capabilities.iter().any(|item| item == feature)
}

fn message_shared(shared: &Shared, peer: &VerifiedPeer, envelope: &nexus_protocol::FeatureEnvelope) -> bool {
    feature_shared(shared, peer, &envelope.feature)
        && envelope.extension().is_none_or(|name| feature_shared(shared, peer, name))
}

/// Sends one feature message. A peer that did not announce the feature would not know the frame.
async fn push_feature(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, json: Vec<u8>) -> Result<(), NexusError> {
    let envelope = nexus_protocol::check_feature(&json).map_err(|_| NexusError::InvalidArgument("feature message does not fit its schema".into()))?;
    if !peer_trusted(shared, peer) || !message_shared(shared, peer, &envelope) {
        return Err(NexusError::Unsupported);
    }
    send_msg(link, ProtocolMessage::Feature(json)).await
}

/// Whether this device trusts the peer now, by its id and the key it paired with. Everything but files needs it.
fn peer_trusted(shared: &Shared, peer: &VerifiedPeer) -> bool {
    shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint) == TrustDecision::Trusted
}

fn device_status_allowed(shared: &Shared, peer: &VerifiedPeer) -> bool {
    if !peer.info.capabilities.iter().any(|item| item == "device-context") {
        return false;
    }
    shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint) == TrustDecision::Trusted
}

pub(crate) fn accepted_status(body: DeviceStatusBody) -> Option<DeviceStatusBody> {
    let model = body.model.trim();
    let system = body.system.trim();
    if model.is_empty() || system.is_empty() || model.len() > 128 || system.len() > 128 {
        return None;
    }
    let battery_state = match body.battery_state.as_str() {
        "charging" | "full" | "unplugged" | "none" => body.battery_state,
        _ => return None,
    };
    let battery_percent = if battery_state == "none" {
        None
    } else {
        let percent = body.battery_percent?;
        if percent > 100 {
            return None;
        }
        Some(percent)
    };
    Some(DeviceStatusBody {
        model: model.to_string(),
        system: system.to_string(),
        battery_percent,
        battery_state,
    })
}

async fn handle_side(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, message: ProtocolMessage) -> Result<(), NexusError> {
    match message {
        ProtocolMessage::Ping(body) => send_msg(link, ProtocolMessage::Pong(body)).await,
        // The clipboard comes only from a trusted device: a stranger that may send a file cannot write to it.
        ProtocolMessage::ClipboardText(body) => {
            if peer.info.common.iter().any(|item| item == "clipboard") && peer_trusted(shared, peer) {
                let mut parts = shared.clipboard_texts.lock().unwrap_or_else(PoisonError::into_inner);
                if let Some(text) = absorb_clipboard_text(&mut parts, peer.info.device_id, body) {
                    drop(parts);
                    (shared.emit)(NexusEvent::ClipboardReceived {
                        device_id: peer.info.device_id,
                        text,
                    });
                }
            }
            Ok(())
        }
        ProtocolMessage::ClipboardImage(chunk) => {
            if peer.info.common.iter().any(|item| item == "clipboard") && peer_trusted(shared, peer) {
                let mut parts = shared.clipboard_images.lock().unwrap_or_else(PoisonError::into_inner);
                if let Some(bytes) = absorb_clipboard_image(&mut parts, peer.info.device_id, chunk) {
                    drop(parts);
                    publish_clipboard_image(shared, peer.info.device_id, &bytes);
                }
            }
            Ok(())
        }
        ProtocolMessage::Find(packet) => {
            // The app checks the signature, the age, and the trust of the sender, the same as for Bluetooth.
            if packet.len() == nexus_protocol::FIND_PACKET_LEN {
                (shared.emit)(NexusEvent::FindReceived { device_id: peer.info.device_id, packet });
            }
            Ok(())
        }
        ProtocolMessage::Feature(bytes) => {
            // Only a trusted device that announced the feature, to a device that announced it too.
            if let Ok(envelope) = nexus_protocol::check_feature(&bytes) {
                if peer_trusted(shared, peer) && message_shared(shared, peer, &envelope) {
                    if let Ok(json) = String::from_utf8(bytes) {
                        (shared.emit)(NexusEvent::FeatureReceived { device_id: peer.info.device_id, feature: envelope.feature, json });
                    }
                }
            }
            Ok(())
        }
        ProtocolMessage::PresenceKey(body) => {
            // A trusted device moved to a new presence key after it removed or blocked another device.
            store_presence(shared, peer, &body.key);
            Ok(())
        }
        ProtocolMessage::DeviceStatusRequest(_) => {
            if device_status_allowed(shared, peer) {
                (shared.emit)(NexusEvent::DeviceStatusRequested { device_id: peer.info.device_id });
            }
            Ok(())
        }
        ProtocolMessage::DeviceStatus(body) => {
            if device_status_allowed(shared, peer) {
                if let Some(status) = accepted_status(body) {
                    (shared.emit)(NexusEvent::DeviceStatus {
                        device_id: peer.info.device_id,
                        model: status.model,
                        system: status.system,
                        battery_state: status.battery_state,
                        battery_percent: status.battery_percent,
                    });
                }
            }
            Ok(())
        }
        _ => Ok(()),
    }
}

async fn handle_server_message(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    message: ProtocolMessage,
    commands: &mut mpsc::UnboundedReceiver<Command>,
) -> Result<(), NexusError> {
    // A guest that is not trusted may only send files (and keep the link alive): anything else closes it.
    if peer.guest
        && !matches!(
            message,
            ProtocolMessage::Ping(_) | ProtocolMessage::FileTransferRequest(_) | ProtocolMessage::FileChunk(_) | ProtocolMessage::FileTransferCancel(_)
        )
    {
        return Err(NexusError::Protocol("a device that is not confirmed may only send files".into()));
    }
    if matches!(
        message,
        ProtocolMessage::Ping(_)
            | ProtocolMessage::ClipboardText(_)
            | ProtocolMessage::ClipboardImage(_)
            | ProtocolMessage::DeviceStatusRequest(_)
            | ProtocolMessage::DeviceStatus(_)
            | ProtocolMessage::Find(_)
            | ProtocolMessage::Feature(_)
            | ProtocolMessage::PresenceKey(_)
    ) {
        return handle_side(link, shared, peer, message).await;
    }
    match message {
        // A cancelled transfer ends here and the session stays for the next one. Before, the cancel closed the
        // session: a later send to a device reached only by its address then failed with "session closed".
        ProtocolMessage::FileTransferRequest(body) => match receive_files(link, shared, peer, body, commands).await {
            Err(NexusError::Cancelled) => Ok(()),
            other => other,
        },
        // A piece, the "complete", or the cancel answer of a transfer that already ended here: the other side sent
        // it before it heard the cancel. The sender reads that cancel as the answer to its "complete".
        ProtocolMessage::FileChunk(_) | ProtocolMessage::FileTransferComplete(_) | ProtocolMessage::FileTransferCancel(_) => Ok(()),
        // The other device forgot this one. Only a trusted device, with the key it paired with, may say so: another
        // key under its id would otherwise remove a trusted device, and a blocked one would lift its own block.
        // The session ends, as when the person removes the device here.
        ProtocolMessage::TrustRevoke(body) => {
            receive_revocation(link, shared, peer, body, true).await?;
            Err(NexusError::Cancelled)
        }
        // The server waits only a moment for a stream's or the camera's first message before it treats the
        // connection as a file session. Over a slow phone Wi-Fi link the message comes later and lands here;
        // the connection still becomes that stream. Closing the command queue first sends file commands to a
        // new connection instead of leaving them behind a stream that may run for an hour.
        ProtocolMessage::StreamOpen(open) => {
            commands.close();
            // It came later than the first moment, so the device's own announcement was not put back yet.
            keep_announced(shared, peer.info.device_id, peer.announced.clone());
            stream_server(link, shared, peer, open).await;
            Err(NexusError::Io("connection closed".into()))
        }
        ProtocolMessage::MediaOpen(open) => {
            commands.close();
            keep_announced(shared, peer.info.device_id, peer.announced.clone());
            media_server(link, shared, peer, open).await;
            Err(NexusError::Io("connection closed".into()))
        }
        ProtocolMessage::Error(body) => Err(NexusError::Protocol(body.message)),
        other => Err(NexusError::Protocol(format!("unexpected {}", other.message_type()))),
    }
}

async fn ping(link: &mut TlsLink) -> Result<(), NexusError> {
    let nonce = b64(&random_bytes::<16>());
    send_msg(link, ProtocolMessage::Ping(PingBody { nonce: nonce.clone() })).await?;
    match recv(link).await? {
        ProtocolMessage::Pong(body) if body.nonce == nonce => Ok(()),
        _ => Err(NexusError::Protocol("pong mismatch".into())),
    }
}

struct FilePlan {
    transfer_id: Uuid,
    epoch: u64,
    items: Vec<OutgoingItem>,
    sizes: Vec<u64>,
    hashes: Vec<String>,
    seal: String,
    label: String,
    total: u64,
    resumable: bool,
    started: bool,
}

struct FileSend {
    transfer_id: Uuid,
    /// The cancel generation when this send started.
    epoch: u64,
    items: Vec<OutgoingItem>,
    /// The size of each item when it was hashed. The bytes sent must match it.
    sizes: Vec<u64>,
    seal: String,
    label: String,
    total: u64,
    done: u64,
    pace: std::time::Instant,
    reported: Option<std::time::Instant>,
    index: usize,
    offset: u64,
    offsets: Vec<u64>,
    reader: Option<File>,
    ack: Option<oneshot::Sender<Result<String, NexusError>>>,
}

fn resume_error_waiting(err: &NexusError) -> bool {
    match err {
        NexusError::Timeout => true,
        NexusError::Io(message) => message != FILE_CHANGED,
        _ => false,
    }
}

fn finish_send_error(shared: &Shared, plan: Option<&FilePlan>, err: NexusError) -> NexusError {
    let Some(plan) = plan.filter(|plan| plan.started) else {
        return err;
    };
    if matches!(err, NexusError::Cancelled) {
        return err;
    }
    if peer_went_away(&err) {
        (shared.emit)(NexusEvent::TransferCancelled { transfer_id: plan.transfer_id });
        return NexusError::Cancelled;
    }
    send_failed(shared, plan.transfer_id, &err);
    err
}

async fn plan_file(shared: &Shared, paths: &[PathBuf], drag: Option<Uuid>) -> Result<FilePlan, NexusError> {
    // Read before anything about this send is announced: a cancel that follows its first event stops it.
    let epoch = shared.cancel.load(Ordering::Relaxed);
    // Walking a folder and hashing 50 GB takes minutes: that runs on a blocking thread, so the other sessions,
    // the camera, and new connections keep their worker threads meanwhile.
    let paths = paths.to_vec();
    let (items, sizes, hashes, total) = tokio::task::spawn_blocking(move || survey(&paths))
        .await
        .map_err(|e| NexusError::Io(e.to_string()))??;
    let resumable = drag.is_none();
    let seal = bundle_hash(&hashes);
    let label = items.first().map(|item| item.relative.split('/').next().unwrap_or(&item.relative).to_string()).unwrap_or_else(|| "File".into());
    Ok(FilePlan {
        transfer_id: Uuid::new_v4(),
        epoch,
        items,
        sizes,
        hashes,
        seal,
        label,
        total,
        resumable,
        started: false,
    })
}

async fn send_attempt(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    paths: &[PathBuf],
    drag: Option<Uuid>,
    plan_slot: &mut Option<FilePlan>,
    retrying: bool,
) -> Result<String, NexusError> {
    if !peer.info.common.iter().any(|c| c == "file-transfer") {
        return Err(NexusError::Unsupported);
    }
    if plan_slot.is_none() {
        *plan_slot = Some(plan_file(shared, paths, drag).await?);
    }
    let plan = plan_slot.as_mut().expect("plan");
    let mut sending = begin_file(link, shared, peer, plan, drag, retrying).await?;
    loop {
        match step_file(link, shared, peer, &mut sending).await {
            Ok(Some(seal)) => return Ok(seal),
            Ok(None) => {}
            Err(err) => return Err(err),
        }
    }
}

async fn begin_file(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    plan: &mut FilePlan,
    drag: Option<Uuid>,
    retrying: bool,
) -> Result<FileSend, NexusError> {
    if !peer.info.common.iter().any(|c| c == "file-transfer") {
        return Err(NexusError::Unsupported);
    }
    send_msg(
        link,
        ProtocolMessage::FileTransferRequest(FileTransferRequestBody {
            transfer_id: plan.transfer_id,
            file_count: plan.items.len() as u32,
            total_bytes: plan.total,
            drag_id: drag,
            resume: plan.resumable,
        }),
    )
    .await?;
    for (index, item) in plan.items.iter().enumerate() {
        send_msg(
            link,
            ProtocolMessage::FileMetadata(FileMetadataBody {
                transfer_id: plan.transfer_id,
                file_index: index as u32,
                filename: item.relative.clone(),
                size: plan.sizes[index],
                mime_type: if item.directory { "inode/directory".into() } else { "application/octet-stream".into() },
                sha256: plan.hashes[index].clone(),
            }),
        )
        .await?;
    }
    let accept = match recv_skipping_side(link, shared, peer).await? {
        ProtocolMessage::FileTransferAccept(body) => body,
        ProtocolMessage::FileTransferReject(_) => return Err(NexusError::Rejected),
        _ => return Err(NexusError::Protocol("expected accept".into())),
    };
    let offsets = if plan.resumable && !accept.resume_offsets.is_empty() {
        if accept.resume_offsets.len() != plan.sizes.len() {
            return Err(NexusError::Protocol("bad resume offsets".into()));
        }
        if accept.resume_offsets.iter().zip(&plan.sizes).any(|(offset, size)| offset > size) {
            return Err(NexusError::Protocol("bad resume offset".into()));
        }
        accept.resume_offsets
    } else {
        vec![0u64; plan.sizes.len()]
    };
    let done: u64 = offsets.iter().sum();
    plan.started = true;
    if !retrying {
        (shared.emit)(NexusEvent::TransferStarted {
            transfer_id: plan.transfer_id,
            name: plan.label.clone(),
        });
    }
    let pace = std::time::Instant::now();
    (shared.emit)(NexusEvent::TransferProgress {
        device_id: peer.info.device_id,
        transfer_id: plan.transfer_id,
        name: plan.label.clone(),
        bytes_done: done,
        bytes_total: plan.total,
        speed_bps: 0,
        eta_ms: if plan.total == 0 { 0 } else { -1 },
    });
    Ok(FileSend {
        transfer_id: plan.transfer_id,
        epoch: plan.epoch,
        items: plan.items.clone(),
        sizes: plan.sizes.clone(),
        seal: plan.seal.clone(),
        label: plan.label.clone(),
        total: plan.total,
        done,
        pace,
        reported: None,
        index: 0,
        offset: 0,
        offsets,
        reader: None,
        ack: None,
    })
}

/// The files under `paths`, with the size and SHA-256 of each, and the total size.
#[allow(clippy::type_complexity)]
fn survey(paths: &[PathBuf]) -> Result<(Vec<OutgoingItem>, Vec<u64>, Vec<String>, u64), NexusError> {
    let mut items = Vec::new();
    for path in paths {
        items.extend(collect_tree(path).map_err(|e| NexusError::Io(e.to_string()))?);
        if items.len() > MAX_FILES as usize {
            return Err(NexusError::InvalidArgument("nothing to send".into()));
        }
    }
    if items.is_empty() {
        return Err(NexusError::InvalidArgument("nothing to send".into()));
    }
    let mut sizes = Vec::with_capacity(items.len());
    let mut hashes = Vec::with_capacity(items.len());
    let mut total = 0u64;
    for item in &items {
        if item.directory {
            sizes.push(0);
            hashes.push(String::new());
            continue;
        }
        let (size, hash) = hash_file(&item.path).map_err(|e| NexusError::Io(e.to_string()))?;
        total = total.saturating_add(size);
        if total > MAX_FILE_BYTES {
            return Err(NexusError::InvalidArgument("file is too large".into()));
        }
        sizes.push(size);
        hashes.push(hash);
    }
    Ok((items, sizes, hashes, total))
}

/// Runs file work that blocks (open, read, write, rename) without holding up the other tasks on this worker:
/// a slow disk or a network folder otherwise stalls every session that shares the thread.
fn blocking<T>(work: impl FnOnce() -> T) -> T {
    match tokio::runtime::Handle::try_current() {
        Ok(handle) if handle.runtime_flavor() == tokio::runtime::RuntimeFlavor::MultiThread => tokio::task::block_in_place(work),
        _ => work(),
    }
}

async fn step_file(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, sending: &mut FileSend) -> Result<Option<String>, NexusError> {
    let mut buf = vec![0u8; CHUNK];
    let mut filled = 0usize;
    loop {
        if filled >= IMAGE_BURST {
            return Ok(None);
        }
        if shared.break_link.swap(false, Ordering::Relaxed) {
            return Err(NexusError::Io("connection closed".into()));
        }
        if stop_requested(shared, sending.transfer_id, sending.epoch) {
            return cancel_send(link, shared, sending.transfer_id, &sending.seal).await.map(|_| None);
        }
        if drain_transfer_side(link, shared, peer, sending.transfer_id).await? {
            return Err(NexusError::Cancelled);
        }
        if sending.reader.is_none() {
            if sending.index >= sending.items.len() {
                return finish_file(link, shared, peer, sending).await.map(Some);
            }
            if sending.items[sending.index].directory {
                sending.index += 1;
                continue;
            }
            let resume = sending.offsets[sending.index];
            if resume == sending.sizes[sending.index] {
                sending.index += 1;
                continue;
            }
            let path = sending.items[sending.index].path.clone();
            let mut file = blocking(|| File::open(&path)).map_err(|e| NexusError::Io(e.to_string()))?;
            if resume > 0 {
                blocking(|| file.seek(SeekFrom::Start(resume))).map_err(|e| NexusError::Io(e.to_string()))?;
            }
            sending.reader = Some(file);
            sending.offset = resume;
        }
        // Only the bytes that were hashed. A file that grew since is sent as it was; one that shrank or was
        // rewritten ends the transfer here. It used to end early with COMPLETE, and the receiver saw a hash mismatch.
        let left = sending.sizes[sending.index].saturating_sub(sending.offset);
        let want = buf.len().min(usize::try_from(left).unwrap_or(usize::MAX));
        let reader = sending.reader.as_mut().expect("reader");
        let n = if want == 0 { 0 } else { blocking(|| reader.read(&mut buf[..want])).map_err(|e| NexusError::Io(e.to_string()))? };
        if n == 0 {
            if left > 0 {
                return changed_while_sending(link, sending.transfer_id).await;
            }
            sending.reader = None;
            sending.index += 1;
            continue;
        }
        let index = sending.index as u32;
        let offset = sending.offset;
        send_msg(
            link,
            ProtocolMessage::FileChunk(FileChunk {
                transfer_id: sending.transfer_id,
                file_index: index,
                offset,
                data: buf[..n].to_vec(),
            }),
        )
        .await?;
        sending.offset += n as u64;
        sending.done += n as u64;
        filled += n;
        if progress_due(&mut sending.reported, sending.done, sending.total) {
            let (speed_bps, eta_ms) = pace_of(sending.pace, sending.done, sending.total);
            (shared.emit)(NexusEvent::TransferProgress {
                device_id: peer.info.device_id,
                transfer_id: sending.transfer_id,
                name: sending.label.clone(),
                bytes_done: sending.done,
                bytes_total: sending.total,
                speed_bps,
                eta_ms,
            });
        }
    }
}

async fn finish_file(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, sending: &FileSend) -> Result<String, NexusError> {
    send_msg(
        link,
        ProtocolMessage::FileTransferComplete(FileTransferCompleteBody {
            transfer_id: sending.transfer_id,
            sha256: sending.seal.clone(),
            resume_offsets: Vec::new(),
        }),
    )
    .await?;
    match recv_skipping_side(link, shared, peer).await? {
        ProtocolMessage::FileTransferComplete(body) if body.sha256.eq_ignore_ascii_case(&sending.seal) => {
            (shared.emit)(NexusEvent::TransferCompleted {
                transfer_id: sending.transfer_id,
                sha256: sending.seal.clone(),
                paths: Vec::new(),
            });
            Ok(sending.seal.clone())
        }
        ProtocolMessage::Error(body) => Err(NexusError::Protocol(body.message)),
        ProtocolMessage::FileTransferCancel(_) => {
            (shared.emit)(NexusEvent::TransferCancelled { transfer_id: sending.transfer_id });
            Err(NexusError::Cancelled)
        }
        _ => Err(NexusError::Protocol("expected complete".into())),
    }
}

/// What a sender reports when a file got shorter or was replaced while it was being sent.
pub const FILE_CHANGED: &str = "The file changed while it was being sent.";

/// Tells the receiver the transfer is off, so it removes the partial file, and fails the send.
async fn changed_while_sending(link: &mut TlsLink, transfer_id: Uuid) -> Result<Option<String>, NexusError> {
    let _ = send_msg(
        link,
        ProtocolMessage::FileTransferCancel(FileTransferCompleteBody {
            transfer_id,
            sha256: String::new(),
            resume_offsets: Vec::new(),
        }),
    )
    .await;
    Err(NexusError::Io(FILE_CHANGED.into()))
}

/// Tells the app a send ended without the file arriving. A dropped connection used to say nothing, and the
/// sending side kept showing the transfer as running. A cancel has its own event.
fn send_failed(shared: &Shared, transfer_id: Uuid, err: &NexusError) {
    if matches!(err, NexusError::Cancelled) {
        return;
    }
    (shared.emit)(NexusEvent::TransferFailed { transfer_id, message: err.to_string() });
}

const RESUME_FAILURE_WAIT: Duration = Duration::from_secs(15);

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ResumeStats {
    pub resumes: u32,
    pub resume_failures: u32,
}

pub(crate) fn note_resume(stats: &Arc<Mutex<HashMap<Uuid, ResumeStats>>>, peer: Uuid, completed: bool) {
    let mut stats = stats.lock().unwrap_or_else(PoisonError::into_inner);
    let entry = stats.entry(peer).or_default();
    if completed {
        entry.resumes = entry.resumes.saturating_add(1);
    } else {
        entry.resume_failures = entry.resume_failures.saturating_add(1);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ResumeWait {
    Active(Uuid),
    Waiting(Uuid),
}

fn begin_resume_attempt(shared: &Shared, transfer_id: Uuid) -> Uuid {
    let token = Uuid::new_v4();
    shared
        .resume_wait
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .insert(transfer_id, ResumeWait::Active(token));
    token
}

fn finish_resume_attempt(shared: &Shared, transfer_id: Uuid, token: Uuid) {
    let mut map = shared.resume_wait.lock().unwrap_or_else(PoisonError::into_inner);
    if map.get(&transfer_id) == Some(&ResumeWait::Active(token)) {
        map.remove(&transfer_id);
    }
}

/// A resumable file was cut off. Keep its partial file quiet until the sender reconnects;
/// if no retry arrives, report the original failure then.
fn arm_resume_wait(
    shared: &Shared,
    transfer_id: Uuid,
    attempt: Uuid,
    peer: Uuid,
    partials: Vec<PathBuf>,
    dirs: Vec<PathBuf>,
    message: String,
) {
    let token = Uuid::new_v4();
    {
        let mut map = shared.resume_wait.lock().unwrap_or_else(PoisonError::into_inner);
        if map.get(&transfer_id) != Some(&ResumeWait::Active(attempt)) {
            return;
        }
        map.insert(transfer_id, ResumeWait::Waiting(token));
    }
    let wait = Arc::clone(&shared.resume_wait);
    let stats = Arc::clone(&shared.resume_stats);
    let emit = Arc::clone(&shared.emit);
    tokio::spawn(async move {
        tokio::time::sleep(RESUME_FAILURE_WAIT).await;
        let still_waiting = {
            let mut map = wait.lock().unwrap_or_else(PoisonError::into_inner);
            if map.get(&transfer_id) == Some(&ResumeWait::Waiting(token)) {
                map.remove(&transfer_id);
                true
            } else {
                false
            }
        };
        if still_waiting {
            let _ = tokio::task::spawn_blocking(move || {
                for path in partials {
                    let _ = fs::remove_file(path);
                }
                for dir in dirs.iter().rev() {
                    let _ = fs::remove_dir(dir);
                }
            })
            .await;
            note_resume(&stats, peer, false);
            emit(NexusEvent::TransferFailed { transfer_id, message });
        }
    });
}

fn stop_requested(shared: &Shared, id: Uuid, epoch: u64) -> bool {
    shared.cancel.load(Ordering::Relaxed) != epoch || shared.cancelled.lock().unwrap_or_else(PoisonError::into_inner).contains(&id)
}

async fn drain_transfer_side(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, transfer_id: Uuid) -> Result<bool, NexusError> {
    loop {
        match recv_for(link, Duration::from_millis(0)).await? {
            Some(ProtocolMessage::FileTransferCancel(_)) => {
                (shared.emit)(NexusEvent::TransferCancelled { transfer_id });
                return Ok(true);
            }
            Some(message @ (ProtocolMessage::ClipboardText(_) | ProtocolMessage::ClipboardImage(_) | ProtocolMessage::Ping(_) | ProtocolMessage::DeviceStatusRequest(_) | ProtocolMessage::DeviceStatus(_) | ProtocolMessage::Find(_) | ProtocolMessage::Feature(_) | ProtocolMessage::PresenceKey(_))) => {
                handle_side(link, shared, peer, message).await?;
            }
            Some(_) => return Err(NexusError::Protocol("unexpected transfer frame".into())),
            None => return Ok(false),
        }
    }
}

async fn recv_skipping_side(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer) -> Result<ProtocolMessage, NexusError> {
    loop {
        let message = recv(link).await?;
        match message {
            side @ (ProtocolMessage::ClipboardText(_) | ProtocolMessage::ClipboardImage(_) | ProtocolMessage::Ping(_) | ProtocolMessage::DeviceStatusRequest(_) | ProtocolMessage::DeviceStatus(_) | ProtocolMessage::Find(_) | ProtocolMessage::Feature(_) | ProtocolMessage::PresenceKey(_)) => {
                handle_side(link, shared, peer, side).await?;
            }
            other => return Ok(other),
        }
    }
}

async fn cancel_send(link: &mut TlsLink, shared: &Shared, transfer_id: Uuid, _seal: &str) -> Result<String, NexusError> {
    let _ = send_msg(
        link,
        ProtocolMessage::FileTransferCancel(FileTransferCompleteBody {
            transfer_id,
            sha256: String::new(),
            resume_offsets: Vec::new(),
        }),
    )
    .await;
    let _ = recv_for(link, Duration::from_millis(400)).await;
    (shared.emit)(NexusEvent::TransferCancelled { transfer_id });
    Err(NexusError::Cancelled)
}

/// Answers a command without starting another file. File and clipboard sends are kept until this transfer ends.
async fn side_command(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, command: Command) -> Result<bool, NexusError> {
        match command {
            Command::ReplyDeviceStatus { model, system, battery_percent, battery_state, ack } => {
                let result = send_msg(
                    link,
                    ProtocolMessage::DeviceStatus(DeviceStatusBody {
                        model,
                        system,
                        battery_percent,
                        battery_state,
                    }),
                )
                .await;
                let broken = result.as_ref().err().is_some_and(link_closed);
                let _ = ack.send(result);
                Ok(broken)
            }
            Command::Ping { ack } => {
                let result = ping(link).await;
                let broken = result.as_ref().err().is_some_and(link_closed);
                let _ = ack.send(result);
                Ok(broken)
            }
            Command::RequestDeviceStatus { ack } => {
                let result = send_msg(link, ProtocolMessage::DeviceStatusRequest(DeviceStatusRequestBody {})).await;
                let broken = result.as_ref().err().is_some_and(link_closed);
                let _ = ack.send(result);
                Ok(broken)
            }
            Command::SendFind { packet, ack } => {
                let result = push_find(link, peer, packet).await;
                let broken = result.as_ref().err().is_some_and(link_closed);
                let _ = ack.send(result);
                Ok(broken)
            }
            Command::SendFeature { json, ack } => {
                let result = push_feature(link, shared, peer, json).await;
                let broken = result.as_ref().err().is_some_and(link_closed);
                let _ = ack.send(result);
                Ok(broken)
            }
            Command::SendPresence { key } => Ok(push_presence(link, shared, peer, &key).await.err().is_some_and(|err| link_closed(&err))),
            Command::Revoke(request) => {
                let _ = deliver_revocation(link, shared, peer, request).await;
                Ok(true)
            }
            Command::Close => Ok(true),
            other => {
                shared.later.lock().unwrap_or_else(PoisonError::into_inner).entry(peer.info.device_id).or_default().push_back(other);
                Ok(false)
            }
        }
}

async fn play_later(link: &mut TlsLink, shared: &Shared, peer: &VerifiedPeer, lane: &mut Lane) -> bool {
    let queued = shared.later.lock().unwrap_or_else(PoisonError::into_inner).remove(&peer.info.device_id).unwrap_or_default();
    for command in queued {
        if handle_command(link, shared, peer, lane, command).await {
            return true;
        }
    }
    false
}

async fn receive_files(
    link: &mut TlsLink,
    shared: &Shared,
    peer: &VerifiedPeer,
    request: FileTransferRequestBody,
    commands: &mut mpsc::UnboundedReceiver<Command>,
) -> Result<(), NexusError> {
    if !peer.info.common.iter().any(|c| c == "file-transfer") {
        send_msg(
            link,
            ProtocolMessage::FileTransferReject(ErrorBody {
                code: "unsupported".into(),
                message: "file transfer is not in the common set".into(),
            }),
        )
        .await?;
        return Ok(());
    }
    if request.file_count == 0 || request.file_count > MAX_FILES || request.total_bytes > MAX_FILE_BYTES {
        return Err(NexusError::InvalidArgument("transfer limits".into()));
    }
    receive_one(link, shared, request, peer, commands).await
}

/// The longest name one received file may have, in bytes, path included.
const MAX_NAME_BYTES: usize = 1024;

/// Checks one file's description before it is kept, and returns the sizes so far with this file.
/// Every description waits in memory until the person answers, so each is held to a few hundred bytes,
/// and the sizes must add up to what the transfer announced.
fn checked_metadata(meta: &FileMetadataBody, index: u32, sizes: u64, total: u64) -> Result<u64, NexusError> {
    let bad = || NexusError::Protocol("bad file metadata".into());
    if meta.file_index != index || meta.filename.is_empty() || meta.filename.len() > MAX_NAME_BYTES {
        return Err(bad());
    }
    let directory = meta.mime_type == "inode/directory";
    if meta.mime_type.len() > 128 || meta.sha256.len() > 64 || (directory && meta.size != 0) || meta.size > MAX_FILE_BYTES {
        return Err(bad());
    }
    let sizes = sizes.checked_add(meta.size).ok_or_else(bad)?;
    if sizes > total {
        return Err(NexusError::Protocol("the file sizes do not add up to the transfer".into()));
    }
    Ok(sizes)
}

async fn receive_one(
    link: &mut TlsLink,
    shared: &Shared,
    request: FileTransferRequestBody,
    peer: &VerifiedPeer,
    commands: &mut mpsc::UnboundedReceiver<Command>,
) -> Result<(), NexusError> {
    let epoch = shared.cancel.load(Ordering::Relaxed);
    let mut metas = Vec::new();
    let mut sizes = 0u64;
    for index in 0..request.file_count {
        match recv(link).await? {
            ProtocolMessage::FileMetadata(body) if body.transfer_id == request.transfer_id => {
                sizes = checked_metadata(&body, index, sizes, request.total_bytes)?;
                metas.push(body);
            }
            _ => return Err(NexusError::Protocol("expected metadata".into())),
        }
    }
    if sizes != request.total_bytes {
        return Err(NexusError::Protocol("the file sizes do not add up to the transfer".into()));
    }
    let save_dir = match request.drag_id {
        Some(drag) => shared.drag_dir.join(drag.to_string()),
        None => shared.save_dir.lock().unwrap_or_else(PoisonError::into_inner).clone(),
    };
    let resumable = request.resume;
    let resume_attempt = resumable.then(|| begin_resume_attempt(shared, request.transfer_id));
    let label = metas.first().map(|m| m.filename.clone()).unwrap_or_default();
    let decision = shared.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(peer.info.device_id, &peer.info.fingerprint);
    // A guest's files always ask the person here, even from a device trusted here.
    let trusted = !peer.guest && (shared.auto_accept_files || decision == TrustDecision::Trusted);
    let accept = if request.drag_id.is_some() {
        // A drag has no one to ask: it lands under the cursor. Only a confirmed computer may drag files in.
        trusted && !stop_requested(shared, request.transfer_id, epoch)
    } else if trusted {
        !stop_requested(shared, request.transfer_id, epoch)
    } else {
        (shared.emit)(NexusEvent::TransferRequested {
            device_id: peer.info.device_id,
            device_name: peer.info.name.clone(),
            transfer_id: request.transfer_id,
            name: label,
            bytes: request.total_bytes,
        });
        let (tx, rx) = oneshot::channel();
        shared.file_wait.lock().unwrap_or_else(PoisonError::into_inner).insert(request.transfer_id, tx);
        let mut rx = rx;
        let started = std::time::Instant::now();
        loop {
            if stop_requested(shared, request.transfer_id, epoch) {
                break false;
            }
            if started.elapsed() > Duration::from_secs(120) {
                break false;
            }
            tokio::select! {
                result = &mut rx => break result.unwrap_or(false),
                _ = tokio::time::sleep(Duration::from_millis(200)) => {}
            }
        }
    };
    if stop_requested(shared, request.transfer_id, epoch) {
        let _ = send_msg(
            link,
            ProtocolMessage::FileTransferCancel(FileTransferCompleteBody {
                transfer_id: request.transfer_id,
                sha256: String::new(),
                resume_offsets: Vec::new(),
            }),
        )
        .await;
        (shared.emit)(NexusEvent::TransferCancelled { transfer_id: request.transfer_id });
        return Err(NexusError::Cancelled);
    }
    if !accept {
        send_msg(
            link,
            ProtocolMessage::FileTransferReject(ErrorBody {
                code: "rejected".into(),
                message: "transfer rejected".into(),
            }),
        )
        .await?;
        return Ok(());
    }
    blocking(|| fs::create_dir_all(&save_dir)).map_err(|e| NexusError::Io(e.to_string()))?;
    let mut created_dirs: Vec<PathBuf> = Vec::new();
    let mut resume_offsets = vec![0u64; metas.len()];
    let mut resume_paths: Vec<Option<PathBuf>> = vec![None; metas.len()];
    if resumable {
        for (index, meta) in metas.iter().enumerate() {
            if meta.mime_type == "inode/directory" {
                continue;
            }
            let path = blocking(|| staging_file(&save_dir, &meta.filename, request.transfer_id, meta.file_index, &mut created_dirs))?;
            let existing = blocking(|| fs::metadata(&path).map(|item| item.len())).unwrap_or(0);
            if existing > 0 && existing <= meta.size {
                resume_offsets[index] = existing;
                resume_paths[index] = Some(path);
            } else if existing > meta.size {
                let _ = blocking(|| fs::remove_file(&path));
            }
        }
    }
    let resumed = resume_offsets.iter().any(|&offset| offset > 0);
    send_msg(
        link,
        ProtocolMessage::FileTransferAccept(FileTransferCompleteBody {
            transfer_id: request.transfer_id,
            sha256: metas.first().map(|m| m.sha256.clone()).unwrap_or_default(),
            resume_offsets: resume_offsets.clone(),
        }),
    )
    .await?;
    let label = metas.first().map(|meta| meta.filename.split(['/', '\\']).next().unwrap_or(&meta.filename).to_string()).unwrap_or_else(|| "File".into());
    (shared.emit)(NexusEvent::TransferStarted { transfer_id: request.transfer_id, name: label.clone() });
    let pace = std::time::Instant::now();
    let mut partials: Vec<Option<PathBuf>> = Vec::with_capacity(metas.len());
    let mut writers: Vec<Option<ChunkWriter>> = Vec::with_capacity(metas.len());
    let mut sealed: Vec<Option<String>> = Vec::with_capacity(metas.len());
    let mut published: Vec<PathBuf> = Vec::new();
    for meta in &metas {
        if meta.mime_type == "inode/directory" {
            let dest = sanitize_relative(&meta.filename, &save_dir).map_err(|e| NexusError::InvalidArgument(e.to_string()))?;
            blocking(|| ensure_dir(&dest, &mut created_dirs))?;
            writers.push(None);
            partials.push(None);
            sealed.push(None);
            continue;
        }
        let index = partials.len();
        let resumed = resume_offsets[index] > 0;
        let partial = if resumed {
            resume_paths[index].clone().ok_or_else(|| NexusError::Protocol("missing partial file".into()))?
        } else {
            blocking(|| staging_file(&save_dir, &meta.filename, request.transfer_id, meta.file_index, &mut created_dirs))?
        };
        let writer = if resumed {
            let bytes = resume_offsets[index];
            Some(blocking(|| ChunkWriter::resume(&partial, meta.size, bytes)).map_err(|e| NexusError::Io(e.to_string()))?)
        } else {
            None
        };
        partials.push(Some(partial));
        writers.push(writer);
        sealed.push(None);
    }
    let mut done: u64 = resume_offsets.iter().sum();
    if done > 0 {
        (shared.emit)(NexusEvent::TransferProgress {
            device_id: peer.info.device_id,
            transfer_id: request.transfer_id,
            name: label.clone(),
            bytes_done: done,
            bytes_total: request.total_bytes,
            speed_bps: 0,
            eta_ms: -1,
        });
    }
    let mut reported = None;
    let outcome = async {
        let mut quiet = std::time::Instant::now();
        let mut commands_open = true;
        loop {
            if stop_requested(shared, request.transfer_id, epoch) {
                let _ = send_msg(
                    link,
                    ProtocolMessage::FileTransferCancel(FileTransferCompleteBody {
                        transfer_id: request.transfer_id,
                        sha256: String::new(),
                        resume_offsets: Vec::new(),
                    }),
                )
                .await;
                (shared.emit)(NexusEvent::TransferCancelled { transfer_id: request.transfer_id });
                return Err(NexusError::Cancelled);
            }
            // A status reply used to wait on this session until the file ended, and that
            // wait ran on the phone's main thread. Read the command here, and wake the
            // read as soon as Cancel is pressed.
            let incoming = tokio::select! {
                biased;
                _ = shared.cancel_wake.notified() => continue,
                command = commands.recv(), if commands_open => {
                    match command {
                        Some(command) => {
                            if side_command(link, shared, peer, command).await? {
                                return Err(NexusError::Io("connection closed".into()));
                            }
                        }
                        None => commands_open = false,
                    }
                    continue;
                }
                incoming = recv_for(link, Duration::from_millis(200)) => incoming?,
            };
            let incoming = match incoming {
                Some(message) => {
                    quiet = std::time::Instant::now();
                    message
                }
                None => {
                    if quiet.elapsed() > Duration::from_secs(30) {
                        return Err(NexusError::Timeout);
                    }
                    continue;
                }
            };
            match incoming {
                ProtocolMessage::FileChunk(chunk) => {
                    let index = chunk.file_index as usize;
                    if index >= writers.len() || partials[index].is_none() {
                        return Err(NexusError::Protocol("bad file index".into()));
                    }
                    if writers[index].is_none() {
                        let partial = partials[index].as_ref().ok_or_else(|| NexusError::Protocol("missing file".into()))?;
                        writers[index] = Some(blocking(|| ChunkWriter::create(partial, metas[index].size)).map_err(|e| NexusError::Io(e.to_string()))?);
                    }
                    let finished = {
                        let writer = writers[index].as_mut().ok_or_else(|| NexusError::Protocol("missing file".into()))?;
                        blocking(|| writer.write(chunk.offset, &chunk.data)).map_err(|e| NexusError::Io(e.to_string()))?;
                        done += chunk.data.len() as u64;
                        writer.written == metas[index].size
                    };
                    if finished {
                        let writer = writers[index].take().ok_or_else(|| NexusError::Protocol("missing file".into()))?;
                        let hex = blocking(|| writer.finish(&metas[index].sha256)).map_err(|_| NexusError::HashMismatch)?;
                        if !resumable {
                            let partial = partials[index].take().ok_or_else(|| NexusError::Protocol("missing file".into()))?;
                            published.push(blocking(|| publish_file(&save_dir, &metas[index].filename, &partial, &mut created_dirs))?);
                        }
                        sealed[index] = Some(hex);
                    }
                    if progress_due(&mut reported, done, request.total_bytes) {
                        let (speed_bps, eta_ms) = pace_of(pace, done, request.total_bytes);
                        (shared.emit)(NexusEvent::TransferProgress {
                            device_id: peer.info.device_id,
                            transfer_id: request.transfer_id,
                            name: label.clone(),
                            bytes_done: done,
                            bytes_total: request.total_bytes,
                            speed_bps,
                            eta_ms,
                        });
                    }
                }
                ProtocolMessage::FileTransferComplete(body) => {
                    let mut seals = Vec::with_capacity(metas.len());
                    let settled: Result<(), NexusError> = blocking(|| {
                        for (index, meta) in metas.iter().enumerate() {
                            if meta.mime_type == "inode/directory" {
                                let dest = sanitize_relative(&meta.filename, &save_dir).map_err(|e| NexusError::InvalidArgument(e.to_string()))?;
                                fs::create_dir_all(&dest).map_err(|e| NexusError::Io(e.to_string()))?;
                                seals.push(meta.sha256.clone());
                                continue;
                            }
                            let hex = if let Some(hex) = sealed[index].clone() {
                                hex
                            } else if meta.size == 0 {
                                let partial = partials[index].as_ref().ok_or_else(|| NexusError::Protocol("missing file".into()))?;
                                ChunkWriter::create(partial, 0)
                                    .map_err(|e| NexusError::Io(e.to_string()))?
                                    .finish(&meta.sha256)
                                    .map_err(|_| NexusError::HashMismatch)?
                            } else {
                                writers[index]
                                    .take()
                                    .ok_or_else(|| NexusError::Protocol("missing file".into()))?
                                    .finish(&meta.sha256)
                                    .map_err(|_| NexusError::HashMismatch)?
                            };
                            if let Some(partial) = partials[index].take() {
                                published.push(publish_file(&save_dir, &meta.filename, &partial, &mut created_dirs)?);
                            }
                            seals.push(hex);
                        }
                        Ok(())
                    });
                    settled?;
                    let hex = bundle_hash(&seals);
                    if !body.sha256.eq_ignore_ascii_case(&hex) {
                        return Err(NexusError::HashMismatch);
                    }
                    partials.clear();
                    send_msg(
                        link,
                        ProtocolMessage::FileTransferComplete(FileTransferCompleteBody {
                            transfer_id: request.transfer_id,
                            sha256: hex.clone(),
                            resume_offsets: Vec::new(),
                        }),
                    )
                    .await?;
                    (shared.emit)(NexusEvent::TransferCompleted {
                        transfer_id: request.transfer_id,
                        sha256: hex,
                        // A pointer drag waits in pointer-drop until it is dropped: nothing to show there.
                        paths: if request.drag_id.is_some() { Vec::new() } else { saved_roots(&save_dir, &published, &metas) },
                    });
                    if let Some(drag_id) = request.drag_id {
                        (shared.emit)(NexusEvent::DragFilesReady {
                            device_id: peer.info.device_id,
                            drag_id,
                            paths: dragged_roots(&save_dir, &metas),
                        });
                    }
                    if resumed {
                        note_resume(&shared.resume_stats, peer.info.device_id, true);
                    }
                    if let Some(token) = resume_attempt {
                        finish_resume_attempt(shared, request.transfer_id, token);
                    }
                    return Ok(());
                }
                ProtocolMessage::FileTransferCancel(_) => {
                    send_msg(
                        link,
                        ProtocolMessage::FileTransferCancel(FileTransferCompleteBody {
                            transfer_id: request.transfer_id,
                            sha256: String::new(),
                            resume_offsets: Vec::new(),
                        }),
                    )
                    .await?;
                    (shared.emit)(NexusEvent::TransferCancelled { transfer_id: request.transfer_id });
                    return Err(NexusError::Cancelled);
                }
                side @ (ProtocolMessage::ClipboardText(_) | ProtocolMessage::ClipboardImage(_) | ProtocolMessage::Ping(_) | ProtocolMessage::DeviceStatusRequest(_) | ProtocolMessage::DeviceStatus(_) | ProtocolMessage::Find(_) | ProtocolMessage::Feature(_) | ProtocolMessage::PresenceKey(_)) => {
                    handle_side(link, shared, peer, side).await?;
                }
                _ => return Err(NexusError::Protocol("unexpected transfer frame".into())),
            }
        }
    }
    .await;
    if let Err(err) = outcome {
        let keep = resumable
            && !partials.is_empty()
            && published.is_empty()
            && matches!(err, NexusError::Io(_) | NexusError::Timeout)
            && !stop_requested(shared, request.transfer_id, epoch);
        if keep {
            if let Some(token) = resume_attempt {
                arm_resume_wait(
                    shared,
                    request.transfer_id,
                    token,
                    peer.info.device_id,
                    partials.iter().flatten().cloned().collect(),
                    created_dirs.clone(),
                    err.to_string(),
                );
            }
        } else {
            for path in partials.iter().flatten() {
                let _ = fs::remove_file(path);
            }
            for path in &published {
                let _ = fs::remove_file(path);
            }
            for dir in created_dirs.iter().rev() {
                let _ = fs::remove_dir(dir);
            }
            if let Some(token) = resume_attempt {
                finish_resume_attempt(shared, request.transfer_id, token);
            }
            if !matches!(err, NexusError::Cancelled) {
                (shared.emit)(NexusEvent::TransferFailed {
                    transfer_id: request.transfer_id,
                    message: err.to_string(),
                });
            }
        }
        return Err(err);
    }
    Ok(())
}

async fn send_msg(link: &mut TlsLink, message: ProtocolMessage) -> Result<(), NexusError> {
    let bytes = encode_message(&message).map_err(|e| NexusError::Protocol(e.to_string()))?;
    link.write_raw(&bytes).await.map_err(|e| NexusError::Io(e.to_string()))
}

async fn recv(link: &mut TlsLink) -> Result<ProtocolMessage, NexusError> {
    let frame = read_frame(link).await.map_err(|e| NexusError::Io(e.to_string()))?;
    decode_message(&frame).map_err(|e| NexusError::Protocol(e.to_string()))
}

async fn recv_for(link: &mut TlsLink, idle: Duration) -> Result<Option<ProtocolMessage>, NexusError> {
    match link.read_frame_for(idle).await.map_err(|e| NexusError::Io(e.to_string()))? {
        Some(frame) => decode_message(&frame).map(Some).map_err(|e| NexusError::Protocol(e.to_string())),
        None => Ok(None),
    }
}

async fn recv_idle(link: &mut TlsLink) -> Result<ProtocolMessage, NexusError> {
    let frame = link.read_frame().await.map_err(|e| NexusError::Io(e.to_string()))?;
    decode_message(&frame).map_err(|e| NexusError::Protocol(e.to_string()))
}

async fn recv_handshake(link: &mut TlsLink) -> Result<ProtocolMessage, NexusError> {
    match tokio::time::timeout(HANDSHAKE_TIMEOUT, recv_idle(link)).await {
        Ok(result) => result,
        Err(_) => Err(NexusError::Timeout),
    }
}

fn ensure_dir(path: &Path, created: &mut Vec<PathBuf>) -> Result<(), NexusError> {
    if path.as_os_str().is_empty() || path.exists() {
        return Ok(());
    }
    if let Some(parent) = path.parent() {
        if parent != path {
            ensure_dir(parent, created)?;
        }
    }
    if !path.exists() {
        fs::create_dir(path).map_err(|e| NexusError::Io(e.to_string()))?;
        created.push(path.to_path_buf());
    }
    Ok(())
}

/// The items the user dragged: the first part of every received name, once each, in order.
fn dragged_roots(dir: &Path, metas: &[FileMetadataBody]) -> Vec<String> {
    let mut roots: Vec<String> = Vec::new();
    for meta in metas {
        let first = meta.filename.split(['/', '\\']).next().unwrap_or(&meta.filename);
        if let Ok(path) = sanitize_relative(first, dir) {
            let path = path.to_string_lossy().into_owned();
            if !roots.contains(&path) {
                roots.push(path);
            }
        }
    }
    roots
}

/// Where a received transfer landed: the top-level file or folder of each saved file, once each, in order.
/// A name taken already gets a suffix such as `name (2).ext`, so the paths come from the saved files.
fn saved_roots(dir: &Path, published: &[PathBuf], metas: &[FileMetadataBody]) -> Vec<String> {
    let mut roots: Vec<String> = Vec::new();
    for path in published {
        let Ok(relative) = path.strip_prefix(dir) else { continue };
        let Some(first) = relative.components().next() else { continue };
        let root = dir.join(first.as_os_str()).to_string_lossy().into_owned();
        if !roots.contains(&root) {
            roots.push(root);
        }
    }
    if roots.is_empty() {
        // Only empty folders came: they have no saved file to point at.
        return dragged_roots(dir, metas);
    }
    roots
}

/// Removes dragged files, and clipboard photos, that waited more than an hour. A drop has copied them long before.
pub fn clear_old_drags(dir: &Path, age: Duration) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let old = entry
            .metadata()
            .and_then(|meta| meta.modified())
            .ok()
            .and_then(|time| time.elapsed().ok())
            .is_some_and(|elapsed| elapsed > age);
        if old {
            let path = entry.path();
            if path.is_dir() {
                let _ = fs::remove_dir_all(path);
            } else {
                let _ = fs::remove_file(path);
            }
        }
    }
}

/// Whether `name` is a file a transfer is still writing: `.{transfer}.{index}.nexuspart`.
fn partial_name(name: &str) -> bool {
    name.starts_with('.') && name.ends_with(".nexuspart")
}

/// Removes unfinished received files older than `age` under `dir`. A crash, a forced quit, or the system
/// closing a phone app left them hidden in the download folder for good. Only a few folders deep and a limited
/// number of entries are looked at: the download folder can be large, and a transfer only nests what it sent.
pub fn clear_old_partials(dir: &Path, age: Duration) {
    fn walk(dir: &Path, depth: u32, budget: &mut usize, age: Duration) {
        let Ok(entries) = fs::read_dir(dir) else { return };
        for entry in entries.flatten() {
            if *budget == 0 {
                return;
            }
            *budget -= 1;
            let Ok(kind) = entry.file_type() else { continue };
            if kind.is_symlink() {
                continue;
            }
            let path = entry.path();
            if kind.is_dir() {
                if depth > 0 {
                    walk(&path, depth - 1, budget, age);
                }
                continue;
            }
            let stale = entry
                .metadata()
                .and_then(|meta| meta.modified())
                .ok()
                .and_then(|time| time.elapsed().ok())
                .is_some_and(|elapsed| elapsed > age);
            if stale && entry.file_name().to_str().is_some_and(partial_name) {
                let _ = fs::remove_file(path);
            }
        }
    }
    let mut budget = 20_000;
    walk(dir, 4, &mut budget, age);
}

fn staging_file(save_dir: &Path, filename: &str, transfer_id: Uuid, index: u32, created: &mut Vec<PathBuf>) -> Result<PathBuf, NexusError> {
    let dest = sanitize_relative(filename, save_dir).map_err(|e| NexusError::InvalidArgument(e.to_string()))?;
    let parent = dest.parent().map(Path::to_path_buf).unwrap_or_else(|| save_dir.to_path_buf());
    ensure_dir(&parent, created)?;
    Ok(parent.join(format!(".{transfer_id}.{index}.nexuspart")))
}

fn publish_file(save_dir: &Path, filename: &str, partial: &Path, created: &mut Vec<PathBuf>) -> Result<PathBuf, NexusError> {
    let dest = sanitize_relative(filename, save_dir).map_err(|e| NexusError::InvalidArgument(e.to_string()))?;
    if let Some(parent) = dest.parent() {
        ensure_dir(parent, created)?;
    }
    place_file(partial, &dest).map_err(|e| NexusError::Io(e.to_string()))
}

/// Progress goes to the app at most this often, and once more at the end. Each 64 KB chunk used to send one
/// event through the FFI thread to the window: 160 000 of them for 10 GB, on each side.
const PROGRESS_EVERY: Duration = Duration::from_millis(100);

/// The first chunk is reported at once, then one event per `PROGRESS_EVERY`, and the last chunk always.
fn progress_due(last: &mut Option<std::time::Instant>, done: u64, total: u64) -> bool {
    if done >= total || last.is_none_or(|at| at.elapsed() >= PROGRESS_EVERY) {
        *last = Some(std::time::Instant::now());
        return true;
    }
    false
}

fn pace_of(started: std::time::Instant, done: u64, total: u64) -> (u64, i64) {
    let elapsed = started.elapsed().as_secs_f64();
    if elapsed < 0.05 || done == 0 {
        return (0, -1);
    }
    let speed = (done as f64 / elapsed) as u64;
    if speed == 0 {
        return (0, -1);
    }
    let eta = ((total.saturating_sub(done)) as f64 / speed as f64 * 1000.0) as i64;
    (speed, eta)
}

fn b64(bytes: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

fn decode_array<const N: usize>(text: &str) -> Result<[u8; N], NexusError> {
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(text)
        .map_err(|e| NexusError::Protocol(e.to_string()))?;
    bytes.try_into().map_err(|_| NexusError::Protocol("bad length".into()))
}

fn decode_hex32(text: &str) -> Result<[u8; 32], NexusError> {
    let bytes = hex::decode(text).map_err(|e| NexusError::Protocol(e.to_string()))?;
    bytes.try_into().map_err(|_| NexusError::Protocol("bad fingerprint".into()))
}

#[cfg(test)]
mod tests {
    use super::{keep_video, pace_video, STALE_VIDEO};
    use std::time::{Duration, Instant};

    #[test]
    fn a_keyframe_leaves_the_phone_in_paced_parts() {
        let now = Instant::now();
        let mut next = None;
        let part = 64 * 1024;
        assert!(pace_video(&mut next, now, part).is_zero(), "the first part goes at once");
        let second = pace_video(&mut next, now, part);
        assert!(second >= Duration::from_millis(6) && second <= Duration::from_millis(7), "64 KB at 80 Mbit/s is about 6.5 ms");
        let third = pace_video(&mut next, now, part);
        assert!(third >= Duration::from_millis(13));
        assert!(pace_video(&mut next, now + Duration::from_millis(100), 20 * 1024).is_zero(), "a small frame later is not held");
    }

    #[test]
    fn stale_video_is_dropped_until_the_next_keyframe() {
        let fresh = Duration::from_millis(20);
        let stale = STALE_VIDEO + Duration::from_millis(1);
        let mut skipping = false;
        assert!(keep_video(false, fresh, &mut skipping));
        assert!(!keep_video(false, stale, &mut skipping));
        assert!(!keep_video(false, fresh, &mut skipping), "a frame after a dropped one cannot be decoded");
        assert!(keep_video(true, stale, &mut skipping), "a keyframe always goes out");
        assert!(keep_video(false, fresh, &mut skipping));
    }

    use super::quiet_disconnect;

    #[test]
    fn one_device_sends_one_clipboard_photo_at_a_time() {
        use nexus_protocol::ClipboardImageChunk;
        use std::collections::HashMap;
        use uuid::Uuid;
        let device = Uuid::new_v4();
        let chunk = |id: Uuid, offset: u64, data: &[u8]| ClipboardImageChunk { id, offset, total: 4, data: data.to_vec() };
        let mut parts = HashMap::new();
        let first = Uuid::new_v4();
        let second = Uuid::new_v4();
        assert!(super::absorb_clipboard_image(&mut parts, device, chunk(first, 0, b"ab")).is_none());
        assert!(super::absorb_clipboard_image(&mut parts, device, chunk(second, 0, b"\x89P")).is_none());
        assert_eq!(parts.len(), 1, "the new photo replaced the unfinished one");
        assert!(super::absorb_clipboard_image(&mut parts, device, chunk(first, 2, b"cd")).is_none(), "the dropped photo does not finish");
        assert_eq!(super::absorb_clipboard_image(&mut parts, device, chunk(second, 2, b"NG")).unwrap(), b"\x89PNG");
        assert_eq!(super::image_extension(b"\x89PNG\r\n"), "png");
        assert_eq!(super::image_extension(&[0xff, 0xd8, 0xff, 0xe0]), "jpg");
    }

    #[test]
    fn file_descriptions_are_held_to_the_announced_transfer() {
        use nexus_protocol::FileMetadataBody;
        let meta = |index: u32, name: &str, size: u64| FileMetadataBody {
            transfer_id: uuid::Uuid::nil(),
            file_index: index,
            filename: name.into(),
            size,
            mime_type: "application/octet-stream".into(),
            sha256: "ab".repeat(32),
        };
        assert_eq!(super::checked_metadata(&meta(0, "a.txt", 5), 0, 0, 9).unwrap(), 5);
        assert_eq!(super::checked_metadata(&meta(1, "b.txt", 4), 1, 5, 9).unwrap(), 9);
        assert!(super::checked_metadata(&meta(1, "b.txt", 5), 1, 5, 9).is_err(), "more bytes than the transfer announced");
        assert!(super::checked_metadata(&meta(2, "c.txt", 0), 1, 0, 9).is_err(), "out of order");
        assert!(super::checked_metadata(&meta(0, &"n".repeat(super::MAX_NAME_BYTES + 1), 0), 0, 0, 9).is_err(), "name too long");
        let mut folder = meta(0, "Album", 1);
        folder.mime_type = "inode/directory".into();
        assert!(super::checked_metadata(&folder, 0, 0, 9).is_err(), "a folder has no size");
    }

    #[test]
    fn a_photo_goes_out_as_one_burst_of_many_chunks() {
        use nexus_protocol::{decode_message, try_decode, ProtocolMessage};
        use uuid::Uuid;

        let bytes = vec![7u8; 200_000];
        let id = Uuid::new_v4();
        let mut burst = Vec::new();
        let next = super::take_image_burst(&mut burst, id, bytes.len() as u64, &bytes, 0, super::IMAGE_BURST).unwrap();
        assert_eq!(next, bytes.len());
        let mut rest = burst.as_slice();
        let mut got = Vec::new();
        let mut frames = 0usize;
        while !rest.is_empty() {
            let (frame, len) = try_decode(rest).unwrap().unwrap();
            rest = &rest[len..];
            frames += 1;
            match decode_message(&frame).unwrap() {
                ProtocolMessage::ClipboardImage(chunk) => got.extend_from_slice(&chunk.data),
                other => panic!("unexpected {other:?}"),
            }
        }
        assert!(frames > 1);
        assert_eq!(got, bytes);
    }

    #[test]
    fn clipboard_text_longer_than_one_frame_is_reassembled() {
        use nexus_protocol::{decode_message, try_decode, ProtocolMessage};
        use std::collections::HashMap;
        use uuid::Uuid;

        let short = super::clipboard_frames("hello").unwrap();
        assert_eq!(short.len(), 1);

        let mut mixed = "a".repeat(32 * 1024 - 1);
        mixed.push('é');
        mixed.push_str(&"\"".repeat(40 * 1024));
        let frames = super::clipboard_frames(&mixed).unwrap();
        assert!(frames.len() > 1);
        let mut parts = HashMap::new();
        let device = Uuid::new_v4();
        let mut assembled = None;
        for frame in frames {
            let (decoded, len) = try_decode(&frame).unwrap().unwrap();
            assert_eq!(len, frame.len());
            let ProtocolMessage::ClipboardText(body) = decode_message(&decoded).unwrap() else {
                panic!("clipboard text");
            };
            assembled = super::absorb_clipboard_text(&mut parts, device, body);
        }
        assert_eq!(assembled.as_deref(), Some(mixed.as_str()));
        assert!(parts.is_empty());
    }

    #[test]
    fn hangup_after_a_finished_transfer_is_not_a_failure() {
        assert!(quiet_disconnect("peer closed connection without sending TLS close_notify: https://docs.rs/rustls/latest/rustls/manual/_03_howto/index.html#unexpected-eof"));
        assert!(quiet_disconnect("connection closed"));
        assert!(!quiet_disconnect("protocol: expected complete"));
        assert!(super::peer_went_away(&crate::error::NexusError::Io("Broken pipe (os error 32)".into())));
        assert!(!super::peer_went_away(&crate::error::NexusError::Io("Connection refused (os error 61)".into())));
    }
}
