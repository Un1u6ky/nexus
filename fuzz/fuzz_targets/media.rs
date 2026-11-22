//! Camera and microphone parts from a phone, put back together into one access unit.
#![no_main]

use arbitrary::Arbitrary;
use libfuzzer_sys::fuzz_target;
use nexus_protocol::{MediaAssembler, MediaSample, MAX_MEDIA_PARTS};

#[derive(Arbitrary, Debug)]
struct Part {
    timestamp_us: u64,
    flags: u16,
    index: u16,
    count: u16,
    data: Vec<u8>,
}

fuzz_target!(|parts: Vec<Part>| {
    let mut assembler = MediaAssembler::default();
    let mut largest = 0usize;
    for part in parts {
        largest = largest.max(part.data.len());
        let sample = MediaSample { timestamp_us: part.timestamp_us, flags: part.flags, index: part.index, count: part.count, data: part.data };
        if let Some((_, _, whole)) = assembler.push(sample) {
            // Never more than the most parts one unit may have, each no larger than the largest part seen.
            assert!(whole.len() <= largest * usize::from(MAX_MEDIA_PARTS));
        }
    }
});
