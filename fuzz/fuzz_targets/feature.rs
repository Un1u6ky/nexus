//! A feature message: JSON from a trusted device, checked before an app sees it.
#![no_main]

use libfuzzer_sys::fuzz_target;
use nexus_protocol::check_feature;

fuzz_target!(|data: &[u8]| {
    let _ = check_feature(data);
});
