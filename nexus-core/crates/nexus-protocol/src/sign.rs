use p256::ecdsa::{Signature, SigningKey, VerifyingKey};
use p256::EncodedPoint;
use sha2::{Digest, Sha256};
use signature::{Signer, Verifier};
use uuid::Uuid;

use crate::error::ProtocolError;

pub const HELLO_TAG: &[u8] = b"NXS-HELLO";
pub const PAIR_REQ_TAG: &[u8] = b"NXS-PAIR-REQ";
pub const PAIR_RES_TAG: &[u8] = b"NXS-PAIR-RES";

pub type PublicKeyBytes = [u8; 65];
pub type SignatureBytes = [u8; 64];

pub fn random_bytes<const N: usize>() -> [u8; N] {
    use rand::RngCore;
    let mut out = [0u8; N];
    rand::thread_rng().fill_bytes(&mut out);
    out
}

pub fn fingerprint(bytes: &[u8]) -> [u8; 32] {
    let digest = Sha256::digest(bytes);
    digest.into()
}

pub fn canonical_hello(
    device_id: Uuid,
    name: &str,
    platform: u8,
    protocol_version: u8,
    capability_bits: u64,
    public_key: &PublicKeyBytes,
    nonce: &[u8; 16],
    cert_fingerprint: &[u8; 32],
) -> Result<Vec<u8>, ProtocolError> {
    let name = name.as_bytes();
    if name.is_empty() || name.len() > 64 {
        return Err(ProtocolError::Malformed);
    }
    let mut out = Vec::with_capacity(9 + 16 + 2 + name.len() + 2 + 8 + 65 + 16 + 32);
    out.extend_from_slice(HELLO_TAG);
    out.extend_from_slice(device_id.as_bytes());
    out.extend_from_slice(&(name.len() as u16).to_be_bytes());
    out.extend_from_slice(name);
    out.push(platform);
    out.push(protocol_version);
    out.extend_from_slice(&capability_bits.to_be_bytes());
    out.extend_from_slice(public_key);
    out.extend_from_slice(nonce);
    out.extend_from_slice(cert_fingerprint);
    Ok(out)
}

pub fn canonical_pair_request(device_id: Uuid, nonce: &[u8; 16]) -> Vec<u8> {
    let mut out = Vec::with_capacity(PAIR_REQ_TAG.len() + 16 + 16);
    out.extend_from_slice(PAIR_REQ_TAG);
    out.extend_from_slice(device_id.as_bytes());
    out.extend_from_slice(nonce);
    out
}

pub fn canonical_pair_response(device_id: Uuid, accepted: bool, nonce: &[u8; 16]) -> Vec<u8> {
    let mut out = Vec::with_capacity(PAIR_RES_TAG.len() + 16 + 1 + 16);
    out.extend_from_slice(PAIR_RES_TAG);
    out.extend_from_slice(device_id.as_bytes());
    out.push(u8::from(accepted));
    out.extend_from_slice(nonce);
    out
}

pub fn sign_p256(key: &SigningKey, message: &[u8]) -> SignatureBytes {
    let sig: Signature = key.sign(message);
    sig.to_bytes().into()
}

pub fn verify_p256(public_key: &PublicKeyBytes, message: &[u8], signature: &SignatureBytes) -> Result<(), ProtocolError> {
    let point = EncodedPoint::from_bytes(public_key).map_err(|_| ProtocolError::BadSignature)?;
    if point.as_bytes().first() != Some(&0x04) {
        return Err(ProtocolError::BadSignature);
    }
    let key = VerifyingKey::from_encoded_point(&point).map_err(|_| ProtocolError::BadSignature)?;
    let sig = Signature::from_slice(signature).map_err(|_| ProtocolError::BadSignature)?;
    key.verify(message, &sig).map_err(|_| ProtocolError::BadSignature)
}

pub fn public_key_of(key: &SigningKey) -> Result<PublicKeyBytes, ProtocolError> {
    let point = key.verifying_key().to_encoded_point(false);
    let bytes = point.as_bytes();
    bytes.try_into().map_err(|_| ProtocolError::Malformed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sign_verify_and_tamper() {
        let key = SigningKey::random(&mut rand::thread_rng());
        let public_key = public_key_of(&key).unwrap();
        assert_eq!(public_key[0], 0x04);
        let nonce = [7u8; 16];
        let cert = [3u8; 32];
        let msg = canonical_hello(
            Uuid::from_u128(9),
            "Nexus",
            1,
            1,
            1,
            &public_key,
            &nonce,
            &cert,
        )
        .unwrap();
        let sig = sign_p256(&key, &msg);
        verify_p256(&public_key, &msg, &sig).unwrap();
        let mut bad = msg.clone();
        bad[12] ^= 1;
        assert_eq!(verify_p256(&public_key, &bad, &sig), Err(ProtocolError::BadSignature));
        let exported = key.to_bytes();
        let exported: &[u8] = exported.as_ref();
        assert!(!msg.windows(exported.len()).any(|window| window == exported));
    }
}
