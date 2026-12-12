//! Nexus wire protocol `NXS1`. Platform-independent. Signatures are over canonical bytes, not JSON.
// Wire bodies and C calls carry many plain fields, and each platform branch under `cfg` ends in its own `return`.
#![allow(clippy::too_many_arguments)]

mod audio;
mod error;
mod feature;
mod find;
mod frame;
mod message;
mod presence;
mod sign;
mod udp;

pub use audio::AudioQueue;
pub use error::ProtocolError;
pub use feature::{check_feature, FeatureEnvelope, FEATURE_NAMES};
pub use find::{open_find, seal_find, FindPacket, FIND_PACKET_LEN, FIND_PLAY, FIND_STOP};
pub use frame::{decode_frame, encode_frame, try_decode, Frame, FrameReader, HEADER_LEN, MAGIC, MAX_CHUNK_DATA, MAX_CONTROL, VERSION};
pub use message::{
    decode_message, encode_message, CapabilitiesBody, ClipboardImageChunk, ClipboardTextBody, DeviceInfoBody, DeviceStatusBody,
    DeviceStatusRequestBody, ErrorBody, FileChunk, FileMetadataBody,
    FileTransferCompleteBody, FileTransferRequestBody, HelloBody, MEDIA_KEYFRAME, MAX_MEDIA_PARTS, MediaAssembler, MediaOpenBody, MediaReadyBody, MediaSample, MediaStopBody,
    BlockVisibility, PairCodeBody, PairRequestBody, PairResponseBody, PresenceKeyBody, PingBody, ProtocolMessage, StreamOpenBody, TrustRevokeBody,
};
pub use presence::{
    pair_code, pair_commitment, presence_id, presence_key, presence_key_at, presence_matches, PRESENCE_ID_LEN, PRESENCE_KEY_LEN, PRESENCE_ROTATE_SECS,
};
pub use udp::{udp_session_key, UDP_CONTEXT_MAX};
pub use sign::{
    canonical_hello, canonical_pair_request, canonical_pair_response, fingerprint, public_key_of, random_bytes,
    sign_p256, verify_p256, PublicKeyBytes, SignatureBytes, HELLO_TAG, PAIR_REQ_TAG, PAIR_RES_TAG,
};

pub const PROTOCOL_VERSION: u8 = 1;
