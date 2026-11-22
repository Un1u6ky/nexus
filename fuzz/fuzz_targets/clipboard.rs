//! Clipboard text and photo pieces from several devices at once, in any order.
#![no_main]

use arbitrary::Arbitrary;
use libfuzzer_sys::fuzz_target;
use nexus_core::ClipboardReassembly;
use nexus_protocol::{ClipboardImageChunk, ClipboardTextBody};
use uuid::Uuid;

#[derive(Arbitrary, Debug)]
enum Piece {
    Text { device: u8, text: String, offset: Option<u64>, total: Option<u64> },
    Image { device: u8, id: u8, offset: u64, total: u64, data: Vec<u8> },
}

fuzz_target!(|pieces: Vec<Piece>| {
    let mut clipboard = ClipboardReassembly::default();
    for piece in pieces {
        match piece {
            Piece::Text { device, text, offset, total } => {
                // Offsets and totals stay small, so pieces really meet and a copy can finish.
                let body = ClipboardTextBody { text, offset: offset.map(|v| v % 4096), total: total.map(|v| v % 4096) };
                let _ = clipboard.text(Uuid::from_u128(u128::from(device % 4)), body);
            }
            Piece::Image { device, id, offset, total, data } => {
                let chunk = ClipboardImageChunk { id: Uuid::from_u128(u128::from(id % 4)), offset: offset % 4096, total: total % 4096, data };
                let _ = clipboard.image(Uuid::from_u128(u128::from(device % 4)), chunk);
            }
        }
    }
});
