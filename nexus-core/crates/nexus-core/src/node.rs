mod direct;
mod radio;

use std::collections::{HashMap, HashSet, VecDeque};
use std::net::{SocketAddr, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU16, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use nexus_discovery::{DiscoveryProvider, LocalNetworkDiscovery};
use nexus_transport::{TlsMaterial, TlsTransport};
use tokio::sync::{mpsc, oneshot};
use uuid::Uuid;
use zeroize::Zeroize;

use crate::capability::{capability_names, Capability};
use crate::error::NexusError;
use crate::events::NexusEvent;
use crate::features::{self, FeatureStatus};
use crate::identity::{Identity, IdentityStore};
use crate::session::{self, Command, MediaNotice, MediaOut, MediaSlot, Shared};
use crate::trust::{TrustDecision, TrustRecord, TrustStore};

#[derive(Debug, Clone)]
pub struct NodeConfig {
    pub data_dir: PathBuf,
    pub device_name: String,
    pub save_dir: PathBuf,
    pub auto_accept_pairing: bool,
    pub auto_accept_files: bool,
    pub loopback_only: bool,
    pub listen_port: u16,
    /// Keep the last events for `events` and `wait_for` (the CLI and tests). The apps get every event through
    /// the hook and turn it off, so clipboard text and feature messages do not stay in memory.
    pub keep_history: bool,
}

impl NodeConfig {
    pub fn new(data_dir: impl Into<PathBuf>, device_name: impl Into<String>) -> Self {
        let data_dir = data_dir.into();
        let save_dir = data_dir.join("incoming");
        Self {
            data_dir,
            device_name: device_name.into(),
            save_dir,
            auto_accept_pairing: false,
            auto_accept_files: false,
            loopback_only: true,
            listen_port: 0,
            keep_history: true,
        }
    }
}

/// Route and measured quality for one device. `route` uses the direct route codes
/// (0 unavailable, 1 LAN, 2 Apple P2P, 3 host, 4 join, 5 join Windows, 6 connected).
/// `rtt_ms` is -1 until a ping over an open session succeeds and while no session is open.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ConnectionQuality {
    pub route: i32,
    pub direct: bool,
    pub lan: bool,
    pub bluetooth: bool,
    pub online: bool,
    pub session: bool,
    pub rtt_ms: i32,
    pub resumes: u32,
    pub resume_failures: u32,
}

#[derive(Debug, Clone)]
pub struct PeerInfo {
    pub device_id: Uuid,
    pub name: String,
    pub platform: String,
    pub fingerprint: String,
    pub capabilities: Vec<String>,
    pub common: Vec<String>,
    pub host: String,
    pub port: u16,
    pub endpoints: Vec<String>,
    pub bluetooth: bool,
    pub lan: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SightSource {
    Lan = 1,
    Bluetooth = 2,
}

impl SightSource {
    pub fn from_code(code: i32) -> Result<Self, NexusError> {
        match code {
            1 => Ok(Self::Lan),
            2 => Ok(Self::Bluetooth),
            _ => Err(NexusError::InvalidArgument("unknown sight source".into())),
        }
    }
}

struct Observation {
    name: String,
    platform: String,
    fingerprint: String,
    seen: Instant,
    hosts: Vec<String>,
    port: u16,
    /// The addresses the report named, kept even when they are not a route.
    announced_hosts: Vec<String>,
}

#[derive(Default)]
struct NearbyRecord {
    lan: Option<Observation>,
    bluetooth: Option<Observation>,
}

impl NearbyRecord {
    fn last_seen(&self) -> Option<Instant> {
        [self.lan.as_ref(), self.bluetooth.as_ref()].into_iter().flatten().map(|obs| obs.seen).max()
    }
}

/// A sighting is used for 30 seconds at most (`remembered_lan`); after this it is only memory.
const NEARBY_KEEP: Duration = Duration::from_secs(120);
/// The most sightings kept. Every rotating id of every device nearby, and every made-up id in a probe, used to
/// stay for good, and each listing checked each of them against every trusted device.
const NEARBY_MAX: usize = 512;

fn prune_nearby(nearby: &mut HashMap<Uuid, NearbyRecord>, now: Instant) {
    nearby.retain(|_, record| record.last_seen().is_some_and(|seen| now.saturating_duration_since(seen) < NEARBY_KEEP));
    if nearby.len() > NEARBY_MAX {
        let mut ages: Vec<(Instant, Uuid)> = nearby.iter().filter_map(|(id, record)| record.last_seen().map(|seen| (seen, *id))).collect();
        ages.sort();
        for (_, id) in ages.iter().take(nearby.len() - NEARBY_MAX) {
            nearby.remove(id);
        }
    }
}

#[derive(Debug, Clone)]
pub struct IdentityInfo {
    pub device_id: Uuid,
    pub device_name: String,
    pub platform: String,
    pub platform_version: String,
    pub protocol_version: u8,
    pub public_key_fingerprint: String,
    pub capabilities: Vec<String>,
}

struct Inner {
    radio: Mutex<Option<radio::Pairing>>,
    refresh_probes: Mutex<radio::RefreshProbes>,
    active_direct: Mutex<Option<direct::Active>>,
    direct: Mutex<Option<direct::Attempt>>,
    config: NodeConfig,
    direct_only: bool,
    identity: Arc<Identity>,
    trust: Arc<Mutex<TrustStore>>,
    trust_path: PathBuf,
    history: Mutex<History>,
    hook: Mutex<Option<Arc<dyn Fn(NexusEvent) + Send + Sync>>>,
    links: Arc<Mutex<HashMap<Uuid, mpsc::UnboundedSender<Command>>>>,
    resume_wait: Arc<Mutex<HashMap<Uuid, session::ResumeWait>>>,
    resume_stats: Arc<Mutex<HashMap<Uuid, session::ResumeStats>>>,
    ping_rtt: Arc<Mutex<HashMap<Uuid, i32>>>,
    peers: Arc<Mutex<HashMap<Uuid, PeerInfo>>>,
    pairing_wait: session::PairingWaits,
    pair_refused: Arc<Mutex<HashMap<Uuid, (String, Instant)>>>,
    file_wait: Arc<Mutex<HashMap<Uuid, oneshot::Sender<bool>>>>,
    port: AtomicU16,
    service_port: AtomicU16,
    listen_port: AtomicU16,
    auto_pair: AtomicBool,
    auto_files: AtomicBool,
    cancel: Arc<AtomicU64>,
    cancelled: Arc<Mutex<HashSet<Uuid>>>,
    cancel_wake: Arc<tokio::sync::Notify>,
    accept_wake: Arc<tokio::sync::Notify>,
    later: Arc<Mutex<HashMap<Uuid, VecDeque<Command>>>>,
    presence: Arc<Mutex<HashMap<Uuid, u32>>>,
    break_link: Arc<AtomicBool>,
    advertised: Arc<Mutex<Vec<Capability>>>,
    media: Arc<Mutex<Option<MediaSlot>>>,
    media_hook: Mutex<Option<Arc<dyn Fn(MediaNotice) + Send + Sync>>>,
    media_generation: Arc<AtomicU64>,
    stream: Arc<Mutex<Option<session::StreamSlot>>>,
    stream_generation: Arc<AtomicU64>,
    save_dir: Arc<Mutex<PathBuf>>,
    display_name: Arc<Mutex<String>>,
    transport: Mutex<Option<Arc<tokio::sync::Mutex<TlsTransport>>>>,
    discovery: Mutex<Option<LocalNetworkDiscovery>>,
    accept: Mutex<Option<tokio::task::JoinHandle<()>>>,
    nearby: Mutex<HashMap<Uuid, NearbyRecord>>,
    /// The adapters a test says this device has, in place of the machine's own.
    #[cfg(test)]
    adapters: Mutex<Option<Vec<std::net::Ipv4Addr>>>,
    status_connect: Mutex<HashSet<Uuid>>,
    revoking: Mutex<HashSet<Uuid>>,
    seen_finds: Mutex<Vec<([u8; 32], std::time::Instant)>>,
    /// Answers LAN probes every second, whether or not the app asks for the device list.
    probe_ticker: Mutex<Option<tokio::task::JoinHandle<()>>>,
    presence_key: Arc<std::sync::RwLock<[u8; nexus_protocol::PRESENCE_KEY_LEN]>>,
    /// This device's earlier presence keys, only to know its own old announcements still in a cache.
    old_presence_keys: Mutex<Vec<[u8; nexus_protocol::PRESENCE_KEY_LEN]>>,
    announce: Mutex<Announce>,
}

/// Events kept for `events` and `wait_for`: the newest `HISTORY_LIMIT`. `dropped` counts the older ones that left.
#[derive(Default)]
struct History {
    items: VecDeque<NexusEvent>,
    dropped: u64,
}

const HISTORY_LIMIT: usize = 1024;

impl History {
    fn push(&mut self, event: NexusEvent) {
        self.items.push_back(event);
        while self.items.len() > HISTORY_LIMIT {
            self.items.pop_front();
            self.dropped += 1;
        }
    }

    fn iter(&self) -> impl Iterator<Item = &NexusEvent> {
        self.items.iter()
    }
}

/// The rotating id this device announces over mDNS, the LAN probe, and Bluetooth instead of its device id.
struct Announce {
    id: [u8; nexus_protocol::PRESENCE_ID_LEN],
    next: [u8; nexus_protocol::PRESENCE_ID_LEN],
    born: Instant,
    addresses: String,
    checked: Instant,
}

impl Announce {
    fn new(key: &[u8; nexus_protocol::PRESENCE_KEY_LEN], addresses: String) -> Self {
        let now = Instant::now();
        Self {
            id: nexus_protocol::presence_id(key, nexus_protocol::random_bytes()),
            next: nexus_protocol::presence_id(key, nexus_protocol::random_bytes()),
            born: now,
            addresses,
            checked: now,
        }
    }
}

impl Inner {
    fn retry_revocation(self: &Arc<Self>, runtime: &tokio::runtime::Handle, id: Uuid, hosts: &[String], port: u16) {
        if port == 0 || hosts.is_empty() || !self.trust.lock().unwrap_or_else(PoisonError::into_inner).has_pending(id) {
            return;
        }
        let announcement = self.presence_id();
        if !self.trust.lock().unwrap_or_else(PoisonError::into_inner).needs_delivery(id, announcement) {
            return;
        }
        if !self.revoking.lock().unwrap_or_else(PoisonError::into_inner).insert(id) {
            return;
        }
        let inner = Arc::clone(self);
        let hosts = hosts.to_vec();
        runtime.spawn(async move {
            let tls = TlsTransport::new(material_of(&inner.identity));
            for host in hosts {
                let Ok(addr) = parse_socket(&host, port) else { continue };
                if let Ok(Ok((link, fp))) = tokio::time::timeout(nexus_transport::HANDSHAKE_TIMEOUT, tls.connect(addr)).await {
                    if session::revoke_session(link, fp, &inner.shared(), id).await.is_ok() {
                        break;
                    }
                }
            }
            tokio::time::sleep(Duration::from_secs(5)).await;
            inner.revoking.lock().unwrap_or_else(PoisonError::into_inner).remove(&id);
        });
    }

    /// This device's IPv4 addresses, read once per use: which home LAN and which mesh it is on.
    fn local_ipv4s(&self) -> Vec<std::net::Ipv4Addr> {
        #[cfg(test)]
        if let Some(fixed) = self.adapters.lock().unwrap_or_else(PoisonError::into_inner).clone() {
            return fixed;
        }
        nexus_discovery::local_ipv4s()
    }

    /// The id to announce now. A new one is drawn every 15 minutes and whenever the addresses change,
    /// so the same device cannot be followed from one network or one quarter hour to the next.
    fn presence_id(&self) -> Uuid {
        self.presence_ids().0
    }

    fn presence_ids(&self) -> (Uuid, Uuid) {
        let mut announce = self.announce.lock().unwrap_or_else(PoisonError::into_inner);
        let mut rotate = announce.born.elapsed() >= Duration::from_secs(nexus_protocol::PRESENCE_ROTATE_SECS);
        if !rotate && announce.checked.elapsed() >= Duration::from_secs(5) {
            announce.checked = Instant::now();
            let addresses = nexus_discovery::announced_addresses();
            if addresses != announce.addresses {
                rotate = true;
            }
        }
        if rotate {
            let key = *self.presence_key.read().unwrap_or_else(PoisonError::into_inner);
            let next = announce.next;
            *announce = Announce::new(&key, nexus_discovery::announced_addresses());
            announce.id = next;
        }
        (Uuid::from_bytes(announce.id), Uuid::from_bytes(announce.next))
    }

    /// The device behind an announced id: a trusted device's own id, this device's id for one of its own
    /// old announcements, or `id` itself for anyone else.
    fn resolve_presence(&self, id: Uuid) -> Uuid {
        let bytes = id.as_bytes();
        let own = *self.presence_key.read().unwrap_or_else(PoisonError::into_inner);
        if nexus_protocol::presence_matches(&own, bytes)
            || self.old_presence_keys.lock().unwrap_or_else(PoisonError::into_inner).iter().any(|key| nexus_protocol::presence_matches(key, bytes))
        {
            return self.identity.device_id;
        }
        self.trust.lock().unwrap_or_else(PoisonError::into_inner).resolve_presence(bytes).unwrap_or(id)
    }

    fn emit(self: &Arc<Self>, event: NexusEvent) {
        // A short transfer can start and finish between two UI activity polls.
        match &event {
            NexusEvent::TransferRequested { device_id, .. }
            | NexusEvent::TransferProgress { device_id, .. }
            | NexusEvent::ClipboardReceived { device_id, .. }
            | NexusEvent::ClipboardImageReceived { device_id, .. } => self.touch_direct(*device_id),
            _ => {}
        }
        if self.config.keep_history {
            self.history.lock().unwrap_or_else(PoisonError::into_inner).push(event.clone());
        }
        let hook = self.hook.lock().unwrap_or_else(PoisonError::into_inner).clone();
        if let Some(hook) = hook {
            hook(event);
        }
    }

    fn rotate_presence_key(&self) -> Result<(), NexusError> {
        let mut trust = self.trust.lock().unwrap_or_else(PoisonError::into_inner);
        let generation = trust.next_presence_generation();
        trust.save(&self.trust_path)?;
        drop(trust);
        let key = self.identity.presence_key(generation);
        let old = std::mem::replace(&mut *self.presence_key.write().unwrap_or_else(PoisonError::into_inner), key);
        self.old_presence_keys.lock().unwrap_or_else(PoisonError::into_inner).push(old);
        *self.announce.lock().unwrap_or_else(PoisonError::into_inner) = Announce::new(&key, nexus_discovery::announced_addresses());
        let links: Vec<_> = self.links.lock().unwrap_or_else(PoisonError::into_inner).values().cloned().collect();
        for tx in links {
            let _ = tx.send(Command::SendPresence { key });
        }
        Ok(())
    }

    /// A device that is no longer trusted keeps no open session: its next connection asks again.
    fn close_links(&self, device_id: Uuid) {
        if let Some(tx) = self.links.lock().unwrap_or_else(PoisonError::into_inner).remove(&device_id) {
            let _ = tx.send(Command::Close);
        }
    }

    /// The other device asked this one to forget it, and the record is gone. The rest is what removing it here does:
    /// no session stays open, this device moves to a new presence key, and the app hears of it.
    fn forgotten_by_peer(self: &Arc<Self>, device_id: Uuid, blocked: bool) {
        self.close_links(device_id);
        if !blocked {
            let _ = self.rotate_presence_key();
        }
        self.emit(NexusEvent::TrustChanged { device_id, state: "removed".into() });
    }

    fn shared(self: &Arc<Self>) -> Arc<Shared> {
        let inner = Arc::clone(self);
        Arc::new(Shared {
            identity: Arc::clone(&self.identity),
            trust: Arc::clone(&self.trust),
            trust_path: self.trust_path.clone(),
            save_dir: Arc::clone(&self.save_dir),
            drag_dir: self.config.data_dir.join("pointer-drop"),
            clip_dir: self.config.data_dir.join(CLIPBOARD_DIR),
            display_name: Arc::clone(&self.display_name),
            auto_accept_pairing: self.auto_pair.load(Ordering::Relaxed),
            auto_accept_files: self.auto_files.load(Ordering::Relaxed),
            emit: Arc::new(move |event| inner.emit(event)),
            revoked: {
                let inner = Arc::clone(self);
                Arc::new(move |device_id, blocked| inner.forgotten_by_peer(device_id, blocked))
            },
            presence_ids: {
                let inner = Arc::clone(self);
                Arc::new(move || inner.presence_ids())
            },
            publish_link: {
                let inner = Arc::clone(self);
                Arc::new(move |peer, tx| inner.publish_link(peer, tx))
            },
            pairing_wait: Arc::clone(&self.pairing_wait),
            presence_key: Arc::clone(&self.presence_key),
            pair_refused: Arc::clone(&self.pair_refused),
            file_wait: Arc::clone(&self.file_wait),
            peers: Arc::clone(&self.peers),
            cancel: Arc::clone(&self.cancel),
            cancelled: Arc::clone(&self.cancelled),
            cancel_wake: Arc::clone(&self.cancel_wake),
            later: Arc::clone(&self.later),
            presence: Arc::clone(&self.presence),
            break_link: Arc::clone(&self.break_link),
            advertised: Arc::clone(&self.advertised),
            links: Arc::clone(&self.links),
            resume_wait: Arc::clone(&self.resume_wait),
            resume_stats: Arc::clone(&self.resume_stats),
            ping_rtt: Arc::clone(&self.ping_rtt),
            clipboard_images: Arc::new(Mutex::new(HashMap::new())),
            clipboard_texts: Arc::new(Mutex::new(HashMap::new())),
            media: Arc::clone(&self.media),
            media_generation: Arc::clone(&self.media_generation),
            stream: Arc::clone(&self.stream),
            stream_generation: Arc::clone(&self.stream_generation),
            media_emit: {
                let inner = Arc::clone(self);
                Arc::new(move |notice| {
                    let hook = inner.media_hook.lock().unwrap_or_else(PoisonError::into_inner).clone();
                    if let Some(hook) = hook {
                        hook(notice);
                    }
                })
            },
        })
    }
}

pub struct NexusNode {
    runtime: tokio::runtime::Runtime,
    inner: Arc<Inner>,
}

impl NexusNode {
    pub fn open(config: NodeConfig) -> Result<Self, NexusError> {
        let direct_only = config.data_dir.join("direct-only").is_file();
        let identity = Arc::new(IdentityStore::load_or_create(&config.data_dir, &config.device_name)?);
        let trust_path = config.data_dir.join("trust.json");
        let trust = TrustStore::load(&trust_path)?;
        let presence_key = identity.presence_key(trust.presence_generation());
        session::clear_old_drags(&config.data_dir.join("pointer-drop"), Duration::from_secs(3600));
        session::clear_old_drags(&config.data_dir.join(CLIPBOARD_DIR), Duration::from_secs(3600));
        clear_partials_later(config.save_dir.clone());
        // Two workers carry every connection: the node waits on the network almost all the time,
        // and one worker per core left a dozen idle threads in the app.
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("nexus-core")
            .enable_all()
            .build()
            .map_err(|e| NexusError::Io(e.to_string()))?;
        Ok(Self {
            runtime,
            inner: Arc::new(Inner {
                radio: Mutex::new(None),
                refresh_probes: Mutex::default(),
                active_direct: Mutex::new(None),
                direct: Mutex::new(None),
                advertised: Arc::new(Mutex::new(identity.capabilities.clone())),
                media: Arc::new(Mutex::new(None)),
                media_hook: Mutex::new(None),
                media_generation: Arc::new(AtomicU64::new(0)),
                stream: Arc::new(Mutex::new(None)),
                stream_generation: Arc::new(AtomicU64::new(0)),
                save_dir: Arc::new(Mutex::new(config.save_dir.clone())),
                display_name: Arc::new(Mutex::new(identity.device_name.clone())),
                identity,
                trust: Arc::new(Mutex::new(trust)),
                trust_path,
                history: Mutex::new(History::default()),
                hook: Mutex::new(None),
                links: Arc::new(Mutex::new(HashMap::new())),
                resume_wait: Arc::new(Mutex::new(HashMap::new())),
                resume_stats: Arc::new(Mutex::new(HashMap::new())),
                ping_rtt: Arc::new(Mutex::new(HashMap::new())),
                peers: Arc::new(Mutex::new(HashMap::new())),
                pairing_wait: Arc::new(Mutex::new(HashMap::new())),
                pair_refused: Arc::new(Mutex::new(HashMap::new())),
                file_wait: Arc::new(Mutex::new(HashMap::new())),
                port: AtomicU16::new(0),
                service_port: AtomicU16::new(0),
                listen_port: AtomicU16::new(config.listen_port),
                auto_pair: AtomicBool::new(config.auto_accept_pairing),
                auto_files: AtomicBool::new(config.auto_accept_files),
                cancel: Arc::new(AtomicU64::new(0)),
                cancelled: Arc::new(Mutex::new(HashSet::new())),
                cancel_wake: Arc::new(tokio::sync::Notify::new()),
                accept_wake: Arc::new(tokio::sync::Notify::new()),
                later: Arc::new(Mutex::new(HashMap::new())),
                presence: Arc::new(Mutex::new(HashMap::new())),
                break_link: Arc::new(AtomicBool::new(false)),
                transport: Mutex::new(None),
                discovery: Mutex::new(None),
                accept: Mutex::new(None),
                nearby: Mutex::new(HashMap::new()),
                #[cfg(test)]
                adapters: Mutex::new(None),
                revoking: Mutex::new(HashSet::new()),
                status_connect: Mutex::new(HashSet::new()),
                seen_finds: Mutex::new(Vec::new()),
                probe_ticker: Mutex::new(None),
                announce: Mutex::new(Announce::new(&presence_key, nexus_discovery::announced_addresses())),
                presence_key: Arc::new(std::sync::RwLock::new(presence_key)),
                old_presence_keys: Mutex::new(Vec::new()),
                direct_only,
                config,
            }),
        })
    }

