//! Binary media replies from TDLib's JSON client.
use serde::Deserialize;

pub const MAX_PART_BYTES: usize = 1024 * 1024;
const MEDIA_PREFIX: &str = "auralis-media:";

#[derive(Deserialize)]
struct Part<'a> {
    #[serde(rename = "@type")]
    kind: &'a str,
    #[serde(rename = "@extra")]
    extra: &'a str,
    data: &'a str,
}

const fn decode_table() -> [u8; 256] {
    let mut table = [255; 256];
    let alphabet = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut position = 0;
    while position < alphabet.len() {
        table[alphabet[position] as usize] = position as u8;
        position += 1;
    }
    table
}
const DECODE: [u8; 256] = decode_table();

fn decode(base64: &[u8], output: &mut Vec<u8>) -> bool {
    if base64.is_empty() {
        return true;
    }
    if base64.len() % 4 != 0 || base64.len() > MAX_PART_BYTES.div_ceil(3) * 4 {
        return false;
    }
    let (pairs, tail) = base64.split_last_chunk::<4>().expect("non-empty");
    output.reserve(base64.len() / 4 * 3);
    for chunk in pairs.chunks_exact(4) {
        let a = DECODE[chunk[0] as usize];
        let b = DECODE[chunk[1] as usize];
        let c = DECODE[chunk[2] as usize];
        let d = DECODE[chunk[3] as usize];
        if (a | b | c | d) >= 64 {
            return false;
        }
        output.extend_from_slice(&[a << 2 | b >> 4, b << 4 | c >> 2, c << 6 | d]);
    }
    let a = DECODE[tail[0] as usize];
    let b = DECODE[tail[1] as usize];
    if (a | b) >= 64 {
        return false;
    }
    output.push(a << 2 | b >> 4);
    if tail[2] == b'=' {
        return tail[3] == b'=' && b & 15 == 0;
    }
    let c = DECODE[tail[2] as usize];
    if c >= 64 {
        return false;
    }
    output.push(b << 4 | c >> 2);
    if tail[3] == b'=' {
        return c & 3 == 0;
    } else {
        let d = DECODE[tail[3] as usize];
        if d >= 64 {
            return false;
        }
        output.push(c << 6 | d);
    }
    true
}

/// Write one event as little-endian header length, binary length (u32::MAX
/// denotes JSON only), header bytes and optional binary bytes. Unknown events
/// and unusual encodings are preserved verbatim for the host's normal parser.
pub(crate) fn push_frame(event: &[u8], output: &mut Vec<u8>) {
    let position = output.len();
    let eligible = event.get(..256).unwrap_or(event);
    if memchr::memmem::find(eligible, b"filePart").is_some()
        && let Ok(part) = serde_json::from_slice::<Part<'_>>(event)
        && part.kind == "filePart"
        && let Some(id) = part.extra.strip_prefix(MEDIA_PREFIX)
        && !id.is_empty()
        && id.len() <= 19
        && id.bytes().all(|byte| byte.is_ascii_digit())
    {
        output.extend_from_slice(&(part.extra.len() as u32).to_le_bytes());
        output.extend_from_slice(&[0; 4]);
        output.extend_from_slice(part.extra.as_bytes());
        let payload_start = output.len();
        if decode(part.data.as_bytes(), output) && output.len() - payload_start <= MAX_PART_BYTES {
            let length = (output.len() - payload_start) as u32;
            output[position + 4..position + 8].copy_from_slice(&length.to_le_bytes());
            return;
        }
        output.truncate(position);
    }
    output.extend_from_slice(&(event.len() as u32).to_le_bytes());
    output.extend_from_slice(&u32::MAX.to_le_bytes());
    output.extend_from_slice(event);
}

/// Parse one explicit HTTP byte range using the proxy's existing bounds.
pub fn byte_range(header: &[u8], size: i64) -> Option<(i64, i64)> {
    fn number(text: &str) -> Option<i64> {
        if text.is_empty() || !text.bytes().all(|byte| byte.is_ascii_digit()) {
            return None;
        }
        text.parse().ok()
    }

    let last = size.checked_sub(1).filter(|last| *last >= 0)?;
    let (start, end) = std::str::from_utf8(header)
        .ok()?
        .strip_prefix("bytes=")?
        .split_once('-')?;
    if start.is_empty() {
        let suffix = number(end).filter(|suffix| *suffix > 0)?;
        return Some(((size - suffix).max(0), last));
    }
    let start = number(start)?;
    let end = if end.is_empty() {
        last
    } else {
        number(end)?.min(last)
    };
    (start <= end).then_some((start, end))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn byte_ranges_keep_inclusive_bounds_and_reject_multiple_ranges() {
        assert_eq!(byte_range(b"bytes=0002-", 100), Some((2, 99)));
        assert_eq!(byte_range(b"bytes=-200", 100), Some((0, 99)));
        assert_eq!(
            byte_range(b"bytes=99-9223372036854775807", 100),
            Some((99, 99))
        );
        for invalid in [
            b"bytes=5-3".as_slice(),
            b"bytes=4-5,7-8",
            b"bytes=-0",
            b"bytes=0-9223372036854775808",
            b"bytes=100-",
            b"bytes=+1-",
        ] {
            assert_eq!(byte_range(invalid, 100), None);
        }
        assert_eq!(byte_range(b"bytes=0-", i64::MIN), None);
    }

    #[test]
    fn accepts_tdlib_padding_and_preserves_unusual_events() {
        for (encoded, expected) in [
            ("dGVzdA==", "test"),
            ("Zg==", "f"),
            ("Zm8=", "fo"),
            ("", ""),
        ] {
            let mut output = Vec::new();
            push_frame(
                format!(r#"{{"@type":"filePart","data":"{encoded}","@extra":"auralis-media:12"}}"#)
                    .as_bytes(),
                &mut output,
            );
            assert_eq!(&output[..4], &16u32.to_le_bytes());
            assert_eq!(&output[4..8], &(expected.len() as u32).to_le_bytes());
            assert_eq!(&output[8..24], b"auralis-media:12");
            assert_eq!(&output[24..], expected.as_bytes());
        }
        for event in [
            br#"{"@type":"filePart","@extra":"12","data":"Zm9v"}"#.as_slice(),
            br#"{"@type":"filePart","@extra":"auralis-media:12","data":"-not"}"#,
            br#"{"@type":"error","@extra":"auralis-media:12","code":400}"#,
        ] {
            let mut output = Vec::new();
            push_frame(event, &mut output);
            assert_eq!(&output[4..8], &u32::MAX.to_le_bytes());
            assert_eq!(&output[8..], event);
        }
    }
}
