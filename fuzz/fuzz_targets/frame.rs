//! NXS1 frames and messages, as a session reads them from the TLS stream: any bytes, cut anywhere.
#![no_main]

use libfuzzer_sys::fuzz_target;
use nexus_protocol::{decode_message, encode_frame, encode_message, try_decode, FrameReader};

fuzz_target!(|data: &[u8]| {
    // A whole buffer: a frame that decodes is exactly the bytes it came from.
    if let Ok(Some((frame, used))) = try_decode(data) {
        assert!(used <= data.len());
        assert_eq!(encode_frame(&frame).expect("a decoded frame encodes"), data[..used]);
    }

    // The same bytes in pieces, as TCP delivers them. The first byte picks the piece size.
    let step = usize::from(data.first().copied().unwrap_or(1)).max(1);
    let mut reader = FrameReader::default();
    for piece in data.chunks(step) {
        reader.push(piece);
        while let Ok(Some(frame)) = reader.next_frame() {
            let Ok(message) = decode_message(&frame) else {
                continue;
            };
            // What a peer sent and the core understood says the same thing when sent on.
            let again = encode_message(&message).expect("a decoded message encodes");
            let (frame, _) = try_decode(&again).expect("own frame").expect("whole frame");
            assert_eq!(decode_message(&frame).expect("own message"), message);
        }
    }
});