    pub fn start(&self) -> Result<u16, NexusError> {
        if self.inner.port.load(Ordering::Relaxed) != 0 {
            return Ok(self.inner.port.load(Ordering::Relaxed));
        }
        let host = if self.inner.config.loopback_only { "127.0.0.1" } else { "0.0.0.0" };
        let addr: SocketAddr = format!("{host}:{}", self.inner.listen_port.load(Ordering::Relaxed))
            .parse()
            .map_err(|e: std::net::AddrParseError| NexusError::InvalidArgument(e.to_string()))?;
        let material = material_of(&self.inner.identity);
        let inner = Arc::clone(&self.inner);
        let port = self.runtime.block_on(async move {
            let mut transport = TlsTransport::new(material);
            let port = transport.bind(addr).await.map_err(|e| NexusError::Io(e.to_string()))?;
            let transport = Arc::new(tokio::sync::Mutex::new(transport));
            let accept_transport = Arc::clone(&transport);
            let accept_inner = Arc::clone(&inner);
            let wake = Arc::clone(&inner.accept_wake);
            let again = SocketAddr::new(addr.ip(), port);
            let handshakes = Arc::new(tokio::sync::Semaphore::new(MAX_HANDSHAKES));
            let handle = tokio::spawn(async move {
                loop {
                    let accepted = {
                        let mut guard = accept_transport.lock().await;
                        tokio::select! {
                            biased;
                            _ = wake.notified() => {
                                let _ = guard.rebind(again).await;
                                continue;
                            }
                            result = guard.accept_tcp() => result,
                        }
                    };
                    match accepted {
                        Ok(stream) => {
                            if accept_inner.direct_only && !accept_inner.accepts_direct_socket(&stream) {
                                continue;
                            }
                            // The handshake runs on its own task with a time limit. One connection that never
                            // speaks used to hold this loop, and nobody else could connect until it closed.
                            // A failed handshake leaves the listening socket alone.
                            let Ok(permit) = Arc::clone(&handshakes).try_acquire_owned() else {
                                continue;
                            };
                            let inner = Arc::clone(&accept_inner);
                            tokio::spawn(async move {
                                let tls = TlsTransport::new(material_of(&inner.identity));
                                let opened = tokio::time::timeout(nexus_transport::HANDSHAKE_TIMEOUT, tls.accept_stream(stream)).await;
                                drop(permit);
                                if let Ok(Ok((link, fp))) = opened {
                                    session::server_session(link, fp, inner.shared()).await;
                                }
                            });
                        }
                        Err(_) => {
                            let mut guard = accept_transport.lock().await;
                            if guard.rebind(again).await.is_err() {
                                drop(guard);
                                tokio::time::sleep(Duration::from_millis(300)).await;
                            }
                        }
                    }
                }
            });
            *inner.accept.lock().unwrap_or_else(PoisonError::into_inner) = Some(handle);
            *inner.transport.lock().unwrap_or_else(PoisonError::into_inner) = Some(transport);
            Ok::<u16, NexusError>(port)
        })?;
        self.inner.port.store(port, Ordering::Relaxed);
        self.inner.service_port.store(port, Ordering::Relaxed);
        if !self.inner.config.loopback_only && !self.inner.direct_only {
            let mut discovery = LocalNetworkDiscovery::new();
            discovery.start().map_err(|e| NexusError::Io(e.to_string()))?;
            // No device id and no key fingerprint: a rotating id only trusted devices can read back.
            let id = self.inner.presence_id().to_string();
            let name = self.inner.display_name.lock().unwrap_or_else(PoisonError::into_inner).clone();
            let caps = capability_names(&self.inner.advertised.lock().unwrap_or_else(PoisonError::into_inner)).join(",");
            let platform = self.inner.identity.platform.as_str();
            let txt = [
                ("id", id.as_str()),
                ("name", name.as_str()),
                ("caps", caps.as_str()),
                ("platform", platform),
            ];
            discovery
                .advertise(&id, port, &txt)
                .map_err(|e| NexusError::Io(e.to_string()))?;
            *self.inner.discovery.lock().unwrap_or_else(PoisonError::into_inner) = Some(discovery);
            let inner = Arc::clone(&self.inner);
            let ticker = self.runtime.spawn(async move {
                let mut every = tokio::time::interval(Duration::from_secs(1));
                every.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                loop {
                    every.tick().await;
                    let id = inner.presence_id().to_string();
                    let pending = inner.trust.lock().unwrap_or_else(PoisonError::into_inner).has_pending_revocations();
                    let candidates: Vec<_> = inner.nearby.lock().unwrap_or_else(PoisonError::into_inner)
                        .values()
                        .filter_map(|record| record.bluetooth.as_ref())
                        .filter(|obs| obs.seen.elapsed() < BLUETOOTH_FRESH)
                        .flat_map(|obs| obs.hosts.iter().filter_map(|host| host.parse().ok()))
                        .take(64)
                        .collect();
                    let peers = {
                        let mut discovery = inner.discovery.lock().unwrap_or_else(PoisonError::into_inner);
                        let Some(discovery) = discovery.as_mut() else { continue };
                        discovery.set_mesh_candidates(candidates.into_iter());
                        let _ = discovery.reannounce(&id);
                        if pending {
                            discovery.poll().unwrap_or_default()
                        } else {
                            discovery.tick();
                            Vec::new()
                        }
                    };
                    for peer in peers {
                        let device = inner.resolve_presence(peer.device_id);
                        let hosts = if peer.endpoints.is_empty() { vec![peer.host] } else { peer.endpoints };
                        inner.retry_revocation(&tokio::runtime::Handle::current(), device, &hosts, peer.port);
                    }
                }
            });
            if let Some(old) = self.inner.probe_ticker.lock().unwrap_or_else(PoisonError::into_inner).replace(ticker) {
                old.abort();
            }
        }
        Ok(port)
    }

    pub fn stop(&self) {
        self.inner.radio.lock().unwrap_or_else(PoisonError::into_inner).take();
        self.inner.direct.lock().unwrap_or_else(PoisonError::into_inner).take();
        if let Some(handle) = self.inner.accept.lock().unwrap_or_else(PoisonError::into_inner).take() {
            handle.abort();
        }
        if let Some(ticker) = self.inner.probe_ticker.lock().unwrap_or_else(PoisonError::into_inner).take() {
            ticker.abort();
        }
        let links: Vec<_> = self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).drain().map(|(_, tx)| tx).collect();
        for tx in links {
            let _ = tx.send(Command::Close);
        }
        self.inner.port.store(0, Ordering::Relaxed);
        *self.inner.transport.lock().unwrap_or_else(PoisonError::into_inner) = None;
        if let Some(mut discovery) = self.inner.discovery.lock().unwrap_or_else(PoisonError::into_inner).take() {
            let _ = discovery.stop();
        }
    }

    pub fn set_listen_port(&self, port: u16) {
        self.inner.listen_port.store(port, Ordering::Relaxed);
    }

    pub fn listening_port(&self) -> u16 {
        self.inner.port.load(Ordering::Relaxed)
    }

    /// Advertise `port` while this process keeps accepting on `listening_port`.
    pub fn set_service_port(&self, port: u16) -> Result<(), NexusError> {
        if port == 0 {
            return Err(NexusError::InvalidArgument("bad service port".into()));
        }
        self.inner.service_port.store(port, Ordering::Relaxed);
        let mut discovery = self.inner.discovery.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(discovery) = discovery.as_mut() else {
            return Ok(());
        };
        discovery.set_service_port(port).map_err(|e| NexusError::Io(e.to_string()))
    }

    /// iOS closes UDP sockets on suspend and leaves the objects in place. The next
    /// poll would keep using them, so a peer learned before the swipe expires and
    /// nothing new arrives.
    pub fn refresh_discovery(&self) -> Result<(), NexusError> {
        let mut discovery = self.inner.discovery.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(discovery) = discovery.as_mut() {
            discovery.restart_sockets();
        }
        self.inner.accept_wake.notify_one();
        Ok(())
    }

    pub fn connect(&self, host: &str, port: u16) -> Result<Uuid, NexusError> {
        self.connect_expecting(host, port, None)
    }

    /// Connects to `host:port`. With `expect`, a known device must be the one that answers (see `session::OTHER_DEVICE`).
    fn connect_expecting(&self, host: &str, port: u16, expect: Option<Uuid>) -> Result<Uuid, NexusError> {
        let inner = Arc::clone(&self.inner);
        let host = host.to_string();
        self.runtime.block_on(async move {
            let (id, _) = open_command_link(&inner, &host, port, expect).await?;
            Ok(id)
        })
    }

    pub fn connect_device(&self, id: Uuid) -> Result<Uuid, NexusError> {
        if self.direct_active(id) { return Ok(id); }
        let peer = self.discover()?.into_iter().find(|peer| peer.device_id == id);
        let (endpoints, port) = if let Some(peer) = peer {
            let mut endpoints = peer.endpoints.clone();
            if endpoints.is_empty() && !peer.host.is_empty() {
                endpoints.push(peer.host.clone());
            }
            (endpoints, peer.port)
        } else if let Some((endpoints, port)) = self.remembered_lan(id) {
            (endpoints, port)
        } else {
            return Err(NexusError::InvalidArgument("That device is not on this network.".into()));
        };
        let mut failure = None;
        if port != 0 {
            for host in endpoints.iter().filter(|host| !host.is_empty()) {
                // Any address in the list can be answered by another device: only `id` itself counts.
                match self.connect_expecting(host, port, Some(id)) {
                    Ok(connected) => return Ok(connected),
                    Err(err @ (NexusError::Cancelled | NexusError::Rejected)) => return Err(err),
                    Err(err) => failure = Some(err),
                }
            }
        }
        Err(failure.unwrap_or_else(|| NexusError::InvalidArgument("That device is not on this network.".into())))
    }

    pub fn note_nearby(&self, id: Uuid, name: &str, platform: &str, fingerprint: &str) {
        self.note_observed(id, name, platform, fingerprint, "", 0, SightSource::Bluetooth);
    }

    /// `source` says which radio produced this report. A Bluetooth report does not
    /// write a LAN address. A mesh address in it is only a target for presence probes.
    pub fn note_observed(&self, id: Uuid, name: &str, platform: &str, fingerprint: &str, hosts: &str, port: u16, source: SightSource) {
        self.note_observed_at(id, name, platform, fingerprint, hosts, port, source, Instant::now());
    }

    fn note_observed_at(&self, id: Uuid, name: &str, platform: &str, fingerprint: &str, hosts: &str, port: u16, source: SightSource, seen: Instant) {
        // Apple peer-to-peer Wi-Fi publishes its proxy as a loopback LAN endpoint.
        if self.inner.direct_only && source == SightSource::Lan
            && !(hosts == "127.0.0.1" && matches!(platform, "macos" | "ios")
                && matches!(self.inner.identity.platform.as_str(), "macos" | "ios"))
        {
            return;
        }
        let id = self.inner.resolve_presence(id);
        if id == self.inner.identity.device_id {
            return;
        }
        let mine = self.inner.local_ipv4s();
        let reported: Vec<String> = hosts
            .split(',')
            .map(str::trim)
            .filter(|host| !host.is_empty())
            .filter(|host| source == SightSource::Lan
                || (!self.inner.direct_only && nexus_discovery::reachable_mesh_host_from(host, &mine)))
            .map(str::to_string)
            .collect();
        let mut nearby = self.inner.nearby.lock().unwrap_or_else(PoisonError::into_inner);
        let record = nearby.entry(id).or_default();
        // A short advertisement only inherits display data, never a fingerprint or route.
        let mut previous = record.bluetooth.iter().chain(record.lan.iter());
        let name = if name.is_empty() && source == SightSource::Bluetooth {
            previous.clone().find(|o| !o.name.is_empty()).map_or(name, |o| o.name.as_str())
        } else { name };
        let platform = if platform.is_empty() && source == SightSource::Bluetooth {
            previous.find(|o| !o.platform.is_empty()).map_or(platform, |o| o.platform.as_str())
        } else { platform };
        let observation = Observation {
            name: name.to_string(),
            platform: platform.to_string(),
            fingerprint: fingerprint.to_string(),
            seen,
            hosts: reported.clone(),
            port: if source == SightSource::Lan || !reported.is_empty() { port } else { 0 },
            announced_hosts: hosts.split(',').map(str::trim).filter(|host| !host.is_empty()).map(str::to_string).collect(),
        };
        match source {
            SightSource::Lan => record.lan = Some(observation),
            SightSource::Bluetooth => record.bluetooth = Some(observation),
        }
        prune_nearby(&mut nearby, Instant::now());
        drop(nearby);
        if source == SightSource::Lan {
            self.inner.retry_revocation(self.runtime.handle(), id, &reported, port);
        }
    }

    pub fn cancel_transfer(&self, id: Uuid) {
        self.inner.cancelled.lock().unwrap_or_else(PoisonError::into_inner).insert(id);
        self.inner.cancel_wake.notify_waiters();
    }

    pub fn send_file(&self, peer: Uuid, path: &Path) -> Result<String, NexusError> {
        self.send_paths(peer, vec![path.to_path_buf()], None)
    }

    /// Sends what was dragged across the screen edge with Shared pointer, all in one transfer.
    /// The receiver stores it apart from its save folder and reports DragFilesReady.
    pub fn send_drag(&self, peer: Uuid, drag_id: Uuid, paths: &[PathBuf]) -> Result<String, NexusError> {
        if paths.is_empty() {
            return Err(NexusError::InvalidArgument("nothing to send".into()));
        }
        self.send_paths(peer, paths.to_vec(), Some(drag_id))
    }

