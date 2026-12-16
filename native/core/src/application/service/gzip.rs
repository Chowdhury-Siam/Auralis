//! Single-member gzip as written by Flutter's portable record codec.
//! Output is bounded before any allocation or back-reference copy.

struct Bits<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl Bits<'_> {
    fn read(&mut self, count: usize) -> Option<u16> {
        let mut value = 0;
        for shift in 0..count {
            value |= u16::from((self.bytes.get(self.pos / 8)? >> (self.pos % 8)) & 1) << shift;
            self.pos += 1;
        }
        Some(value)
    }
}

struct Codes {
    counts: [usize; 16],
    symbols: Vec<usize>,
}

impl Codes {
    fn new(lengths: &[u16]) -> Option<Self> {
        let mut counts = [0; 16];
        for &length in lengths {
            if length != 0 {
                *counts.get_mut(usize::from(length))? += 1;
            }
        }
        let mut available = 1usize;
        for count in &counts[1..] {
            available = (available * 2).checked_sub(*count)?;
        }
        let mut symbols = Vec::with_capacity(lengths.len());
        for length in 1..=15 {
            symbols.extend(
                lengths
                    .iter()
                    .enumerate()
                    .filter_map(|(symbol, &size)| (size == length).then_some(symbol)),
            );
        }
        Some(Self { counts, symbols })
    }

    fn next(&self, bits: &mut Bits<'_>) -> Option<usize> {
        let (mut code, mut first, mut offset) = (0, 0, 0);
        for &count in &self.counts[1..] {
            code = code * 2 + usize::from(bits.read(1)?);
            if code >= first && code - first < count {
                return self.symbols.get(offset + code - first).copied();
            }
            offset += count;
            first = (first + count) * 2;
        }
        None
    }
}

fn tables(bits: &mut Bits<'_>, block: u16) -> Option<(Codes, Codes)> {
    if block == 1 {
        let mut literals = [8; 288];
        literals[144..256].fill(9);
        literals[256..280].fill(7);
        return Some((Codes::new(&literals)?, Codes::new(&[5; 32])?));
    }
    if block != 2 {
        return None;
    }
    let literal_count = usize::from(bits.read(5)?) + 257;
    let distance_count = usize::from(bits.read(5)?) + 1;
    let code_count = usize::from(bits.read(4)?) + 4;
    let order = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ];
    let mut lengths = [0; 19];
    for &index in &order[..code_count] {
        lengths[index] = bits.read(3)?;
    }
    let alphabet = Codes::new(&lengths)?;
    let total = literal_count + distance_count;
    let mut lengths = Vec::with_capacity(total);
    while lengths.len() < total {
        let symbol = alphabet.next(bits)?;
        let (length, count) = match symbol {
            0..=15 => (symbol as u16, 1),
            16 => (*lengths.last()?, usize::from(bits.read(2)?) + 3),
            17 => (0, usize::from(bits.read(3)?) + 3),
            18 => (0, usize::from(bits.read(7)?) + 11),
            _ => return None,
        };
        if lengths.len() + count > total {
            return None;
        }
        lengths.resize(lengths.len() + count, length);
    }
    if lengths[256] == 0 {
        return None;
    }
    Some((
        Codes::new(&lengths[..literal_count])?,
        Codes::new(&lengths[literal_count..])?,
    ))
}

pub(super) fn decode(bytes: &[u8], limit: usize) -> Option<Vec<u8>> {
    const LENGTH: [usize; 29] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115,
        131, 163, 195, 227, 258,
    ];
    const DISTANCE: [usize; 30] = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
        2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
    ];
    if !bytes.starts_with(&[0x1f, 0x8b, 8, 0]) || bytes.len() < 18 {
        return None;
    }
    let footer = bytes.len() - 8;
    let expected = u32::from_le_bytes(bytes[footer + 4..].try_into().ok()?) as usize;
    if expected > limit {
        return None;
    }
    let mut output = Vec::with_capacity(expected);
    let mut bits = Bits {
        bytes: &bytes[10..footer],
        pos: 0,
    };
    loop {
        let last = bits.read(1)? == 1;
        let block = bits.read(2)?;
        if block == 0 {
            bits.pos = bits.pos.div_ceil(8) * 8;
            let length = bits.read(16)?;
            if bits.read(16)? != !length || output.len() + usize::from(length) > expected {
                return None;
            }
            for _ in 0..length {
                output.push(bits.read(8)? as u8);
            }
        } else {
            let (literals, distances) = tables(&mut bits, block)?;
            loop {
                match literals.next(&mut bits)? {
                    symbol @ 0..=255 => {
                        if output.len() == expected {
                            return None;
                        }
                        output.push(symbol as u8);
                    }
                    256 => break,
                    symbol @ 257..=285 => {
                        let index = symbol - 257;
                        let extra = if (8..28).contains(&index) {
                            index / 4 - 1
                        } else {
                            0
                        };
                        let count = LENGTH[index] + usize::from(bits.read(extra)?);
                        let index = distances.next(&mut bits)?;
                        let distance = *DISTANCE.get(index)?
                            + usize::from(bits.read((index / 2).saturating_sub(1))?);
                        if output.len() + count > expected || distance > output.len() {
                            return None;
                        }
                        for _ in 0..count {
                            output.push(output[output.len() - distance]);
                        }
                    }
                    _ => return None,
                }
            }
        }
        if last {
            break;
        }
    }
    if output.len() != expected || bits.pos.div_ceil(8) != bits.bytes.len() {
        return None;
    }
    let mut crc = !0_u32;
    for &byte in &output {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            crc = (crc >> 1) ^ (0xedb8_8320 & 0_u32.wrapping_sub(crc & 1));
        }
    }
    (bytes[footer..footer + 4] == (!crc).to_le_bytes()).then_some(output)
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{Engine, engine::general_purpose::STANDARD};

    #[test]
    fn decodes_flutter_gzip_and_rejects_damaged_records() {
        let dynamic = STANDARD.decode("H4sIAAAAAAACA23QKw6AMBAFQM8pyGpES+ln6zgKAkFSVYogTe+OfQnPj5ou7WrllCz7U49y3bORRd7zqJKtJjOm/hMWhWViRbEy4VA4JjYUGxMehWcioAhMRBSRiYQiMaEolI5hqvJUXFU7PmT4swGZAQAA").unwrap();
        let fixed = STANDARD
            .decode("H4sIAAAAAAAEA1NKLC3J103LrEhNUQIAOmviegwAAAA=")
            .unwrap();
        let mut stored = STANDARD
            .decode("H4sIAAAAAAAEAwENAPL/ImF1dG8tc3RvcmVkIpyRVfMNAAAA")
            .unwrap();
        let expected = (0..12)
            .map(|index| format!(r#"{{"title":"Auralis {index}","year":{}}}"#, 1980 + index))
            .collect::<Vec<_>>()
            .join("\n");
        assert_eq!(decode(&dynamic, 6000).unwrap(), expected.as_bytes());
        assert_eq!(decode(&fixed, 64).unwrap(), br#""auto-fixed""#);
        assert_eq!(decode(&stored, 64).unwrap(), br#""auto-stored""#);
        assert!(decode(&dynamic, 100).is_none());
        let checksum = stored.len() - 8;
        stored[checksum] ^= 1;
        assert!(decode(&stored, 64).is_none());
    }
}
