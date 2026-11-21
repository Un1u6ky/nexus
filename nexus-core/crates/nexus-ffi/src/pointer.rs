use std::os::raw::c_int;

use crate::{guard, NEXUS_INVALID_ARGUMENT, NEXUS_OK, NEXUS_PROTOCOL};

pub const PACKET: usize = 40;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Spot {
    pub remote: bool,
    pub x: i32,
    pub y: i32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Cross {
    Local(Spot),
    Entered(Spot),
    Remote(Spot),
    Returned(Spot),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Packet {
    pub kind: u8,
    pub id: [u8; 16],
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
    pub button: u8,
    pub down: bool,
    pub scroll: i32,
}

pub fn step(
    spot: Spot,
    dx: i32,
    dy: i32,
    local_width: i32,
    local_height: i32,
    remote_width: i32,
    remote_height: i32,
    home_right: bool,
) -> Cross {
    let local_width = local_width.max(1);
    let local_height = local_height.max(1);
    let remote_width = remote_width.max(1);
    let remote_height = remote_height.max(1);
    if !spot.remote {
        let next_y = clamp(spot.y + dy, 0, local_height - 1);
        let next_x = spot.x + dx;
        if next_x >= local_width {
            return Cross::Entered(Spot {
                remote: true,
                x: clamp(next_x - local_width, 0, remote_width - 1),
                y: middle(remote_height),
            });
        }
        if next_x < 0 {
            return Cross::Entered(Spot {
                remote: true,
                x: clamp(remote_width + next_x, 0, remote_width - 1),
                y: middle(remote_height),
            });
        }
        return Cross::Local(Spot {
            remote: false,
            x: clamp(next_x, 0, local_width - 1),
            y: next_y,
        });
    }

    let next_y = clamp(spot.y + dy, 0, remote_height - 1);
    let next_x = spot.x + dx;
    if home_right {
        if next_x >= remote_width {
            return Cross::Returned(Spot {
                remote: false,
                x: clamp(next_x - remote_width, 0, local_width - 1),
                y: middle(local_height),
            });
        }
        return Cross::Remote(Spot {
            remote: true,
            x: clamp(next_x, 0, remote_width - 1),
            y: next_y,
        });
    }
    if next_x < 0 {
        return Cross::Returned(Spot {
            remote: false,
            x: clamp(local_width + next_x, 0, local_width - 1),
            y: middle(local_height),
        });
    }
    Cross::Remote(Spot {
        remote: true,
        x: clamp(next_x, 0, remote_width - 1),
        y: next_y,
    })
}

pub fn encode(packet: &Packet) -> [u8; PACKET] {
    let mut bytes = [0u8; PACKET];
    bytes[0] = b'N';
    bytes[1] = b'X';
    bytes[2] = b'S';
    bytes[3] = b'P';
    bytes[4] = 1;
    bytes[5] = packet.kind;
    bytes[6] = packet.button;
    bytes[7] = u8::from(packet.down);
    bytes[8..24].copy_from_slice(&packet.id);
    write_u16(&mut bytes, 24, clamp_u16(packet.x));
    write_u16(&mut bytes, 26, clamp_u16(packet.y));
    write_u16(&mut bytes, 28, clamp_u16(packet.width));
    write_u16(&mut bytes, 30, clamp_u16(packet.height));
    write_u16(&mut bytes, 32, clamp_i16(packet.scroll) as u16);
    bytes
}

pub fn decode(bytes: &[u8]) -> Option<Packet> {
    if bytes.len() < PACKET || bytes[0] != b'N' || bytes[1] != b'X' || bytes[2] != b'S' || bytes[3] != b'P' || bytes[4] != 1 {
        return None;
    }
    if !(1..=7).contains(&bytes[5]) {
        return None;
    }
    let mut id = [0u8; 16];
    id.copy_from_slice(&bytes[8..24]);
    Some(Packet {
        kind: bytes[5],
        id,
        x: i32::from(read_u16(bytes, 24)),
        y: i32::from(read_u16(bytes, 26)),
        width: i32::from(read_u16(bytes, 28)),
        height: i32::from(read_u16(bytes, 30)),
        button: bytes[6],
        down: bytes[7] == 1,
        scroll: i32::from(read_u16(bytes, 32) as i16),
    })
}

fn clamp(value: i32, low: i32, high: i32) -> i32 {
    value.clamp(low, high.max(low))
}

fn middle(height: i32) -> i32 {
    height.max(1) / 2
}

fn clamp_u16(value: i32) -> u16 {
    value.clamp(0, i32::from(u16::MAX)) as u16
}

fn clamp_i16(value: i32) -> i16 {
    value.clamp(i32::from(i16::MIN), i32::from(i16::MAX)) as i16
}

fn write_u16(bytes: &mut [u8], offset: usize, value: u16) {
    bytes[offset..offset + 2].copy_from_slice(&value.to_be_bytes());
}

fn read_u16(bytes: &[u8], offset: usize) -> u16 {
    u16::from_be_bytes([bytes[offset], bytes[offset + 1]])
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_pointer_step(
    remote: c_int,
    x: c_int,
    y: c_int,
    dx: c_int,
    dy: c_int,
    local_width: c_int,
    local_height: c_int,
    remote_width: c_int,
    remote_height: c_int,
    home_right: c_int,
    out_kind: *mut c_int,
    out_remote: *mut c_int,
    out_x: *mut c_int,
    out_y: *mut c_int,
) -> c_int {
    guard(|| {
        if out_kind.is_null() || out_remote.is_null() || out_x.is_null() || out_y.is_null() {
            return NEXUS_INVALID_ARGUMENT;
        }
        let cross = step(
            Spot { remote: remote != 0, x, y },
            dx,
            dy,
            local_width,
            local_height,
            remote_width,
            remote_height,
            home_right != 0,
        );
        let (kind, spot) = match cross {
            Cross::Local(spot) => (0, spot),
            Cross::Entered(spot) => (1, spot),
            Cross::Remote(spot) => (2, spot),
            Cross::Returned(spot) => (3, spot),
        };
        unsafe {
            *out_kind = kind;
            *out_remote = c_int::from(spot.remote);
            *out_x = spot.x;
            *out_y = spot.y;
        }
        NEXUS_OK
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_pointer_encode(
    kind: c_int,
    id: *const u8,
    x: c_int,
    y: c_int,
    width: c_int,
    height: c_int,
    button: u8,
    down: c_int,
    scroll: c_int,
    out: *mut u8,
) -> c_int {
    guard(|| {
        if id.is_null() || out.is_null() {
            return NEXUS_INVALID_ARGUMENT;
        }
        let mut packet_id = [0u8; 16];
        unsafe {
            std::ptr::copy_nonoverlapping(id, packet_id.as_mut_ptr(), 16);
        }
        let bytes = encode(&Packet {
            kind: kind as u8,
            id: packet_id,
            x,
            y,
            width,
            height,
            button,
            down: down != 0,
            scroll,
        });
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), out, PACKET);
        }
        NEXUS_OK
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_pointer_decode(
    bytes: *const u8,
    len: usize,
    out_kind: *mut c_int,
    out_id: *mut u8,
    out_x: *mut c_int,
    out_y: *mut c_int,
    out_width: *mut c_int,
    out_height: *mut c_int,
    out_button: *mut u8,
    out_down: *mut c_int,
    out_scroll: *mut c_int,
) -> c_int {
    guard(|| {
        if bytes.is_null()
            || out_kind.is_null()
            || out_id.is_null()
            || out_x.is_null()
            || out_y.is_null()
            || out_width.is_null()
            || out_height.is_null()
            || out_button.is_null()
            || out_down.is_null()
            || out_scroll.is_null()
        {
            return NEXUS_INVALID_ARGUMENT;
        }
        let slice = unsafe { std::slice::from_raw_parts(bytes, len) };
        let Some(packet) = decode(slice) else {
            return NEXUS_PROTOCOL;
        };
        unsafe {
            *out_kind = c_int::from(packet.kind);
            std::ptr::copy_nonoverlapping(packet.id.as_ptr(), out_id, 16);
            *out_x = packet.x;
            *out_y = packet.y;
            *out_width = packet.width;
            *out_height = packet.height;
            *out_button = packet.button;
            *out_down = c_int::from(packet.down);
            *out_scroll = packet.scroll;
        }
        NEXUS_OK
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(remote: bool, x: i32, y: i32) -> Spot {
        Spot { remote, x, y }
    }

    #[test]
    fn crossing_lands_at_the_middle_of_the_other_screen() {
        let entered = step(at(false, 99, 10), 1, 0, 100, 50, 80, 40, false);
        assert_eq!(entered, Cross::Entered(at(true, 0, 20)));
    }

    #[test]
    fn a_fast_move_keeps_the_distance_past_the_edge() {
        let entered = step(at(false, 99, 10), 5, 0, 100, 50, 80, 40, false);
        assert_eq!(entered, Cross::Entered(at(true, 4, 20)));
    }

    #[test]
    fn leaving_the_left_edge_appears_on_the_right_of_the_other_screen() {
        let entered = step(at(false, 0, 10), -1, 0, 100, 50, 80, 40, false);
        assert_eq!(entered, Cross::Entered(at(true, 79, 20)));
    }

    #[test]
    fn coming_home_lands_at_the_middle_of_the_main_screen() {
        let returned = step(at(true, 0, 10), -1, 0, 100, 50, 80, 40, false);
        assert_eq!(returned, Cross::Returned(at(false, 99, 25)));
    }

    #[test]
    fn the_right_edge_of_the_other_screen_comes_home_on_the_left() {
        let returned = step(at(true, 79, 10), 1, 0, 100, 50, 80, 40, true);
        assert_eq!(returned, Cross::Returned(at(false, 0, 25)));
        let held = step(at(true, 79, 10), 1, 0, 100, 50, 80, 40, false);
        assert_eq!(held, Cross::Remote(at(true, 79, 10)));
        let held_left = step(at(true, 0, 10), -1, 0, 100, 50, 80, 40, true);
        assert_eq!(held_left, Cross::Remote(at(true, 0, 10)));
    }

    #[test]
    fn the_pointer_stays_on_the_other_screen_until_it_crosses_back() {
        let held = step(at(true, 10, 10), 3, -100, 100, 50, 80, 40, false);
        assert_eq!(held, Cross::Remote(at(true, 13, 0)));
    }

    #[test]
    fn crossing_uses_the_main_screen_height() {
        let entered = step(at(false, 2559, 1260), 1, 0, 2560, 1440, 1920, 1440, false);
        assert_eq!(entered, Cross::Entered(at(true, 0, 720)));
    }

    #[test]
    fn a_pointer_packet_keeps_its_fields_in_order() {
        let id = [
            0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff,
        ];
        let packet = Packet { kind: 4, id, x: 4, y: 9, width: 80, height: 40, button: 1, down: false, scroll: -3 };
        let bytes = encode(&packet);
        assert_eq!(&bytes[0..4], b"NXSP");
        assert_eq!(bytes[4], 1);
        assert_eq!(bytes[5], 4);
        assert_eq!(bytes[6], 1);
        assert_eq!(bytes[7], 0);
        assert_eq!(&bytes[8..24], &id);
        assert_eq!(&bytes[24..26], &4u16.to_be_bytes());
        assert_eq!(&bytes[26..28], &9u16.to_be_bytes());
        assert_eq!(&bytes[32..34], &(-3i16).to_be_bytes());
        assert_eq!(decode(&bytes), Some(packet));
        assert_eq!(decode(&bytes[..8]), None);
        let mut foreign = bytes;
        foreign[0] = b'X';
        assert_eq!(decode(&foreign), None);
        let key = Packet { kind: 7, id, x: 0x3F, y: 0, width: 0, height: 0, button: 0, down: true, scroll: 0 };
        assert_eq!(decode(&encode(&key)), Some(key));
        let mut unknown = encode(&key);
        unknown[5] = 8;
        assert_eq!(decode(&unknown), None);
    }
}
