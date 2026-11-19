use crate::error::ProtocolError;

pub const MAGIC: &[u8; 4] = b"NXS1";
pub const VERSION: u8 = 1;
pub const HEADER_LEN: usize = 12;
pub const MAX_CONTROL: u32 = 64 * 1024;
pub const MAX_CHUNK_DATA: u32 = 64 * 1024;
pub const MAX_CHUNK_PAYLOAD: u32 = 32 + MAX_CHUNK_DATA;

/// Session namespace `0x00` and file-transfer namespace `0x01`.
pub mod ty {
    pub const HELLO: u16 = 0x0001;
    pub const DEVICE_INFO: u16 = 0x0002;
    pub const CAPABILITIES: u16 = 0x0003;
    pub const PAIR_REQUEST: u16 = 0x0004;
    pub const PAIR_RESPONSE: u16 = 0x0005;
    pub const PING: u16 = 0x0006;
    pub const PONG: u16 = 0x0007;
    pub const ERROR: u16 = 0x0008;
    pub const TRUST_REVOKE: u16 = 0x0009;
    pub const DEVICE_STATUS_REQUEST: u16 = 0x000A;
    pub const DEVICE_STATUS: u16 = 0x000B;
    /// A signed Find device packet, the same 155 bytes that also go over Bluetooth.
    pub const FIND: u16 = 0x000C;
    /// One side's pairing nonce, for the short code both screens show. See `presence::pair_code`.
    pub const PAIR_CODE: u16 = 0x000D;
    /// The key that turns this device's rotating announcement id back into its device id. Sent only to a trusted peer.
    pub const PRESENCE_KEY: u16 = 0x000E;
    pub const FILE_TRANSFER_REQUEST: u16 = 0x0101;
    pub const FILE_TRANSFER_ACCEPT: u16 = 0x0102;
    pub const FILE_TRANSFER_REJECT: u16 = 0x0103;
    pub const FILE_METADATA: u16 = 0x0104;
    pub const FILE_CHUNK: u16 = 0x0105;
    pub const FILE_TRANSFER_COMPLETE: u16 = 0x0106;
    pub const FILE_TRANSFER_CANCEL: u16 = 0x0107;
    pub const CLIPBOARD_TEXT: u16 = 0x0201;
    pub const CLIPBOARD_IMAGE: u16 = 0x0202;
    pub const MEDIA_OPEN: u16 = 0x0301;
    pub const MEDIA_READY: u16 = 0x0302;
    pub const MEDIA_VIDEO: u16 = 0x0303;
    pub const MEDIA_AUDIO: u16 = 0x0304;
    pub const MEDIA_STOP: u16 = 0x0305;
    /// One JSON message of a feature from the catalog. The body names the feature and the kind.
    pub const FEATURE_MESSAGE: u16 = 0x0401;
    /// Sound a computer plays on a phone, on its own TLS connection.
    pub const STREAM_OPEN: u16 = 0x0501;
    pub const STREAM_AUDIO: u16 = 0x0502;
    pub const STREAM_STOP: u16 = 0x0503;
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Frame {
    pub version: u8,
    pub message_type: u16,
    pub flags: u8,
    pub payload: Vec<u8>,
}

pub fn max_payload(message_type: u16) -> u32 {
    if message_type == ty::FILE_CHUNK
        || message_type == ty::CLIPBOARD_IMAGE
        || message_type == ty::MEDIA_VIDEO
        || message_type == ty::MEDIA_AUDIO
        || message_type == ty::STREAM_AUDIO
    {
        MAX_CHUNK_PAYLOAD
    } else {
        MAX_CONTROL
    }
}

pub fn encode_frame(frame: &Frame) -> Result<Vec<u8>, ProtocolError> {
    let len = u32::try_from(frame.payload.len()).map_err(|_| ProtocolError::TooLarge)?;
    if len > max_payload(frame.message_type) {
        return Err(ProtocolError::TooLarge);
    }
    let mut out = Vec::with_capacity(HEADER_LEN + frame.payload.len());
    out.extend_from_slice(MAGIC);
    out.push(frame.version);
    out.extend_from_slice(&frame.message_type.to_be_bytes());
    out.push(frame.flags);
    out.extend_from_slice(&len.to_be_bytes());
    out.extend_from_slice(&frame.payload);
    Ok(out)
}

/// Decode one frame from the front of `buf`, leaving any remainder.
pub fn try_decode(buf: &[u8]) -> Result<Option<(Frame, usize)>, ProtocolError> {
    if buf.len() < HEADER_LEN {
        return Ok(None);
    }
    if &buf[0..4] != MAGIC {
        return Err(ProtocolError::BadMagic);
    }
    let version = buf[4];
    if version != VERSION {
        return Err(ProtocolError::BadVersion);
    }
    let message_type = u16::from_be_bytes([buf[5], buf[6]]);
    let flags = buf[7];
    let len = u32::from_be_bytes([buf[8], buf[9], buf[10], buf[11]]);
    if len > max_payload(message_type) {
        return Err(ProtocolError::TooLarge);
    }
    let total = HEADER_LEN + len as usize;
    if buf.len() < total {
        return Ok(None);
    }
    let payload = buf[HEADER_LEN..total].to_vec();
    Ok(Some((
        Frame {
            version,
            message_type,
            flags,
            payload,
        },
        total,
    )))
}

pub fn decode_frame(buf: &[u8]) -> Result<Frame, ProtocolError> {
    match try_decode(buf)? {
        Some((frame, n)) if n == buf.len() => Ok(frame),
        Some(_) => Err(ProtocolError::Malformed),
        None => Err(ProtocolError::Truncated),
    }
}

#[derive(Debug, Default)]
pub struct FrameReader {
    buf: Vec<u8>,
}

impl FrameReader {
    pub fn push(&mut self, bytes: &[u8]) {
        self.buf.extend_from_slice(bytes);
    }

