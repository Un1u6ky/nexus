//! A presence probe on UDP: anyone on the LAN or a mesh network can send one.
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    nexus_discovery::fuzz::probe(data);
});
