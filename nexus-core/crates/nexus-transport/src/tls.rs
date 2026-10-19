use std::net::{Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use nexus_protocol::{Frame, FrameReader};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::server::danger::{ClientCertVerified, ClientCertVerifier};
use rustls::{DigitallySignedStruct, DistinguishedName, SignatureScheme};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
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
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(err)) => Err(TransportError::Io(err.to_string())),
        Err(_) => Err(TransportError::Timeout),
    }
}

/// An exit node owns the default route. A computer on the same Wi-Fi with no
/// mesh address is only reachable on the physical interface, so the socket is
/// pinned there before the tunnel can swallow it.
async fn connect_on_lan(addr: SocketAddr) -> Option<Result<TcpStream, TransportError>> {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        let SocketAddr::V4(dest) = addr else {
            return None;
        };
        let (name, source) = lan_interface(*dest.ip())?;
        let socket = match tokio::net::TcpSocket::new_v4() {
            Ok(socket) => socket,
            Err(err) => return Some(Err(TransportError::Io(err.to_string()))),
        };
        if let Err(err) = pin_to_interface(&socket, &name) {
            return Some(Err(TransportError::Io(err.to_string())));
        }
        if let Err(err) = socket.bind(SocketAddr::new(source.into(), 0)) {
            return Some(Err(TransportError::Io(err.to_string())));
        }
        return Some(connect_default_socket(socket, addr).await);
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    {
        let _ = addr;
        None
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
async fn connect_default_socket(socket: tokio::net::TcpSocket, addr: SocketAddr) -> Result<TcpStream, TransportError> {
    match tokio::time::timeout(Duration::from_secs(2), socket.connect(addr)).await {
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(err)) => Err(TransportError::Io(err.to_string())),
        Err(_) => Err(TransportError::Timeout),
    }
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn pin_to_interface(socket: &tokio::net::TcpSocket, name: &str) -> std::io::Result<()> {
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

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn lan_interface(dest: Ipv4Addr) -> Option<(String, Ipv4Addr)> {
    let list = if_addrs::get_if_addrs().ok()?;
    let nics: Vec<Nic> = list
        .into_iter()
        .filter_map(|iface| {
            let if_addrs::IfAddr::V4(addr) = iface.addr else {
                return None;
            };
            Some(Nic { name: iface.name, addr: addr.ip, mask: addr.netmask })
        })
        .collect();
    lan_bind_target(dest, &nics)
}

struct Nic {
    name: String,
    addr: Ipv4Addr,
    mask: Ipv4Addr,
}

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

fn physical_nic(name: &str) -> bool {
    let rest = name.strip_prefix("en").unwrap_or("");
    !rest.is_empty() && rest.chars().all(|c| c.is_ascii_digit())
}

fn same_net(dest: Ipv4Addr, addr: Ipv4Addr, mask: Ipv4Addr) -> bool {
    let mask = u32::from(mask);
    mask != 0 && (u32::from(dest) & mask) == (u32::from(addr) & mask)
}

#[derive(Debug)]
struct RecordedCert {
    slot: Arc<Mutex<Option<Vec<u8>>>>,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl RecordedCert {
    fn store(&self, cert: &CertificateDer<'_>) {
        *self.slot.lock().expect("cert slot") = Some(cert.as_ref().to_vec());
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
    pub key_pkcs8: Vec<u8>,
}

enum Role {
    Client(tokio_rustls::client::TlsStream<TcpStream>),
    Server(tokio_rustls::server::TlsStream<TcpStream>),
}

/// Keeps a frame buffer for the life of the connection. A single TCP read can contain two frames.
pub struct TlsLink {
    role: Role,
    reader: FrameReader,
    last_wait: Duration,
    last_reads: u32,
    last_bytes: usize,
}

impl TlsLink {
    fn client(stream: tokio_rustls::client::TlsStream<TcpStream>) -> Self {
        Self {
            role: Role::Client(stream),
            reader: FrameReader::default(),
            last_wait: Duration::ZERO,
            last_reads: 0,
            last_bytes: 0,
        }
    }

    fn server(stream: tokio_rustls::server::TlsStream<TcpStream>) -> Self {
        Self {
            role: Role::Server(stream),
            reader: FrameReader::default(),
            last_wait: Duration::ZERO,
            last_reads: 0,
            last_bytes: 0,
        }
    }

    /// A delayed acknowledgement holds the tail of a frame on the sender, so
    /// frames captured 16 ms apart arrive in one clump. Prompt acknowledgements
    /// and no Nagle let each frame leave on its own. Returns 0 when the prompt
    /// acknowledgement setting is applied.
    pub fn low_latency(&self) -> i32 {
        let stream = match &self.role {
            Role::Client(stream) => stream.get_ref().0,
            Role::Server(stream) => stream.get_ref().0,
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

    /// How long the socket blocked to finish the protocol frame just read.
    /// Zero means the frame was already sitting in the buffer from an earlier read.
    pub fn last_wait(&self) -> Duration {
        self.last_wait
    }

    pub fn last_reads(&self) -> u32 {
        self.last_reads
    }

    pub fn last_bytes(&self) -> usize {
        self.last_bytes
    }

    pub async fn write_raw(&mut self, bytes: &[u8]) -> Result<(), TransportError> {
        self.write_all(bytes).await
    }

    pub async fn write_frame(&mut self, frame: Frame) -> Result<(), TransportError> {
        let bytes = nexus_protocol::encode_frame(&frame)?;
        self.write_all(&bytes).await
    }

    pub async fn read_frame(&mut self) -> Result<Frame, TransportError> {
        let mut buf = [0u8; 16 * 1024];
        self.last_wait = Duration::ZERO;
        self.last_reads = 0;
        self.last_bytes = 0;
        loop {
            if let Some(frame) = self.reader.next_frame()? {
                return Ok(frame);
            }
            let started = std::time::Instant::now();
            let n = self.read(&mut buf).await?;
            self.last_wait += started.elapsed();
            self.last_reads = self.last_reads.saturating_add(1);
            if n > self.last_bytes {
                self.last_bytes = n;
            }
            if n == 0 {
                return Err(TransportError::Io("connection closed".into()));
            }
            self.reader.push(&buf[..n]);
        }
    }

    /// `Ok(None)` means the idle time passed and no complete frame arrived.
    /// Bytes already read stay in the buffer, so a later read continues the same frame.
    pub async fn read_frame_for(&mut self, idle: std::time::Duration) -> Result<Option<Frame>, TransportError> {
        let mut buf = [0u8; 16 * 1024];
        loop {
            if let Some(frame) = self.reader.next_frame()? {
                return Ok(Some(frame));
            }
            match tokio::time::timeout(idle, self.read(&mut buf)).await {
                Err(_) => return Ok(None),
                Ok(Err(err)) => return Err(err),
                Ok(Ok(0)) => return Err(TransportError::Io("connection closed".into())),
                Ok(Ok(n)) => self.reader.push(&buf[..n]),
            }
        }
    }

    async fn write_all(&mut self, bytes: &[u8]) -> Result<(), TransportError> {
        match &mut self.role {
            Role::Client(stream) => stream.write_all(bytes).await.map_err(|e| TransportError::Io(e.to_string()))?,
            Role::Server(stream) => stream.write_all(bytes).await.map_err(|e| TransportError::Io(e.to_string()))?,
        }
        match &mut self.role {
            Role::Client(stream) => stream.flush().await.map_err(|e| TransportError::Io(e.to_string())),
            Role::Server(stream) => stream.flush().await.map_err(|e| TransportError::Io(e.to_string())),
        }
    }

    async fn read(&mut self, buf: &mut [u8]) -> Result<usize, TransportError> {
        match &mut self.role {
            Role::Client(stream) => stream.read(buf).await.map_err(|e| TransportError::Io(e.to_string())),
            Role::Server(stream) => stream.read(buf).await.map_err(|e| TransportError::Io(e.to_string())),
        }
    }
}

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
    Arc::new(rustls::crypto::ring::default_provider())
}

fn configs(material: &TlsMaterial, slot: Arc<Mutex<Option<Vec<u8>>>>) -> Result<(rustls::ClientConfig, rustls::ServerConfig), TransportError> {
    let provider = provider();
    let cert = CertificateDer::from(material.cert_der.clone());
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(material.key_pkcs8.clone()));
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

    pub async fn accept(&mut self) -> Result<(TlsLink, [u8; 32]), TransportError> {
        let listener = self.listener.as_mut().ok_or_else(|| TransportError::Io("not listening".into()))?;
        let (stream, _) = listener.accept().await.map_err(|e| TransportError::Io(e.to_string()))?;
        self.accept_stream(stream).await
    }

    pub async fn connect(&self, addr: SocketAddr) -> Result<(TlsLink, [u8; 32]), TransportError> {
        let stream = connect_within(addr).await?;
        self.connect_stream(stream).await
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
        Ok((TlsLink::client(link), fp))
    }

    pub async fn accept_stream(&self, stream: TcpStream) -> Result<(TlsLink, [u8; 32]), TransportError> {
        let slot = Arc::new(Mutex::new(None));
        let (_, server) = configs(&self.material, slot.clone())?;
        let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(server));
        let link = acceptor.accept(stream).await.map_err(|e| TransportError::Io(e.to_string()))?;
        let fp = cert_fingerprint(link.get_ref().1.peer_certificates())?;
        let _ = slot;
        Ok((TlsLink::server(link), fp))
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
        let dest: Ipv4Addr = "100.105.132.34".parse().unwrap();
        assert_eq!(lan_bind_target(dest, &nics), None);
    }

    #[test]
    fn tunnel_address_is_not_a_wifi_pin() {
        let nics = [nic("utun4", "192.168.1.173", "255.255.255.0")];
        let dest: Ipv4Addr = "192.168.1.20".parse().unwrap();
        assert_eq!(lan_bind_target(dest, &nics), None);
    }
}