    pub fn next_frame(&mut self) -> Result<Option<Frame>, ProtocolError> {
        match try_decode(&self.buf)? {
            Some((frame, n)) => {
                self.buf.drain(..n);
                Ok(Some(frame))
            }
            None => Ok(None),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Frame {
        Frame {
            version: VERSION,
            message_type: ty::HELLO,
            flags: 0,
            payload: b"{\"a\":1}".to_vec(),
        }
    }

    #[test]
    fn round_trip_and_split_reads() {
        let bytes = encode_frame(&sample()).unwrap();
        let mut reader = FrameReader::default();
        reader.push(&bytes[..5]);
        assert!(reader.next_frame().unwrap().is_none());
        reader.push(&bytes[5..]);
        let frame = reader.next_frame().unwrap().unwrap();
        assert_eq!(frame, sample());
        assert!(reader.next_frame().unwrap().is_none());
    }

    #[test]
    fn two_frames_in_one_buffer() {
        let mut bytes = encode_frame(&sample()).unwrap();
        bytes.extend(encode_frame(&sample()).unwrap());
        let mut reader = FrameReader::default();
        reader.push(&bytes);
        assert!(reader.next_frame().unwrap().is_some());
        assert!(reader.next_frame().unwrap().is_some());
    }

    #[test]
    fn bad_magic_version_and_length() {
        let mut bytes = encode_frame(&sample()).unwrap();
        bytes[0] = b'X';
        assert_eq!(try_decode(&bytes), Err(ProtocolError::BadMagic));
        let mut bytes = encode_frame(&sample()).unwrap();
        bytes[4] = 9;
        assert_eq!(try_decode(&bytes), Err(ProtocolError::BadVersion));
        let mut huge = sample();
        huge.payload = vec![0; (MAX_CONTROL as usize) + 1];
        assert_eq!(encode_frame(&huge), Err(ProtocolError::TooLarge));
        let mut bytes = encode_frame(&sample()).unwrap();
        bytes[8..12].copy_from_slice(&(MAX_CONTROL + 1).to_be_bytes());
        assert_eq!(try_decode(&bytes), Err(ProtocolError::TooLarge));
    }
}
