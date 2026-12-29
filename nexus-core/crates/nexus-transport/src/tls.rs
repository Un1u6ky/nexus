#[cfg(any(test, target_os = "macos", target_os = "ios", target_os = "windows"))]
use std::net::Ipv4Addr;
use std::net::SocketAddr;
use std::pin::Pin;
use std::sync::{Arc, Mutex, PoisonError};
use std::task::Poll;
use std::time::Duration;

use nexus_protocol::{Frame, FrameReader};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::server::danger::{ClientCertVerified, ClientCertVerifier};
use rustls::{DigitallySignedStruct, DistinguishedName, SignatureScheme};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt, ReadBuf};
use tokio::net::{TcpListener, TcpStream};

use crate::TransportError;

pub fn fingerprint(der: &[u8]) -> [u8; 32] {
    Sha256::digest(der).into()
}

/// A missing route used to wait for the system timeout, so the next address
/// and the rest of the app sat idle for most of a minute.
async fn connect_within(addr: SocketAddr) -> Result<TcpStream, TransportError> {
    if let Some(Ok(stream)) = connect_on_lan(addr).await {
        return Ok(stream);
    }
    // The pinned attempt can be refused locally while the normal route still
    // reaches a peer, so a failure here is not the final answer.
    connect_default(addr).await
}

async fn connect_default(addr: SocketAddr) -> Result<TcpStream, TransportError> {
        match tokio::time::timeout(Duration::from_secs(2), TcpStream::connect(addr)).await {
        Ok(Ok(stream)) => {
            widen(&stream);
            Ok(stream)
        }
        Ok(Err(err)) => Err(TransportError::Io(err.to_string())),
        Err(_) => Err(TransportError::Timeout),
    }
}

