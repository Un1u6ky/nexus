//! Keys for the screen (NXRD) and pointer (NXSE) UDP channels. Those packets are sealed by the apps; the core only
//! gives each session its own key, so nothing recorded in one session opens or replays in another.

use hmac::{Hmac, KeyInit, Mac};
use sha2::Sha256;

type HmacSha256 = Hmac<Sha256>;

const UDP_INFO: &[u8] = b"nexus-udp-v2";
/// The longest context a caller may pass: two nonces and a short label fit with room to spare.
pub const UDP_CONTEXT_MAX: usize = 256;

/// HKDF-SHA256 (RFC 5869) of the pair key of two devices, with `context` as the salt. The screen passes the
/// viewer's and the host's nonces, the pointer the receiver's nonce. One 32-byte block, so expand is one HMAC.
pub fn udp_session_key(pair_key: &[u8; 32], context: &[u8]) -> [u8; 32] {
    let mut extract = <HmacSha256 as KeyInit>::new_from_slice(context).expect("hmac key");
    extract.update(pair_key);
    let prk = extract.finalize().into_bytes();
    let mut expand = <HmacSha256 as KeyInit>::new_from_slice(&prk).expect("hmac key");
    expand.update(UDP_INFO);
    expand.update(&[1]);
    expand.finalize().into_bytes().into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_context_gets_its_own_key() {
        let pair = [7u8; 32];
        let one = udp_session_key(&pair, b"viewer-nonce-one-host-nonce-one");
        let two = udp_session_key(&pair, b"viewer-nonce-one-host-nonce-two");
        assert_ne!(one, two);
        assert_eq!(one, udp_session_key(&pair, b"viewer-nonce-one-host-nonce-one"));
        assert_ne!(one, udp_session_key(&[8u8; 32], b"viewer-nonce-one-host-nonce-one"));
    }

    #[test]
    fn matches_rfc5869_construction() {
        // HKDF-SHA256 with this salt, IKM and info, L = 32, checked against an independent HKDF implementation.
        let key = udp_session_key(&[0x0b; 32], &[0x00, 0x01, 0x02, 0x03]);
        assert_eq!(hex::encode(key), EXPECTED);
    }

    const EXPECTED: &str = "74806dbad911cc789d749e524b6059b63a1b049c9ef024ea57c359fe7cb5703c";
}
