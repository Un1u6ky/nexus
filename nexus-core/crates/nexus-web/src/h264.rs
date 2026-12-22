//! H.264 helpers shared by the phone camera stream, the screen stream, and the browser camera upload.
//! The browser decodes with WebCodecs, which takes an `avcC` description and length-prefixed (AVCC)
//! access units; the native apps produce and consume Annex-B.

/// Splits an H.264 Annex-B stream into NAL units without their start codes or trailing zeros.
pub fn annexb_units(data: &[u8]) -> Vec<&[u8]> {
    let mut units = Vec::new();
    let mut start = None;
    let mut index = 0;
    while index + 3 <= data.len() {
        if data[index] == 0 && data[index + 1] == 0 && data[index + 2] == 1 {
            if let Some(begin) = start {
                let mut end = index;
                while end > begin && data[end - 1] == 0 {
                    end -= 1;
                }
                if end > begin {
                    units.push(&data[begin..end]);
                }
            }
            index += 3;
            start = Some(index);
        } else {
            index += 1;
        }
    }
    if let Some(begin) = start {
        let mut end = data.len();
        while end > begin && data[end - 1] == 0 {
            end -= 1;
        }
        if end > begin {
            units.push(&data[begin..end]);
        }
    }
    units
}

pub fn nal_kind(unit: &[u8]) -> u8 {
    unit.first().map_or(0, |byte| byte & 0x1f)
}

/// The avcC box the browser decoder takes: the SPS and PPS it needs before the first picture.
pub fn avcc_description(sps: &[u8], pps: &[u8]) -> Vec<u8> {
    let mut out = vec![1, sps.get(1).copied().unwrap_or(0x42), sps.get(2).copied().unwrap_or(0), sps.get(3).copied().unwrap_or(0x1f), 0xff, 0xe1];
    out.extend((sps.len() as u16).to_be_bytes());
    out.extend_from_slice(sps);
    out.push(1);
    out.extend((pps.len() as u16).to_be_bytes());
    out.extend_from_slice(pps);
    out
}

pub fn codec_string(sps: &[u8]) -> String {
    format!("avc1.{:02X}{:02X}{:02X}", sps.get(1).copied().unwrap_or(0x42), sps.get(2).copied().unwrap_or(0), sps.get(3).copied().unwrap_or(0x1f))
}

/// Length-prefixed NAL units, as the browser decoder takes them with an avcC description.
pub fn avcc(units: &[&[u8]]) -> Vec<u8> {
    let mut out = Vec::new();
    for unit in units {
        out.extend((unit.len() as u32).to_be_bytes());
        out.extend_from_slice(unit);
    }
    out
}

/// The SPS and PPS from an `avcC` description, in the order they appear.
pub fn avcc_parameter_sets(description: &[u8]) -> Vec<Vec<u8>> {
    let mut sets = Vec::new();
    if description.len() < 7 {
        return sets;
    }
    let mut index = 5;
    let sps_count = usize::from(description[index] & 0x1f);
    index += 1;
    for _ in 0..sps_count {
        if index + 2 > description.len() {
            return sets;
        }
        let len = usize::from(u16::from_be_bytes([description[index], description[index + 1]]));
        index += 2;
        if index + len > description.len() {
            return sets;
        }
        sets.push(description[index..index + len].to_vec());
        index += len;
    }
    if index >= description.len() {
        return sets;
    }
    let pps_count = usize::from(description[index]);
    index += 1;
    for _ in 0..pps_count {
        if index + 2 > description.len() {
            return sets;
        }
        let len = usize::from(u16::from_be_bytes([description[index], description[index + 1]]));
        index += 2;
        if index + len > description.len() {
            break;
        }
        sets.push(description[index..index + len].to_vec());
        index += len;
    }
    sets
}

/// The NAL length field width of an `avcC` description: 1, 2, or 4 bytes.
pub fn avcc_length_size(description: &[u8]) -> usize {
    description.get(4).map_or(4, |byte| usize::from(byte & 0x03) + 1)
}

/// Converts length-prefixed (AVCC) units to an Annex-B access unit. `prefix` holds the SPS and PPS
/// that are put before the slices when the picture is a keyframe.
pub fn avcc_to_annexb(data: &[u8], length_size: usize, prefix: &[Vec<u8>]) -> Vec<u8> {
    let size = length_size.clamp(1, 4);
    let mut out = Vec::with_capacity(data.len() + 64);
    for set in prefix {
        out.extend_from_slice(&[0, 0, 0, 1]);
        out.extend_from_slice(set);
    }
    let mut offset = 0;
    while offset + size <= data.len() {
        let mut length = 0usize;
        for index in 0..size {
            length = (length << 8) | usize::from(data[offset + index]);
        }
        offset += size;
        if length == 0 || offset + length > data.len() {
            break;
        }
        out.extend_from_slice(&[0, 0, 0, 1]);
        out.extend_from_slice(&data[offset..offset + length]);
        offset += length;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn annexb_splits_and_avcc_prefixes() {
        let stream = [0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 1, 0x68, 4, 5, 0, 0, 1, 0x65, 6, 7, 0, 0];
        let units = annexb_units(&stream);
        assert_eq!(units.len(), 3);
        assert_eq!(units[0], &[0x67, 1, 2, 3]);
        assert_eq!(nal_kind(units[0]), 7);
        assert_eq!(nal_kind(units[1]), 8);
        assert_eq!(units[2], &[0x65, 6, 7]);
        assert_eq!(codec_string(units[0]), "avc1.010203");
        let description = avcc_description(units[0], units[1]);
        assert_eq!(&description[..6], &[1, 1, 2, 3, 0xff, 0xe1]);
        assert_eq!(&description[6..8], &(4u16).to_be_bytes());
        assert_eq!(avcc_parameter_sets(&description), vec![vec![0x67, 1, 2, 3], vec![0x68, 4, 5]]);
        assert_eq!(avcc_length_size(&description), 4);
        let prefixed = avcc(&[units[2]]);
        assert_eq!(&prefixed[..4], &(3u32).to_be_bytes());
        assert_eq!(&prefixed[4..], units[2]);
        let annex = avcc_to_annexb(&prefixed, 4, &avcc_parameter_sets(&description));
        assert_eq!(annex, [0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 0, 1, 0x68, 4, 5, 0, 0, 0, 1, 0x65, 6, 7]);
    }
}
