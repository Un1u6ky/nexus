use p256::ecdsa::SigningKey;
use uuid::Uuid;

use crate::error::ProtocolError;
use crate::sign::{fingerprint, public_key_of, sign_p256, verify_p256, PublicKeyBytes};

pub const FIND_MAGIC: &[u8; 4] = b"NXFD";
pub const FIND_VERSION: u8 = 1;
pub const FIND_PLAY: u8 = 1;
pub const FIND_STOP: u8 = 2;
pub const FIND_PACKET_LEN: usize = 155;
const SIGNED_LEN: usize = 91;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FindPacket {
    pub play: bool,
    pub sender: Uuid,
    pub expiry: u32,
    pub public_key: PublicKeyBytes,
    pub fingerprint: [u8; 32],
}

pub fn seal_find(key: &SigningKey, sender: Uuid, play: bool, expiry: u32) -> Result<Vec<u8>, ProtocolError> {
    let public_key = public_key_of(key)?;
    let signed = signed_bytes(play, expiry, sender, &public_key);
    let signature = sign_p256(key, &signed);
    let mut out = signed;
    out.extend_from_slice(&signature);
    Ok(out)
}

pub fn open_find(bytes: &[u8], now: u32) -> Result<FindPacket, ProtocolError> {
    if bytes.len() != FIND_PACKET_LEN || bytes.get(..4) != Some(FIND_MAGIC.as_slice()) || bytes.get(4) != Some(&FIND_VERSION) {
        return Err(ProtocolError::Malformed);
    }
    let play = match bytes[5] {
        FIND_PLAY => true,
        FIND_STOP => false,
        _ => return Err(ProtocolError::Malformed),
    };
    let expiry = u32::from_be_bytes(bytes[6..10].try_into().map_err(|_| ProtocolError::Malformed)?);
    if expiry.saturating_add(20) < now || expiry > now.saturating_add(90) {
        return Err(ProtocolError::Malformed);
    }
    let sender = Uuid::from_slice(&bytes[10..26]).map_err(|_| ProtocolError::Malformed)?;
    let mut public_key = [0u8; 65];
    public_key.copy_from_slice(&bytes[26..91]);
    let mut signature = [0u8; 64];
    signature.copy_from_slice(&bytes[91..155]);
    verify_p256(&public_key, &bytes[..SIGNED_LEN], &signature)?;
    Ok(FindPacket {
        play,
        sender,
        expiry,
        fingerprint: fingerprint(&public_key),
        public_key,
    })
}

fn signed_bytes(play: bool, expiry: u32, sender: Uuid, public_key: &PublicKeyBytes) -> Vec<u8> {
    let mut out = Vec::with_capacity(FIND_PACKET_LEN);
    out.extend_from_slice(FIND_MAGIC);
    out.push(FIND_VERSION);
    out.push(if play { FIND_PLAY } else { FIND_STOP });
    out.extend_from_slice(&expiry.to_be_bytes());
    out.extend_from_slice(sender.as_bytes());
    out.extend_from_slice(public_key);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tamper_and_expiry_fail() {
        let key = <SigningKey as p256::elliptic_curve::Generate>::generate();
        let sender = Uuid::from_u128(7);
        let now = 1_700_000_000;
        let packet = seal_find(&key, sender, true, now + 30).unwrap();
        assert_eq!(packet.len(), FIND_PACKET_LEN);
        let opened = open_find(&packet, now).unwrap();
        assert!(opened.play);
        assert_eq!(opened.sender, sender);
        let mut bad = packet.clone();
        bad[5] = FIND_STOP;
        assert!(open_find(&bad, now).is_err());
        assert!(open_find(&packet, now + 80).is_err());
        let other = <SigningKey as p256::elliptic_curve::Generate>::generate();
        let stranger = seal_find(&other, sender, true, now + 30).unwrap();
        assert_ne!(open_find(&stranger, now).unwrap().fingerprint, opened.fingerprint);
    }
}