    fn send_paths(&self, peer: Uuid, paths: Vec<PathBuf>, drag: Option<Uuid>) -> Result<String, NexusError> {
        let Some((hosts, port)) = self.lan_endpoints(peer) else {
            return self.send_on_link(peer, paths, drag);
        };
        // The files go only to `peer`. An address that does not answer, or where another device answers,
        // is skipped before anything is sent, and the next address is tried.
        let mut failure = None;
        for host in &hosts {
            match self.send_direct(host, port, paths.clone(), drag, peer) {
                Ok(seal) => return Ok(seal),
                Err((true, err)) => failure = Some(err),
                Err((false, err)) => return Err(err),
            }
        }
        if self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).contains_key(&peer) {
            return self.send_on_link(peer, paths, drag);
        }
        Err(failure.unwrap_or_else(|| NexusError::InvalidArgument("That device is not on this network.".into())))
    }

    /// The addresses the device list publishes, best first. A remembered session host is not an address.
    fn lan_endpoints(&self, peer: Uuid) -> Option<(Vec<String>, u16)> {
        if let Some(item) = self.discover().ok().and_then(|list| list.into_iter().find(|item| item.device_id == peer)) {
            if item.lan && !item.host.is_empty() && item.port != 0 {
                let mut hosts = vec![item.host.clone()];
                hosts.extend(item.endpoints.into_iter().filter(|host| !host.is_empty() && *host != item.host));
                return Some((hosts, item.port));
            }
        }
        // While a direct link is open, only a fresh LAN discovery moves new
        // file transfers to the LAN; an old remembered address would delay or fail them.
        if self.direct_active(peer) {
            return None;
        }
        // The list only keeps a device for a few seconds. A file dropped on a
        // row that was just online still has an address to try.
        let (endpoints, port) = self.remembered_lan(peer)?;
        let hosts: Vec<String> = endpoints.into_iter().filter(|host| !host.is_empty()).collect();
        (port != 0 && !hosts.is_empty()).then_some((hosts, port))
    }

    /// Last LAN address from the past half minute. The on-screen list is stricter.
    fn remembered_lan(&self, id: Uuid) -> Option<(Vec<String>, u16)> {
        let nearby = self.inner.nearby.lock().unwrap_or_else(PoisonError::into_inner);
        let obs = nearby.get(&id)?.lan.as_ref()?;
        if obs.seen.elapsed() > Duration::from_secs(30) || obs.port == 0 || obs.hosts.is_empty() {
            return None;
        }
        let ranked = ranked_endpoints(&obs.hosts, &self.inner.local_ipv4s());
        let endpoints = if ranked.is_empty() { obs.hosts.clone() } else { ranked };
        Some((endpoints, obs.port))
    }

    /// Sends to `peer` at one address. `Err((true, _))` means nothing was sent and the next address may be tried.
    fn send_direct(&self, host: &str, port: u16, paths: Vec<PathBuf>, drag: Option<Uuid>, peer: Uuid) -> Result<String, (bool, NexusError)> {
        let addr = parse_socket(host, port).map_err(|err| (true, err))?;
        let material = material_of(&self.inner.identity);
        let inner = Arc::clone(&self.inner);
        let host = host.to_string();
        self.runtime.block_on(async move {
            let transport = TlsTransport::new(material);
            let (link, fp) = transport.connect(addr).await.map_err(|e| (true, NexusError::Io(e.to_string())))?;
            session::transfer_session(link, fp, inner.shared(), host, port, addr, paths, drag, Some(peer))
                .await
                .map_err(|err| (session::is_other_device(&err), err))
        })
    }

    fn send_on_link(&self, peer: Uuid, paths: Vec<PathBuf>, drag: Option<Uuid>) -> Result<String, NexusError> {
        let tx = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .cloned()
            .ok_or_else(|| NexusError::InvalidArgument("peer is not connected".into()))?;
        let (ack_tx, ack_rx) = oneshot::channel();
        tx.send(Command::SendFile {
            paths,
            drag,
            ack: ack_tx,
        })
        .map_err(|_| NexusError::Io("session closed".into()))?;
        self.runtime
            .block_on(ack_rx)
            .map_err(|_| NexusError::Io("session closed".into()))?
    }

    pub fn send_clipboard(&self, peer: Uuid, text: &str) -> Result<(), NexusError> {
        if text.is_empty() || text.len() > session::MAX_CLIPBOARD_TEXT {
            return Err(NexusError::InvalidArgument("clipboard text is empty or too long".into()));
        }
        self.inner.touch_direct(peer);
        let tx = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .cloned()
            .ok_or_else(|| NexusError::InvalidArgument("peer is not connected".into()))?;
        let (ack_tx, ack_rx) = oneshot::channel();
        tx.send(Command::SendClipboard {
            text: text.to_string(),
            ack: ack_tx,
        })
        .map_err(|_| NexusError::Io("session closed".into()))?;
        self.runtime
            .block_on(ack_rx)
            .map_err(|_| NexusError::Io("session closed".into()))?
    }

    pub fn send_clipboard_image(&self, peer: Uuid, bytes: &[u8]) -> Result<(), NexusError> {
        if bytes.is_empty() || bytes.len() > session::MAX_CLIPBOARD_IMAGE {
            return Err(NexusError::InvalidArgument("clipboard photo is empty or too large".into()));
        }
        self.inner.touch_direct(peer);
        let tx = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .cloned()
            .ok_or_else(|| NexusError::InvalidArgument("peer is not connected".into()))?;
        let (ack_tx, ack_rx) = oneshot::channel();
        tx.send(Command::SendClipboardImage {
            bytes: bytes.to_vec(),
            ack: ack_tx,
        })
        .map_err(|_| NexusError::Io("session closed".into()))?;
        self.runtime
            .block_on(ack_rx)
            .map_err(|_| NexusError::Io("session closed".into()))?
    }

    pub fn ping(&self, peer: Uuid) -> Result<(), NexusError> {
        let tx = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .cloned()
            .ok_or_else(|| NexusError::InvalidArgument("peer is not connected".into()))?;
        let (ack_tx, ack_rx) = oneshot::channel();
        let started = std::time::Instant::now();
        tx.send(Command::Ping { ack: ack_tx }).map_err(|_| NexusError::Io("session closed".into()))?;
        self.runtime
            .block_on(ack_rx)
            .map_err(|_| NexusError::Io("session closed".into()))??;
        let rtt_ms = started.elapsed().as_millis().min(i32::MAX as u128) as i32;
        self.inner
            .ping_rtt
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(peer, rtt_ms);
        Ok(())
    }

    pub fn request_device_status(&self, peer: Uuid) -> Result<(), NexusError> {
        let record = self.inner.peers.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).cloned();
        if let Some(record) = &record {
            if !record.capabilities.is_empty() && !record.capabilities.iter().any(|name| name == "device-context") {
                return Err(NexusError::InvalidArgument("device details are not shared".into()));
            }
        }
        let located = record.or_else(|| {
            self.discover().ok().and_then(|list| list.into_iter().find(|item| item.device_id == peer))
        });
        let Some(info) = located else {
            return Err(NexusError::InvalidArgument("peer is not connected".into()));
        };
        if (info.host.is_empty() || info.port == 0) && self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).is_none() {
            return Err(NexusError::InvalidArgument("peer is not connected".into()));
        }
        let inner = Arc::clone(&self.inner);
        let host = info.host.clone();
        let port = info.port;
        self.runtime.spawn(async move {
            let existing = inner.links.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).cloned();
            let tx = if let Some(tx) = existing {
                tx
            } else {
                {
                    let mut opening = inner.status_connect.lock().unwrap_or_else(PoisonError::into_inner);
                    if !opening.insert(peer) {
                        return;
                    }
                }
                let opened = open_command_link(&inner, &host, port, Some(peer)).await;
                inner.status_connect.lock().unwrap_or_else(PoisonError::into_inner).remove(&peer);
                match opened {
                    Ok((_, tx)) => tx,
                    Err(_) => return,
                }
            };
            let shares = inner
                .peers
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .get(&peer)
                .is_some_and(|item| item.capabilities.is_empty() || item.capabilities.iter().any(|name| name == "device-context"));
            if !shares {
                return;
            }
            let (ack_tx, ack_rx) = oneshot::channel();
            if tx.send(Command::RequestDeviceStatus { ack: ack_tx }).is_err() {
                return;
            }
            let _ = ack_rx.await;
        });
        Ok(())
    }

    /// Sends one feature message (see `nexus_protocol::check_feature`) to a trusted peer. It reuses the
    /// session or opens one, and returns at once. The peer must have announced the feature.
    pub fn send_feature(&self, peer: Uuid, json: &str) -> Result<(), NexusError> {
        let envelope = nexus_protocol::check_feature(json.as_bytes())
            .map_err(|_| NexusError::InvalidArgument("feature message does not fit its schema".into()))?;
        let extension = envelope.extension();
        let feature = envelope.feature;
        // A lost write acknowledgement does not mean the phone did not send the SMS.
        let retry = !matches!((feature.as_str(), envelope.kind.as_str()), ("messages", "send") | ("calls", "command"));
        if let Some(name) = extension {
            if !self.inner.advertised.lock().unwrap_or_else(PoisonError::into_inner).iter().any(|cap| cap.wire_name() == name) {
                return Err(NexusError::Unsupported);
            }
        }
        if !self.inner.advertised.lock().unwrap_or_else(PoisonError::into_inner).iter().any(|cap| cap.wire_name() == feature) {
            return Err(NexusError::InvalidArgument("this device does not announce the feature".into()));
        }
        let record = self.inner.peers.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).cloned();
        if let Some(record) = &record {
            if !record.capabilities.is_empty() && (!record.capabilities.contains(&feature)
                || extension.is_some_and(|name| !record.capabilities.iter().any(|cap| cap == name))) {
                return Err(NexusError::Unsupported);
            }
        }
        // A state request may open a session. Input belongs to that session only:
        // replaying an uncertain click or key after reconnect would apply it twice.
        if feature == "remote-input" && envelope.kind != "state-request" {
            return self.queue_feature(peer, json).map(drop);
        }
        let located = record.or_else(|| self.discover().ok().and_then(|list| list.into_iter().find(|item| item.device_id == peer)));
        let Some(info) = located else {
            return Err(NexusError::InvalidArgument("peer is not connected".into()));
        };
        if (info.host.is_empty() || info.port == 0) && self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).is_none() {
            return Err(NexusError::InvalidArgument("peer is not connected".into()));
        }
        let mut hosts = vec![info.host.clone()];
        hosts.extend(info.endpoints.iter().filter(|host| **host != info.host).cloned());
        let inner = Arc::clone(&self.inner);
        let json = json.as_bytes().to_vec();
        // An open session takes the message here, before this call returns, so messages keep the order they
        // were sent in: a click from a phone used as a mouse does not overtake the move before it.
        let live = self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).cloned().filter(|tx| !tx.is_closed());
        let mut first = None;
        if let Some(tx) = live {
            let (ack_tx, ack_rx) = oneshot::channel();
            if tx.send(Command::SendFeature { json: json.clone(), ack: ack_tx }).is_ok() {
                first = Some(ack_rx);
            }
        }
        self.runtime.spawn(async move {
            for attempt in 0..2 {
                let ack_rx = match (attempt, first.take()) {
                    (0, Some(ack_rx)) => ack_rx,
                    _ => {
                        let Some(tx) = feature_link(&inner, peer, &hosts, info.port).await else {
                            return;
                        };
                        let (ack_tx, ack_rx) = oneshot::channel();
                        if tx.send(Command::SendFeature { json: json.clone(), ack: ack_tx }).is_err() {
                            let mut links = inner.links.lock().unwrap_or_else(PoisonError::into_inner);
                            if links.get(&peer).is_some_and(|current| current.same_channel(&tx)) {
                                links.remove(&peer);
                            }
                            continue;
                        }
                        ack_rx
                    }
                };
                match ack_rx.await {
                    Ok(Ok(())) => return,
                    Ok(Err(NexusError::Io(_))) | Err(_) if retry && attempt == 0 => continue,
                    _ => return,
                }
            }
        });
        Ok(())
    }

    fn queue_feature(&self, peer: Uuid, json: &str) -> Result<oneshot::Receiver<Result<(), NexusError>>, NexusError> {
        let tx = self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).cloned();
        let disconnected = || NexusError::InvalidArgument("peer is not connected".into());
        let tx = tx.ok_or_else(disconnected)?;
        let (ack, result) = oneshot::channel();
        tx.send(Command::SendFeature { json: json.as_bytes().to_vec(), ack }).map_err(|_| disconnected())?;
        Ok(result)
    }

    /// Called off the UI thread. The next movement can be coalesced until this write completes.
    pub fn write_input(&self, peer: Uuid, json: &str) -> Result<(), NexusError> {
        let envelope = nexus_protocol::check_feature(json.as_bytes()).map_err(|_| NexusError::InvalidArgument("invalid input".into()))?;
        if envelope.feature != "remote-input" || envelope.kind == "state-request" {
            return Err(NexusError::Unsupported);
        }
        let result = self.queue_feature(peer, json)?;
        result.blocking_recv().map_err(|_| NexusError::Io("connection closed".into()))?
    }

    /// Wait for the already-open session to write a handoff before its caller exits.
    pub fn write_handoff(&self, peer: Uuid, json: &str) -> Result<(), NexusError> {
        let envelope = nexus_protocol::check_feature(json.as_bytes())
            .map_err(|_| NexusError::InvalidArgument("invalid handoff".into()))?;
        if envelope.feature != "handoff" || envelope.kind != "open" {
            return Err(NexusError::Unsupported);
        }
        self.queue_feature(peer, json)?
            .blocking_recv()
            .map_err(|_| NexusError::Io("connection closed".into()))?
    }

    pub fn reply_device_status(&self, peer: Uuid, model: &str, system: &str, battery_percent: Option<u8>, battery_state: &str) -> Result<(), NexusError> {
        let status = session::accepted_status(nexus_protocol::DeviceStatusBody {
            model: model.to_string(),
            system: system.to_string(),
            battery_percent,
            battery_state: battery_state.to_string(),
        })
        .ok_or_else(|| NexusError::InvalidArgument("device details are not valid".into()))?;
        let (ack_tx, ack_rx) = oneshot::channel();
        let tx = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .cloned()
            .ok_or_else(|| NexusError::InvalidArgument("peer is not connected".into()))?;
        tx.send(Command::ReplyDeviceStatus {
            model: status.model,
            system: status.system,
            battery_percent: status.battery_percent,
            battery_state: status.battery_state,
            ack: ack_tx,
        })
        .map_err(|_| NexusError::Io("session closed".into()))?;
        // The file session cannot answer until it next reads its command queue.
        // Waiting here used to freeze the phone for the rest of the transfer:
        // the progress bar stopped, and Cancel could not run, while the file
        // still arrived.
        self.runtime.spawn(async move {
            let _ = ack_rx.await;
        });
        Ok(())
    }

    pub fn set_auto_accept_pairing(&self, value: bool) {
        self.inner.auto_pair.store(value, Ordering::Relaxed);
    }

    /// Cancels the transfers running now. Transfers started afterwards run as usual.
    pub fn cancel(&self) {
        self.inner.radio.lock().unwrap_or_else(PoisonError::into_inner).take();
        self.inner.direct.lock().unwrap_or_else(PoisonError::into_inner).take();
        self.inner.cancel.fetch_add(1, Ordering::Relaxed);
        self.inner.cancel_wake.notify_waiters();
    }

    pub fn arm_link_break(&self) {
        self.inner.break_link.store(true, Ordering::Relaxed);
    }

    pub fn public_key_bytes(&self) -> [u8; 65] {
        self.inner.identity.public_key
    }

    pub fn seal_find(&self, play: bool) -> Result<Vec<u8>, NexusError> {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_err(|e| NexusError::Io(e.to_string()))?
            .as_secs();
        let expiry = u32::try_from(now.saturating_add(30)).unwrap_or(u32::MAX);
        nexus_protocol::seal_find(&self.inner.identity.signing, self.inner.identity.device_id, play, expiry)
            .map_err(|e| NexusError::Protocol(e.to_string()))
    }

    pub fn open_find(&self, bytes: &[u8]) -> Result<bool, NexusError> {
        self.open_find_from(bytes).map(|(play, _)| play)
    }

    /// Opens a Find packet and also gives the device that sealed it. The id is checked against the trusted
    /// key, so a device that answers a ring knows whom to send its stop back to.
    pub fn open_find_from(&self, bytes: &[u8]) -> Result<(bool, Uuid), NexusError> {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_err(|e| NexusError::Io(e.to_string()))?
            .as_secs();
        let now = u32::try_from(now).unwrap_or(u32::MAX);
        let packet = nexus_protocol::open_find(bytes, now).map_err(|e| NexusError::Protocol(e.to_string()))?;
        let fingerprint = hex::encode(packet.fingerprint);
        let decision = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(packet.sender, &fingerprint);
        if decision != TrustDecision::Trusted {
            return Err(NexusError::Protocol("find command is not from a trusted device".into()));
        }
        // The same command comes over the LAN and over Bluetooth. Only the first one counts, so the
        // sound does not start over. A packet lives about 30 s, so a minute of memory is enough.
        let digest: [u8; 32] = <sha2::Sha256 as sha2::Digest>::digest(bytes).into();
        let mut seen = self.inner.seen_finds.lock().unwrap_or_else(PoisonError::into_inner);
        seen.retain(|(_, at)| at.elapsed() < Duration::from_secs(60));
        if seen.iter().any(|(known, _)| *known == digest) {
            return Err(NexusError::Protocol("find command already handled".into()));
        }
        seen.push((digest, std::time::Instant::now()));
        Ok((packet.play, packet.sender))
    }

    /// Sends a sealed Find device packet over the LAN session, connecting first if there is none.
    pub fn send_find(&self, peer: Uuid, packet: &[u8]) -> Result<(), NexusError> {
        match self.send_find_on_link(peer, packet) {
            Err(NexusError::InvalidArgument(_)) => {
                let connected = self.connect_device(peer)?;
                self.send_find_on_link(connected, packet)
            }
            other => other,
        }
    }

    fn send_find_on_link(&self, peer: Uuid, packet: &[u8]) -> Result<(), NexusError> {
        let tx = self
            .inner
            .links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&peer)
            .cloned()
            .ok_or_else(|| NexusError::InvalidArgument("peer is not connected".into()))?;
        let (ack_tx, ack_rx) = oneshot::channel();
        tx.send(Command::SendFind { packet: packet.to_vec(), ack: ack_tx })
            .map_err(|_| NexusError::Io("session closed".into()))?;
        self.runtime
            .block_on(ack_rx)
            .map_err(|_| NexusError::Io("session closed".into()))?
    }

    pub fn agree(&self, peer: &[u8]) -> Result<[u8; 32], NexusError> {
        self.inner.identity.agree(peer)
    }

    /// The screen and pointer key with `device_id`, only while it is trusted here and `peer` is the key it paired
    /// with. A blocked or removed device gets nothing, whatever the app's own list says.
    pub fn agree_trusted(&self, device_id: Uuid, peer: &[u8]) -> Result<[u8; 32], NexusError> {
        let fingerprint = hex::encode(nexus_protocol::fingerprint(peer));
        let decision = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner).evaluate(device_id, &fingerprint);
        if decision != TrustDecision::Trusted {
            return Err(NexusError::InvalidArgument("That device is not trusted here.".into()));
        }
        self.inner.identity.agree(peer)
    }

    /// The screen and pointer key with a trusted device, from the public key stored when it last connected.
    /// Its announcement then carries no key, which would otherwise name the device on any network.
    pub fn agree_device(&self, device_id: Uuid) -> Result<[u8; 32], NexusError> {
        let key = self
            .inner
            .trust
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .trusted_key(device_id)
            .ok_or_else(|| NexusError::InvalidArgument("unknown device".into()))?;
        self.inner.identity.agree(&key)
    }

    /// A key for one screen or pointer session with a trusted device: HKDF of the pair key with `context`
    /// (the nonces of that session). A blocked or removed device gets nothing.
    pub fn udp_key(&self, device_id: Uuid, context: &[u8]) -> Result<[u8; 32], NexusError> {
        if context.is_empty() || context.len() > nexus_protocol::UDP_CONTEXT_MAX {
            return Err(NexusError::InvalidArgument("bad key context".into()));
        }
        let mut pair = self.agree_device(device_id)?;
        let key = nexus_protocol::udp_session_key(&pair, context);
        pair.zeroize();
        Ok(key)
    }

    /// The data folder owned by this node. Adapters such as Nexus Web keep their separate state below it.
    pub fn data_dir(&self) -> &Path {
        &self.inner.config.data_dir
    }

    pub fn identity(&self) -> IdentityInfo {
        let id = &self.inner.identity;
        IdentityInfo {
            device_id: id.device_id,
            device_name: self.inner.display_name.lock().unwrap_or_else(PoisonError::into_inner).clone(),
            platform: id.platform.as_str().into(),
            platform_version: id.platform_version.clone(),
            protocol_version: id.protocol_version,
            public_key_fingerprint: id.public_key_fingerprint(),
            capabilities: capability_names(&self.inner.advertised.lock().unwrap_or_else(PoisonError::into_inner)),
        }
    }

    pub fn set_capabilities(&self, capabilities: Vec<Capability>) {
        *self.inner.advertised.lock().unwrap_or_else(PoisonError::into_inner) = capabilities;
    }

    pub fn trusted(&self) -> Vec<TrustRecord> {
        self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner).list()
    }

    pub fn remove_trust(&self, device_id: Uuid) -> Result<(), NexusError> {
        let mut trust = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
        let request = trust.saved_change(&self.inner.trust_path, |store| store.remove_locally(device_id))?;
        drop(trust);
        if let Some(tx) = self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).remove(&device_id) {
            let _ = tx.send(request.map_or(Command::Close, Command::Revoke));
        }
        self.rotate_presence_key()?;
        if let Some((hosts, port)) = self.remembered_lan(device_id) {
            self.inner.retry_revocation(self.runtime.handle(), device_id, &hosts, port);
        }
        Ok(())
    }

    /// Moves to a new presence key, so a removed or blocked device no longer recognizes this device's
    /// announcements. The new id goes out at once, and the trusted devices with an open session get the key
    /// now; the others get it at their next connection.
    fn rotate_presence_key(&self) -> Result<(), NexusError> {
        self.inner.rotate_presence_key()
    }

    pub fn block(&self, device_id: Uuid) -> Result<(), NexusError> {
        let (mut fingerprint, mut name, mut platform) = self
            .inner
            .peers
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&device_id)
            .map(|peer| (peer.fingerprint.clone(), peer.name.clone(), peer.platform.clone()))
            .unwrap_or_default();
        // A device that waits for confirmation is only a sighting: its name and system come from there, so it
        // is listed by name under Blocked and known again under its next rotating id.
        if let Some(record) = self.inner.nearby.lock().unwrap_or_else(PoisonError::into_inner).get(&device_id) {
            for obs in [record.lan.as_ref(), record.bluetooth.as_ref()].into_iter().flatten() {
                if name.is_empty() {
                    name = obs.name.clone();
                }
                if platform.is_empty() {
                    platform = obs.platform.clone();
                }
                if fingerprint.is_empty() {
                    fingerprint = obs.fingerprint.clone();
                }
            }
        }
        let request = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner)
            .saved_change(&self.inner.trust_path, |store| store.block_locally(device_id, fingerprint, name, &platform))?;
        let link = self.inner.links.lock().unwrap_or_else(PoisonError::into_inner).remove(&device_id);
        let rotated = self.rotate_presence_key();
        if let Some(tx) = link {
            let _ = tx.send(request.map_or(Command::Close, Command::Revoke));
        }
        rotated?;
        if let Some((hosts, port)) = self.remembered_lan(device_id) {
            self.inner.retry_revocation(self.runtime.handle(), device_id, &hosts, port);
        }
        self.inner.emit(NexusEvent::TrustChanged {
            device_id,
            state: "blocked".into(),
        });
        Ok(())
    }

    pub fn decide_pairing(&self, device_id: Uuid, accept: bool) -> Result<(), NexusError> {
        let mut pending = self.inner.pairing_wait.lock().unwrap_or_else(PoisonError::into_inner);
        let (fingerprint, waiters, revision) = pending.remove(&device_id)
            .ok_or_else(|| NexusError::InvalidArgument("no pairing is waiting".into()))?;
        if accept && waiters.iter().any(|waiter| !waiter.is_closed()) {
            self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner).approve_pairing(device_id, fingerprint, revision);
        } else if !accept {
            // The other device reconnects at once (a retry, the camera, status). Its next requests are refused
            // without asking again for a minute, so a refusal does not bring the same window back.
            self.inner.pair_refused.lock().unwrap_or_else(PoisonError::into_inner).insert(device_id, (fingerprint, Instant::now()));
        }
        drop(pending);
        let mut delivered = false;
        for tx in waiters {
            delivered |= tx.send(accept).is_ok();
        }
        if delivered {
            Ok(())
        } else {
            Err(NexusError::Io("pairing waiter is gone".into()))
        }
    }

    pub fn decide_transfer(&self, transfer_id: Uuid, accept: bool) -> Result<(), NexusError> {
        let tx = self
            .inner
            .file_wait
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&transfer_id)
            .ok_or_else(|| NexusError::InvalidArgument("no transfer is waiting".into()))?;
        tx.send(accept).map_err(|_| NexusError::Io("transfer waiter is gone".into()))
    }

    pub fn peers(&self) -> Vec<PeerInfo> {
        self.inner.peers.lock().unwrap_or_else(PoisonError::into_inner).values().cloned().collect()
    }

    pub fn events(&self) -> Vec<NexusEvent> {
        self.inner.history.lock().unwrap_or_else(PoisonError::into_inner).iter().cloned().collect()
    }

    pub fn set_event_hook(&self, hook: Option<Arc<dyn Fn(NexusEvent) + Send + Sync>>) {
        *self.inner.hook.lock().unwrap_or_else(PoisonError::into_inner) = hook;
    }

    pub fn set_media_hook(&self, hook: Option<Arc<dyn Fn(MediaNotice) + Send + Sync>>) {
        *self.inner.media_hook.lock().unwrap_or_else(PoisonError::into_inner) = hook;
    }

    /// A second TLS connection. It uses the same handshake and does not replace the file channel.
    pub fn open_media(
        &self,
        host: &str,
        port: u16,
        video: bool,
        audio: bool,
        max_width: u16,
        max_height: u16,
        max_fps: u16,
    ) -> Result<(), NexusError> {
        let addr = parse_socket(host, port)?;
        let material = material_of(&self.inner.identity);
        let inner = Arc::clone(&self.inner);
        let host = host.to_string();
        let source = self.direct_source(addr);
        if self.inner.direct_only && !addr.ip().is_loopback() && source.is_none() {
            return Err(NexusError::InvalidArgument("That device is not on this network.".into()));
        }
        let generation = self.inner.media_generation.fetch_add(1, Ordering::SeqCst) + 1;
        self.runtime.spawn(async move {
            let transport = TlsTransport::new(material);
            let shared = inner.shared();
            let open = nexus_protocol::MediaOpenBody {
                version: 1,
                video,
                audio,
                max_width,
                max_height,
                max_fps,
            };
            let connected = tokio::time::timeout(Duration::from_secs(5), async {
                match source {
                    Some((local, network)) => transport.connect_bound(local, addr, network).await,
                    None => transport.connect(addr).await,
                }
            }).await;
            match connected {
                Ok(Ok((link, fp))) => {
                    session::media_client_session(link, fp, shared, host, port, open, generation).await;
                }
                Ok(Err(err)) => {
                    if inner.media_generation.load(Ordering::SeqCst) != generation {
                        return;
                    }
                    inner.emit(NexusEvent::Error { message: err.to_string() });
                    let hook = inner.media_hook.lock().unwrap_or_else(PoisonError::into_inner).clone();
                    if let Some(hook) = hook {
                        hook(MediaNotice::Stopped { reason: "stop".into() });
                    }
                }
                Err(_) => {
                    if inner.media_generation.load(Ordering::SeqCst) != generation {
                        return;
                    }
                    let hook = inner.media_hook.lock().unwrap_or_else(PoisonError::into_inner).clone();
                    if let Some(hook) = hook {
                        hook(MediaNotice::Stopped { reason: "The phone did not answer.".into() });
                    }
                }
            }
        });
        Ok(())
    }

    pub fn media_ready(&self, width: u16, height: u16, fps: u16, sample_rate: u32, channels: u16) -> Result<(), NexusError> {
        self.media_send(MediaOut::Ready(nexus_protocol::MediaReadyBody {
            width,
            height,
            fps,
            sample_rate,
            channels,
        }))
    }

    pub fn send_media(&self, video: bool, timestamp_us: u64, flags: u16, data: Vec<u8>) -> Result<(), NexusError> {
        self.media_send(MediaOut::Sample { video, timestamp_us, flags, data, queued: std::time::Instant::now() })
    }

    /// True while a camera or microphone session with a phone is open in either direction.
    pub fn media_busy(&self) -> bool {
        self.inner.media.lock().unwrap_or_else(PoisonError::into_inner).is_some()
    }

    pub fn stop_media_with(&self, reason: &str) {
        self.inner.media_generation.fetch_add(1, Ordering::SeqCst);
        let text = if reason.is_empty() { "stop" } else { reason };
        let _ = self.media_send(MediaOut::Stop { reason: text.to_string() });
    }

    /// Plays this computer's sound on a phone: a third TLS connection that carries PCM, Int16, interleaved.
    /// Samples given to `send_stream` before the phone answered wait in the queue.
    pub fn open_stream(&self, host: &str, port: u16, sample_rate: u32, channels: u16) -> Result<(), NexusError> {
        let addr = parse_socket(host, port)?;
        let open = nexus_protocol::StreamOpenBody { version: 1, sample_rate, channels };
        if !matches!(sample_rate, 44_100 | 48_000) || !(1..=2).contains(&channels) {
            return Err(NexusError::InvalidArgument("sound format".into()));
        }
        if !self.inner.advertised.lock().unwrap_or_else(PoisonError::into_inner).contains(&Capability::MediaStreaming) {
            return Err(NexusError::InvalidArgument("this device does not announce media-streaming".into()));
        }
        let source = self.direct_source(addr);
        if self.inner.direct_only && !addr.ip().is_loopback() && source.is_none() {
            return Err(NexusError::InvalidArgument("That device is not on this network.".into()));
        }
        let generation = self.inner.stream_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let shared = self.inner.shared();
        let (tx, rx) = mpsc::unbounded_channel();
        let backlog = Arc::new(session::Backlog::default());
        session::install_stream(&shared, tx.clone(), Arc::clone(&backlog));
        let material = material_of(&self.inner.identity);
        let host = host.to_string();
        self.runtime.spawn(async move {
            let transport = TlsTransport::new(material);
            match tokio::time::timeout(Duration::from_secs(5), async {
                match source {
                    Some((local, network)) => transport.connect_bound(local, addr, network).await,
                    None => transport.connect(addr).await,
                }
            }).await {
                Ok(Ok((link, fp))) => session::stream_client_session(link, fp, shared, host, port, open, generation, tx, rx, backlog).await,
                failed => {
                    let mut slot = shared.stream.lock().unwrap_or_else(PoisonError::into_inner);
                    if slot.as_ref().is_some_and(|current| current.tx.same_channel(&tx)) {
                        *slot = None;
                        drop(slot);
                        let reason = match failed {
                            Ok(Err(err)) => err.to_string(),
                            _ => "The device did not answer.".into(),
                        };
                        (shared.media_emit)(MediaNotice::StreamStopped { reason });
                    }
                }
            }
        });
        Ok(())
    }

    pub fn send_stream(&self, timestamp_us: u64, data: Vec<u8>) -> Result<(), NexusError> {
        let slot = self.inner.stream.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(slot) = slot.as_ref() else {
            return Err(NexusError::InvalidArgument("There is no sound stream.".into()));
        };
        // Sound the stalled connection has no room for is dropped here instead of piling up in memory.
        if !slot.backlog.admit(data.len()) {
            return Ok(());
        }
        let len = data.len();
        slot.tx.send(session::StreamOut::Audio { timestamp_us, data }).map_err(|_| {
            slot.backlog.taken(len);
            NexusError::Io("sound stream closed".into())
        })
    }

    /// Ends the sound stream on either end.
    pub fn stop_stream(&self) {
        let slot = self.inner.stream.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(slot) = slot.as_ref() {
            let _ = slot.tx.send(session::StreamOut::Stop { reason: "stop".into() });
        }
    }

    fn media_send(&self, message: MediaOut) -> Result<(), NexusError> {
        let slot = self.inner.media.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(slot) = slot.as_ref() else {
            return Err(NexusError::InvalidArgument("There is no camera session.".into()));
        };
        // A frame the stalled connection has no room for is dropped here; the video then waits for a keyframe.
        let len = match &message {
            MediaOut::Sample { data, .. } => data.len(),
            _ => 0,
        };
        if len > 0 && !slot.backlog.admit(len) {
            return Ok(());
        }
        slot.tx.send(message).map_err(|_| {
            slot.backlog.taken(len);
            NexusError::Io("camera session closed".into())
        })
    }

    pub fn capabilities(&self) -> Vec<String> {
        capability_names(&self.inner.advertised.lock().unwrap_or_else(PoisonError::into_inner))
    }

    pub fn features(&self, device_id: Uuid) -> Result<Vec<String>, NexusError> {
        self.inner
            .peers
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .get(&device_id)
            .map(|peer| peer.common.clone())
            .ok_or_else(|| NexusError::InvalidArgument("unknown device".into()))
    }

    pub fn invoke_feature(&self, name: &str) -> Result<(), NexusError> {
        features::invoke_stub(name)
    }

    pub fn feature_status(&self, name: &str) -> Option<FeatureStatus> {
        features::feature_catalog().into_iter().find(|(n, _, _)| *n == name).map(|(_, status, _)| status)
    }

    pub fn rename(&self, name: &str) -> Result<(), NexusError> {
        let trimmed = name.trim();
        IdentityStore::update_device_name(&self.inner.config.data_dir, trimmed)?;
        *self.inner.display_name.lock().unwrap_or_else(PoisonError::into_inner) = trimmed.to_string();
        Ok(())
    }

    pub fn set_save_dir(&self, path: PathBuf) {
        let changed = *self.inner.save_dir.lock().unwrap_or_else(PoisonError::into_inner) != path;
        if changed {
            clear_partials_later(path.clone());
        }
        *self.inner.save_dir.lock().unwrap_or_else(PoisonError::into_inner) = path;
    }

    /// Where received files are saved now. The app changes it with `set_save_dir`.
    pub fn save_dir(&self) -> PathBuf {
        self.inner.save_dir.lock().unwrap_or_else(PoisonError::into_inner).clone()
    }

    /// The id this device announces right now, for the Bluetooth advertisement and the screen and pointer services.
    pub fn presence_id(&self) -> Uuid {
        self.inner.presence_id()
    }

    /// Turns an announced id into the trusted device that sent it. Anyone else's id comes back unchanged.
    pub fn resolve_presence(&self, id: Uuid) -> Uuid {
        self.inner.resolve_presence(id)
    }

    pub fn trust_label(&self, device_id: Uuid, fingerprint: &str) -> String {
        let trust = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
        let decision = if fingerprint.is_empty() {
            trust.stored(device_id)
        } else {
            trust.evaluate(device_id, fingerprint)
        };
        match decision {
            crate::trust::TrustDecision::Trusted => "trusted".into(),
            crate::trust::TrustDecision::Blocked => "blocked".into(),
            crate::trust::TrustDecision::Unknown => "unknown".into(),
        }
    }

    pub fn discover(&self) -> Result<Vec<PeerInfo>, NexusError> {
        let myself = self.inner.identity.device_id;
        let mut found = self.peers();
        if let Some(discovery) = self.inner.discovery.lock().unwrap_or_else(PoisonError::into_inner).as_mut() {
            let peers = discovery.poll().map_err(|e| NexusError::Io(e.to_string()))?;
            let polled = Instant::now();
            for mut peer in peers {
                let heard = discovery.last_heard(&peer.device_id).unwrap_or(polled);
                if polled.saturating_duration_since(heard) >= LAN_FRESH {
                    continue;
                }
                peer.device_id = self.inner.resolve_presence(peer.device_id);
                if peer.device_id == myself {
                    continue;
                }
                if peer.host.is_empty() || peer.port == 0 {
                    continue;
                }
                let hosts = if peer.endpoints.is_empty() { peer.host.clone() } else { peer.endpoints.join(",") };
                self.note_observed_at(peer.device_id, &peer.name, &peer.platform, &peer.fingerprint, &hosts, peer.port, SightSource::Lan, heard);
                if let Some(existing) = found.iter_mut().find(|item| item.device_id == peer.device_id) {
                    existing.lan = true;
                    existing.host = peer.host;
                    existing.port = peer.port;
                    existing.endpoints = peer.endpoints.clone();
                    if existing.platform.is_empty() && !peer.platform.is_empty() {
                        existing.platform = peer.platform.clone();
                    }
                    continue;
                }
                found.push(PeerInfo {
                    device_id: peer.device_id,
                    name: peer.name,
                    platform: peer.platform,
                    fingerprint: peer.fingerprint,
                    capabilities: peer.capabilities,
                    common: Vec::new(),
                    host: peer.host.clone(),
                    port: peer.port,
                    endpoints: peer.endpoints,
                    bluetooth: false,
                    lan: true,
                });
            }
        }
        let now = Instant::now();
        let sights: Vec<_> = self
            .inner
            .nearby
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .iter()
            .filter_map(|(id, record)| observed_peer(*id, record, now))
            .collect();
        // A sighting filed under a rotating id before the device was paired is that device now: list it once.
        let sights: Vec<_> = sights
            .into_iter()
            .map(|(id, name, platform, fingerprint, hosts, port, lan, bluetooth)| {
                (self.inner.resolve_presence(id), name, platform, fingerprint, hosts, port, lan, bluetooth)
            })
            .collect();
        let mine = self.inner.local_ipv4s();
        for (id, name, platform, fingerprint, hosts, port, lan, bluetooth) in sights {
            if id == myself {
                continue;
            }
            if let Some(existing) = found.iter_mut().find(|item| item.device_id == id) {
                if bluetooth {
                    existing.bluetooth = true;
                }
                if lan {
                    existing.lan = true;
                    if port != 0 && !hosts.is_empty() {
                        let ranked = ranked_endpoints(&hosts, &mine);
                        let endpoints = if ranked.is_empty() { hosts } else { ranked };
                        existing.host = endpoints[0].clone();
                        existing.port = port;
                        existing.endpoints = endpoints;
                    }
                }
                if existing.platform.is_empty() && !platform.is_empty() {
                    existing.platform = platform.clone();
                }
                if existing.name.is_empty() {
                    existing.name = name;
                }
                if existing.fingerprint.is_empty() && !fingerprint.is_empty() {
                    existing.fingerprint = fingerprint;
                }
                continue;
            }
            let ranked = ranked_endpoints(&hosts, &mine);
            let endpoints = if ranked.is_empty() { hosts } else { ranked };
            let host = endpoints.first().cloned().unwrap_or_default();
            found.push(PeerInfo {
                device_id: id,
                name,
                platform,
                fingerprint,
                capabilities: Vec::new(),
                common: Vec::new(),
                host,
                port,
                endpoints,
                bluetooth,
                lan,
            });
        }
        // A device that is not trusted cannot be read back from its rotating id, and a Bluetooth report can
        // carry another id, or an old one with the port of an earlier run. The same name and system are one
        // device unless the addresses tell them apart.
        let mut heard: HashMap<Uuid, HashSet<String>> = HashMap::new();
        for peer in found.iter().filter(|peer| peer.lan) {
            heard
                .entry(peer.device_id)
                .or_default()
                .extend(peer.endpoints.iter().chain(std::iter::once(&peer.host)).filter(|host| !host.is_empty()).cloned());
        }
        let reported: Vec<(Uuid, Vec<String>)> = self
            .inner
            .nearby
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .iter()
            .flat_map(|(id, record)| {
                [record.lan.as_ref(), record.bluetooth.as_ref()].into_iter().flatten().map(move |obs| (*id, obs.announced_hosts.clone()))
            })
            .collect();
        for (id, hosts) in reported {
            heard.entry(self.inner.resolve_presence(id)).or_default().extend(hosts);
        }
        {
            let trust = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
            found.retain(|peer| !trust.hidden(peer.device_id)
                && (trust.stored(peer.device_id) != TrustDecision::Unknown || !trust.hidden_announcement(peer.device_id)));
            merge_unknown_twins(&mut found, &heard, |id| trust.stored(id) == TrustDecision::Unknown);
        }
        for peer in &mut found {
            if !peer.lan {
                peer.host.clear();
                peer.port = 0;
                peer.endpoints.clear();
            }
        }
        self.apply_direct_route(&mut found);
        found.retain(|peer| peer.device_id != myself && (peer.lan || peer.bluetooth || self.direct_active(peer.device_id)));
        let mut trust = self.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
        // A device blocked before it was confirmed comes back under a new rotating id: it stays off the list.
        found.retain(|peer| trust.stored(peer.device_id) != TrustDecision::Unknown || trust.blocked_unconfirmed(&peer.name, &peer.platform).is_none());
        let mut changed = false;
        for peer in &found {
            if trust.remember_platform(peer.device_id, &peer.platform) {
                changed = true;
            }
        }
        if changed {
            let _ = trust.save(&self.inner.trust_path);
        }
        Ok(found)
    }

    pub fn wait_for(&self, timeout: Duration, mut pred: impl FnMut(&NexusEvent) -> bool) -> Result<NexusEvent, NexusError> {
        let start = Instant::now();
        let mut seen = 0u64;
        loop {
            let history = self.inner.history.lock().unwrap_or_else(PoisonError::into_inner);
            let skip = seen.saturating_sub(history.dropped) as usize;
            if let Some(event) = history.iter().skip(skip).find(|event| pred(event)) {
                return Ok(event.clone());
            }
            seen = history.dropped + history.items.len() as u64;
            drop(history);
            if start.elapsed() > timeout {
                return Err(NexusError::Timeout);
            }
            thread::sleep(Duration::from_millis(20));
        }
    }
}

