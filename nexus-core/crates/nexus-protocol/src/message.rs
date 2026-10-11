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
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PairResponseBody {
    pub device_id: Uuid,
    pub accepted: bool,
    pub nonce: String,
    pub signature: String,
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
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FileTransferRequestBody {
    pub transfer_id: Uuid,
    pub file_count: u32,
    pub total_bytes: u64,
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
pub struct FileTransferCompleteBody {
    pub transfer_id: Uuid,
    pub sha256: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProtocolMessage {
    Hello(HelloBody),
    DeviceInfo(DeviceInfoBody),
    Capabilities(CapabilitiesBody),
    PairRequest(PairRequestBody),
    PairResponse(PairResponseBody),
    Ping(PingBody),
    Pong(PingBody),
    Error(ErrorBody),
    TrustRevoke(TrustRevokeBody),
    FileTransferRequest(FileTransferRequestBody),
    FileTransferAccept(FileTransferCompleteBody),
    FileTransferReject(ErrorBody),
    FileMetadata(FileMetadataBody),
    FileChunk(FileChunk),
    FileTransferComplete(FileTransferCompleteBody),
    FileTransferCancel(FileTransferCompleteBody),
    ClipboardText(ClipboardTextBody),
    ClipboardImage(ClipboardImageChunk),
}

impl ProtocolMessage {
    pub fn message_type(&self) -> u16 {
        match self {
            Self::Hello(_) => ty::HELLO,
            Self::DeviceInfo(_) => ty::DEVICE_INFO,
            Self::Capabilities(_) => ty::CAPABILITIES,
            Self::PairRequest(_) => ty::PAIR_REQUEST,
            Self::PairResponse(_) => ty::PAIR_RESPONSE,
            Self::Ping(_) => ty::PING,
            Self::Pong(_) => ty::PONG,
            Self::Error(_) => ty::ERROR,
            Self::TrustRevoke(_) => ty::TRUST_REVOKE,
            Self::FileTransferRequest(_) => ty::FILE_TRANSFER_REQUEST,
            Self::FileTransferAccept(_) => ty::FILE_TRANSFER_ACCEPT,
            Self::FileTransferReject(_) => ty::FILE_TRANSFER_REJECT,
            Self::FileMetadata(_) => ty::FILE_METADATA,
            Self::FileChunk(_) => ty::FILE_CHUNK,
            Self::FileTransferComplete(_) => ty::FILE_TRANSFER_COMPLETE,
            Self::FileTransferCancel(_) => ty::FILE_TRANSFER_CANCEL,
            Self::ClipboardText(_) => ty::CLIPBOARD_TEXT,
            Self::ClipboardImage(_) => ty::CLIPBOARD_IMAGE,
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
        ProtocolMessage::Ping(b) | ProtocolMessage::Pong(b) => json(b)?,
        ProtocolMessage::Error(b) | ProtocolMessage::FileTransferReject(b) => json(b)?,
        ProtocolMessage::TrustRevoke(b) => json(b)?,
        ProtocolMessage::FileTransferRequest(b) => json(b)?,
        ProtocolMessage::FileMetadata(b) => json(b)?,
        ProtocolMessage::FileChunk(b) => b.encode()?,
        ProtocolMessage::FileTransferAccept(b)
        | ProtocolMessage::FileTransferComplete(b)
        | ProtocolMessage::FileTransferCancel(b) => json(b)?,
        ProtocolMessage::ClipboardText(b) => json(b)?,
        ProtocolMessage::ClipboardImage(b) => b.encode()?,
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
        ty::PING => ProtocolMessage::Ping(from_json(p)?),
        ty::PONG => ProtocolMessage::Pong(from_json(p)?),
        ty::ERROR => ProtocolMessage::Error(from_json(p)?),
        ty::TRUST_REVOKE => ProtocolMessage::TrustRevoke(from_json(p)?),
        ty::FILE_TRANSFER_REQUEST => ProtocolMessage::FileTransferRequest(from_json(p)?),
        ty::FILE_TRANSFER_ACCEPT => ProtocolMessage::FileTransferAccept(from_json(p)?),
        ty::FILE_TRANSFER_REJECT => ProtocolMessage::FileTransferReject(from_json(p)?),
        ty::FILE_METADATA => ProtocolMessage::FileMetadata(from_json(p)?),
        ty::FILE_CHUNK => ProtocolMessage::FileChunk(FileChunk::decode(p)?),
        ty::FILE_TRANSFER_COMPLETE => ProtocolMessage::FileTransferComplete(from_json(p)?),
        ty::FILE_TRANSFER_CANCEL => ProtocolMessage::FileTransferCancel(from_json(p)?),
        ty::CLIPBOARD_TEXT => ProtocolMessage::ClipboardText(from_json(p)?),
        ty::CLIPBOARD_IMAGE => ProtocolMessage::ClipboardImage(ClipboardImageChunk::decode(p)?),
        other => return Err(ProtocolError::UnknownType(other)),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn malformed_json_is_rejected() {
        let frame = Frame {
            version: frame::VERSION,
            message_type: ty::PING,
            flags: 0,
            payload: b"not-json".to_vec(),
        };
        assert_eq!(decode_message(&frame), Err(ProtocolError::Malformed));
    }
}