/// An exit node owns the default route. A computer on the same Wi-Fi with no
/// mesh address is only reachable on the physical interface, so the socket is
/// pinned there before the tunnel can swallow it.
async fn connect_on_lan(addr: SocketAddr) -> Option<Result<TcpStream, TransportError>> {
    #[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
    {
        let SocketAddr::V4(dest) = addr else {
            return None;
        };
        let (name, source, index) = lan_interface(*dest.ip())?;
        let socket = match tokio::net::TcpSocket::new_v4() {
            Ok(socket) => socket,
            Err(err) => return Some(Err(TransportError::Io(err.to_string()))),
        };
        if let Err(err) = pin_to_interface(&socket, &name, index) {
            return Some(Err(TransportError::Io(err.to_string())));
        }
        if let Err(err) = socket.bind(SocketAddr::new(source.into(), 0)) {
            return Some(Err(TransportError::Io(err.to_string())));
        }
        widen_socket(&socket);
        return Some(connect_default_socket(socket, addr).await);
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios", target_os = "windows")))]
    {
        let _ = addr;
        None
    }
}

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
async fn connect_default_socket(socket: tokio::net::TcpSocket, addr: SocketAddr) -> Result<TcpStream, TransportError> {
    match tokio::time::timeout(Duration::from_secs(2), socket.connect(addr)).await {
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(err)) => Err(TransportError::Io(err.to_string())),
        Err(_) => Err(TransportError::Timeout),
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn pin_to_interface(socket: &tokio::net::TcpSocket, name: &str, _index: Option<u32>) -> std::io::Result<()> {
    use std::os::fd::AsRawFd;

    let c_name = std::ffi::CString::new(name).map_err(|err| std::io::Error::new(std::io::ErrorKind::InvalidInput, err))?;
    let index = unsafe { libc::if_nametoindex(c_name.as_ptr()) };
    if index == 0 {
        return Err(std::io::Error::last_os_error());
    }
    let index = index as libc::c_int;
    let rc = unsafe {
        libc::setsockopt(
            socket.as_raw_fd(),
            libc::IPPROTO_IP,
            libc::IP_BOUND_IF,
            &index as *const libc::c_int as *const libc::c_void,
            std::mem::size_of::<libc::c_int>() as libc::socklen_t,
        )
    };
    if rc != 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

/// The index is already the adapter's IPv4 interface index. Winsock wants it
/// in network order so an exit node cannot take the SYN off this NIC.
#[cfg(windows)]
fn pin_to_interface(socket: &tokio::net::TcpSocket, _name: &str, index: Option<u32>) -> std::io::Result<()> {
    use std::os::windows::io::AsRawSocket;

    let Some(index) = index else {
        return Ok(());
    };
    const IPPROTO_IP: i32 = 0;
    const IP_UNICAST_IF: i32 = 31;
    let value = index.to_be();
    let rc = unsafe {
        setsockopt(
            socket.as_raw_socket(),
            IPPROTO_IP,
            IP_UNICAST_IF,
            &value as *const u32 as *const u8,
            std::mem::size_of::<u32>() as i32,
        )
    };
    if rc != 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(windows)]
#[link(name = "ws2_32")]
extern "system" {
    fn setsockopt(
        s: std::os::windows::raw::SOCKET,
        level: i32,
        optname: i32,
        optval: *const u8,
        optlen: i32,
    ) -> i32;
}

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
fn lan_interface(dest: Ipv4Addr) -> Option<(String, Ipv4Addr, Option<u32>)> {
    let list = if_addrs::get_if_addrs().ok()?;
    let nics: Vec<Nic> = list
        .iter()
        .filter_map(|iface| {
            let if_addrs::IfAddr::V4(ref addr) = iface.addr else {
                return None;
            };
            Some(Nic { name: iface.name.clone(), addr: addr.ip, mask: addr.netmask })
        })
        .collect();
    let (name, source) = lan_bind_target(dest, &nics)?;
    let index = list
        .iter()
        .find(|iface| iface.name == name && matches!(iface.addr, if_addrs::IfAddr::V4(ref addr) if addr.ip == source))
        .and_then(|iface| iface.index);
    Some((name, source, index))
}

#[cfg(any(test, target_os = "macos", target_os = "ios", target_os = "windows"))]
struct Nic {
    name: String,
    addr: Ipv4Addr,
    mask: Ipv4Addr,
}

#[cfg(any(test, target_os = "macos", target_os = "ios", target_os = "windows"))]
fn lan_bind_target(dest: Ipv4Addr, nics: &[Nic]) -> Option<(String, Ipv4Addr)> {
    if dest.is_loopback() || dest.is_link_local() || dest.is_unspecified() || dest.is_multicast() || dest.is_broadcast() {
        return None;
    }
    let mut found: Vec<&Nic> = nics
        .iter()
        .filter(|nic| physical_nic(&nic.name) && same_net(dest, nic.addr, nic.mask))
        .collect();
    found.sort_by_key(|nic| if nic.name == "en0" { 0 } else { 1 });
    found.first().map(|nic| (nic.name.clone(), nic.addr))
}

#[cfg(any(test, target_os = "macos", target_os = "ios", target_os = "windows"))]
fn physical_nic(name: &str) -> bool {
    if name.is_empty() || virtual_nic(name) {
        return false;
    }
    let rest = name.strip_prefix("en").unwrap_or("");
    if !rest.is_empty() && rest.chars().all(|c| c.is_ascii_digit()) {
        return true;
    }
    let lower = name.to_ascii_lowercase();
    // Windows names its adapters freely ("Ethernet 2", a brand name): any adapter that is not virtual counts there.
    lower.starts_with("ethernet") || lower.starts_with("wi-fi") || lower.starts_with("wifi") || lower.starts_with("wlan") || cfg!(windows)
}

#[cfg(any(test, target_os = "macos", target_os = "ios", target_os = "windows"))]
fn virtual_nic(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    const NEEDLES: &[&str] = &[
        "utun", "wintun", "tun", "tap", "tailscale", "wireguard", "vethernet", "hyper-v", "wsl", "docker", "bluetooth",
        "loopback", "nordlynx",
    ];
    NEEDLES.iter().any(|needle| name.contains(needle))
}

#[cfg(any(test, target_os = "macos", target_os = "ios", target_os = "windows"))]
fn same_net(dest: Ipv4Addr, addr: Ipv4Addr, mask: Ipv4Addr) -> bool {
    let mask = u32::from(mask);
    mask != 0 && (u32::from(dest) & mask) == (u32::from(addr) & mask)
}

/// The default window is one 64 KB chunk. On Wi-Fi that is about 1.6 MB/s,
/// and a delayed acknowledgement drops it to tens of KB/s.
const SOCKET_BUFFER: i32 = 4 * 1024 * 1024;

/// A connection that says nothing for this long is asked by the system whether the other end is still there.
const KEEPALIVE_IDLE_SECS: i32 = 15;
/// Seconds between those questions, and how many go unanswered before the connection is closed:
/// a device that slept, left the Wi-Fi, or lost power is gone from the list within about half a minute.
const KEEPALIVE_INTERVAL_SECS: i32 = 5;
const KEEPALIVE_PROBES: i32 = 3;

/// A write that cannot hand its bytes to the system for this long means the other side stopped reading.
pub const WRITE_TIMEOUT: Duration = Duration::from_secs(30);

fn widen(stream: &TcpStream) {
    let _ = stream.set_nodelay(true);
    #[cfg(windows)]
    unsafe {
        use std::os::windows::io::AsRawSocket;
        set_socket_buffers(stream.as_raw_socket());
        set_keepalive(stream.as_raw_socket());
    }
    #[cfg(unix)]
    unsafe {
        use std::os::fd::AsRawFd;
        set_socket_buffers(stream.as_raw_fd());
        set_keepalive(stream.as_raw_fd());
    }
}

#[cfg(any(target_os = "macos", target_os = "ios", target_os = "windows"))]
fn widen_socket(socket: &tokio::net::TcpSocket) {
    let _ = socket.set_nodelay(true);
    #[cfg(windows)]
    unsafe {
        use std::os::windows::io::AsRawSocket;
        set_socket_buffers(socket.as_raw_socket());
        set_keepalive(socket.as_raw_socket());
    }
    #[cfg(unix)]
    unsafe {
        use std::os::fd::AsRawFd;
        set_socket_buffers(socket.as_raw_fd());
        set_keepalive(socket.as_raw_fd());
    }
}

#[cfg(windows)]
unsafe fn set_keepalive(socket: std::os::windows::raw::SOCKET) {
    const SOL_SOCKET: i32 = 0xffff;
    const SO_KEEPALIVE: i32 = 0x0008;
    const IPPROTO_TCP: i32 = 6;
    const TCP_KEEPIDLE: i32 = 3;
    const TCP_KEEPCNT: i32 = 16;
    const TCP_KEEPINTVL: i32 = 17;
    let on: i32 = 1;
    let _ = setsockopt(socket, SOL_SOCKET, SO_KEEPALIVE, &on as *const i32 as *const u8, 4);
    let _ = setsockopt(socket, IPPROTO_TCP, TCP_KEEPIDLE, &KEEPALIVE_IDLE_SECS as *const i32 as *const u8, 4);
    let _ = setsockopt(socket, IPPROTO_TCP, TCP_KEEPINTVL, &KEEPALIVE_INTERVAL_SECS as *const i32 as *const u8, 4);
    let _ = setsockopt(socket, IPPROTO_TCP, TCP_KEEPCNT, &KEEPALIVE_PROBES as *const i32 as *const u8, 4);
}

#[cfg(unix)]
unsafe fn set_keepalive(socket: std::os::fd::RawFd) {
    let len = std::mem::size_of::<i32>() as libc::socklen_t;
    let int = |value: &i32| value as *const i32 as *const libc::c_void;
    let on: i32 = 1;
    let _ = libc::setsockopt(socket, libc::SOL_SOCKET, libc::SO_KEEPALIVE, int(&on), len);
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    let _ = libc::setsockopt(socket, libc::IPPROTO_TCP, libc::TCP_KEEPALIVE, int(&KEEPALIVE_IDLE_SECS), len);
    #[cfg(any(target_os = "linux", target_os = "android"))]
    {
        let _ = libc::setsockopt(socket, libc::IPPROTO_TCP, libc::TCP_KEEPIDLE, int(&KEEPALIVE_IDLE_SECS), len);
        // Bytes the other side never acknowledges close the connection too, not only silence.
        let unacked_ms: i32 = (KEEPALIVE_IDLE_SECS + KEEPALIVE_INTERVAL_SECS * KEEPALIVE_PROBES) * 1000;
        let _ = libc::setsockopt(socket, libc::IPPROTO_TCP, libc::TCP_USER_TIMEOUT, int(&unacked_ms), len);
    }
    let _ = libc::setsockopt(socket, libc::IPPROTO_TCP, libc::TCP_KEEPINTVL, int(&KEEPALIVE_INTERVAL_SECS), len);
    let _ = libc::setsockopt(socket, libc::IPPROTO_TCP, libc::TCP_KEEPCNT, int(&KEEPALIVE_PROBES), len);
}

#[cfg(windows)]
unsafe fn set_socket_buffers(socket: std::os::windows::raw::SOCKET) {
    const SOL_SOCKET: i32 = 0xffff;
    const SO_SNDBUF: i32 = 0x1001;
    const SO_RCVBUF: i32 = 0x1002;
    let _ = setsockopt(socket, SOL_SOCKET, SO_SNDBUF, &SOCKET_BUFFER as *const i32 as *const u8, 4);
    let _ = setsockopt(socket, SOL_SOCKET, SO_RCVBUF, &SOCKET_BUFFER as *const i32 as *const u8, 4);
}

#[cfg(unix)]
unsafe fn set_socket_buffers(socket: std::os::fd::RawFd) {
    let len = std::mem::size_of::<i32>() as libc::socklen_t;
    let _ = libc::setsockopt(socket, libc::SOL_SOCKET, libc::SO_SNDBUF, &SOCKET_BUFFER as *const i32 as *const libc::c_void, len);
    let _ = libc::setsockopt(socket, libc::SOL_SOCKET, libc::SO_RCVBUF, &SOCKET_BUFFER as *const i32 as *const libc::c_void, len);
}

#[derive(Debug)]
struct RecordedCert {
    slot: Arc<Mutex<Option<Vec<u8>>>>,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl RecordedCert {
    fn store(&self, cert: &CertificateDer<'_>) {
        *self.slot.lock().unwrap_or_else(PoisonError::into_inner) = Some(cert.as_ref().to_vec());
    }
}

impl ServerCertVerifier for RecordedCert {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        self.store(end_entity);
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(&self, _: &[u8], _: &CertificateDer<'_>, _: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        Err(rustls::Error::PeerIncompatible(rustls::PeerIncompatible::ServerDoesNotSupportTls12Or13))
    }

    fn verify_tls13_signature(&self, message: &[u8], cert: &CertificateDer<'_>, dss: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }
}

impl ClientCertVerifier for RecordedCert {
    fn verify_client_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _now: UnixTime,
    ) -> Result<ClientCertVerified, rustls::Error> {
        self.store(end_entity);
        Ok(ClientCertVerified::assertion())
    }

    fn verify_tls12_signature(&self, _: &[u8], _: &CertificateDer<'_>, _: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        Err(rustls::Error::PeerIncompatible(rustls::PeerIncompatible::ServerDoesNotSupportTls12Or13))
    }

    fn verify_tls13_signature(&self, message: &[u8], cert: &CertificateDer<'_>, dss: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(message, cert, dss, &self.provider.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider.signature_verification_algorithms.supported_schemes()
    }

    fn root_hint_subjects(&self) -> &[DistinguishedName] {
        &[]
    }
}

pub struct TlsMaterial {
    pub cert_der: Vec<u8>,
    /// The private key, wiped from memory when the material goes away.
    pub key_pkcs8: zeroize::Zeroizing<Vec<u8>>,
}

enum Role {
    Radio(tokio_rustls::TlsStream<tokio::io::DuplexStream>),
    Client(tokio_rustls::client::TlsStream<TcpStream>),
    Server(tokio_rustls::server::TlsStream<TcpStream>),
}

/// Keeps a frame buffer for the life of the connection. A single TCP read can contain two frames.
pub struct TlsLink {
    role: Role,
    reader: FrameReader,
    // Keep scratch space out of the nested async reads that run on FFI callers' stacks.
    read_buffer: Box<[u8]>,
    write_timeout: Duration,
}

impl TlsLink {
    fn new(role: Role) -> Self {
        Self {
            role,
            reader: FrameReader::default(),
            read_buffer: vec![0; 16 * 1024].into_boxed_slice(),
            write_timeout: WRITE_TIMEOUT,
        }
    }

    /// Bind signed Direct HELLO nonces to this exact TLS connection.
    pub fn direct_exporter(&self, context: &[u8]) -> Result<[u8; 32], TransportError> {
        let label = b"EXPORTER-Nexus-Direct-v1";
        let result = match &self.role {
            Role::Client(stream) => stream.get_ref().1.export_keying_material([0; 32], label, Some(context)),
            Role::Server(stream) => stream.get_ref().1.export_keying_material([0; 32], label, Some(context)),
            Role::Radio(tokio_rustls::TlsStream::Client(stream)) => stream.get_ref().1.export_keying_material([0; 32], label, Some(context)),
            Role::Radio(tokio_rustls::TlsStream::Server(stream)) => stream.get_ref().1.export_keying_material([0; 32], label, Some(context)),
        };
        result.map_err(|e| TransportError::Io(e.to_string()))
    }

    /// How long one write may wait for the other side to read. Tests shorten it.
    pub fn set_write_timeout(&mut self, timeout: Duration) {
        self.write_timeout = timeout;
    }

    /// A delayed acknowledgement holds the tail of a frame on the sender, so
    /// frames captured 16 ms apart arrive in one clump. Prompt acknowledgements
    /// and no Nagle let each frame leave on its own. Returns 0 when the prompt
    /// acknowledgement setting is applied.
    pub fn low_latency(&self) -> i32 {
        let stream = match &self.role {
            Role::Client(stream) => stream.get_ref().0,
            Role::Server(stream) => stream.get_ref().0,
            Role::Radio(_) => return 0,
        };
        let _ = stream.set_nodelay(true);
        #[cfg(windows)]
        {
            return prompt_acks(stream);
        }
        #[cfg(not(windows))]
        {
            let _ = stream;
            0
        }
    }

    pub async fn write_raw(&mut self, bytes: &[u8]) -> Result<(), TransportError> {
        self.write_all(bytes).await
    }

    pub async fn write_frame(&mut self, frame: Frame) -> Result<(), TransportError> {
        let bytes = nexus_protocol::encode_frame(&frame)?;
        self.write_all(&bytes).await
    }

    pub async fn read_frame(&mut self) -> Result<Frame, TransportError> {
        loop {
            if let Some(frame) = self.reader.next_frame()? {
                return Ok(frame);
            }
            let n = Self::read(&mut self.role, &mut self.read_buffer).await?;
            if n == 0 {
                return Err(TransportError::Io("connection closed".into()));
            }
            self.reader.push(&self.read_buffer[..n]);
        }
    }

    /// `Ok(None)` means the idle time passed and no complete frame arrived.
    /// Bytes already read stay in the buffer, so a later read continues the same frame.
    pub async fn read_frame_for(&mut self, idle: std::time::Duration) -> Result<Option<Frame>, TransportError> {
        loop {
            if let Some(frame) = self.reader.next_frame()? {
                return Ok(Some(frame));
            }
            if idle.is_zero() {
                return self.read_if_ready().await;
            }
            match tokio::time::timeout(idle, Self::read(&mut self.role, &mut self.read_buffer)).await {
                Err(_) => return Ok(None),
                Ok(Err(err)) => return Err(err),
                Ok(Ok(0)) => return Err(TransportError::Io("connection closed".into())),
                Ok(Ok(n)) => self.reader.push(&self.read_buffer[..n]),
            }
        }
    }

    /// One poll. A zero timer used to return before the runtime looked at the socket,
    /// and a timed-out read could leave the cancel frame inside the TLS buffer where
    /// a later peek of the kernel socket would not see it.
    async fn read_if_ready(&mut self) -> Result<Option<Frame>, TransportError> {
        let n = std::future::poll_fn(|cx| {
            let mut read_buf = ReadBuf::new(&mut self.read_buffer);
            let poll = match &mut self.role {
                Role::Client(stream) => Pin::new(stream).poll_read(cx, &mut read_buf),
                Role::Server(stream) => Pin::new(stream).poll_read(cx, &mut read_buf),
                Role::Radio(stream) => Pin::new(stream).poll_read(cx, &mut read_buf),
            };
            match poll {
                Poll::Pending => Poll::Ready(Ok(None)),
                Poll::Ready(Err(err)) => Poll::Ready(Err(TransportError::Io(err.to_string()))),
                Poll::Ready(Ok(())) => Poll::Ready(Ok(Some(read_buf.filled().len()))),
            }
        })
        .await?;
        let Some(n) = n else {
            return Ok(None);
        };
        if n == 0 {
            return Err(TransportError::Io("connection closed".into()));
        }
        self.reader.push(&self.read_buffer[..n]);
        Ok(self.reader.next_frame()?)
    }

    /// A peer that stopped reading (a frozen app, a half-open socket) used to hold this write, and every command
    /// queued behind it, until the system gave up on the connection hours later.
    async fn write_all(&mut self, bytes: &[u8]) -> Result<(), TransportError> {
        let limit = self.write_timeout;
        match tokio::time::timeout(limit, self.write_now(bytes)).await {
            Ok(result) => result,
            Err(_) => Err(TransportError::Io(STALLED_WRITE.into())),
        }
    }

    async fn write_now(&mut self, bytes: &[u8]) -> Result<(), TransportError> {
        match &mut self.role {
            Role::Client(stream) => stream.write_all(bytes).await.map_err(|e| TransportError::Io(e.to_string()))?,
            Role::Server(stream) => stream.write_all(bytes).await.map_err(|e| TransportError::Io(e.to_string()))?,
            Role::Radio(stream) => stream.write_all(bytes).await.map_err(|e| TransportError::Io(e.to_string()))?,
        }
        match &mut self.role {
            Role::Client(stream) => stream.flush().await.map_err(|e| TransportError::Io(e.to_string())),
            Role::Server(stream) => stream.flush().await.map_err(|e| TransportError::Io(e.to_string())),
            Role::Radio(stream) => stream.flush().await.map_err(|e| TransportError::Io(e.to_string())),
        }
    }

    #[cfg(all(test, unix))]
    fn keepalive_on(&self) -> bool {
        use std::os::fd::AsRawFd;
        let stream = match &self.role {
            Role::Client(stream) => stream.get_ref().0,
            Role::Server(stream) => stream.get_ref().0,
            Role::Radio(_) => return false,
        };
        let mut value: i32 = 0;
        let mut len = std::mem::size_of::<i32>() as libc::socklen_t;
        let rc = unsafe {
            libc::getsockopt(stream.as_raw_fd(), libc::SOL_SOCKET, libc::SO_KEEPALIVE, &mut value as *mut i32 as *mut libc::c_void, &mut len)
        };
        rc == 0 && value != 0
    }

    async fn read(role: &mut Role, buf: &mut [u8]) -> Result<usize, TransportError> {
        match role {
            Role::Client(stream) => stream.read(buf).await.map_err(|e| TransportError::Io(e.to_string())),
            Role::Server(stream) => stream.read(buf).await.map_err(|e| TransportError::Io(e.to_string())),
            Role::Radio(stream) => stream.read(buf).await.map_err(|e| TransportError::Io(e.to_string())),
        }
    }
}

/// What a write reports when the other side stopped reading. It reads as a closed connection to the session.
pub const STALLED_WRITE: &str = "connection closed: the other device stopped reading";

#[cfg(windows)]
fn prompt_acks(stream: &TcpStream) -> i32 {
    use std::os::windows::io::AsRawSocket;
    set_ack_frequency(stream.as_raw_socket() as usize)
}

#[cfg(windows)]
fn set_ack_frequency(socket: usize) -> i32 {
    const SIO_TCP_SET_ACK_FREQUENCY: u32 = 0x9800_0017;
    let frequency: u32 = 1;
    let mut returned = 0u32;
    unsafe {
        WSAIoctl(
            socket,
            SIO_TCP_SET_ACK_FREQUENCY,
            &frequency as *const u32 as *const u8,
            4,
            std::ptr::null_mut(),
            0,
            &mut returned,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    }
}

#[cfg(windows)]
#[link(name = "ws2_32")]
extern "system" {
    fn WSAIoctl(
        socket: usize,
        control: u32,
        input: *const u8,
        input_len: u32,
        output: *mut u8,
        output_len: u32,
        returned: *mut u32,
        overlapped: *mut u8,
        completion: *mut u8,
    ) -> i32;
}

fn provider() -> Arc<rustls::crypto::CryptoProvider> {
    // Keep the explicit ring provider for all targets. Rustls deprecated its
    // constructor because ring has no post-quantum key exchange.
    #[allow(deprecated)]
    let provider = rustls::crypto::ring::default_provider();
    Arc::new(provider)
}

fn configs(material: &TlsMaterial, slot: Arc<Mutex<Option<Vec<u8>>>>) -> Result<(rustls::ClientConfig, rustls::ServerConfig), TransportError> {
    let provider = provider();
    let cert = CertificateDer::from(material.cert_der.clone());
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(material.key_pkcs8.to_vec()));
    let client = rustls::ClientConfig::builder_with_provider(provider.clone())
        .with_protocol_versions(&[&rustls::version::TLS13])
        .map_err(|e| TransportError::Io(e.to_string()))?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(RecordedCert {
            slot: slot.clone(),
            provider: provider.clone(),
        }))
        .with_client_auth_cert(vec![cert.clone()], key.clone_key())
        .map_err(|e| TransportError::Io(e.to_string()))?;
    let server = rustls::ServerConfig::builder_with_provider(provider.clone())
        .with_protocol_versions(&[&rustls::version::TLS13])
        .map_err(|e| TransportError::Io(e.to_string()))?
        .with_client_cert_verifier(Arc::new(RecordedCert { slot, provider }))
        .with_single_cert(vec![cert], key)
        .map_err(|e| TransportError::Io(e.to_string()))?;
    Ok((client, server))
}

pub struct TlsTransport {
    material: TlsMaterial,
    listener: Option<TcpListener>,
}

impl TlsTransport {
    pub fn new(material: TlsMaterial) -> Self {
        Self { material, listener: None }
    }

    pub async fn bind(&mut self, addr: SocketAddr) -> Result<u16, TransportError> {
        let listener = TcpListener::bind(addr).await.map_err(|e| TransportError::Io(e.to_string()))?;
        let port = listener.local_addr().map_err(|e| TransportError::Io(e.to_string()))?.port();
        self.listener = Some(listener);
        Ok(port)
    }

    /// Close the listening socket and open the same port again. iOS invalidates
    /// the descriptor while the app is suspended, and the accept task otherwise
    /// stays on that dead socket.
    pub async fn rebind(&mut self, addr: SocketAddr) -> Result<u16, TransportError> {
        self.listener = None;
        let mut last = TransportError::Io("not listening".into());
        for attempt in 0..5 {
            match self.bind(addr).await {
                Ok(port) => return Ok(port),
                Err(err) => {
                    last = err;
                    if attempt + 1 < 5 {
                        tokio::time::sleep(Duration::from_millis(40 * (attempt as u64 + 1))).await;
                    }
                }
            }
        }
        Err(last)
    }

    /// Takes the next TCP connection only. The TLS handshake runs apart (`accept_stream`), so a peer that
    /// connects and then says nothing does not hold up the connections behind it.
    pub async fn accept_tcp(&mut self) -> Result<TcpStream, TransportError> {
        let listener = self.listener.as_mut().ok_or_else(|| TransportError::Io("not listening".into()))?;
        let (stream, _) = listener.accept().await.map_err(|e| TransportError::Io(e.to_string()))?;
        widen(&stream);
        Ok(stream)
    }

    pub async fn connect(&self, addr: SocketAddr) -> Result<(TlsLink, [u8; 32]), TransportError> {
        let stream = connect_within(addr).await?;
        self.connect_stream(stream).await
    }

    /// A bounded duplex pipe lets the platform drive a pairing handshake over GATT.
    pub async fn pair_over_radio(&self, pipe: tokio::io::DuplexStream, outgoing: bool) -> Result<(TlsLink, [u8; 32]), TransportError> {
        let (client, server) = configs(&self.material, Arc::new(Mutex::new(None)))?;
        let stream = if outgoing {
            let name = ServerName::try_from("nexus").map_err(|e| TransportError::Io(e.to_string()))?;
            tokio_rustls::TlsStream::Client(tokio_rustls::TlsConnector::from(Arc::new(client))
                .connect(name, pipe).await.map_err(|e| TransportError::Io(e.to_string()))?)
        } else {
            tokio_rustls::TlsStream::Server(tokio_rustls::TlsAcceptor::from(Arc::new(server))
                .accept(pipe).await.map_err(|e| TransportError::Io(e.to_string()))?)
        };
        let fp = cert_fingerprint(stream.get_ref().1.peer_certificates())?;
        Ok((TlsLink::new(Role::Radio(stream)), fp))
    }

    /// A Direct connection must not fall back to a VPN or another interface.
    pub async fn connect_bound(&self, local: std::net::Ipv4Addr, addr: SocketAddr, network: u64) -> Result<(TlsLink, [u8; 32]), TransportError> {
        // DHCP can complete before the group owner finishes binding its listener.
        // Retry only TCP setup, never a TLS or identity failure.
        let mut retries = [150, 300, 600, 1200, 2000].into_iter();
        loop {
            match Self::bound_socket(local, addr, network).await {
                Ok(stream) => return self.connect_stream(stream).await,
                Err(err) if matches!(err.kind(), std::io::ErrorKind::ConnectionRefused
                    | std::io::ErrorKind::AddrNotAvailable | std::io::ErrorKind::TimedOut
                    | std::io::ErrorKind::NetworkUnreachable | std::io::ErrorKind::HostUnreachable) => {
                    let Some(delay) = retries.next() else { return Err(TransportError::Io(err.to_string())) };
                    tokio::time::sleep(Duration::from_millis(delay)).await;
                }
                Err(err) => return Err(TransportError::Io(err.to_string())),
            }
        }
    }

    async fn bound_socket(local: std::net::Ipv4Addr, addr: SocketAddr, network: u64) -> std::io::Result<TcpStream> {
        let socket = tokio::net::TcpSocket::new_v4()?;
        // A WifiNetworkSpecifier reservation can coexist with the default
        // network, even on the same subnet. Bind each new socket before connect.
        #[cfg(target_os = "android")]
        if network != 0 {
            use std::os::fd::AsRawFd;
            #[link(name = "android")]
            unsafe extern "C" {
                fn android_setsocknetwork(network: u64, fd: i32) -> i32;
            }
            // SAFETY: the descriptor is owned by socket throughout this call;
            // the network is an opaque handle from Android's Network callback.
            if unsafe { android_setsocknetwork(network, socket.as_raw_fd()) } != 0 {
                return Err(std::io::Error::last_os_error());
            }
        }
        #[cfg(not(target_os = "android"))]
        debug_assert_eq!(network, 0);
        #[cfg(any(target_os = "macos", target_os = "ios", windows))]
        if !local.is_loopback() {
            let interface = if_addrs::get_if_addrs()?.into_iter().find(|nic| nic.ip() == local)
                .ok_or(std::io::ErrorKind::AddrNotAvailable)?;
            pin_to_interface(&socket, &interface.name, interface.index)?;
        }
        socket.bind(SocketAddr::new(local.into(), 0))?;
        let stream = tokio::time::timeout(Duration::from_secs(3), socket.connect(addr)).await
            .map_err(|_| std::io::ErrorKind::TimedOut)??;
        widen(&stream);
        Ok(stream)
    }

    pub async fn connect_stream(&self, stream: TcpStream) -> Result<(TlsLink, [u8; 32]), TransportError> {
        let slot = Arc::new(Mutex::new(None));
        let (client, _) = configs(&self.material, slot.clone())?;
        let connector = tokio_rustls::TlsConnector::from(Arc::new(client));
        let link = connector
            .connect(ServerName::try_from("nexus").map_err(|e| TransportError::Io(e.to_string()))?, stream)
            .await
            .map_err(|e| TransportError::Io(e.to_string()))?;
        let fp = cert_fingerprint(link.get_ref().1.peer_certificates())?;
        let _ = slot;
        Ok((TlsLink::new(Role::Client(link)), fp))
    }

    pub async fn accept_stream(&self, stream: TcpStream) -> Result<(TlsLink, [u8; 32]), TransportError> {
        let slot = Arc::new(Mutex::new(None));
        let (_, server) = configs(&self.material, slot.clone())?;
        let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(server));
        let link = acceptor.accept(stream).await.map_err(|e| TransportError::Io(e.to_string()))?;
        let fp = cert_fingerprint(link.get_ref().1.peer_certificates())?;
        let _ = slot;
        Ok((TlsLink::new(Role::Server(link)), fp))
    }
}

fn cert_fingerprint(certs: Option<&[CertificateDer<'_>]>) -> Result<[u8; 32], TransportError> {
    certs
        .and_then(|list| list.first())
        .map(|der| fingerprint(der.as_ref()))
        .ok_or_else(|| TransportError::Io("missing peer certificate".into()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn nic(name: &str, addr: &str, mask: &str) -> Nic {
        Nic {
            name: name.into(),
            addr: addr.parse().unwrap(),
            mask: mask.parse().unwrap(),
        }
    }

    fn material(pair: &rcgen::KeyPair, cert: &rcgen::Certificate) -> TlsMaterial {
        TlsMaterial { cert_der: cert.der().to_vec(), key_pkcs8: zeroize::Zeroizing::new(pair.serialize_der()) }
    }

    async fn connected_pair() -> (TlsLink, TlsLink) {
        let pair = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256).unwrap();
        let cert = rcgen::CertificateParams::new(vec!["nexus".into()]).unwrap().self_signed(&pair).unwrap();
        let mut server = TlsTransport::new(material(&pair, &cert));
        let port = server.bind("127.0.0.1:0".parse().unwrap()).await.unwrap();
        let accept = tokio::spawn(async move {
            let tcp = server.accept_tcp().await.unwrap();
            let (link, _) = server.accept_stream(tcp).await.unwrap();
            (server, link)
        });
        let client = TlsTransport::new(material(&pair, &cert));
        let (link, _) = client.connect(SocketAddr::new(Ipv4Addr::LOCALHOST.into(), port)).await.unwrap();
        let (_server, held) = accept.await.unwrap();
        (link, held)
    }

    #[tokio::test]
    async fn frame_reads_keep_scratch_space_off_the_stack() {
        let (mut link, _) = connected_pair().await;
        // The 16 KiB scratch space must not be copied into every read future or into the link itself.
        assert!(std::mem::size_of_val(&link) < 16 * 1024);
        assert!(std::mem::size_of_val(&link.read_frame()) < 4 * 1024);
        assert!(std::mem::size_of_val(&link.read_frame_for(Duration::from_secs(1))) < 4 * 1024);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_peer_that_stops_reading_ends_the_write_and_silence_is_watched() {
        // The other side holds its end open and never reads.
        let (mut link, held) = connected_pair().await;
        #[cfg(unix)]
        {
            assert!(link.keepalive_on(), "the dialing side asks the system to watch a silent connection");
            assert!(held.keepalive_on(), "so does the accepting side");
        }
        link.set_write_timeout(Duration::from_millis(300));
        let started = std::time::Instant::now();
        let block = vec![7u8; 1024 * 1024];
        let err = loop {
            match link.write_raw(&block).await {
                Ok(()) => assert!(started.elapsed() < Duration::from_secs(20), "the writes never stalled"),
                Err(err) => break err,
            }
        };
        assert!(err.to_string().contains("connection closed"), "{err}");
        drop(held);
    }

    #[test]
    fn same_wifi_pins_to_that_interface() {
        let nics = [
            nic("utun3", "100.64.1.5", "255.192.0.0"),
            nic("en0", "192.168.1.173", "255.255.255.0"),
            nic("en1", "10.0.0.4", "255.255.255.0"),
        ];
        let dest: Ipv4Addr = "192.168.1.20".parse().unwrap();
        assert_eq!(lan_bind_target(dest, &nics), Some(("en0".into(), "192.168.1.173".parse().unwrap())));
    }

    #[test]
    fn mesh_address_stays_on_the_tunnel() {
        let nics = [nic("en0", "192.168.1.173", "255.255.255.0")];
        let dest: Ipv4Addr = "100.70.0.12".parse().unwrap();
        assert_eq!(lan_bind_target(dest, &nics), None);
    }

    #[test]
    fn tunnel_address_is_not_a_wifi_pin() {
        let nics = [nic("utun4", "192.168.1.173", "255.255.255.0")];
        let dest: Ipv4Addr = "192.168.1.20".parse().unwrap();
        assert_eq!(lan_bind_target(dest, &nics), None);
    }

    #[test]
    fn ethernet_and_wifi_pick_the_shared_subnet() {
        let nics = [
            nic("Ethernet", "192.168.1.10", "255.255.255.0"),
            nic("Wi-Fi", "10.0.0.5", "255.255.255.0"),
            nic("Tailscale", "100.64.1.8", "255.255.255.255"),
        ];
        let dest: Ipv4Addr = "10.0.0.20".parse().unwrap();
        assert_eq!(lan_bind_target(dest, &nics), Some(("Wi-Fi".into(), "10.0.0.5".parse().unwrap())));
    }
}
