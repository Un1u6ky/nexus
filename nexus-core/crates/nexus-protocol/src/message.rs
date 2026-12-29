use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::error::ProtocolError;
use crate::frame::{self, ty, Frame};

fn json<T: Serialize>(value: &T) -> Result<Vec<u8>, ProtocolError> {
    serde_json::to_vec(value).map_err(|_| ProtocolError::Malformed)
}

fn from_json<T: for<'de> Deserialize<'de>>(bytes: &[u8]) -> Result<T, ProtocolError> {
    serde_json::from_slice(bytes).map_err(|_| ProtocolError::Malformed)
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct HelloBody {
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub revocation_sync: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub block_visibility: bool,
    pub device_id: Uuid,
    pub device_name: String,
    pub platform: String,
    pub platform_version: String,
    pub protocol_version: u8,
    pub capabilities: Vec<String>,
    pub public_key: String,
    pub nonce: String,
    pub certificate_fingerprint: String,
    pub signature: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DeviceInfoBody {
    pub device_id: Uuid,
    pub device_name: String,
    pub platform: String,
    pub platform_version: String,
    pub protocol_version: u8,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DeviceStatusRequestBody {}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DeviceStatusBody {
    pub model: String,
    pub system: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub battery_percent: Option<u8>,
    pub battery_state: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CapabilitiesBody {
    pub device_id: Uuid,
    pub capabilities: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PairRequestBody {
    pub device_id: Uuid,
    pub nonce: String,
    pub signature: String,
    /// SHA-256 over the client's pairing-code nonce, sent before it sees the server's. Empty from an older client.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub commitment: String,
    /// The client only wants to send files and does not ask to pair. A device that does not trust it answers with
    /// `guest` instead of asking its person to pair; an older device ignores this and asks to pair as before.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub files_only: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PairCodeBody {
    pub nonce: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PresenceKeyBody {
    pub key: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PairResponseBody {
    pub device_id: Uuid,
    pub accepted: bool,
    pub nonce: String,
    pub signature: String,
    /// The server's presence key, only in an accepted response. The client answers with its own.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub presence: String,
    /// With `accepted` false, to a `files_only` request: the connection goes on untrusted, for files only, and
    /// each transfer asks the person here.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub guest: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PingBody {
    pub nonce: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ErrorBody {
    pub code: String,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TrustRevokeBody {
    pub device_id: Uuid,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub request: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub visibility: Option<BlockVisibility>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum BlockVisibility {
    Hidden { announcement: Uuid, next: Uuid },
    Released,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FileTransferRequestBody {
    pub transfer_id: Uuid,
    pub file_count: u32,
    pub total_bytes: u64,
    /// Set when the files were dragged across the screen edge with Shared pointer.
    /// The receiver keeps them apart and starts a drag with them under its cursor.
    /// Older peers leave the field out and older receivers ignore it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub drag_id: Option<Uuid>,
    /// The sender can continue a single file after a connection loss.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub resume: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FileMetadataBody {
    pub transfer_id: Uuid,
    pub file_index: u32,
    pub filename: String,
    pub size: u64,
    pub mime_type: String,
    pub sha256: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileChunk {
    pub transfer_id: Uuid,
    pub file_index: u32,
    pub offset: u64,
    pub data: Vec<u8>,
}

impl FileChunk {
    pub fn encode(&self) -> Result<Vec<u8>, ProtocolError> {
        if self.data.len() > frame::MAX_CHUNK_DATA as usize {
            return Err(ProtocolError::TooLarge);
        }
        let mut out = Vec::with_capacity(32 + self.data.len());
        out.extend_from_slice(self.transfer_id.as_bytes());
        out.extend_from_slice(&self.file_index.to_be_bytes());
        out.extend_from_slice(&self.offset.to_be_bytes());
        out.extend_from_slice(&(self.data.len() as u32).to_be_bytes());
        out.extend_from_slice(&self.data);
        Ok(out)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, ProtocolError> {
        if bytes.len() < 32 {
            return Err(ProtocolError::Malformed);
        }
        let transfer_id = Uuid::from_bytes(bytes[0..16].try_into().unwrap());
        let file_index = u32::from_be_bytes(bytes[16..20].try_into().unwrap());
        let offset = u64::from_be_bytes(bytes[20..28].try_into().unwrap());
        let len = u32::from_be_bytes(bytes[28..32].try_into().unwrap()) as usize;
        if bytes.len() != 32 + len || len > frame::MAX_CHUNK_DATA as usize {
            return Err(ProtocolError::Malformed);
        }
        Ok(Self {
            transfer_id,
            file_index,
            offset,
            data: bytes[32..].to_vec(),
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardTextBody {
    pub text: String,
    /// Byte offset of this piece. Absent when the whole copy fits in one frame.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub offset: Option<u64>,
    /// Byte length of the whole copy. Absent when the whole copy fits in one frame.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
}

/// One piece of a PNG. The header is 32 bytes: id, offset, total. The rest is PNG bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClipboardImageChunk {
    pub id: Uuid,
    pub offset: u64,
    pub total: u64,
    pub data: Vec<u8>,
}

impl ClipboardImageChunk {
    pub fn encode(&self) -> Result<Vec<u8>, ProtocolError> {
        if self.data.len() > frame::MAX_CHUNK_DATA as usize {
            return Err(ProtocolError::TooLarge);
        }
        let mut out = Vec::with_capacity(32 + self.data.len());
        out.extend_from_slice(self.id.as_bytes());
        out.extend_from_slice(&self.offset.to_be_bytes());
        out.extend_from_slice(&self.total.to_be_bytes());
        out.extend_from_slice(&self.data);
        Ok(out)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, ProtocolError> {
        if bytes.len() < 32 || bytes.len() > 32 + frame::MAX_CHUNK_DATA as usize {
            return Err(ProtocolError::Malformed);
        }
        let id = Uuid::from_bytes(bytes[0..16].try_into().unwrap());
        let offset = u64::from_be_bytes(bytes[16..24].try_into().unwrap());
        let total = u64::from_be_bytes(bytes[24..32].try_into().unwrap());
        Ok(Self {
            id,
            offset,
            total,
            data: bytes[32..].to_vec(),
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct MediaOpenBody {
    pub version: u8,
    pub video: bool,
    pub audio: bool,
    pub max_width: u16,
    pub max_height: u16,
    pub max_fps: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct MediaReadyBody {
    pub width: u16,
    pub height: u16,
    pub fps: u16,
    pub sample_rate: u32,
    pub channels: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct MediaStopBody {
    pub reason: String,
}

/// Opens a sound stream from a computer to a phone. PCM, Int16, little-endian, interleaved.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct StreamOpenBody {
    pub version: u8,
    pub sample_rate: u32,
    pub channels: u16,
}

/// One piece of an encoded video access unit or a PCM block.
/// Header is 14 bytes: timestamp, flags, part index, part count.
pub const MEDIA_KEYFRAME: u16 = 1;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaSample {
    pub timestamp_us: u64,
    pub flags: u16,
    pub index: u16,
    pub count: u16,
    pub data: Vec<u8>,
}

impl MediaSample {
    pub fn split(timestamp_us: u64, flags: u16, data: &[u8]) -> Result<Vec<Self>, ProtocolError> {
        let chunk = frame::MAX_CHUNK_DATA as usize;
        if data.is_empty() {
            return Ok(vec![Self {
                timestamp_us,
                flags,
                index: 0,
                count: 1,
                data: Vec::new(),
            }]);
        }
        let count = u16::try_from(data.len().div_ceil(chunk)).map_err(|_| ProtocolError::TooLarge)?;
        if count > MAX_MEDIA_PARTS {
            return Err(ProtocolError::TooLarge);
        }
        let mut parts = Vec::with_capacity(count as usize);
        for (index, piece) in data.chunks(chunk).enumerate() {
            parts.push(Self {
                timestamp_us,
                flags,
                index: index as u16,
                count,
                data: piece.to_vec(),
            });
        }
        Ok(parts)
    }

    pub fn encode(&self) -> Result<Vec<u8>, ProtocolError> {
        if self.data.len() > frame::MAX_CHUNK_DATA as usize || self.count == 0 || self.index >= self.count {
            return Err(ProtocolError::TooLarge);
        }
        let mut out = Vec::with_capacity(14 + self.data.len());
        out.extend_from_slice(&self.timestamp_us.to_be_bytes());
        out.extend_from_slice(&self.flags.to_be_bytes());
        out.extend_from_slice(&self.index.to_be_bytes());
        out.extend_from_slice(&self.count.to_be_bytes());
        out.extend_from_slice(&self.data);
        Ok(out)
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, ProtocolError> {
        if bytes.len() < 14 || bytes.len() > 14 + frame::MAX_CHUNK_DATA as usize {
            return Err(ProtocolError::Malformed);
        }
        let timestamp_us = u64::from_be_bytes(bytes[0..8].try_into().unwrap());
        let flags = u16::from_be_bytes(bytes[8..10].try_into().unwrap());
        let index = u16::from_be_bytes(bytes[10..12].try_into().unwrap());
        let count = u16::from_be_bytes(bytes[12..14].try_into().unwrap());
        if count == 0 || index >= count || count > MAX_MEDIA_PARTS {
            return Err(ProtocolError::Malformed);
        }
        Ok(Self {
            timestamp_us,
            flags,
            index,
            count,
            data: bytes[14..].to_vec(),
        })
    }
}

/// The most parts one camera frame or sound block may have: 4 MiB. A phone's keyframe is well under that,
/// and a trusted device could otherwise make the receiver hold up to 4 GiB for one frame.
pub const MAX_MEDIA_PARTS: u16 = 64;

/// Collects the parts of one access unit. A newer timestamp drops an unfinished one.
#[derive(Debug, Default)]
pub struct MediaAssembler {
    timestamp_us: u64,
    count: u16,
    parts: Vec<Option<Vec<u8>>>,
}

#[allow(dead_code)]
impl MediaAssembler {
    pub fn push(&mut self, sample: MediaSample) -> Option<(u64, u16, Vec<u8>)> {
        if sample.count == 0 || sample.index >= sample.count || sample.count > MAX_MEDIA_PARTS {
            return None;
        }
        if self.count != sample.count || self.timestamp_us != sample.timestamp_us || self.parts.len() != sample.count as usize {
            self.timestamp_us = sample.timestamp_us;
            self.count = sample.count;
            self.parts = vec![None; sample.count as usize];
        }
        self.parts[sample.index as usize] = Some(sample.data);
        if self.parts.iter().any(|part| part.is_none()) {
            return None;
        }
        let mut data = Vec::new();
        for part in self.parts.drain(..) {
            data.extend(part.unwrap_or_default());
        }
        self.count = 0;
        Some((sample.timestamp_us, sample.flags, data))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FileTransferCompleteBody {
    pub transfer_id: Uuid,
    pub sha256: String,
    /// On an accept of a resumable transfer: bytes already held for each file.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub resume_offsets: Vec<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProtocolMessage {
    Hello(HelloBody),
    DeviceInfo(DeviceInfoBody),
    Capabilities(CapabilitiesBody),
    PairRequest(PairRequestBody),
    PairResponse(PairResponseBody),
    PairCode(PairCodeBody),
    PresenceKey(PresenceKeyBody),
    Ping(PingBody),
    Pong(PingBody),
    Error(ErrorBody),
    TrustRevoke(TrustRevokeBody),
    DeviceStatusRequest(DeviceStatusRequestBody),
    DeviceStatus(DeviceStatusBody),
    /// A signed Find device packet, sent raw. The receiver checks it like the Bluetooth one.
    Find(Vec<u8>),
    FileTransferRequest(FileTransferRequestBody),
    FileTransferAccept(FileTransferCompleteBody),
    FileTransferReject(ErrorBody),
    FileMetadata(FileMetadataBody),
    FileChunk(FileChunk),
    FileTransferComplete(FileTransferCompleteBody),
    FileTransferCancel(FileTransferCompleteBody),
    ClipboardText(ClipboardTextBody),
    ClipboardImage(ClipboardImageChunk),
    MediaOpen(MediaOpenBody),
    MediaReady(MediaReadyBody),
    MediaVideo(MediaSample),
    MediaAudio(MediaSample),
    MediaStop(MediaStopBody),
    /// A feature message. The bytes are JSON already checked by [`crate::check_feature`].
    Feature(Vec<u8>),
    StreamOpen(StreamOpenBody),
    StreamAudio(MediaSample),
    StreamStop(MediaStopBody),
}

impl ProtocolMessage {
    pub fn message_type(&self) -> u16 {
        match self {
            Self::Hello(_) => ty::HELLO,
            Self::DeviceInfo(_) => ty::DEVICE_INFO,
            Self::Capabilities(_) => ty::CAPABILITIES,
            Self::PairRequest(_) => ty::PAIR_REQUEST,
            Self::PairResponse(_) => ty::PAIR_RESPONSE,
            Self::PairCode(_) => ty::PAIR_CODE,
            Self::PresenceKey(_) => ty::PRESENCE_KEY,
            Self::Ping(_) => ty::PING,
            Self::Pong(_) => ty::PONG,
            Self::Error(_) => ty::ERROR,
            Self::TrustRevoke(_) => ty::TRUST_REVOKE,
            Self::DeviceStatusRequest(_) => ty::DEVICE_STATUS_REQUEST,
            Self::DeviceStatus(_) => ty::DEVICE_STATUS,
            Self::Find(_) => ty::FIND,
            Self::FileTransferRequest(_) => ty::FILE_TRANSFER_REQUEST,
            Self::FileTransferAccept(_) => ty::FILE_TRANSFER_ACCEPT,
            Self::FileTransferReject(_) => ty::FILE_TRANSFER_REJECT,
            Self::FileMetadata(_) => ty::FILE_METADATA,
            Self::FileChunk(_) => ty::FILE_CHUNK,
            Self::FileTransferComplete(_) => ty::FILE_TRANSFER_COMPLETE,
            Self::FileTransferCancel(_) => ty::FILE_TRANSFER_CANCEL,
            Self::ClipboardText(_) => ty::CLIPBOARD_TEXT,
            Self::ClipboardImage(_) => ty::CLIPBOARD_IMAGE,
            Self::MediaOpen(_) => ty::MEDIA_OPEN,
            Self::MediaReady(_) => ty::MEDIA_READY,
            Self::MediaVideo(_) => ty::MEDIA_VIDEO,
            Self::MediaAudio(_) => ty::MEDIA_AUDIO,
            Self::MediaStop(_) => ty::MEDIA_STOP,
            Self::Feature(_) => ty::FEATURE_MESSAGE,
            Self::StreamOpen(_) => ty::STREAM_OPEN,
            Self::StreamAudio(_) => ty::STREAM_AUDIO,
            Self::StreamStop(_) => ty::STREAM_STOP,
        }
    }
}

pub fn encode_message(message: &ProtocolMessage) -> Result<Vec<u8>, ProtocolError> {
    let payload = match message {
        ProtocolMessage::Hello(b) => json(b)?,
        ProtocolMessage::DeviceInfo(b) => json(b)?,
        ProtocolMessage::Capabilities(b) => json(b)?,
        ProtocolMessage::PairRequest(b) => json(b)?,
        ProtocolMessage::PairResponse(b) => json(b)?,
        ProtocolMessage::PairCode(b) => json(b)?,
        ProtocolMessage::PresenceKey(b) => json(b)?,
        ProtocolMessage::Ping(b) | ProtocolMessage::Pong(b) => json(b)?,
        ProtocolMessage::Error(b) | ProtocolMessage::FileTransferReject(b) => json(b)?,
        ProtocolMessage::TrustRevoke(b) => json(b)?,
        ProtocolMessage::DeviceStatusRequest(b) => json(b)?,
        ProtocolMessage::DeviceStatus(b) => json(b)?,
        ProtocolMessage::Find(b) => b.clone(),
        ProtocolMessage::FileTransferRequest(b) => json(b)?,
        ProtocolMessage::FileMetadata(b) => json(b)?,
        ProtocolMessage::FileChunk(b) => b.encode()?,
        ProtocolMessage::FileTransferAccept(b)
        | ProtocolMessage::FileTransferComplete(b)
        | ProtocolMessage::FileTransferCancel(b) => json(b)?,
        ProtocolMessage::ClipboardText(b) => json(b)?,
        ProtocolMessage::ClipboardImage(b) => b.encode()?,
        ProtocolMessage::MediaOpen(b) => json(b)?,
        ProtocolMessage::MediaReady(b) => json(b)?,
        ProtocolMessage::MediaVideo(b) | ProtocolMessage::MediaAudio(b) => b.encode()?,
        ProtocolMessage::MediaStop(b) => json(b)?,
        ProtocolMessage::Feature(b) => {
            crate::feature::check_feature(b)?;
            b.clone()
        }
        ProtocolMessage::StreamOpen(b) => json(b)?,
        ProtocolMessage::StreamAudio(b) => b.encode()?,
        ProtocolMessage::StreamStop(b) => json(b)?,
    };
    frame::encode_frame(&Frame {
        version: frame::VERSION,
        message_type: message.message_type(),
        flags: 0,
        payload,
    })
}

pub fn decode_message(frame: &Frame) -> Result<ProtocolMessage, ProtocolError> {
    let p = frame.payload.as_slice();
    Ok(match frame.message_type {
        ty::HELLO => ProtocolMessage::Hello(from_json(p)?),
        ty::DEVICE_INFO => ProtocolMessage::DeviceInfo(from_json(p)?),
        ty::CAPABILITIES => ProtocolMessage::Capabilities(from_json(p)?),
        ty::PAIR_REQUEST => ProtocolMessage::PairRequest(from_json(p)?),
        ty::PAIR_RESPONSE => ProtocolMessage::PairResponse(from_json(p)?),
        ty::PAIR_CODE => ProtocolMessage::PairCode(from_json(p)?),
        ty::PRESENCE_KEY => ProtocolMessage::PresenceKey(from_json(p)?),
        ty::PING => ProtocolMessage::Ping(from_json(p)?),
        ty::PONG => ProtocolMessage::Pong(from_json(p)?),
        ty::ERROR => ProtocolMessage::Error(from_json(p)?),
        ty::TRUST_REVOKE => ProtocolMessage::TrustRevoke(from_json(p)?),
        ty::DEVICE_STATUS_REQUEST => ProtocolMessage::DeviceStatusRequest(from_json(p)?),
        ty::DEVICE_STATUS => ProtocolMessage::DeviceStatus(from_json(p)?),
        ty::FIND => ProtocolMessage::Find(p.to_vec()),
        ty::FILE_TRANSFER_REQUEST => ProtocolMessage::FileTransferRequest(from_json(p)?),
        ty::FILE_TRANSFER_ACCEPT => ProtocolMessage::FileTransferAccept(from_json(p)?),
        ty::FILE_TRANSFER_REJECT => ProtocolMessage::FileTransferReject(from_json(p)?),
        ty::FILE_METADATA => ProtocolMessage::FileMetadata(from_json(p)?),
        ty::FILE_CHUNK => ProtocolMessage::FileChunk(FileChunk::decode(p)?),
        ty::FILE_TRANSFER_COMPLETE => ProtocolMessage::FileTransferComplete(from_json(p)?),
        ty::FILE_TRANSFER_CANCEL => ProtocolMessage::FileTransferCancel(from_json(p)?),
        ty::CLIPBOARD_TEXT => ProtocolMessage::ClipboardText(from_json(p)?),
        ty::CLIPBOARD_IMAGE => ProtocolMessage::ClipboardImage(ClipboardImageChunk::decode(p)?),
        ty::MEDIA_OPEN => ProtocolMessage::MediaOpen(from_json(p)?),
        ty::MEDIA_READY => ProtocolMessage::MediaReady(from_json(p)?),
        ty::MEDIA_VIDEO => ProtocolMessage::MediaVideo(MediaSample::decode(p)?),
        ty::MEDIA_AUDIO => ProtocolMessage::MediaAudio(MediaSample::decode(p)?),
        ty::MEDIA_STOP => ProtocolMessage::MediaStop(from_json(p)?),
        ty::FEATURE_MESSAGE => {
            crate::feature::check_feature(p)?;
            ProtocolMessage::Feature(p.to_vec())
        }
        ty::STREAM_OPEN => ProtocolMessage::StreamOpen(from_json(p)?),
        ty::STREAM_AUDIO => ProtocolMessage::StreamAudio(MediaSample::decode(p)?),
        ty::STREAM_STOP => ProtocolMessage::StreamStop(from_json(p)?),
        other => return Err(ProtocolError::UnknownType(other)),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_find_packet_round_trips_raw() {
        let bytes = encode_message(&ProtocolMessage::Find(vec![7; 155])).unwrap();
        let frame = frame::decode_frame(&bytes).unwrap();
        assert_eq!(frame.message_type, ty::FIND);
        assert_eq!(decode_message(&frame).unwrap(), ProtocolMessage::Find(vec![7; 155]));
    }

    #[test]
    fn a_request_from_an_older_peer_has_no_drag() {
        let body: FileTransferRequestBody = serde_json::from_str(r#"{"transferId":"00000000-0000-0000-0000-000000000000","fileCount":1,"totalBytes":5}"#).unwrap();
        assert_eq!(body.drag_id, None);
        let plain = serde_json::to_string(&body).unwrap();
        assert!(!plain.contains("dragId"));
        assert!(!body.resume);
        let drag = FileTransferRequestBody { drag_id: Some(Uuid::nil()), resume: true, ..body };
        let back: FileTransferRequestBody = serde_json::from_str(&serde_json::to_string(&drag).unwrap()).unwrap();
        assert_eq!(back, drag);
        let old_accept: FileTransferCompleteBody = serde_json::from_str(r#"{"transferId":"00000000-0000-0000-0000-000000000000","sha256":""}"#).unwrap();
        assert!(old_accept.resume_offsets.is_empty());
        let resumed = FileTransferCompleteBody { resume_offsets: vec![4096], ..old_accept };
        let back: FileTransferCompleteBody = serde_json::from_str(&serde_json::to_string(&resumed).unwrap()).unwrap();
        assert_eq!(back, resumed);
    }

    #[test]
    fn chunk_round_trip_inside_a_split_stream() {
        let chunk = FileChunk {
            transfer_id: Uuid::nil(),
            file_index: 1,
            offset: 64,
            data: vec![9, 8, 7],
        };
        let bytes = encode_message(&ProtocolMessage::FileChunk(chunk.clone())).unwrap();
        let mut reader = frame::FrameReader::default();
        reader.push(&bytes[..frame::HEADER_LEN + 4]);
        assert!(reader.next_frame().unwrap().is_none());
        reader.push(&bytes[frame::HEADER_LEN + 4..]);
        let frame = reader.next_frame().unwrap().unwrap();
        assert_eq!(decode_message(&frame).unwrap(), ProtocolMessage::FileChunk(chunk));
    }

    #[test]
    fn clipboard_image_round_trip() {
        let chunk = ClipboardImageChunk {
            id: Uuid::nil(),
            offset: 0,
            total: 3,
            data: vec![1, 2, 3],
        };
        let bytes = encode_message(&ProtocolMessage::ClipboardImage(chunk.clone())).unwrap();
        let mut reader = frame::FrameReader::default();
        reader.push(&bytes);
        let frame = reader.next_frame().unwrap().unwrap();
        assert_eq!(decode_message(&frame).unwrap(), ProtocolMessage::ClipboardImage(chunk));
    }

    #[test]
    fn media_sample_round_trip_and_reassembly() {
        let payload = vec![7u8; (frame::MAX_CHUNK_DATA as usize) + 20];
        let parts = MediaSample::split(90_000, MEDIA_KEYFRAME, &payload).unwrap();
        assert_eq!(parts.len(), 2);
        let mut assembler = MediaAssembler::default();
        assert!(assembler.push(parts[0].clone()).is_none());
        let (timestamp, flags, data) = assembler.push(parts[1].clone()).unwrap();
        assert_eq!(timestamp, 90_000);
        assert_eq!(flags, MEDIA_KEYFRAME);
        assert_eq!(data, payload);
        let bytes = encode_message(&ProtocolMessage::MediaVideo(parts[0].clone())).unwrap();
        let mut reader = frame::FrameReader::default();
        reader.push(&bytes);
        let frame = reader.next_frame().unwrap().unwrap();
        assert_eq!(decode_message(&frame).unwrap(), ProtocolMessage::MediaVideo(parts[0].clone()));
    }

    #[test]
    fn a_frame_of_too_many_parts_is_refused() {
        let huge = MediaSample { timestamp_us: 1, flags: 0, index: 0, count: u16::MAX, data: vec![1] };
        assert!(MediaAssembler::default().push(huge.clone()).is_none());
        assert!(MediaSample::decode(&huge.encode().unwrap()).is_err(), "65535 parts do not decode");
        let most = vec![0u8; MAX_MEDIA_PARTS as usize * frame::MAX_CHUNK_DATA as usize];
        assert_eq!(MediaSample::split(1, 0, &most).unwrap().len(), MAX_MEDIA_PARTS as usize);
        let more = vec![0u8; most.len() + 1];
        assert!(MediaSample::split(1, 0, &more).is_err());
    }

    #[test]
    fn a_newer_media_timestamp_drops_an_unfinished_frame() {
        let mut assembler = MediaAssembler::default();
        let first = MediaSample {
            timestamp_us: 1,
            flags: 0,
            index: 0,
            count: 2,
            data: vec![1],
        };
        assert!(assembler.push(first).is_none());
        let next = MediaSample {
            timestamp_us: 2,
            flags: MEDIA_KEYFRAME,
            index: 0,
            count: 1,
            data: vec![9],
        };
        let (_, flags, data) = assembler.push(next).unwrap();
        assert_eq!(flags, MEDIA_KEYFRAME);
        assert_eq!(data, vec![9]);
    }

    #[test]
    fn malformed_json_is_rejected() {
        let frame = Frame {
            version: frame::VERSION,
            message_type: ty::PING,
            flags: 0,
            payload: b"not-json".to_vec(),
        };
        assert_eq!(decode_message(&frame), Err(ProtocolError::Malformed));
    }

    #[test]
    fn device_status_round_trip() {
        let request = ProtocolMessage::DeviceStatusRequest(DeviceStatusRequestBody {});
        let request_bytes = encode_message(&request).unwrap();
        let mut reader = frame::FrameReader::default();
        reader.push(&request_bytes);
        assert_eq!(decode_message(&reader.next_frame().unwrap().unwrap()).unwrap(), request);
        let status = ProtocolMessage::DeviceStatus(DeviceStatusBody {
            model: "Mac14,6".into(),
            system: "macOS 15.0.0".into(),
            battery_percent: Some(87),
            battery_state: "charging".into(),
        });
        let bytes = encode_message(&status).unwrap();
        reader.push(&bytes);
        assert_eq!(decode_message(&reader.next_frame().unwrap().unwrap()).unwrap(), status);
    }
}