impl Drop for NexusNode {
    fn drop(&mut self) {
        self.stop();
    }
}

fn ranked_endpoints(hosts: &[String], mine: &[std::net::Ipv4Addr]) -> Vec<String> {
    nexus_discovery::rank_addresses_from(hosts.iter().filter_map(|host| host.parse().ok()), mine)
}

/// The command channel to `peer`: the live session, or a new one. A second caller waits for the first connect.
async fn feature_link(inner: &Arc<Inner>, peer: Uuid, hosts: &[String], port: u16) -> Option<mpsc::UnboundedSender<Command>> {
    for _ in 0..100 {
        if let Some(tx) = inner.links.lock().unwrap_or_else(PoisonError::into_inner).get(&peer).cloned() {
            if !tx.is_closed() {
                return Some(tx);
            }
        }
        let first = inner.status_connect.lock().unwrap_or_else(PoisonError::into_inner).insert(peer);
        if first {
            // Each address is tried in turn; one where another device answers gets nothing.
            let mut opened = None;
            if port != 0 {
                for host in hosts.iter().filter(|host| !host.is_empty()) {
                    if let Ok((_, tx)) = open_command_link(inner, host, port, Some(peer)).await {
                        opened = Some(tx);
                        break;
                    }
                }
            }
            inner.status_connect.lock().unwrap_or_else(PoisonError::into_inner).remove(&peer);
            return opened;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    None
}

async fn open_command_link(
    inner: &Arc<Inner>,
    host: &str,
    port: u16,
    expect: Option<Uuid>,
) -> Result<(Uuid, mpsc::UnboundedSender<Command>), NexusError> {
    let addr = parse_socket(host, port)?;
    if inner.direct_only && !addr.ip().is_loopback() {
        return Err(NexusError::InvalidArgument("That device is not on this network.".into()));
    }
    let transport = TlsTransport::new(material_of(&inner.identity));
    let (link, fp) = transport.connect(addr).await.map_err(|e| NexusError::Io(e.to_string()))?;
    let (cmd_tx, cmd_rx) = mpsc::unbounded_channel();
    let (ready_tx, ready_rx) = oneshot::channel();
    let shared = inner.shared();
    tokio::spawn(session::client_session(link, fp, shared, cmd_rx, host.to_string(), port, expect, ready_tx));
    let id = ready_rx.await.map_err(|_| NexusError::Io("session ended".into()))??;
    Ok((id, inner.publish_link(id, cmd_tx)))
}

fn parse_socket(host: &str, port: u16) -> Result<SocketAddr, NexusError> {
    let host = host.trim().trim_matches(|c| c == '[' || c == ']');
    if host.is_empty() {
        return Err(NexusError::InvalidArgument("bad address".into()));
    }
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        return Ok(SocketAddr::new(ip, port));
    }
    (host, port)
        .to_socket_addrs()
        .map_err(|e| NexusError::Io(e.to_string()))?
        .find(|addr| addr.is_ipv4())
        .or_else(|| {
            (host, port).to_socket_addrs().ok().and_then(|mut addrs| addrs.next())
        })
        .ok_or_else(|| NexusError::InvalidArgument(format!("bad address {host}")))
}

/// Folds the entries of one device that is not trusted, seen under several rotating ids, into one.
/// Two unknown entries are one device when name and system match and they share an address, or one of
/// them names none: a short Bluetooth advertisement carries no address. An unknown entry is a known
/// device's own when name and system match and they share an address: right after pairing the other
/// side's presence key has not come yet, so its announcement is not recognized for a moment. The port is
/// not compared: a Bluetooth report can still carry the port of an earlier run. A known entry keeps its
/// id; between unknown ones the entry seen on the network does. The others add their sightings.
fn merge_unknown_twins(found: &mut Vec<PeerInfo>, heard: &HashMap<Uuid, HashSet<String>>, unknown: impl Fn(Uuid) -> bool) {
    let nothing = HashSet::new();
    let twins = |a: &PeerInfo, b: &PeerInfo| -> bool {
        let (first, second) = (unknown(a.device_id), unknown(b.device_id));
        if a.name.is_empty() || a.name != b.name || a.platform != b.platform || !(first || second) {
            return false;
        }
        let (one, two) = (heard.get(&a.device_id).unwrap_or(&nothing), heard.get(&b.device_id).unwrap_or(&nothing));
        let shared = !one.is_disjoint(two);
        if first && second {
            one.is_empty() || two.is_empty() || shared
        } else {
            shared
        }
    };
    let mut kept: Vec<PeerInfo> = Vec::with_capacity(found.len());
    for mut peer in found.drain(..) {
        let Some(keeper) = kept.iter_mut().find(|have| twins(have, &peer)) else {
            kept.push(peer);
            continue;
        };
        let (keeper_known, peer_known) = (!unknown(keeper.device_id), !unknown(peer.device_id));
        if (peer_known && !keeper_known) || (peer_known == keeper_known && peer.lan && !keeper.lan) {
            std::mem::swap(keeper, &mut peer);
        }
        keeper.bluetooth |= peer.bluetooth;
        if peer.lan && !keeper.lan {
            keeper.lan = true;
            keeper.host = peer.host;
            keeper.port = peer.port;
            keeper.endpoints = peer.endpoints;
        }
        if keeper.capabilities.is_empty() {
            keeper.capabilities = peer.capabilities;
        }
        if keeper.fingerprint.is_empty() {
            keeper.fingerprint = peer.fingerprint;
        }
    }
    *found = kept;
}

/// How long a LAN sighting counts: discovery reports a device on the network about every second.
const LAN_FRESH: Duration = Duration::from_secs(4);
/// How long a Bluetooth sighting counts. A Mac, a Windows PC, and a phone off screen are read over a link
/// every 20 seconds, not heard in every advertisement. With the LAN window they showed BLE 4 seconds in 20.
/// This spans two reads, so one missed read does not drop the device either.
const BLUETOOTH_FRESH: Duration = Duration::from_secs(45);

fn observed_peer(id: Uuid, record: &NearbyRecord, now: Instant) -> Option<(Uuid, String, String, String, Vec<String>, u16, bool, bool)> {
    let lan = record.lan.as_ref().filter(|obs| now.duration_since(obs.seen) < LAN_FRESH);
    let radio = record.bluetooth.as_ref().filter(|obs| now.duration_since(obs.seen) < BLUETOOTH_FRESH);
    if lan.is_none() && radio.is_none() {
        return None;
    }
    let text = |get: fn(&Observation) -> &String| -> String {
        lan.map(get)
            .filter(|value| !value.is_empty())
            .or_else(|| radio.map(get).filter(|value| !value.is_empty()))
            .cloned()
            .unwrap_or_default()
    };
    let hosts = lan.map(|obs| obs.hosts.clone()).unwrap_or_default();
    let port = lan.map_or(0, |obs| obs.port);
    Some((
        id,
        text(|obs| &obs.name),
        text(|obs| &obs.platform),
        text(|obs| &obs.fingerprint),
        hosts,
        port,
        lan.is_some(),
        radio.is_some(),
    ))
}

/// Unfinished files an hour old belong to no transfer: one that stalls for half a minute ends.
/// The folder is looked through on a thread of its own, so a large download folder does not slow the start.
fn clear_partials_later(dir: PathBuf) {
    let _ = thread::Builder::new()
        .name("nexus-partials".into())
        .spawn(move || session::clear_old_partials(&dir, Duration::from_secs(3600)));
}

/// The folder in the data folder where clipboard photos from other devices wait for the app.
const CLIPBOARD_DIR: &str = "clipboard-in";

/// TLS handshakes that may run at once on the listening port. A connection beyond them is closed at once.
const MAX_HANDSHAKES: usize = 32;

pub(crate) fn material_of(identity: &Identity) -> TlsMaterial {
    TlsMaterial {
        cert_der: identity.certificate_der.clone(),
        key_pkcs8: identity.key_pkcs8.clone(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn twin(id: Uuid, name: &str, lan: bool, bluetooth: bool) -> PeerInfo {
        PeerInfo {
            device_id: id,
            name: name.into(),
            platform: "linux".into(),
            fingerprint: String::new(),
            capabilities: Vec::new(),
            common: Vec::new(),
            host: if lan { "192.168.2.36".into() } else { String::new() },
            port: if lan { 38561 } else { 0 },
            endpoints: Vec::new(),
            bluetooth,
            lan,
        }
    }

    #[test]
    fn an_unknown_device_under_two_rotating_ids_is_listed_once() {
        let (radio, network, other) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
        let mut found = vec![twin(radio, "test", false, true), twin(network, "test", true, false), twin(other, "test", false, true)];
        // The Bluetooth report names both of the computer's addresses; another computer named test is elsewhere.
        let heard = HashMap::from([
            (radio, HashSet::from(["192.168.2.36".to_string(), "192.168.1.174".to_string()])),
            (network, HashSet::from(["192.168.1.174".to_string()])),
            (other, HashSet::from(["192.168.2.50".to_string()])),
        ]);
        merge_unknown_twins(&mut found, &heard, |_| true);
        assert_eq!(found.len(), 2);
        assert_eq!(found[0].device_id, network);
        assert!(found[0].lan && found[0].bluetooth);
        assert_eq!(found[0].host, "192.168.2.36");
        assert_eq!(found[1].device_id, other);
    }

    #[test]
    fn a_short_bluetooth_advertisement_without_port_joins_the_network_entry() {
        let (radio, network) = (Uuid::new_v4(), Uuid::new_v4());
        let mut found = vec![twin(network, "test", true, false), twin(radio, "test", false, true)];
        let heard = HashMap::from([(network, HashSet::from(["192.168.2.36".to_string()]))]);
        merge_unknown_twins(&mut found, &heard, |_| true);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].device_id, network);
        assert!(found[0].lan && found[0].bluetooth);
    }

    #[test]
    fn two_unknown_devices_with_one_name_on_other_addresses_stay_apart() {
        let (first, second) = (Uuid::new_v4(), Uuid::new_v4());
        let mut found = vec![twin(first, "test", true, false), twin(second, "test", true, false)];
        let heard = HashMap::from([
            (first, HashSet::from(["192.168.2.36".to_string()])),
            (second, HashSet::from(["192.168.2.50".to_string()])),
        ]);
        merge_unknown_twins(&mut found, &heard, |_| true);
        assert_eq!(found.len(), 2);
    }

    #[test]
    fn a_just_paired_device_announced_under_an_unknown_id_joins_its_trusted_entry() {
        let (unknown_id, trusted_id, stranger) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
        let mut found = vec![twin(unknown_id, "test", true, false), twin(trusted_id, "test", true, false), twin(stranger, "test", false, true)];
        let heard = HashMap::from([
            (unknown_id, HashSet::from(["192.168.2.36".to_string()])),
            (trusted_id, HashSet::from(["192.168.2.36".to_string()])),
        ]);
        merge_unknown_twins(&mut found, &heard, |id| id != trusted_id);
        // The trusted entry keeps its id. A same-named device without an address is not hidden behind it.
        assert_eq!(found.len(), 2);
        assert_eq!(found[0].device_id, trusted_id);
        assert_eq!(found[1].device_id, stranger);
    }

    #[test]
    fn trusted_devices_with_the_same_name_are_not_folded() {
        let (first, second) = (Uuid::new_v4(), Uuid::new_v4());
        let mut found = vec![twin(first, "test", true, false), twin(second, "test", false, true)];
        merge_unknown_twins(&mut found, &HashMap::new(), |id| id != second);
        assert_eq!(found.len(), 2);
    }
    use crate::events::NexusEvent;
    use std::sync::atomic::AtomicUsize;
    use std::sync::mpsc;
    use nexus_transport::HANDSHAKE_TIMEOUT;

    fn temp_node(name: &str, auto: bool) -> NexusNode {
        let dir = std::env::temp_dir().join(format!("nexus-node-{}-{}", name, Uuid::new_v4()));
        let mut config = NodeConfig::new(&dir, name);
        config.auto_accept_pairing = auto;
        config.auto_accept_files = auto;
        config.save_dir = dir.join("in");
        NexusNode::open(config).unwrap()
    }

    #[test]
    fn the_screen_key_goes_only_to_a_trusted_device_with_its_own_key() {
        let host = temp_node("udp-host", false);
        let viewer = temp_node("udp-viewer", false);
        let stranger = temp_node("udp-stranger", false);
        let id = viewer.identity();
        let key = viewer.public_key_bytes();
        assert!(host.agree_trusted(id.device_id, &key).is_err(), "an unknown device gets no key");
        {
            let mut trust = host.inner.trust.lock().expect("trust");
            trust.trust_key(id.device_id, id.public_key_fingerprint.clone(), id.device_name.clone(), "macos", Some(&key));
        }
        assert_eq!(host.agree_trusted(id.device_id, &key).unwrap(), viewer.agree(&host.public_key_bytes()).unwrap());
        assert!(host.agree_trusted(id.device_id, &stranger.public_key_bytes()).is_err(), "another key under that id gets nothing");
        {
            let mut trust = host.inner.trust.lock().expect("trust");
            trust.block(id.device_id, id.public_key_fingerprint.clone(), id.device_name.clone(), "macos");
        }
        assert!(host.agree_trusted(id.device_id, &key).is_err(), "a blocked device gets no key");
        assert!(host.agree_device(id.device_id).is_err(), "nor through its stored key");
        for node in [&host, &viewer, &stranger] {
            let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
        }
    }

    #[test]
    fn each_screen_session_gets_its_own_key_and_a_blocked_device_none() {
        let host = temp_node("rd-host", false);
        let viewer = temp_node("rd-viewer", false);
        let host_id = host.identity();
        let viewer_id = viewer.identity();
        let context = [1u8; 32];
        assert!(host.udp_key(viewer_id.device_id, &context).is_err(), "an unknown device gets no key");
        {
            let mut trust = host.inner.trust.lock().expect("trust");
            trust.trust_key(viewer_id.device_id, viewer_id.public_key_fingerprint.clone(), viewer_id.device_name.clone(), "macos", Some(&viewer.public_key_bytes()));
        }
        {
            let mut trust = viewer.inner.trust.lock().expect("trust");
            trust.trust_key(host_id.device_id, host_id.public_key_fingerprint.clone(), host_id.device_name.clone(), "macos", Some(&host.public_key_bytes()));
        }
        let mine = host.udp_key(viewer_id.device_id, &context).unwrap();
        assert_eq!(mine, viewer.udp_key(host_id.device_id, &context).unwrap(), "both ends derive the same key");
        assert_ne!(mine, host.udp_key(viewer_id.device_id, &[2u8; 32]).unwrap(), "another session, another key");
        assert_ne!(mine.to_vec(), host.agree_device(viewer_id.device_id).unwrap().to_vec(), "not the pair key itself");
        assert!(host.udp_key(viewer_id.device_id, &[]).is_err());
        assert!(host.udp_key(viewer_id.device_id, &[0u8; 257]).is_err());
        {
            let mut trust = host.inner.trust.lock().expect("trust");
            trust.block(viewer_id.device_id, viewer_id.public_key_fingerprint.clone(), viewer_id.device_name.clone(), "macos");
        }
        assert!(host.udp_key(viewer_id.device_id, &context).is_err(), "a blocked device gets no key");
        for node in [&host, &viewer] {
            let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
        }
    }

    #[test]
    fn find_sound_accepts_only_a_trusted_device() {
        let sender = temp_node("finder", false);
        let receiver = temp_node("found", false);
        let stranger = temp_node("stranger", false);
        let play = sender.seal_find(true).unwrap();
        assert!(receiver.open_find(&play).is_err());
        let id = sender.identity();
        {
            let mut trust = receiver.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
            trust.trust(id.device_id, id.public_key_fingerprint.clone(), id.device_name.clone(), "macos");
            trust.save(&receiver.inner.trust_path).unwrap();
        }
        assert!(receiver.open_find(&play).unwrap());
        let stop = sender.seal_find(false).unwrap();
        assert!(!receiver.open_find(&stop).unwrap());
        assert!(receiver.open_find(&stranger.seal_find(true).unwrap()).is_err());
        {
            let mut trust = receiver.inner.trust.lock().unwrap_or_else(PoisonError::into_inner);
            trust.block(id.device_id, id.public_key_fingerprint, id.device_name, "macos");
        }
        assert!(receiver.open_find(&play).is_err());
        let _ = std::fs::remove_dir_all(&sender.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&receiver.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&stranger.inner.config.data_dir);
    }

    #[test]
    fn the_same_find_command_counts_once() {
        let sender = temp_node("find-twice-s", false);
        let receiver = temp_node("find-twice-r", false);
        let id = sender.identity();
        receiver.inner.trust.lock().unwrap_or_else(PoisonError::into_inner).trust(id.device_id, id.public_key_fingerprint.clone(), id.device_name.clone(), "macos");
        let play = sender.seal_find(true).unwrap();
        assert!(receiver.open_find(&play).unwrap());
        assert!(receiver.open_find(&play).is_err());
        // Stop is a different packet and still counts, and it says who sent it.
        assert_eq!(receiver.open_find_from(&sender.seal_find(false).unwrap()).unwrap(), (false, id.device_id));
        let _ = std::fs::remove_dir_all(&sender.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&receiver.inner.config.data_dir);
    }

    #[test]
    fn a_find_command_goes_over_the_lan_session() {
        let server = temp_node("find-lan-s", true);
        server.set_capabilities(vec![Capability::FileTransfer, Capability::FindDevice]);
        let port = server.start().unwrap();
        let client = temp_node("find-lan-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let packet = client.seal_find(true).unwrap();
        client.send_find(id, &packet).unwrap();
        let mut got = None;
        for _ in 0..50 {
            got = server.inner.history.lock().unwrap_or_else(PoisonError::into_inner).iter().find_map(|event| match event {
                NexusEvent::FindReceived { packet, .. } => Some(packet.clone()),
                _ => None,
            });
            if got.is_some() {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(got.expect("find arrived"), packet);
        assert!(server.open_find(&packet).unwrap());
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_peer_without_find_device_gets_no_find_frame() {
        let server = temp_node("find-old-s", true);
        let port = server.start().unwrap();
        let client = temp_node("find-old-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let packet = client.seal_find(true).unwrap();
        assert!(matches!(client.send_find(id, &packet), Err(NexusError::Unsupported)));
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn ipv6_literal_keeps_the_port() {
        let addr = parse_socket("2001:db8::1", 9).unwrap();
        assert_eq!(addr.port(), 9);
        assert!(addr.is_ipv6());
    }

    #[test]
    fn a_radio_report_does_not_replace_a_lan_address() {
        let node = temp_node("sights", false);
        let id = Uuid::new_v4();
        node.note_observed(id, "Phone", "ios", "abc", "192.168.1.9", 47622, SightSource::Lan);
        node.note_observed(id, "Phone", "ios", "", "10.0.0.5", 1, SightSource::Bluetooth);
        let peer = node.discover().unwrap().into_iter().find(|peer| peer.device_id == id).unwrap();
        assert!(peer.lan);
        assert!(peer.bluetooth);
        assert_eq!(peer.host, "192.168.1.9");
        assert_eq!(peer.port, 47622);
        assert_eq!(peer.fingerprint, "abc");
        let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
    }

    #[test]
    fn a_short_bluetooth_presence_keeps_the_known_name() {
        let node = temp_node("short-presence", false);
        let id = Uuid::new_v4();
        let now = Instant::now();
        node.note_observed_at(
            id,
            "Redmi Note 9 Pro",
            "android",
            "abc",
            "192.168.1.9",
            47622,
            SightSource::Lan,
            now - LAN_FRESH - Duration::from_millis(10),
        );
        node.note_observed(id, "", "android", "", "", 47622, SightSource::Bluetooth);
        let peer = node.discover().unwrap().into_iter().find(|peer| peer.device_id == id).unwrap();
        assert!(peer.bluetooth);
        assert!(!peer.lan);
        assert_eq!(peer.name, "Redmi Note 9 Pro");
        assert_eq!(peer.platform, "android");
        assert!(peer.fingerprint.is_empty());
        let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
    }

    #[test]
    fn a_bluetooth_sighting_read_every_20_seconds_stays_between_reads() {
        let now = Instant::now();
        let seen = now - Duration::from_secs(20);
        let sight = |at: Instant| Observation { name: "Mac".into(), platform: "macos".into(), fingerprint: String::new(), seen: at, hosts: Vec::new(), port: 0, announced_hosts: Vec::new() };
        let radio = NearbyRecord { lan: None, bluetooth: Some(sight(seen)) };
        let (_, _, _, _, _, _, lan, bluetooth) = observed_peer(Uuid::new_v4(), &radio, now).expect("still nearby");
        assert!(bluetooth);
        assert!(!lan);
        let stale = NearbyRecord { lan: None, bluetooth: Some(sight(now - BLUETOOTH_FRESH)) };
        assert!(observed_peer(Uuid::new_v4(), &stale, now).is_none());
        let network = NearbyRecord { lan: Some(sight(seen)), bluetooth: None };
        assert!(observed_peer(Uuid::new_v4(), &network, now).is_none(), "a LAN sighting still ends after 4 seconds");
    }

    #[test]
    fn bluetooth_alone_has_no_lan_address() {
        let node = temp_node("ble-only", false);
        let id = Uuid::new_v4();
        node.note_observed(id, "Phone", "ios", "", "192.168.1.9", 47622, SightSource::Bluetooth);
        let peer = node.discover().unwrap().into_iter().find(|peer| peer.device_id == id).unwrap();
        assert!(peer.bluetooth);
        assert!(!peer.lan);
        assert!(peer.host.is_empty());
        assert_eq!(peer.port, 0);
        let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
    }

    #[test]
    fn a_lan_sighting_keeps_the_time_it_was_heard() {
        let node = temp_node("lan-heard", false);
        let id = Uuid::new_v4();
        let heard = Instant::now() - LAN_FRESH - Duration::from_millis(50);
        node.note_observed_at(id, "Mac", "macos", "", "192.168.1.9", 47622, SightSource::Lan, heard);
        assert!(node.discover().unwrap().iter().all(|peer| peer.device_id != id));
        let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
    }

    /// The adapters are given, not read from the machine: a PC with Radmin VPN or Hamachi, or with Tailscale
    /// off, used to fail this test.
    #[test]
    fn a_radio_mesh_address_needs_network_confirmation() {
        let lan: std::net::Ipv4Addr = "192.168.2.36".parse().unwrap();
        let cases: [(&str, Vec<std::net::Ipv4Addr>, bool); 3] = [
            ("no mesh here: Tailscale may be hidden", vec![lan], true),
            ("on Tailscale", vec![lan, "100.80.1.2".parse().unwrap()], true),
            ("on Radmin VPN only", vec![lan, "26.12.0.4".parse().unwrap()], false),
        ];
        for (case, adapters, probe) in cases {
            let node = temp_node("ble-mesh", false);
            *node.inner.adapters.lock().unwrap() = Some(adapters);
            let id = Uuid::new_v4();
            node.note_observed(id, "Mac", "macos", "", "192.168.1.140,100.70.0.11", 47622, SightSource::Bluetooth);
            let peer = node.discover().unwrap().into_iter().find(|peer| peer.device_id == id).unwrap();
            assert!(peer.bluetooth, "{case}");
            assert!(peer.endpoints.iter().all(|host| host != "192.168.1.140"), "{case}: a LAN address from Bluetooth is not used");
            assert!(!peer.lan && peer.endpoints.is_empty() && peer.host.is_empty() && peer.port == 0, "{case}");
            let candidates = node.inner.nearby.lock().unwrap()[&id].bluetooth.as_ref().unwrap().hosts.clone();
            assert_eq!(candidates.iter().any(|host| host == "100.70.0.11"), probe, "{case}");
            if probe {
                node.note_observed(id, "Mac", "macos", "", "100.70.0.11", 54321, SightSource::Lan);
                let confirmed = node.discover().unwrap().into_iter().find(|peer| peer.device_id == id).unwrap();
                assert!(confirmed.lan && confirmed.bluetooth && confirmed.host == "100.70.0.11" && confirmed.port == 54321);
                node.inner.nearby.lock().unwrap().get_mut(&id).unwrap().lan.as_mut().unwrap().seen = Instant::now() - LAN_FRESH;
                let expired = node.discover().unwrap().into_iter().find(|peer| peer.device_id == id).unwrap();
                assert!(expired.bluetooth && !expired.lan && expired.host.is_empty() && expired.port == 0);
            }
            let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
        }
    }

    /// "Cancel everything" stops what runs now and nothing later. It used to leave a flag set: the next send was
    /// cancelled at once and the session closed, until the app was restarted. Found by the Windows soak.
    #[test]
    fn a_send_after_cancel_everything_goes_through() {
        let server = temp_node("after-cancel-s", true);
        let port = server.start().unwrap();
        let client = temp_node("after-cancel-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("note.txt");
        std::fs::write(&file, b"one").unwrap();
        client.send_file(id, &file).unwrap();
        client.cancel();
        client.send_file(id, &file).unwrap();
        client.send_file(id, &file).unwrap();
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    /// Cancels the first transfer `node` reports progress for, as Cancel on its window would.
    fn cancel_first_transfer(node: &NexusNode) {
        let cancelled = Arc::clone(&node.inner.cancelled);
        let wake = Arc::clone(&node.inner.cancel_wake);
        let first = Arc::new(Mutex::new(None));
        node.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::TransferProgress { transfer_id, .. } = event {
                if first.lock().unwrap().get_or_insert(transfer_id) == &transfer_id {
                    cancelled.lock().unwrap().insert(transfer_id);
                    wake.notify_waiters();
                }
            }
        })));
    }

    /// A transfer cancelled halfway, by either side, leaves the session open for the next one. It used to close
    /// the session, and a device reached only by its address could not be sent to again. Found by the Windows soak.
    #[test]
    fn the_session_outlives_a_cancelled_transfer() {
        for receiver_cancels in [false, true] {
            let server = temp_node("mid-s", true);
            let port = server.start().unwrap();
            let client = temp_node("mid-c", true);
            let id = client.connect("127.0.0.1", port).unwrap();
            let big = client.inner.config.data_dir.join("big.bin");
            std::fs::write(&big, vec![7u8; 8 << 20]).unwrap();
            let small = client.inner.config.data_dir.join("note.txt");
            std::fs::write(&small, b"one").unwrap();
            cancel_first_transfer(if receiver_cancels { &server } else { &client });
            assert_eq!(client.send_file(id, &big).unwrap_err(), NexusError::Cancelled, "receiver cancels: {receiver_cancels}");
            client.send_file(id, &small).unwrap();
            client.send_file(id, &small).unwrap();
            let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
            let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
        }
    }

    /// A receiver that cancels after the sender already sent the last piece and its "complete" reads that
    /// "complete" once the transfer is over here. It used to close the session as an unexpected frame, and the
    /// next send failed with "session closed": now and then on the Windows CI, where the 8 MB of the test above
    /// sometimes all left before the cancel. A file of one piece makes that order certain.
    #[test]
    fn a_complete_after_the_receiver_cancelled_keeps_the_session() {
        let server = temp_node("late-complete-s", true);
        let port = server.start().unwrap();
        let client = temp_node("late-complete-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let small = client.inner.config.data_dir.join("note.txt");
        std::fs::write(&small, b"one").unwrap();
        cancel_first_transfer(&server);
        assert_eq!(client.send_file(id, &small).unwrap_err(), NexusError::Cancelled);
        server.set_event_hook(None);
        client.send_file(id, &small).unwrap();
        client.send_file(id, &small).unwrap();
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_received_transfer_reports_where_it_was_saved() {
        let server = temp_node("saved-s", true);
        let port = server.start().unwrap();
        let client = temp_node("saved-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("note.txt");
        std::fs::write(&file, b"one").unwrap();
        let folder = client.inner.config.data_dir.join("album");
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join("a.txt"), b"a").unwrap();
        client.send_file(id, &file).unwrap();
        client.send_file(id, &file).unwrap();
        client.send_file(id, &folder).unwrap();
        let save = &server.inner.config.save_dir;
        let wanted = vec![
            vec![save.join("note.txt").to_string_lossy().into_owned()],
            vec![save.join("note (2).txt").to_string_lossy().into_owned()],
            vec![save.join("album").to_string_lossy().into_owned()],
        ];
        let mut saved = Vec::new();
        for _ in 0..100 {
            saved = server.inner.history.lock().unwrap_or_else(PoisonError::into_inner).iter().filter_map(|event| match event {
                NexusEvent::TransferCompleted { paths, .. } => Some(paths.clone()),
                _ => None,
            }).collect::<Vec<_>>();
            if saved.len() == 3 {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(saved, wanted);
        let sent = client.inner.history.lock().unwrap_or_else(PoisonError::into_inner).iter().any(|event| matches!(event, NexusEvent::TransferCompleted { paths, .. } if !paths.is_empty()));
        assert!(!sent, "a sent transfer has no saved path");
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_session_is_not_a_lan_address() {
        let server = temp_node("sess-s", true);
        let port = server.start().unwrap();
        let client = temp_node("sess-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        assert!(client.discover().unwrap().iter().all(|peer| peer.device_id != id));
        let file = client.inner.config.data_dir.join("note.txt");
        std::fs::write(&file, b"via-link").unwrap();
        client.send_file(id, &file).unwrap();
        assert_eq!(std::fs::read(server.inner.config.save_dir.join("note.txt")).unwrap(), b"via-link");
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_pointer_drag_waits_apart_and_reports_its_items() {
        let server = temp_node("drag-s", true);
        let port = server.start().unwrap();
        let client = temp_node("drag-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("photo.jpg");
        std::fs::write(&file, b"picture").unwrap();
        let folder = client.inner.config.data_dir.join("album");
        std::fs::create_dir_all(folder.join("inner")).unwrap();
        std::fs::write(folder.join("inner").join("a.txt"), b"a").unwrap();
        let drag = Uuid::new_v4();
        client.send_drag(id, drag, &[file, folder]).unwrap();
        let stage = server.inner.config.data_dir.join("pointer-drop").join(drag.to_string());
        assert_eq!(std::fs::read(stage.join("photo.jpg")).unwrap(), b"picture");
        assert_eq!(std::fs::read(stage.join("album").join("inner").join("a.txt")).unwrap(), b"a");
        assert!(!server.inner.config.save_dir.join("photo.jpg").exists());
        let mut ready = None;
        for _ in 0..50 {
            ready = server.inner.history.lock().unwrap_or_else(PoisonError::into_inner).iter().find_map(|event| match event {
                NexusEvent::DragFilesReady { drag_id, paths, .. } if *drag_id == drag => Some(paths.clone()),
                _ => None,
            });
            if ready.is_some() {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        let paths = ready.expect("drag reported");
        assert_eq!(paths, vec![stage.join("photo.jpg").to_string_lossy().into_owned(), stage.join("album").to_string_lossy().into_owned()]);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_stranger_cannot_drag_files_in() {
        let server = temp_node("drag-strict", false);
        server.inner.auto_pair.store(true, Ordering::Relaxed);
        let port = server.start().unwrap();
        let client = temp_node("drag-stranger", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        // Pairing on connect trusted the client. Forget it again, keeping the session open.
        server.inner.trust.lock().unwrap_or_else(PoisonError::into_inner).remove(client.identity().device_id);
        let file = client.inner.config.data_dir.join("x.txt");
        std::fs::write(&file, b"x").unwrap();
        assert!(client.send_drag(id, Uuid::new_v4(), &[file]).is_err());
        assert!(!server.inner.config.data_dir.join("pointer-drop").exists());
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn sightings_of_strangers_do_not_pile_up() {
        let node = temp_node("sightings", true);
        for _ in 0..10_000 {
            node.note_observed(Uuid::new_v4(), "stranger", "windows", "", "192.168.1.9", 4000, SightSource::Lan);
        }
        assert!(node.inner.nearby.lock().unwrap_or_else(PoisonError::into_inner).len() <= NEARBY_MAX);
        let kept = Uuid::new_v4();
        node.note_observed(kept, "phone", "ios", "", "192.168.1.7", 4000, SightSource::Lan);
        let later = Instant::now() + NEARBY_KEEP + Duration::from_secs(1);
        let mut nearby = node.inner.nearby.lock().unwrap_or_else(PoisonError::into_inner);
        prune_nearby(&mut nearby, later);
        assert!(nearby.is_empty(), "sightings older than two minutes are gone");
        drop(nearby);
        let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
    }

    #[test]
    fn a_stalled_camera_connection_keeps_a_bounded_queue() {
        let node = temp_node("camera-queue", true);
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let backlog = Arc::new(session::Backlog::default());
        *node.inner.media.lock().unwrap_or_else(PoisonError::into_inner) = Some(MediaSlot { tx, backlog: Arc::clone(&backlog) });
        // Nothing reads the queue, as when the Wi-Fi link stopped moving: 100 MiB of frames are offered.
        for _ in 0..100 {
            node.send_media(true, 0, 0, vec![0u8; 1024 * 1024]).unwrap();
        }
        assert!(backlog.queued() <= session::MAX_MEDIA_BACKLOG);
        let mut waiting = 0usize;
        while let Ok(MediaOut::Sample { data, .. }) = rx.try_recv() {
            waiting += data.len();
        }
        assert!(waiting <= session::MAX_MEDIA_BACKLOG, "{waiting} bytes waited");
        assert!(backlog.take_lost(), "the video knows frames were dropped and waits for a keyframe");
        let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
    }

    #[test]
    fn a_file_cut_short_while_it_is_sent_fails_instead_of_finishing() {
        let server = temp_node("changed-recv", true);
        let port = server.start().unwrap();
        let client = temp_node("changed-send", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("video.bin");
        std::fs::write(&file, vec![1u8; 8 * 1024 * 1024]).unwrap();
        // As when the phone app copied the same file again over the copy being sent.
        let cut = file.clone();
        client.set_event_hook(Some(Arc::new(move |event| {
            if matches!(event, NexusEvent::TransferProgress { bytes_done, .. } if bytes_done > 0) {
                let _ = std::fs::write(&cut, b"short");
            }
        })));
        let err = client.send_file(id, &file).unwrap_err();
        assert_eq!(err, NexusError::Io(session::FILE_CHANGED.into()));
        let deadline = Instant::now() + Duration::from_secs(3);
        let saved = server.inner.config.save_dir.join("video.bin");
        while Instant::now() < deadline && std::fs::read_dir(&server.inner.config.save_dir).map(|dir| dir.count()).unwrap_or(0) > 0 {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(!saved.exists(), "no cut-short file is published");
        assert!(
            client.events().iter().any(|event| matches!(event, NexusEvent::TransferFailed { message, .. } if message == session::FILE_CHANGED)),
            "the sending side hears that the transfer ended"
        );
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_large_transfer_reports_progress_a_few_times_a_second() {
        let server = temp_node("progress-recv", true);
        let port = server.start().unwrap();
        let client = temp_node("progress-send", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("big.bin");
        std::fs::write(&file, vec![5u8; 32 * 1024 * 1024]).unwrap();
        let started = Instant::now();
        client.send_file(id, &file).unwrap();
        let seconds = started.elapsed().as_secs_f64();
        let count = |node: &NexusNode| node.events().iter().filter(|event| matches!(event, NexusEvent::TransferProgress { .. })).count();
        // 512 chunks used to give 512 events on each side. Now about ten a second, and the first and the last.
        let most = (seconds * 10.0) as usize + 4;
        assert!(count(&client) <= most, "sender: {} events in {seconds:.1} s", count(&client));
        assert!(count(&server) <= most, "receiver: {} events in {seconds:.1} s", count(&server));
        assert!(client.events().iter().any(|event| matches!(event, NexusEvent::TransferProgress { bytes_done, bytes_total, .. } if bytes_done == bytes_total && *bytes_total > 0)));
        // Each side names the other: a trusted sender does not ask first, so this is where the receiver learns who it is.
        let sender = client.identity().device_id;
        assert!(server.events().iter().all(|event| !matches!(event, NexusEvent::TransferProgress { device_id, .. } if *device_id != sender)));
        assert!(client.events().iter().all(|event| !matches!(event, NexusEvent::TransferProgress { device_id, .. } if *device_id != id)));
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn an_unfinished_file_an_hour_old_is_removed() {
        let dir = std::env::temp_dir().join(format!("nexus-partials-{}", Uuid::new_v4()));
        std::fs::create_dir_all(dir.join("Album")).unwrap();
        let aged = |path: &std::path::Path| {
            std::fs::write(path, b"x").unwrap();
            let file = std::fs::File::options().write(true).open(path).unwrap();
            file.set_modified(std::time::SystemTime::now() - Duration::from_secs(2 * 3600)).unwrap();
        };
        let old = dir.join("Album").join(".a.0.nexuspart");
        aged(&old);
        let photo = dir.join("photo.jpg");
        aged(&photo);
        let fresh = dir.join(".b.0.nexuspart");
        std::fs::write(&fresh, b"x").unwrap();
        session::clear_old_partials(&dir, Duration::from_secs(3600));
        assert!(!old.exists(), "an old unfinished file is removed");
        assert!(photo.exists(), "a received file stays");
        assert!(fresh.exists(), "a transfer that is still running keeps its file");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn old_drags_are_cleared() {
        let dir = std::env::temp_dir().join(format!("nexus-drag-clear-{}", Uuid::new_v4()));
        std::fs::create_dir_all(dir.join("old")).unwrap();
        session::clear_old_drags(&dir, Duration::from_secs(3600));
        assert!(dir.join("old").exists());
        session::clear_old_drags(&dir, Duration::ZERO);
        assert!(!dir.join("old").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn two_nodes_transfer_and_reconnect() {
        let server = temp_node("server", true);
        let port = server.start().unwrap();
        let client = temp_node("client", true);
        client.start().unwrap();
        let id = client.connect("127.0.0.1", port).unwrap();
        assert!(client.ping(id).is_ok());
        let common = client.features(id).unwrap();
        assert_eq!(common, vec!["file-transfer".to_string()]);
        let file = client.inner.config.data_dir.join("note.txt");
        std::fs::write(&file, b"nexus-payload").unwrap();
        let hash = client.send_file(id, &file).unwrap();
        let saved = server.inner.config.save_dir.join("note.txt");
        let bytes = std::fs::read(&saved).unwrap();
        assert_eq!(bytes, b"nexus-payload");
        assert_eq!(hash, nexus_transfer::sha256_hex(&bytes));
        assert!(server.events().iter().any(|e| matches!(e, NexusEvent::DeviceFound { .. })));
        assert!(client.events().iter().any(|e| matches!(e, NexusEvent::TransferProgress { .. })));
        assert!(server.trusted().iter().any(|r| r.device_id == client.identity().device_id));
        server.set_auto_accept_pairing(false);
        client.stop();
        let again = client.connect("127.0.0.1", port).unwrap();
        let second = client.inner.config.data_dir.join("note2.txt");
        std::fs::write(&second, b"again").unwrap();
        client.send_file(again, &second).unwrap();
        assert_eq!(std::fs::read(server.inner.config.save_dir.join("note2.txt")).unwrap(), b"again");
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn connection_quality_measures_route_and_latency() {
        use crate::{Capability, SightSource};
        let server = temp_node("quality-s", true);
        server.set_capabilities(vec![Capability::FileTransfer]);
        let port = server.start().unwrap();
        let client = temp_node("quality-c", true);
        client.set_capabilities(vec![Capability::FileTransfer]);
        let id = client.connect("127.0.0.1", port).unwrap();
        let fresh = client.quality(id);
        assert!(fresh.session);
        assert!(!fresh.direct);
        assert_eq!(fresh.rtt_ms, -1);
        assert_eq!(fresh.resumes, 0);
        assert_eq!(fresh.resume_failures, 0);
        let peer = server.identity();
        client.note_observed(
            id,
            &peer.device_name,
            &peer.platform,
            &peer.public_key_fingerprint,
            "127.0.0.1",
            port,
            SightSource::Lan,
        );
        let measured = client.measure_quality(id).unwrap();
        assert!(measured.online);
        assert!(measured.lan);
        assert!(measured.session);
        assert!(!measured.direct);
        assert_eq!(measured.route, 1);
        assert!(measured.rtt_ms >= 0, "rtt {}", measured.rtt_ms);
        client.stop();
        let gone = client.quality(id);
        assert!(!gone.session);
        assert_eq!(gone.rtt_ms, -1);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn cancel_removes_the_partial_file() {
        let server = temp_node("recv", true);
        let port = server.start().unwrap();
        let client = temp_node("send", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("blob.bin");
        std::fs::write(&file, vec![7u8; 32]).unwrap();
        let (tx, rx) = mpsc::channel();
        let flag = Arc::clone(&client.inner.cancel);
        client.set_event_hook(Some(Arc::new(move |event| {
            if matches!(event, NexusEvent::TransferProgress { .. }) {
                flag.fetch_add(1, Ordering::Relaxed);
                let _ = tx.send(());
            }
        })));
        let err = client.send_file(id, &file).unwrap_err();
        assert_eq!(err, NexusError::Cancelled);
        let _ = rx.recv_timeout(Duration::from_secs(2));
        let left = std::fs::read_dir(&server.inner.config.save_dir).map(|rd| rd.count()).unwrap_or(0);
        assert_eq!(left, 0);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn cancel_removes_the_received_folder() {
        let server = temp_node("recv-folder-stop", true);
        let port = server.start().unwrap();
        let client = temp_node("send-folder-stop", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let root = client.inner.config.data_dir.join("Album");
        std::fs::create_dir_all(root.join("nested")).unwrap();
        std::fs::write(root.join("a.txt"), b"photo").unwrap();
        std::fs::write(root.join("nested").join("b.txt"), vec![1u8; 256 * 1024]).unwrap();
        let flag = Arc::clone(&client.inner.cancel);
        client.set_event_hook(Some(Arc::new(move |event| {
            if matches!(event, NexusEvent::TransferProgress { .. }) {
                flag.fetch_add(1, Ordering::Relaxed);
            }
        })));
        let err = client.send_file(id, &root).unwrap_err();
        assert_eq!(err, NexusError::Cancelled);
        // The sender returns as soon as it cancels. The receiver removes the partial folder on its own task.
        let partial = server.inner.config.save_dir.join("Album");
        let deadline = Instant::now() + Duration::from_secs(3);
        while partial.exists() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(!partial.exists());
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn receiver_cancel_stops_the_transfer() {
        let server = temp_node("recv-cancel", true);
        let port = server.start().unwrap();
        let client = temp_node("send-cancel", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("blob.bin");
        std::fs::write(&file, vec![9u8; 256 * 1024]).unwrap();
        let cancelled = Arc::clone(&server.inner.cancelled);
        server.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::TransferProgress { transfer_id, bytes_done, .. } = event {
                if bytes_done > 0 {
                    cancelled.lock().unwrap_or_else(PoisonError::into_inner).insert(transfer_id);
                }
            }
        })));
        assert_eq!(client.send_file(id, &file).unwrap_err(), NexusError::Cancelled);
        // The receiver sends the cancellation before removing the partial file.
        let remaining_files = || std::fs::read_dir(&server.inner.config.save_dir).unwrap().count();
        let deadline = Instant::now() + Duration::from_secs(3);
        while remaining_files() != 0 && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(remaining_files(), 0, "receiver did not clean up the cancelled transfer");
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_single_file_resumes_after_a_dropped_connection() {
        let server = temp_node("resume-s", true);
        let port = server.start().unwrap();
        let client = temp_node("resume-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("resume.bin");
        let bytes: Vec<u8> = (0..(2 * 1024 * 1024 + 37)).map(|index| (index % 251) as u8).collect();
        std::fs::write(&file, &bytes).unwrap();
        let flag = Arc::clone(&client.inner.break_link);
        let armed = Arc::new(AtomicBool::new(false));
        client.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::TransferProgress { bytes_done, .. } = event {
                if bytes_done > 0 && !armed.swap(true, Ordering::Relaxed) {
                    flag.store(true, Ordering::Relaxed);
                }
            }
        })));
        let hash = client
            .send_direct("127.0.0.1", port, vec![file], None, id)
            .map_err(|(_, err)| err)
            .unwrap();
        assert_eq!(hash, nexus_transfer::sha256_hex(&bytes));
        let saved = server.inner.config.save_dir.join("resume.bin");
        assert_eq!(std::fs::read(&saved).unwrap(), bytes);
        assert!(client.events().iter().any(|event| matches!(event, NexusEvent::TransferProgress { bytes_done, .. } if *bytes_done > 0)));
        assert_eq!(
            client.events().iter().filter(|event| matches!(event, NexusEvent::TransferProgress { bytes_done: 0, .. })).count(),
            1,
            "the retry resumed from the receiver's offset instead of starting from zero again"
        );
        assert!(server.events().iter().any(|event| matches!(event, NexusEvent::TransferCompleted { .. })));
        assert!(client.events().iter().all(|event| !matches!(event, NexusEvent::TransferFailed { .. })), "a resumed retry is not a failed transfer");
        assert!(server.events().iter().all(|event| !matches!(event, NexusEvent::TransferFailed { .. })), "the receiver waited for the retry without failing it");
        let leftovers = std::fs::read_dir(&server.inner.config.save_dir)
            .map(|items| {
                items
                    .flatten()
                    .filter(|item| item.file_name().to_string_lossy().ends_with(".nexuspart"))
                    .count()
            })
            .unwrap_or(0);
        assert_eq!(leftovers, 0);
        let sender_quality = client.quality(id);
        assert_eq!(sender_quality.resumes, 1);
        assert_eq!(sender_quality.resume_failures, 0);
        let receiver_quality = server.quality(client.identity().device_id);
        assert_eq!(receiver_quality.resumes, 1);
        assert_eq!(receiver_quality.resume_failures, 0);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_folder_resumes_after_a_dropped_connection() {
        let server = temp_node("folder-resume-s", true);
        let port = server.start().unwrap();
        let client = temp_node("folder-resume-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let root = client.inner.config.data_dir.join("bundle");
        std::fs::create_dir_all(root.join("sub")).unwrap();
        let first: Vec<u8> = (0..(1024 * 1024 + 11)).map(|i| (i % 199) as u8).collect();
        let second: Vec<u8> = (0..700_000).map(|i| (i % 211) as u8).collect();
        std::fs::write(root.join("one.bin"), &first).unwrap();
        std::fs::write(root.join("sub/two.bin"), &second).unwrap();
        let flag = Arc::clone(&client.inner.break_link);
        let armed = Arc::new(AtomicBool::new(false));
        client.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::TransferProgress { bytes_done, .. } = event {
                if bytes_done > 0 && !armed.swap(true, Ordering::Relaxed) {
                    flag.store(true, Ordering::Relaxed);
                }
            }
        })));
        client
            .send_direct("127.0.0.1", port, vec![root], None, id)
            .map_err(|(_, err)| err)
            .unwrap();
        assert_eq!(std::fs::read(server.inner.config.save_dir.join("bundle/one.bin")).unwrap(), first);
        assert_eq!(std::fs::read(server.inner.config.save_dir.join("bundle/sub/two.bin")).unwrap(), second);
        assert_eq!(
            client.events().iter().filter(|event| matches!(event, NexusEvent::TransferProgress { bytes_done: 0, .. })).count(),
            1,
            "the retry resumed the folder instead of starting every file over"
        );
        assert!(client.events().iter().all(|event| !matches!(event, NexusEvent::TransferFailed { .. })));
        assert!(server.events().iter().all(|event| !matches!(event, NexusEvent::TransferFailed { .. })));
        assert_eq!(client.quality(id).resumes, 1);
        assert_eq!(server.quality(client.identity().device_id).resumes, 1);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn dropped_link_deletes_the_partial() {
        let server = temp_node("drop-s", true);
        let port = server.start().unwrap();
        let client = temp_node("drop-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let file = client.inner.config.data_dir.join("blob.bin");
        std::fs::write(&file, vec![3u8; 80]).unwrap();
        client.arm_link_break();
        let err = client.send_file(id, &file).unwrap_err();
        assert!(matches!(err, NexusError::Io(_)));
        server
            .wait_for(Duration::from_secs(2), |event| matches!(event, NexusEvent::TransferFailed { .. }))
            .unwrap();
        let left = std::fs::read_dir(&server.inner.config.save_dir).map(|rd| rd.count()).unwrap_or(0);
        assert_eq!(left, 0);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_long_clipboard_arrives_whole() {
        let server = temp_node("clip-s", true);
        server.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
        let port = server.start().unwrap();
        let client = temp_node("clip-c", true);
        client.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
        let id = client.connect("127.0.0.1", port).unwrap();
        let text = "a".repeat(10 * 1024 * 1024);
        client.send_clipboard(id, &text).unwrap();
        let event = server
            .wait_for(Duration::from_secs(30), |event| matches!(event, NexusEvent::ClipboardReceived { .. }))
            .unwrap();
        match event {
            NexusEvent::ClipboardReceived { text: got, .. } => assert_eq!(got, text),
            other => panic!("unexpected {other:?}"),
        }
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_clipboard_from_a_device_that_is_not_trusted_is_dropped() {
        let server = temp_node("clip-stranger-s", true);
        server.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
        let port = server.start().unwrap();
        let client = temp_node("clip-stranger-c", true);
        client.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
        let id = client.connect("127.0.0.1", port).unwrap();
        server.remove_trust(client.identity().device_id).unwrap();
        let _ = client.send_clipboard(id, "from a stranger");
        let got = server.wait_for(Duration::from_millis(400), |event| matches!(event, NexusEvent::ClipboardReceived { .. }));
        assert!(matches!(got, Err(NexusError::Timeout)));
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    /// Opens the camera session from `client` to `server` and says whether the phone end opened it.
    fn media_opens(trusted: bool, tag: &str) -> bool {
        let server = temp_node(&format!("media-{tag}-s"), true);
        let port = server.start().unwrap();
        let opened = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&opened);
        server.set_media_hook(Some(Arc::new(move |notice| {
            if matches!(notice, MediaNotice::Opened { .. }) {
                flag.store(true, Ordering::SeqCst);
            }
        })));
        let client = temp_node(&format!("media-{tag}-c"), true);
        client.connect("127.0.0.1", port).unwrap();
        if !trusted {
            // A stranger that may still send a file: no longer trusted, and not paired again on its own.
            server.set_auto_accept_pairing(false);
            server.remove_trust(client.identity().device_id).unwrap();
        }
        client.open_media("127.0.0.1", port, false, true, 0, 0, 0).unwrap();
        let deadline = Instant::now() + Duration::from_millis(1500);
        while Instant::now() < deadline && !opened.load(Ordering::SeqCst) {
            std::thread::sleep(Duration::from_millis(20));
        }
        client.stop_media_with("stop");
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
        opened.load(Ordering::SeqCst)
    }

    #[test]
    fn the_camera_and_microphone_open_only_for_a_trusted_computer() {
        assert!(media_opens(true, "trusted"));
        assert!(!media_opens(false, "stranger"));
    }

    /// A sender that knows `receiver` only from the network, as a phone that sees a device it never confirmed.
    fn stranger_pair(tag: &str) -> (NexusNode, NexusNode, u16) {
        let receiver = temp_node(&format!("guest-{tag}-r"), false);
        let port = receiver.start().unwrap();
        let sender = temp_node(&format!("guest-{tag}-s"), false);
        let info = receiver.identity();
        sender.note_observed(info.device_id, "Desk", "macos", &info.public_key_fingerprint, "127.0.0.1", port, SightSource::Lan);
        (sender, receiver, port)
    }

    #[test]
    fn files_to_a_device_that_is_not_confirmed_ask_for_the_files_not_for_pairing() {
        let (sender, receiver, _) = stranger_pair("files");
        let file = sender.inner.config.data_dir.join("note.txt");
        std::fs::write(&file, b"hello").unwrap();
        let target = receiver.identity().device_id;
        std::thread::scope(|scope| {
            let sending = scope.spawn(|| sender.send_file(target, &file));
            let asked = receiver
                .wait_for(Duration::from_secs(10), |event| matches!(event, NexusEvent::TransferRequested { .. }))
                .unwrap();
            let NexusEvent::TransferRequested { transfer_id, device_id, device_name, .. } = asked else { unreachable!() };
            assert_eq!(device_id, sender.identity().device_id);
            assert_eq!(device_name, sender.identity().device_name, "the receiver learns who sends, without a list entry");
            receiver.decide_transfer(transfer_id, true).unwrap();
            sending.join().unwrap().unwrap();
        });
        receiver.wait_for(Duration::from_secs(10), |event| matches!(event, NexusEvent::TransferCompleted { .. })).unwrap();
        let paired = |node: &NexusNode| node.events().iter().any(|event| matches!(event, NexusEvent::PairingRequested { .. } | NexusEvent::PairingCode { .. } | NexusEvent::PairingCompleted { .. }));
        assert!(!paired(&sender) && !paired(&receiver), "no pairing question on either side");
        assert!(sender.trusted().is_empty() && receiver.trusted().is_empty(), "nobody became trusted");
        let _ = std::fs::remove_dir_all(&sender.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&receiver.inner.config.data_dir);
    }

    #[test]
    fn a_declined_file_from_a_device_that_is_not_confirmed_does_not_arrive() {
        let (sender, receiver, _) = stranger_pair("declined");
        let file = sender.inner.config.data_dir.join("note.txt");
        std::fs::write(&file, b"hello").unwrap();
        let target = receiver.identity().device_id;
        std::thread::scope(|scope| {
            let sending = scope.spawn(|| sender.send_file(target, &file));
            let asked = receiver
                .wait_for(Duration::from_secs(10), |event| matches!(event, NexusEvent::TransferRequested { .. }))
                .unwrap();
            let NexusEvent::TransferRequested { transfer_id, .. } = asked else { unreachable!() };
            receiver.decide_transfer(transfer_id, false).unwrap();
            assert!(sending.join().unwrap().is_err());
        });
        assert!(!receiver.events().iter().any(|event| matches!(event, NexusEvent::TransferCompleted { .. })));
        let _ = std::fs::remove_dir_all(&sender.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&receiver.inner.config.data_dir);
    }

    fn wait_for_revocation(sender: &NexusNode, receiver: &NexusNode) {
        let sender_id = sender.identity().device_id;
        let receiver_id = receiver.identity().device_id;
        receiver.wait_for(Duration::from_secs(5), |event| matches!(event,
            NexusEvent::TrustChanged { device_id, state } if *device_id == sender_id && state == "removed"
        )).unwrap();
        let start = Instant::now();
        while sender.inner.trust.lock().unwrap().has_pending(receiver_id) {
            assert!(start.elapsed() < Duration::from_secs(5), "revocation was not acknowledged");
            thread::sleep(Duration::from_millis(10));
        }
        let stored = TrustStore::load(&receiver.inner.trust_path).unwrap();
        assert_eq!(stored.stored(sender_id), TrustDecision::Unknown);
        assert!(!TrustStore::load(&sender.inner.trust_path).unwrap().has_pending(receiver_id));
    }

    #[test]
    fn removing_an_online_peer_revokes_only_that_pairing() {
        let server = temp_node("remove-online", true);
        let port = server.start().unwrap();
        let client = temp_node("removed-online", true);
        let other = temp_node("still-trusted", true);
        let server_id = client.connect("127.0.0.1", port).unwrap();
        other.connect("127.0.0.1", port).unwrap();
        server.remove_trust(client.identity().device_id).unwrap();
        wait_for_revocation(&server, &client);
        assert_eq!(server.trusted().len(), 1);
        assert_eq!(server.trusted()[0].device_id, other.identity().device_id);
        assert_eq!(other.trusted()[0].device_id, server_id);
        for node in [&server, &client, &other] { forget_node(node); }
    }

    #[test]
    fn pending_revocation_survives_both_restarts_and_checks_the_discovered_key() {
        let server = temp_node("remove-offline", true);
        let port = server.start().unwrap();
        let client = temp_node("removed-offline", true);
        client.connect("127.0.0.1", port).unwrap();
        let client_id = client.identity().device_id;
        // The client can return from connect before the server has saved its presence key.
        server.wait_for(Duration::from_secs(5), |event| matches!(event,
            NexusEvent::PairingCompleted { device_id } if *device_id == client_id
        )).expect("server must finish pairing before the client goes offline");
        let client_config = client.inner.config.clone();
        let server_config = server.inner.config.clone();
        drop(client);
        server.remove_trust(client_id).unwrap();
        drop(server);

        let server = NexusNode::open(server_config).unwrap();
        let client = NexusNode::open(client_config).unwrap();
        let forged = forged_node("wrong-revocation-target", client_id);
        let port = forged.start().unwrap();
        server.note_observed(client.presence_id(), "Phone", "ios", "", "127.0.0.1", port, SightSource::Lan);
        assert!(server.inner.revoking.lock().unwrap().contains(&client_id), "the stored presence key must trigger a delivery attempt");
        let start = Instant::now();
        while server.inner.revoking.lock().unwrap().contains(&client_id) {
            assert!(start.elapsed() < Duration::from_secs(10));
            thread::sleep(Duration::from_millis(20));
        }
        assert!(server.inner.trust.lock().unwrap().has_pending(client_id));
        assert_eq!(client.trusted().len(), 1);
        let port = client.start().unwrap();
        server.note_observed(client.presence_id(), "Phone", "ios", "", "127.0.0.1", port, SightSource::Lan);
        wait_for_revocation(&server, &client);
        assert!(server.trusted().is_empty());
        assert!(client.trusted().is_empty());
        assert!(!client.events().iter().any(|e| matches!(e, NexusEvent::PairingRequested { .. })));
        // A later explicit pairing can use the same identities.
        server.connect("127.0.0.1", port).unwrap();
        assert_eq!(server.trusted()[0].device_id, client_id);
        for node in [&server, &client, &forged] { forget_node(node); }
    }

    #[test]
    fn returning_peer_receives_pending_revocation_when_it_connects_first() {
        let server = temp_node("remaining-trust", true);
        let client = temp_node("removed-locally", true);
        let port = server.start().unwrap();
        let server_id = client.connect("127.0.0.1", port).unwrap();
        let config = client.inner.config.clone();
        drop(client);
        let client = NexusNode::open(config).unwrap();
        client.remove_trust(server_id).unwrap();
        let port = client.start().unwrap();
        assert!(server.connect("127.0.0.1", port).is_err());
        wait_for_revocation(&client, &server);
        assert!(!server.events().iter().any(|e| matches!(e, NexusEvent::Error { .. })));
        forget_node(&server);
        forget_node(&client);
    }

    #[test]
    fn blocking_removes_the_pairing_and_hides_the_sender_on_the_other_device() {
        let blocker = temp_node("blocker", true);
        let port = blocker.start().unwrap();
        let blocked = temp_node("blocked", true);
        let blocked_port = blocked.start().unwrap();
        let blocker_id = blocked.connect("127.0.0.1", port).unwrap();
        let blocked_id = blocked.identity().device_id;
        blocker.wait_for(Duration::from_secs(5), |event| matches!(event,
            NexusEvent::PairingCompleted { device_id } if *device_id == blocked_id
        )).unwrap();

        let old_announcement = blocker.presence_id();
        blocked.note_nearby(old_announcement, "blocker", "macos", "");
        assert!(blocked.discover().unwrap().iter().any(|peer| peer.device_id == blocker_id));
        blocker.note_observed(blocked.presence_id(), "blocked", "macos", "", "127.0.0.1", blocked_port, SightSource::Lan);
        blocker.block(blocked_id).unwrap();

        blocked.wait_for(Duration::from_secs(5), |event| matches!(event,
            NexusEvent::TrustChanged { device_id, state } if *device_id == blocker_id && state == "removed"
        )).unwrap();
        assert!(blocked.trusted().is_empty());
        assert_eq!(blocker.trusted()[0].state, crate::trust::TrustState::Blocked);
        let announcement = blocker.presence_id();
        blocked.note_nearby(announcement, "blocker", "macos", "");
        let unrelated = Uuid::new_v4();
        blocked.note_nearby(unrelated, "blocker", "macos", "");
        let visible = blocked.discover().unwrap();
        assert!(!visible.iter().any(|p| [blocker_id, old_announcement, announcement].contains(&p.device_id)));
        assert!(visible.iter().any(|peer| peer.device_id == unrelated));
        assert!(TrustStore::load(&blocked.inner.trust_path).unwrap().hidden_announcement(announcement));

        blocker.inner.announce.lock().unwrap().born -= Duration::from_secs(nexus_protocol::PRESENCE_ROTATE_SECS);
        let rotated = blocker.presence_id();
        assert_ne!(rotated, announcement);
        blocked.note_nearby(rotated, "blocker", "macos", "");
        assert!(!blocked.discover().unwrap().iter().any(|peer| peer.device_id == rotated));

        blocker.remove_trust(blocked_id).unwrap();
        let start = Instant::now();
        while blocked.inner.trust.lock().unwrap().hidden(blocker_id) {
            blocker.note_observed(blocked.presence_id(), "blocked", "macos", "", "127.0.0.1", blocked_port, SightSource::Lan);
            assert!(start.elapsed() < Duration::from_secs(10), "unblocking did not restore visibility");
            thread::sleep(Duration::from_millis(20));
        }
        assert!(blocked.trusted().is_empty());
        let released = blocker.presence_id();
        blocked.note_observed(released, "blocker", "macos", "", "127.0.0.1", port, SightSource::Lan);
        assert!(blocked.discover().unwrap().iter().any(|peer| peer.device_id == released));
        for node in [&blocker, &blocked] { forget_node(node); }
    }

    #[test]
    fn an_offline_blocked_device_hides_the_sender_when_it_returns() {
        let blocker = temp_node("offline-blocker", true);
        let port = blocker.start().unwrap();
        let blocked = temp_node("offline-blocked", true);
        let blocker_id = blocked.connect("127.0.0.1", port).unwrap();
        let blocked_id = blocked.identity().device_id;
        blocker.wait_for(Duration::from_secs(5), |event| matches!(event,
            NexusEvent::PairingCompleted { device_id } if *device_id == blocked_id
        )).unwrap();
        let blocked_config = blocked.inner.config.clone();
        let blocker_config = blocker.inner.config.clone();
        drop(blocked);
        blocker.block(blocked_id).unwrap();
        drop(blocker);

        let blocker = NexusNode::open(blocker_config).unwrap();
        let port = blocker.start().unwrap();
        let blocked = NexusNode::open(blocked_config).unwrap();
        assert!(matches!(blocked.connect("127.0.0.1", port), Err(NexusError::Cancelled)));
        assert!(blocked.trusted().is_empty());
        let announcement = blocker.presence_id();
        blocked.note_nearby(announcement, "offline-blocker", "macos", "");
        assert!(!blocked.discover().unwrap().iter().any(|peer| peer.device_id == announcement || peer.device_id == blocker_id));
        for node in [&blocker, &blocked] { forget_node(node); }
    }

    #[test]
    fn unequal_capabilities_intersect() {
        let server = temp_node("cap-s", true);
        let port = server.start().unwrap();
        let client = temp_node("cap-c", true);
        client.set_capabilities(vec![Capability::Clipboard]);
        let id = client.connect("127.0.0.1", port).unwrap();
        assert!(client.features(id).unwrap().is_empty());
        let file = client.inner.config.data_dir.join("x.bin");
        std::fs::write(&file, b"x").unwrap();
        assert_eq!(client.send_file(id, &file).unwrap_err(), NexusError::Unsupported);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    fn client_id_of(node: &NexusNode) -> Uuid {
        node.identity().device_id
    }

    fn forget_node(node: &NexusNode) {
        crate::secret::discard(&node.identity().device_id.to_string());
        let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
    }

    /// A node that claims `device_id` with a key of its own, as an attacker at a trusted device's address would.
    fn forged_node(name: &str, device_id: Uuid) -> NexusNode {
        use base64::Engine;
        use p256::pkcs8::DecodePrivateKey;
        let dir = std::env::temp_dir().join(format!("nexus-node-{}-{}", name, Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let pair = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256).unwrap();
        let pkcs8 = pair.serialize_der();
        let signing = p256::ecdsa::SigningKey::from_pkcs8_der(&pkcs8).unwrap();
        let public = signing.verifying_key().to_sec1_point(false);
        let mut params = rcgen::CertificateParams::new(vec!["nexus".into()]).unwrap();
        params.distinguished_name.push(rcgen::DnType::CommonName, name);
        let cert = params.self_signed(&pair).unwrap();
        let b64 = |bytes: &[u8]| base64::engine::general_purpose::STANDARD.encode(bytes);
        let file = serde_json::json!({
            "deviceId": device_id, "deviceName": name, "platform": "macos", "platformVersion": "0", "protocolVersion": 1,
            "publicKey": b64(public.as_bytes()), "certificateDer": b64(cert.der()), "privateKeyPkcs8": b64(&pkcs8),
        });
        std::fs::write(dir.join("identity.json"), serde_json::to_vec(&file).unwrap()).unwrap();
        let mut config = NodeConfig::new(&dir, name);
        config.auto_accept_pairing = true;
        config.auto_accept_files = true;
        config.save_dir = dir.join("in");
        NexusNode::open(config).unwrap()
    }

    #[test]
    fn the_asking_device_does_not_trust_a_device_that_says_yes_on_its_own() {
        // The other side accepts everyone and shows no code, as an attacker at an address would.
        let stranger = temp_node("yes-to-all", true);
        let port = stranger.start().unwrap();
        let asker = temp_node("careful", false);
        assert!(matches!(asker.connect("127.0.0.1", port), Err(NexusError::Rejected)));
        assert!(!asker.trusted().iter().any(|record| record.device_id == stranger.identity().device_id));
        // The other side is asked to forget its one-sided trust, so the next attempt asks both people again.
        let start = Instant::now();
        while stranger.trusted().iter().any(|record| record.device_id == asker.identity().device_id) && start.elapsed() < Duration::from_secs(3) {
            thread::sleep(Duration::from_millis(20));
        }
        assert!(!stranger.trusted().iter().any(|record| record.device_id == asker.identity().device_id));
        // As when its own person removes a device: the app hears of it and the presence key moves on.
        let asker_id = asker.identity().device_id;
        stranger
            .wait_for(Duration::from_secs(2), |event| matches!(event, NexusEvent::TrustChanged { device_id, state } if *device_id == asker_id && state == "removed"))
            .unwrap();
        assert_eq!(stranger.inner.trust.lock().unwrap_or_else(PoisonError::into_inner).presence_generation(), 1);
        forget_node(&stranger);
        forget_node(&asker);
    }

    #[test]
    fn a_new_pairing_is_allowed_on_both_screens() {
        let server = Arc::new(temp_node("both-host", false));
        let port = server.start().unwrap();
        let client = Arc::new(temp_node("both-guest", false));
        let (server_tx, server_rx) = mpsc::channel();
        server.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingRequested { device_id, code, .. } = event {
                let _ = server_tx.send((device_id, code));
            }
        })));
        let (client_tx, client_rx) = mpsc::channel();
        client.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingRequested { device_id, code, .. } = event {
                let _ = client_tx.send((device_id, code));
            }
        })));
        let answering = (Arc::clone(&server), Arc::clone(&client));
        let handle = thread::spawn(move || {
            let (client_id, server_code) = server_rx.recv_timeout(Duration::from_secs(5)).unwrap();
            let (server_id, client_code) = client_rx.recv_timeout(Duration::from_secs(5)).unwrap();
            assert_eq!(server_code, client_code, "both screens show one code");
            // The asking side answers after the other one, later than the handshake timeout.
            answering.0.decide_pairing(client_id, true).unwrap();
            thread::sleep(HANDSHAKE_TIMEOUT + Duration::from_secs(1));
            answering.1.decide_pairing(server_id, true).unwrap();
        });
        assert_eq!(client.connect("127.0.0.1", port).unwrap(), server.identity().device_id);
        handle.join().unwrap();
        assert_eq!(client.trust_label(server.identity().device_id, &server.identity().public_key_fingerprint), "trusted");
        assert!(server.trusted().iter().any(|record| record.device_id == client.identity().device_id));
        forget_node(&server);
        forget_node(&client);
    }

    #[test]
    fn a_refusal_on_the_asking_screen_trusts_neither_side() {
        let server = Arc::new(temp_node("refused-host", false));
        let port = server.start().unwrap();
        let client = Arc::new(temp_node("refused-guest", false));
        let answer = Arc::clone(&server);
        server.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingRequested { device_id, .. } = event {
                let answer = Arc::clone(&answer);
                thread::spawn(move || {
                    let _ = answer.decide_pairing(device_id, true);
                });
            }
        })));
        let refuse = Arc::clone(&client);
        client.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingRequested { device_id, .. } = event {
                let refuse = Arc::clone(&refuse);
                thread::spawn(move || {
                    thread::sleep(Duration::from_millis(300));
                    let _ = refuse.decide_pairing(device_id, false);
                });
            }
        })));
        assert!(matches!(client.connect("127.0.0.1", port), Err(NexusError::Rejected)));
        thread::sleep(Duration::from_millis(300));
        assert!(!client.trusted().iter().any(|record| record.device_id == server.identity().device_id));
        assert!(!server.trusted().iter().any(|record| record.device_id == client.identity().device_id));
        // Each hook holds its own node: clear them, or the nodes keep each other alive (LSan saw the cycle).
        server.set_event_hook(None);
        client.set_event_hook(None);
        forget_node(&server);
        forget_node(&client);
    }

    #[test]
    fn another_device_at_a_trusted_address_gets_nothing() {
        let phone = temp_node("real-phone", true);
        let phone_port = phone.start().unwrap();
        let mac = temp_node("mac", false);
        // Paired before: the phone is trusted here with its own key.
        let phone_id = phone.identity().device_id;
        let phone_fp = phone.identity().public_key_fingerprint;
        mac.inner.trust.lock().unwrap().trust_key(phone_id, phone_fp.clone(), "Phone".into(), "ios", Some(&phone.public_key_bytes()));
        assert_eq!(mac.connect_expecting("127.0.0.1", phone_port, Some(phone_id)).unwrap(), phone_id);
        mac.stop();
        drop(phone);
        let start = Instant::now();
        while !mac.peers().is_empty() && start.elapsed() < Duration::from_secs(3) {
            thread::sleep(Duration::from_millis(20));
        }

        // An attacker takes the address, first as itself, then under the phone's id with its own key.
        let attacker = temp_node("attacker", true);
        let attacker_port = attacker.start().unwrap();
        let forged = forged_node("forged-phone", phone_id);
        let forged_port = forged.start().unwrap();
        for port in [attacker_port, forged_port] {
            mac.note_observed(phone_id, "Phone", "ios", "", "127.0.0.1", port, SightSource::Lan);
            let err = mac.connect_device(phone_id).unwrap_err();
            assert!(crate::session::is_other_device(&err), "{err:?}");
            let file = mac.inner.config.data_dir.join("secret.txt");
            std::fs::write(&file, b"secret").unwrap();
            assert!(mac.send_file(phone_id, &file).is_err());
        }
        assert!(!attacker.inner.config.save_dir.join("secret.txt").exists());
        assert!(!forged.inner.config.save_dir.join("secret.txt").exists());
        let record = mac.trusted().into_iter().find(|record| record.device_id == phone_id).unwrap();
        assert_eq!(record.public_key_fingerprint, phone_fp, "the trusted key is not replaced");
        assert!(!mac.trusted().iter().any(|record| record.device_id == attacker.identity().device_id));
        // Asked to pair by hand, the forged key under the phone's id still needs a person here.
        assert!(matches!(mac.connect("127.0.0.1", forged_port), Err(NexusError::Rejected)));
        assert_eq!(mac.trusted().into_iter().find(|record| record.device_id == phone_id).unwrap().public_key_fingerprint, phone_fp);
        forget_node(&attacker);
        forget_node(&forged);
        forget_node(&mac);
    }

    #[test]
    fn a_silent_connection_does_not_hold_up_the_others() {
        let host = temp_node("silent-host", true);
        let port = host.start().unwrap();
        let guest = temp_node("silent-guest", true);
        // One connection that never speaks, and one that sends bytes that are not TLS.
        let _silent = std::net::TcpStream::connect(("127.0.0.1", port)).unwrap();
        {
            use std::io::Write;
            let mut junk = std::net::TcpStream::connect(("127.0.0.1", port)).unwrap();
            let _ = junk.write_all(b"not a TLS hello at all");
        }
        let started = Instant::now();
        assert_eq!(guest.connect("127.0.0.1", port).unwrap(), host.identity().device_id);
        assert!(started.elapsed() < Duration::from_secs(3), "waited {:?}", started.elapsed());
        assert_eq!(host.listening_port(), port, "a failed handshake leaves the listening socket alone");
        forget_node(&host);
        forget_node(&guest);
    }

    #[test]
    fn the_event_history_stays_bounded() {
        let node = temp_node("history", true);
        for index in 0..(HISTORY_LIMIT + 500) {
            node.inner.emit(NexusEvent::Error { message: format!("e{index}") });
        }
        assert_eq!(node.events().len(), HISTORY_LIMIT);
        // `wait_for` still finds an event that came after the old ones left.
        let waiter = {
            let inner = Arc::clone(&node.inner);
            thread::spawn(move || {
                thread::sleep(Duration::from_millis(100));
                inner.emit(NexusEvent::Error { message: "late".into() });
            })
        };
        node.wait_for(Duration::from_secs(2), |event| matches!(event, NexusEvent::Error { message } if message == "late")).unwrap();
        waiter.join().unwrap();
        forget_node(&node);
    }

    #[test]
    fn an_app_node_keeps_no_history() {
        let dir = std::env::temp_dir().join(format!("nexus-node-quiet-{}", Uuid::new_v4()));
        let mut config = NodeConfig::new(&dir, "quiet");
        config.keep_history = false;
        let node = NexusNode::open(config).unwrap();
        let heard = Arc::new(AtomicUsize::new(0));
        let count = Arc::clone(&heard);
        node.set_event_hook(Some(Arc::new(move |_| {
            count.fetch_add(1, Ordering::SeqCst);
        })));
        node.inner.emit(NexusEvent::ClipboardReceived { device_id: Uuid::nil(), text: "secret".into() });
        assert!(node.events().is_empty());
        assert_eq!(heard.load(Ordering::SeqCst), 1, "the app still gets the event");
        forget_node(&node);
    }

    #[test]
    fn a_blocked_device_is_not_paired_from_this_side() {
        let other = temp_node("blocked-host", true);
        let port = other.start().unwrap();
        let here = temp_node("blocking", true);
        here.inner.trust.lock().unwrap().block(other.identity().device_id, other.identity().public_key_fingerprint, "Blocked".into(), "windows");
        assert!(matches!(here.connect("127.0.0.1", port), Err(NexusError::Rejected)));
        assert_eq!(here.trust_label(other.identity().device_id, &other.identity().public_key_fingerprint), "blocked");
        forget_node(&other);
        forget_node(&here);
    }

    #[test]
    fn a_refused_device_is_not_asked_about_again_at_once() {
        let server = Arc::new(temp_node("refuse-ask", false));
        let port = server.start().unwrap();
        let client = temp_node("refuse-guest", true);
        let asked = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&asked);
        let answer = Arc::clone(&server);
        server.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingRequested { device_id, .. } = event {
                counter.fetch_add(1, Ordering::SeqCst);
                let answer = Arc::clone(&answer);
                thread::spawn(move || {
                    thread::sleep(Duration::from_millis(100));
                    let _ = answer.decide_pairing(device_id, false);
                });
            }
        })));
        assert!(matches!(client.connect("127.0.0.1", port), Err(NexusError::Rejected)));
        // The phone or the computer tries again right away: the refusal stands without a second window.
        assert!(matches!(client.connect("127.0.0.1", port), Err(NexusError::Rejected)));
        assert_eq!(asked.load(Ordering::SeqCst), 1);
        assert!(!server.trusted().iter().any(|r| r.device_id == client.identity().device_id));
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_trusted_reconnect_recognizes_an_unresolved_ble_sighting_after_key_rotation() {
        let phone = temp_node("ble-phone", true);
        let tablet = temp_node("ble-tablet", true);
        let port = phone.start().unwrap();
        let id = tablet.connect("127.0.0.1", port).unwrap();
        assert_eq!(tablet.resolve_presence(phone.presence_id()), id);

        // While the tablet was offline the phone removed another device.
        phone.stop();
        phone.rotate_presence_key().unwrap();
        let advertised = phone.presence_id();
        tablet.note_nearby(advertised, "ble-phone", "android", "");
        assert_eq!(tablet.resolve_presence(advertised), advertised, "a matching name cannot confer trust");
        assert!(tablet.discover().unwrap().iter().any(|peer| peer.device_id == advertised && peer.bluetooth));

        let port = phone.start().unwrap();
        assert_eq!(tablet.connect_expecting("127.0.0.1", port, Some(id)).unwrap(), id);
        assert_eq!(tablet.resolve_presence(advertised), id);
        let peers = tablet.discover().unwrap();
        assert!(peers.iter().any(|peer| peer.device_id == id && peer.bluetooth));
        assert!(!peers.iter().any(|peer| peer.device_id == advertised));
        forget_node(&phone);
        forget_node(&tablet);
    }

    #[test]
    fn a_removed_device_no_longer_reads_the_rotating_id() {
        let hub = temp_node("rotate-hub", true);
        let port = hub.start().unwrap();
        let kept = temp_node("rotate-kept", true);
        let removed = temp_node("rotate-removed", true);
        let hub_id = kept.connect("127.0.0.1", port).unwrap();
        removed.connect("127.0.0.1", port).unwrap();
        let wait = |node: &NexusNode, seen: Uuid| {
            let start = Instant::now();
            while node.resolve_presence(seen) != hub_id && start.elapsed() < Duration::from_secs(5) {
                thread::sleep(Duration::from_millis(20));
            }
            node.resolve_presence(seen)
        };
        let before = hub.presence_id();
        assert_eq!(wait(&kept, before), hub_id);
        assert_eq!(wait(&removed, before), hub_id);

        hub.remove_trust(removed.identity().device_id).unwrap();
        let after = hub.presence_id();
        assert_ne!(after, before, "removing a device draws a new id at once");
        // The device still trusted gets the new key over its open session, without reconnecting.
        assert_eq!(wait(&kept, after), hub_id);
        thread::sleep(Duration::from_millis(300));
        assert_eq!(removed.resolve_presence(after), after, "the removed device no longer recognizes this device");
        assert_eq!(hub.resolve_presence(before), hub_id, "this device still knows its own old id");
        for node in [&hub, &kept, &removed] {
            let _ = std::fs::remove_dir_all(&node.inner.config.data_dir);
        }
    }

    #[test]
    fn manual_pairing_waits_for_a_decision() {
        let server = temp_node("ask", false);
        let port = server.start().unwrap();
        let client = temp_node("guest", true);
        let (tx, rx) = mpsc::channel();
        server.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingRequested { device_id, code, .. } = event {
                let _ = tx.send((device_id, code));
            }
        })));
        let (code_tx, code_rx) = mpsc::channel();
        client.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingCode { code, .. } = event {
                let _ = code_tx.send(code);
            }
        })));
        let handle = thread::spawn(move || {
            let (id, code) = rx.recv_timeout(Duration::from_secs(5)).unwrap();
            // The asking device shows its code before the person here answers.
            let shown = code_rx.recv_timeout(Duration::from_secs(5)).unwrap();
            assert_eq!(code, shown);
            assert_eq!(code.len(), 7);
            server.decide_pairing(id, true).unwrap();
            server
        });
        let client_id = client.connect("127.0.0.1", port).unwrap();
        let server = handle.join().unwrap();
        assert!(server.trusted().iter().any(|r| r.device_id == client.identity().device_id));
        // Each side now reads the other's rotating announcement id back as its device id.
        let seen = client.presence_id();
        assert_ne!(seen, client.identity().device_id);
        let start = Instant::now();
        while server.resolve_presence(seen) != client.identity().device_id && start.elapsed() < Duration::from_secs(5) {
            thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(server.resolve_presence(seen), client.identity().device_id);
        assert_eq!(client.resolve_presence(server.presence_id()), client_id);
        let stranger = temp_node("stranger", true);
        assert_eq!(stranger.resolve_presence(seen), seen);
        let _ = std::fs::remove_dir_all(&stranger.inner.config.data_dir);
        // The pointer and screen key comes from the stored public key, with nothing announced.
        assert_eq!(server.agree_device(client_id_of(&client)).unwrap(), client.agree(&server.public_key_bytes()).unwrap());
        assert!(stranger.agree_device(client_id_of(&client)).is_err());
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_slow_pairing_answer_still_reaches_the_asking_device() {
        let server = temp_node("slow-ask", false);
        let port = server.start().unwrap();
        let client = temp_node("slow-guest", true);
        let (tx, rx) = mpsc::channel();
        server.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::PairingRequested { device_id, .. } = event {
                let _ = tx.send(device_id);
            }
        })));
        let handle = thread::spawn(move || {
            let id = rx.recv_timeout(Duration::from_secs(5)).unwrap();
            // Longer than the handshake timeout: the person takes a while to read the prompt.
            thread::sleep(HANDSHAKE_TIMEOUT + Duration::from_secs(2));
            server.decide_pairing(id, true).unwrap();
            server
        });
        client.connect("127.0.0.1", port).unwrap();
        let server = handle.join().unwrap();
        assert!(server.trusted().iter().any(|r| r.device_id == client.identity().device_id));
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn two_connections_from_one_device_share_one_pairing_answer() {
        let server = Arc::new(temp_node("twice-ask", false));
        let port = server.start().unwrap();
        let client = Arc::new(temp_node("twice-guest", true));
        let asked = Arc::new(AtomicUsize::new(0));
        let counter = Arc::clone(&asked);
        server.set_event_hook(Some(Arc::new(move |event| {
            if matches!(event, NexusEvent::PairingRequested { .. }) {
                counter.fetch_add(1, Ordering::SeqCst);
            }
        })));
        let connects: Vec<_> = (0..2)
            .map(|_| {
                let client = Arc::clone(&client);
                thread::spawn(move || client.connect("127.0.0.1", port))
            })
            .collect();
        let client_id = client.identity().device_id;
        let started = Instant::now();
        loop {
            let waiting = server.inner.pairing_wait.lock().unwrap().get(&client_id).map(|w| w.1.len()).unwrap_or(0);
            if waiting == 2 {
                break;
            }
            assert!(started.elapsed() < Duration::from_secs(5), "both connections did not ask");
            thread::sleep(Duration::from_millis(20));
        }
        server.decide_pairing(client_id, true).unwrap();
        for connect in connects {
            assert_eq!(connect.join().unwrap().unwrap(), server.identity().device_id);
        }
        assert_eq!(asked.load(Ordering::SeqCst), 1);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_connection_after_local_approval_does_not_show_a_second_code() {
        let server = Arc::new(temp_node("already-allowed", false));
        let client = Arc::new(temp_node("still-confirming", false));
        let port = server.start().unwrap();
        let connect = || {
            let client = Arc::clone(&client);
            thread::spawn(move || client.connect("127.0.0.1", port))
        };
        let first = connect();
        let requested = |event: &NexusEvent| matches!(event, NexusEvent::PairingRequested { .. });
        server.wait_for(Duration::from_secs(5), requested).unwrap();
        client.wait_for(Duration::from_secs(5), requested).unwrap();
        server.decide_pairing(client.identity().device_id, true).unwrap();
        assert!(server.trusted().is_empty(), "the other person has not accepted yet");
        let second = connect();
        let start = Instant::now();
        while client.inner.pairing_wait.lock().unwrap().get(&server.identity().device_id)
            .map_or(0, |entry| entry.1.len()) < 2
        {
            assert!(start.elapsed() < Duration::from_secs(5), "the second connection did not reuse approval");
            thread::sleep(Duration::from_millis(10));
        }
        client.decide_pairing(server.identity().device_id, true).unwrap();
        first.join().unwrap().unwrap();
        second.join().unwrap().unwrap();
        assert_eq!(server.events().iter().filter(|event| requested(event)).count(), 1);
        assert_eq!(client.events().iter().filter(|event| requested(event)).count(), 1);
        forget_node(&server);
        forget_node(&client);
    }

    #[test]
    fn folder_arrives_with_relative_paths() {
        let server = temp_node("folder-s", true);
        let port = server.start().unwrap();
        let client = temp_node("folder-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let root = client.inner.config.data_dir.join("Album");
        std::fs::create_dir_all(root.join("empty")).unwrap();
        std::fs::create_dir_all(root.join("nested")).unwrap();
        std::fs::write(root.join("a.txt"), b"photo").unwrap();
        std::fs::write(root.join("nested").join("b.txt"), b"side").unwrap();
        client.send_file(id, &root).unwrap();
        let saved = &server.inner.config.save_dir;
        assert_eq!(std::fs::read(saved.join("Album").join("a.txt")).unwrap(), b"photo");
        assert_eq!(std::fs::read(saved.join("Album").join("nested").join("b.txt")).unwrap(), b"side");
        assert!(saved.join("Album").join("empty").is_dir());
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_photo_yields_the_link_so_a_file_can_start() {
        let server = Arc::new(temp_node("mix-s", true));
        server.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
        let port = server.start().unwrap();
        let client = temp_node("mix-c", true);
        client.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
        let client_id = client.identity().device_id;
        client.connect("127.0.0.1", port).unwrap();
        let started = Instant::now();
        while !server.peers().iter().any(|peer| peer.device_id == client_id) {
            if started.elapsed() > Duration::from_secs(2) {
                panic!("server did not see the client");
            }
            thread::sleep(Duration::from_millis(20));
        }
        let file = server.inner.config.data_dir.join("side.bin");
        std::fs::write(&file, vec![4u8; 8 * 1024 * 1024]).unwrap();
        let (started_tx, started_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let started_tx = Mutex::new(started_tx);
        let release_rx = Mutex::new(release_rx);
        let once = AtomicBool::new(false);
        server.set_event_hook(Some(Arc::new(move |event| {
            if !matches!(event, NexusEvent::TransferStarted { .. }) || once.swap(true, Ordering::Relaxed) {
                return;
            }
            let _ = started_tx.lock().unwrap_or_else(PoisonError::into_inner).send(());
            let _ = release_rx.lock().unwrap_or_else(PoisonError::into_inner).recv();
        })));
        let sending = Arc::clone(&server);
        let file_thread = thread::spawn(move || sending.send_file(client_id, &file));
        started_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        let photo = vec![5u8; 4 * 1024 * 1024];
        let pasting = Arc::clone(&server);
        let photo_thread = thread::spawn(move || pasting.send_clipboard_image(client_id, &photo));
        thread::sleep(Duration::from_millis(50));
        release_tx.send(()).unwrap();
        photo_thread.join().unwrap().unwrap();
        file_thread.join().unwrap().unwrap();
        // Sending returns once the bytes are out; the receiver may still be turning them into events.
        client.wait_for(Duration::from_secs(10), |event| matches!(event, NexusEvent::ClipboardImageReceived { .. })).unwrap();
        client.wait_for(Duration::from_secs(10), |event| matches!(event, NexusEvent::TransferCompleted { .. })).unwrap();
        let events = client.events();
        let photo_at = events.iter().position(|event| matches!(event, NexusEvent::ClipboardImageReceived { .. }));
        let done_at = events.iter().position(|event| matches!(event, NexusEvent::TransferCompleted { .. }));
        let progressed = events.iter().any(|event| matches!(event, NexusEvent::TransferProgress { bytes_done, .. } if *bytes_done > 0));
        assert!(progressed);
        assert!(photo_at.unwrap() < done_at.unwrap());
        assert_eq!(std::fs::read(client.inner.config.save_dir.join("side.bin")).unwrap().len(), 8 * 1024 * 1024);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn two_transfers_overlap() {
        let server = temp_node("many-s", true);
        let port = server.start().unwrap();
        let client = temp_node("many-c", true);
        let id = client.connect("127.0.0.1", port).unwrap();
        let first = client.inner.config.data_dir.join("one.bin");
        let second = client.inner.config.data_dir.join("two.bin");
        std::fs::write(&first, vec![1u8; 256 * 1024]).unwrap();
        std::fs::write(&second, b"two").unwrap();
        let client = Arc::new(client);
        let left = Arc::clone(&client);
        let right = Arc::clone(&client);
        let done = thread::scope(|scope| {
            let a = scope.spawn(move || left.send_file(id, &first));
            let b = scope.spawn(move || right.send_file(id, &second));
            (a.join().unwrap(), b.join().unwrap())
        });
        assert!(done.0.is_ok(), "{:?}", done.0);
        assert!(done.1.is_ok(), "{:?}", done.1);
        assert_eq!(std::fs::read(server.inner.config.save_dir.join("one.bin")).unwrap().len(), 256 * 1024);
        assert_eq!(std::fs::read(server.inner.config.save_dir.join("two.bin")).unwrap(), b"two");
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn trusted_device_status_comes_back() {
        let server = temp_node("status-s", true);
        server.set_capabilities(vec![Capability::FileTransfer, Capability::DeviceContext, Capability::Battery]);
        let port = server.start().unwrap();
        let (tx, rx) = mpsc::channel();
        server.set_event_hook(Some(Arc::new(move |event| {
            if let NexusEvent::DeviceStatusRequested { device_id } = event {
                let _ = tx.send(device_id);
            }
        })));
        let client = temp_node("status-c", true);
        client.set_capabilities(vec![Capability::FileTransfer, Capability::DeviceContext, Capability::Battery]);
        let id = client.connect("127.0.0.1", port).unwrap();
        client.request_device_status(id).unwrap();
        let requester = rx.recv_timeout(Duration::from_secs(5)).unwrap();
        server.reply_device_status(requester, "Mac14,6", "macOS 15.0.0", Some(87), "charging").unwrap();
        let event = client
            .wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::DeviceStatus { .. }))
            .unwrap();
        match event {
            NexusEvent::DeviceStatus { model, system, battery_state, battery_percent, .. } => {
                assert_eq!(model, "Mac14,6");
                assert_eq!(system, "macOS 15.0.0");
                assert_eq!(battery_state, "charging");
                assert_eq!(battery_percent, Some(87));
            }
            other => panic!("unexpected {other:?}"),
        }
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn untrusted_device_status_is_ignored() {
        let server = temp_node("status-stranger-s", true);
        server.set_capabilities(vec![Capability::FileTransfer, Capability::DeviceContext]);
        let port = server.start().unwrap();
        let client = temp_node("status-stranger-c", true);
        client.set_capabilities(vec![Capability::FileTransfer, Capability::DeviceContext]);
        let id = client.connect("127.0.0.1", port).unwrap();
        // Keep the link open to test a request processed after trust was removed but before disconnection.
        server.inner.trust.lock().unwrap().remove(client.identity().device_id);
        let tx = client.inner.links.lock().unwrap().get(&id).cloned().unwrap();
        let (ack, sent) = oneshot::channel();
        tx.send(Command::RequestDeviceStatus { ack }).unwrap();
        client.runtime.block_on(sent).unwrap().unwrap();
        // The pong confirms the server has processed the preceding status request on this link.
        client.ping(id).unwrap();
        assert!(!server.events().iter().any(|event| matches!(event, NexusEvent::DeviceStatusRequested { .. })));
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn a_feature_message_reaches_a_trusted_device() {
        let caps = vec![Capability::FileTransfer, Capability::Handoff, Capability::Contacts];
        let server = temp_node("feature-s", true);
        server.set_capabilities(caps.clone());
        let port = server.start().unwrap();
        let client = temp_node("feature-c", true);
        client.set_capabilities(caps);
        let id = client.connect("127.0.0.1", port).unwrap();
        let json = r#"{"feature":"handoff","kind":"open","url":"https://example.com/"}"#;
        client.send_feature(id, json).unwrap();
        let event = server
            .wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { .. }))
            .unwrap();
        match event {
            NexusEvent::FeatureReceived { device_id, feature, json: got } => {
                assert_eq!(device_id, client.identity().device_id);
                assert_eq!(feature, "handoff");
                assert_eq!(got, json);
            }
            other => panic!("unexpected {other:?}"),
        }
        // A request and its reply on the same session, with a capability newer than old cores.
        let ask = r#"{"feature":"contacts","kind":"list","requestId":"r1","offset":0,"limit":10}"#;
        client.send_feature(id, ask).unwrap();
        server.wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { feature, .. } if feature == "contacts")).unwrap();
        let reply = r#"{"feature":"contacts","kind":"items","requestId":"r1","total":0,"offset":0,"items":[]}"#;
        server.send_feature(client.identity().device_id, reply).unwrap();
        client.wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { json, .. } if json == reply)).unwrap();
        assert!(client.send_feature(id, r#"{"feature":"handoff","kind":"open","url":"file:///"}"#).is_err());
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn phone_extensions_need_both_devices_to_announce_them() {
        let base = vec![Capability::FileTransfer, Capability::Calls];
        let server = temp_node("phone-old-s", true);
        server.set_capabilities(base.clone());
        let port = server.start().unwrap();
        let client = temp_node("phone-old-c", true);
        client.set_capabilities(base);
        let id = client.connect("127.0.0.1", port).unwrap();
        let legacy = r#"{"feature":"calls","kind":"dial","requestId":"r","number":"123"}"#;
        client.send_feature(id, legacy).unwrap();
        server.wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { feature, .. } if feature == "calls")).unwrap();
        let state = r#"{"feature":"calls","kind":"state-request"}"#;
        assert!(matches!(client.send_feature(id, state), Err(NexusError::Unsupported)));
        client.set_capabilities(vec![Capability::FileTransfer, Capability::Calls, Capability::CallsRemote]);
        assert!(matches!(client.send_feature(id, state), Err(NexusError::Unsupported)));
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn handoff_written_before_a_short_lived_sender_closes() {
        let caps = vec![Capability::FileTransfer, Capability::Handoff];
        let server = temp_node("handoff-write-s", true);
        server.set_capabilities(caps.clone());
        let port = server.start().unwrap();
        let client = temp_node("handoff-write-c", true);
        client.set_capabilities(caps);
        let id = client.connect("127.0.0.1", port).unwrap();
        let json = r#"{"feature":"handoff","kind":"open","url":"https://example.com/"}"#;
        assert!(client.write_handoff(id, r#"{"feature":"handoff","kind":"open","url":"file:///"}"#).is_err());
        client.write_handoff(id, json).unwrap();
        let data_dir = client.inner.config.data_dir.clone();
        drop(client);
        server.wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { json: got, .. } if got == json)).unwrap();
        let _ = std::fs::remove_dir_all(&data_dir);
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
    }

    /// A phone answers a computer's thumbnail request with many full-size thumbnails at once, on the
    /// computer's own connection. Every one of them arrives.
    #[test]
    fn a_burst_of_full_size_thumbnails_all_arrive() {
        let caps = vec![Capability::FileTransfer, Capability::Photos];
        let phone = temp_node("thumbs-phone", true);
        phone.set_capabilities(caps.clone());
        let port = phone.start().unwrap();
        let computer = temp_node("thumbs-computer", true);
        computer.set_capabilities(caps);
        let id = computer.connect("127.0.0.1", port).unwrap();
        let ask = r#"{"feature":"photos","kind":"thumbs","requestId":"r1","ids":["A/L0/001"]}"#;
        computer.send_feature(id, ask).unwrap();
        phone.wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { feature, .. } if feature == "photos")).unwrap();
        let jpeg = "A/".repeat(53_336 / 2);
        for index in 0..24 {
            let json = format!(r#"{{"feature":"photos","kind":"thumb","requestId":"r1","id":"A/L0/{index:03}","jpeg":"{jpeg}"}}"#);
            phone.send_feature(computer.identity().device_id, &json).unwrap();
        }
        let mut got = 0;
        while got < 24 {
            computer
                .wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { feature, .. } if feature == "photos"))
                .unwrap();
            got += 1;
        }
        let _ = std::fs::remove_dir_all(&phone.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&computer.inner.config.data_dir);
    }

    #[test]
    fn remote_input_arrives_in_order_on_the_existing_session() {
        let caps = vec![Capability::FileTransfer, Capability::RemoteInput];
        let host = temp_node("input-host", true);
        host.set_capabilities(caps.clone());
        let port = host.start().unwrap();
        let phone = temp_node("input-phone", true);
        phone.set_capabilities(caps);
        let id = phone.connect("127.0.0.1", port).unwrap();
        let events = [
            r#"{"feature":"remote-input","kind":"button","button":"middle","down":true}"#,
            r#"{"feature":"remote-input","kind":"move","dx":3,"dy":-1}"#,
            r#"{"feature":"remote-input","kind":"release"}"#,
        ];
        phone.send_feature(id, events[0]).unwrap();
        phone.write_input(id, events[1]).unwrap();
        phone.write_input(id, events[2]).unwrap();
        assert!(phone.write_input(id, r#"{"feature":"device-control","kind":"command","action":"lock"}"#).is_err());
        let mut received = Vec::new();
        host.wait_for(Duration::from_secs(5), |event| {
            if let NexusEvent::FeatureReceived { json, .. } = event {
                received.push(json.clone());
            }
            received.len() == events.len()
        }).unwrap();
        assert_eq!(received, events);
        phone.inner.links.lock().unwrap().remove(&id);
        assert!(phone.send_feature(id, events[0]).is_err());
        assert!(phone.write_input(id, events[1]).is_err());
        let _ = std::fs::remove_dir_all(&host.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&phone.inner.config.data_dir);
    }

    #[test]
    fn a_peer_without_the_feature_gets_no_frame_and_the_session_lives() {
        let server = temp_node("feature-old-s", true);
        server.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard]);
        let port = server.start().unwrap();
        let client = temp_node("feature-old-c", true);
        client.set_capabilities(vec![Capability::FileTransfer, Capability::Clipboard, Capability::Notifications, Capability::RemoteInput]);
        let id = client.connect("127.0.0.1", port).unwrap();
        let post = r#"{"feature":"notifications","kind":"post","id":"n","app":"Nexus","title":"Hi","body":"","time":1}"#;
        assert!(matches!(client.send_feature(id, post), Err(NexusError::Unsupported)));
        let movement = r#"{"feature":"remote-input","kind":"move","dx":1,"dy":1}"#;
        assert!(matches!(client.send_feature(id, movement), Err(NexusError::Unsupported)));
        client.send_clipboard(id, "still here").unwrap();
        server.wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::ClipboardReceived { .. })).unwrap();
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    #[test]
    fn an_untrusted_feature_message_is_ignored() {
        let caps = vec![Capability::FileTransfer, Capability::DeviceControl];
        let server = temp_node("feature-stranger-s", true);
        server.set_capabilities(caps.clone());
        let port = server.start().unwrap();
        let client = temp_node("feature-stranger-c", true);
        client.set_capabilities(caps);
        let id = client.connect("127.0.0.1", port).unwrap();
        // Auto-accept is only for the initial setup. A retry is allowed to
        // reconnect, but it must not silently pair the two nodes again.
        server.set_auto_accept_pairing(false);
        client.set_auto_accept_pairing(false);
        server.remove_trust(client.identity().device_id).unwrap();
        // Removing trust closes the session, so the send may already find it gone; either way nothing may arrive.
        let _ = client.send_feature(id, r#"{"feature":"device-control","kind":"command","action":"lock"}"#);
        let err = server.wait_for(Duration::from_millis(500), |event| matches!(event, NexusEvent::FeatureReceived { .. }));
        assert!(matches!(err, Err(NexusError::Timeout)), "{err:?}");
        let _ = std::fs::remove_dir_all(&server.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&client.inner.config.data_dir);
    }

    /// A slow link brings the stream's first message after the server stopped waiting for it. The
    /// connection still becomes the stream instead of a file session that drops it as unexpected.
    #[test]
    fn a_late_stream_open_still_plays() {
        session::LATE_STREAM_OPEN_MS.store(400, std::sync::atomic::Ordering::SeqCst);
        let caps = vec![Capability::FileTransfer, Capability::MediaStreaming];
        let computer = temp_node("late-stream-computer", true);
        computer.set_capabilities(caps.clone());
        let port = computer.start().unwrap();
        let (tx, rx) = mpsc::channel();
        computer.set_media_hook(Some(Arc::new(move |notice| {
            let _ = tx.send(notice);
        })));
        let phone = temp_node("late-stream-phone", true);
        phone.set_capabilities(caps);
        phone.connect("127.0.0.1", port).unwrap();
        phone.open_stream("127.0.0.1", port, 44_100, 2).unwrap();
        phone.send_stream(7, vec![1u8; 8_000]).unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut heard = None;
        while heard.is_none() && Instant::now() < deadline {
            if let Ok(MediaNotice::StreamAudio { timestamp_us, bytes }) = rx.recv_timeout(Duration::from_millis(200)) {
                heard = Some((timestamp_us, bytes.len()));
            }
        }
        session::LATE_STREAM_OPEN_MS.store(0, std::sync::atomic::Ordering::SeqCst);
        assert_eq!(heard, Some((7, 8_000)));
        phone.stop_stream();
        let _ = std::fs::remove_dir_all(&phone.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&computer.inner.config.data_dir);
    }

    /// The iPhone's broadcast extension opens the sound stream under the phone's identity and announces
    /// only file transfer and sound. The computer keeps what the phone's app announced, so notifications
    /// and the other feature messages still go to the phone while its sound plays.
    #[test]
    fn a_sound_stream_from_a_helper_keeps_the_phone_features() {
        let computer = temp_node("helper-stream-computer", true);
        computer.set_capabilities(vec![Capability::FileTransfer, Capability::MediaStreaming, Capability::Notifications]);
        let port = computer.start().unwrap();
        let (tx, rx) = mpsc::channel();
        computer.set_media_hook(Some(Arc::new(move |notice| {
            let _ = tx.send(notice);
        })));
        let phone = temp_node("helper-stream-phone", true);
        phone.set_capabilities(vec![Capability::FileTransfer, Capability::MediaStreaming, Capability::Notifications]);
        phone.connect("127.0.0.1", port).unwrap();
        let id = phone.identity().device_id;
        // The computer files the phone once the phone's presence key arrives, right after the answer.
        let start = Instant::now();
        while computer.features(id).is_err() && start.elapsed() < Duration::from_secs(5) {
            thread::sleep(Duration::from_millis(10));
        }
        assert!(computer.features(id).unwrap().iter().any(|name| name == "notifications"));

        let mut config = NodeConfig::new(&phone.inner.config.data_dir, "helper-stream-phone");
        config.auto_accept_pairing = true;
        config.save_dir = phone.inner.config.data_dir.join("helper-in");
        let helper = NexusNode::open(config).unwrap();
        assert_eq!(helper.identity().device_id, id);
        helper.set_capabilities(vec![Capability::FileTransfer, Capability::MediaStreaming]);
        helper.open_stream("127.0.0.1", port, 48_000, 2).unwrap();
        helper.send_stream(1, vec![0u8; 1_920]).unwrap();
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut heard = false;
        while !heard && Instant::now() < deadline {
            heard = matches!(rx.recv_timeout(Duration::from_millis(200)), Ok(MediaNotice::StreamAudio { .. }));
        }
        assert!(heard, "the helper's sound plays");
        assert!(computer.features(id).unwrap().iter().any(|name| name == "notifications"), "the phone still shares notifications");
        let post = r#"{"feature":"notifications","kind":"post","id":"n","app":"Nexus","title":"Hi","body":"","time":1}"#;
        computer.send_feature(id, post).unwrap();
        phone.wait_for(Duration::from_secs(5), |event| matches!(event, NexusEvent::FeatureReceived { feature, .. } if feature == "notifications")).unwrap();
        helper.stop_stream();
        let _ = std::fs::remove_dir_all(&phone.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&computer.inner.config.data_dir);
    }

    /// The opener sends and the other end plays, whichever is the phone: a Mac playing its sound on an
    /// iPhone, and an iPhone's screen broadcast playing on a Mac, are the same exchange.
    #[test]
    fn a_computer_plays_its_sound_on_a_phone() {
        let caps = vec![Capability::FileTransfer, Capability::MediaStreaming];
        let phone = temp_node("stream-phone", true);
        phone.set_capabilities(caps.clone());
        let port = phone.start().unwrap();
        let (tx, rx) = mpsc::channel();
        phone.set_media_hook(Some(Arc::new(move |notice| {
            let _ = tx.send(notice);
        })));
        let computer = temp_node("stream-computer", true);
        computer.set_capabilities(caps);
        computer.connect("127.0.0.1", port).unwrap();
        computer.open_stream("127.0.0.1", port, 48_000, 2).unwrap();
        let block = vec![7u8; 96_000];
        computer.send_stream(42, block.clone()).unwrap();
        let mut opened = false;
        let mut heard = None;
        let deadline = Instant::now() + Duration::from_secs(5);
        while heard.is_none() && Instant::now() < deadline {
            match rx.recv_timeout(Duration::from_millis(200)) {
                Ok(MediaNotice::StreamOpened { sample_rate, channels, .. }) => {
                    assert_eq!((sample_rate, channels), (48_000, 2));
                    opened = true;
                }
                Ok(MediaNotice::StreamAudio { timestamp_us, bytes }) => heard = Some((timestamp_us, bytes)),
                _ => {}
            }
        }
        assert!(opened);
        assert_eq!(heard, Some((42, block)));
        phone.stop_stream();
        let deadline = Instant::now() + Duration::from_secs(5);
        let mut stopped = false;
        while !stopped && Instant::now() < deadline {
            stopped = matches!(rx.recv_timeout(Duration::from_millis(200)), Ok(MediaNotice::StreamStopped { .. }));
        }
        assert!(stopped);
        let _ = std::fs::remove_dir_all(&phone.inner.config.data_dir);
        let _ = std::fs::remove_dir_all(&computer.inner.config.data_dir);
    }
}
