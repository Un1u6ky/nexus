//! A Find device packet, from Bluetooth or the session: signed, with an expiry.
#![no_main]

use libfuzzer_sys::fuzz_target;
use nexus_protocol::open_find;

fuzz_target!(|data: &[u8]| {
    let now = data.get(..4).map(|b| u32::from_be_bytes([b[0], b[1], b[2], b[3]])).unwrap_or(0);
    let _ = open_find(data, now);
    let _ = open_find(data.get(4..).unwrap_or_default(), now);
});
