use std::net::SocketAddr;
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
    match tokio::time::timeout(Duration::from_secs(2), TcpStream::connect(addr)).await {
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(err)) => Err(TransportError::Io(err.to_string())),
        Err(_) => Err(TransportError::Timeout),
    }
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
}

impl TlsLink {
    fn client(stream: tokio_rustls::client::TlsStream<TcpStream>) -> Self {
        Self {
            role: Role::Client(stream),
            reader: FrameReader::default(),
        }
    }

    fn server(stream: tokio_rustls::server::TlsStream<TcpStream>) -> Self {
        Self {
            role: Role::Server(stream),
            reader: FrameReader::default(),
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
        let mut buf = [0u8; 16 * 1024];
        loop {
            if let Some(frame) = self.reader.next_frame()? {
                return Ok(frame);
            }
            let n = self.read(&mut buf).await?;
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
