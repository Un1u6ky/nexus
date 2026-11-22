//! The short pairing code both screens show, and the rotating id a device announces instead of its device id.

use hmac::{Hmac, KeyInit, Mac};
use sha2::{Digest, Sha256};

use crate::sign::PublicKeyBytes;

type HmacSha256 = Hmac<Sha256>;

const COMMIT_TAG: &[u8] = b"NXS-PAIR-COMMIT";
const CODE_TAG: &[u8] = b"NXS-PAIR-CODE";
const PRESENCE_KEY_TAG: &[u8] = b"NXS-PRESENCE-KEY";
const PRESENCE_TAG: &[u8] = b"NXS-PRESENCE";

/// Bytes of an announced presence id: 8 random bytes, then 8 bytes of HMAC over them.
pub const PRESENCE_ID_LEN: usize = 16;
pub const PRESENCE_KEY_LEN: usize = 32;
/// A device draws a new presence id at least this often, and whenever its addresses change.
pub const PRESENCE_ROTATE_SECS: u64 = 15 * 60;

/// What the client sends before it sees the server's nonce, so neither side can steer the code.
pub fn pair_commitment(nonce: &[u8; 16]) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(COMMIT_TAG);
    hash.update(nonce);
    hash.finalize().into()
}

/// Six digits, "123 456", from both public keys and both nonces. The same on both screens only when
/// each side holds the other's real key.
pub fn pair_code(client_key: &PublicKeyBytes, server_key: &PublicKeyBytes, client_nonce: &[u8; 16], server_nonce: &[u8; 16]) -> String {
    let mut hash = Sha256::new();
    hash.update(CODE_TAG);
    hash.update(client_key);
    hash.update(server_key);
    hash.update(client_nonce);
    hash.update(server_nonce);
    let digest = hash.finalize();
    let value = u32::from_be_bytes([digest[0], digest[1], digest[2], digest[3]]) % 1_000_000;
    format!("{:03} {:03}", value / 1000, value % 1000)
}

/// The presence key, derived from the device's private signing key so nothing new is stored.
pub fn presence_key(secret: &[u8]) -> [u8; PRESENCE_KEY_LEN] {
    presence_key_at(secret, 0)
}

/// The presence key of one generation. A device moves to the next generation when it removes or blocks
/// a device, so the removed one no longer recognizes its announcements. Generation 0 is `presence_key`.
pub fn presence_key_at(secret: &[u8], generation: u32) -> [u8; PRESENCE_KEY_LEN] {
    let mut mac = <HmacSha256 as KeyInit>::new_from_slice(secret).expect("hmac key");
    mac.update(PRESENCE_KEY_TAG);
    if generation != 0 {
        mac.update(&generation.to_be_bytes());
    }
    mac.finalize().into_bytes().into()
}

fn tag(key: &[u8; PRESENCE_KEY_LEN], salt: &[u8]) -> [u8; 8] {
    let mut mac = <HmacSha256 as KeyInit>::new_from_slice(key).expect("hmac key");
    mac.update(PRESENCE_TAG);
    mac.update(salt);
    let full = mac.finalize().into_bytes();
    let mut out = [0u8; 8];
    out.copy_from_slice(&full[..8]);
    out
}

/// An announced id for `salt`. Someone without the key cannot tell two ids of one device apart.
pub fn presence_id(key: &[u8; PRESENCE_KEY_LEN], salt: [u8; 8]) -> [u8; PRESENCE_ID_LEN] {
    let mut out = [0u8; PRESENCE_ID_LEN];
    out[..8].copy_from_slice(&salt);
    out[8..].copy_from_slice(&tag(key, &salt));
    out
}

/// Whether `id` was made with `key`.
pub fn presence_matches(key: &[u8; PRESENCE_KEY_LEN], id: &[u8; PRESENCE_ID_LEN]) -> bool {
    let expected = tag(key, &id[..8]);
    // Constant time is not needed: the tag is public in the announcement.
    expected == id[8..]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn code_is_six_digits_and_depends_on_every_input() {
        let a = [4u8; 65];
        let b = [5u8; 65];
        let code = pair_code(&a, &b, &[1; 16], &[2; 16]);
        assert_eq!(code.len(), 7);
        assert_eq!(code.as_bytes()[3], b' ');
        assert!(code.chars().filter(|c| *c != ' ').all(|c| c.is_ascii_digit()));
        assert_eq!(code, pair_code(&a, &b, &[1; 16], &[2; 16]));
        assert_ne!(code, pair_code(&b, &a, &[1; 16], &[2; 16]));
        assert_ne!(code, pair_code(&a, &b, &[3; 16], &[2; 16]));
        assert_ne!(code, pair_code(&a, &b, &[1; 16], &[3; 16]));
    }

    #[test]
    fn commitment_binds_the_nonce() {
        assert_eq!(pair_commitment(&[7; 16]), pair_commitment(&[7; 16]));
        assert_ne!(pair_commitment(&[7; 16]), pair_commitment(&[8; 16]));
    }

    #[test]
    fn presence_id_resolves_only_with_its_key() {
        let key = presence_key(b"secret one");
        let other = presence_key(b"secret two");
        let first = presence_id(&key, [1; 8]);
        let second = presence_id(&key, [2; 8]);
        assert!(presence_matches(&key, &first));
        assert!(presence_matches(&key, &second));
        assert!(!presence_matches(&other, &first));
        assert_ne!(first, second);
        assert_ne!(first[8..], second[8..]);
        assert_eq!(presence_key_at(b"secret one", 0), key);
        let next = presence_key_at(b"secret one", 1);
        assert_ne!(next, key);
        assert!(!presence_matches(&next, &first), "a new generation does not read the old ids");
    }
}
