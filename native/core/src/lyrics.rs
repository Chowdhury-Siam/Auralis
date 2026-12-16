use std::ops::Range;

pub const MAX_CUES: usize = 2_000;
pub const MAX_INPUT: usize = 256 * 1024;

/// A line-timed LRC cue. The span refers to UTF-16 code units in the input.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Cue {
    pub milliseconds: u32,
    pub text: Range<usize>,
}

fn number(units: &[u16]) -> Option<u32> {
    if units.is_empty() {
        return None;
    }
    units.iter().try_fold(0, |value, &unit| {
        (48..=57)
            .contains(&unit)
            .then(|| value * 10 + u32::from(unit - 48))
    })
}

/// Match the legacy parser's LRC timestamp syntax, including invalid seconds:
/// such a tag is consumed and ignored so later tags on the line still work.
fn stamp(units: &[u16]) -> Option<Option<u32>> {
    let colon = units.iter().position(|&unit| unit == u16::from(b':'))?;
    if !(1..=3).contains(&colon) {
        return None;
    }
    let mins = number(&units[..colon])?;
    let secs = number(units.get(colon + 1..colon + 3)?)?;
    let fraction = match units.get(colon + 3..)? {
        [] => 0,
        [46 | 58, digits @ ..] if (1..=3).contains(&digits.len()) => {
            number(digits)? * [100, 10, 1][digits.len() - 1]
        }
        _ => return None,
    };
    Some((secs < 60).then_some(mins * 60_000 + secs * 1_000 + fraction))
}

/// Conservatively handle line-only LRC. The caller uses its full parser for
/// enhanced tags, other formats, ambiguous input, and files exceeding limits.
pub fn scan(input: &[u16], mut push: impl FnMut(Cue)) -> bool {
    if input.len() > MAX_INPUT || input.contains(&u16::from(b'<')) {
        return false;
    }

    let mut offset = 0;
    let mut count = 0;
    let mut stamps = Vec::new();
    for (row, source) in input.split(|&unit| unit == u16::from(b'\n')).enumerate() {
        if row >= MAX_CUES {
            return false;
        }
        let line = source.strip_suffix(&[u16::from(b'\r')]).unwrap_or(source);
        let whitespace = line
            .iter()
            .take_while(|&&unit| matches!(unit, 9..=13 | 32))
            .count();
        let mut text = &line[whitespace..];
        if text.first().is_some_and(|&unit| unit > 127) {
            // Let the caller's Unicode trim rules decide if a tag follows.
            return false;
        }
        stamps.clear();
        while let Some(remainder) = text.strip_prefix(&[u16::from(b'[')]) {
            let limit = &remainder[..remainder.len().min(11)];
            let Some(end) = limit.iter().position(|&unit| unit == u16::from(b']')) else {
                break;
            };
            let Some(time) = stamp(&limit[..end]) else {
                break;
            };
            if let Some(time) = time {
                count += 1;
                if count > MAX_CUES {
                    return false;
                }
                stamps.push(time);
            }
            text = &remainder[end + 1..];
        }
        let start = offset + line.len() - text.len();
        for &milliseconds in &stamps {
            push(Cue {
                milliseconds,
                text: start..start + text.len(),
            });
        }
        offset += source.len() + 1;
    }
    true
}

pub const MAX_TIMING_WORDS: usize = 1 << 20;
const MAX_TAGS: usize = 513;
const UNTIMED: u32 = u32::MAX;

#[derive(Clone, Copy)]
pub enum TimingFormat {
    Lrc,
    Qrc,
}

struct Tag {
    from: usize,
    to: usize,
    start: Option<u32>,
    length: Option<u32>,
}

fn pair(units: &[u16]) -> Option<(u32, u32)> {
    let comma = units.iter().position(|&unit| unit == b',' as u16)?;
    let (begin, duration) = (&units[..comma], &units[comma + 1..]);
    if begin.len() > 8 || duration.len() > 8 {
        return None;
    }
    Some((number(begin)?, number(duration)?))
}

fn delimited(units: &[u16], left: u8, right: u8, maximum: usize) -> Option<&[u16]> {
    let rest = units.strip_prefix(&[u16::from(left)])?;
    let end = rest
        .iter()
        .take(maximum + 1)
        .position(|&unit| unit == u16::from(right))?;
    Some(&rest[..end])
}

fn collect_tags(words: &[u16], format: TimingFormat, tags: &mut Vec<Tag>) {
    let mut i = 0;
    while i < words.len() && tags.len() < MAX_TAGS {
        let tag = match format {
            TimingFormat::Lrc => delimited(&words[i..], b'<', b'>', 10)
                .and_then(|raw| Some((raw.len(), stamp(raw)?, None))),
            TimingFormat::Qrc => delimited(&words[i..], b'(', b')', 17).and_then(|raw| {
                pair(raw).map(|(start, length)| (raw.len(), Some(start), Some(length)))
            }),
        };
        if let Some((len, start, length)) = tag {
            let to = i + len + 2;
            tags.push(Tag {
                from: i,
                to,
                start,
                length,
            });
            i = to;
        } else {
            i += 1;
        }
    }
}

fn piece(
    output: &mut Vec<u32>,
    base: usize,
    from: usize,
    to: usize,
    start: Option<u32>,
    end: Option<u32>,
) {
    output.extend_from_slice(&[
        (base + from) as u32,
        (base + to) as u32,
        start.unwrap_or(UNTIMED),
        end.unwrap_or(UNTIMED),
    ]);
}

/// Emit rows with their start clocks and source pieces. A row stores its
/// first clock as the origin for enhanced LRC tags shared by multiple cues.
/// Keep Unicode text and offsets in source units and never cross a line.
pub fn timing(input: &[u16], format: TimingFormat) -> Option<Vec<u32>> {
    if input.len() > MAX_INPUT {
        return None;
    }
    let mut output = Vec::new();
    let mut starts = Vec::new();
    let mut tags = Vec::new();
    let mut offset = 0;
    let mut count = 0;
    let mut rows = input.split(|&unit| unit == b'\n' as u16).peekable();
    for row in 0.. {
        let Some(source) = rows.next() else { break };
        if row >= MAX_CUES {
            return None;
        }
        let line = if rows.peek().is_some() {
            source.strip_suffix(&[b'\r' as u16]).unwrap_or(source)
        } else {
            source
        };
        let leading = line
            .iter()
            .take_while(|&&unit| matches!(unit, 9..=13 | 32))
            .count();
        let mut words = &line[leading..];
        if words.first().is_some_and(|&unit| unit > 127) {
            return None;
        }
        starts.clear();
        tags.clear();
        let numeric = matches!(format, TimingFormat::Qrc)
            .then(|| {
                delimited(words, b'[', b']', 17).and_then(|raw| Some((raw.len(), pair(raw)?.0)))
            })
            .flatten();
        if let Some((len, start)) = numeric {
            starts.push(start);
            words = &words[len + 2..];
        } else {
            while let Some(raw) = delimited(words, b'[', b']', 10) {
                let Some(time) = stamp(raw) else { break };
                if let Some(time) = time {
                    starts.push(time);
                }
                words = &words[raw.len() + 2..];
                if matches!(format, TimingFormat::Qrc) {
                    break;
                }
            }
        }
        if !starts.is_empty() {
            count += starts.len();
            if count > MAX_CUES {
                return None;
            }
            collect_tags(words, format, &mut tags);
            if output.len() + 2 + starts.len() + (tags.len() + 1) * 4 > MAX_TIMING_WORDS {
                return None;
            }
            let base = offset + line.len() - words.len();
            let pieces = if tags.is_empty() {
                1
            } else if matches!(format, TimingFormat::Lrc) || numeric.is_some() {
                tags.len() + 1
            } else {
                tags.len()
            };
            output.extend_from_slice(&[starts.len() as u32, pieces as u32]);
            output.extend_from_slice(&starts);
            if tags.is_empty() {
                piece(&mut output, base, 0, words.len(), None, None);
            } else if matches!(format, TimingFormat::Lrc) {
                piece(&mut output, base, 0, tags[0].from, None, None);
                for (i, tag) in tags.iter().enumerate() {
                    let next = tags.get(i + 1);
                    piece(
                        &mut output,
                        base,
                        tag.to,
                        next.map_or(words.len(), |item| item.from),
                        tag.start,
                        next.and_then(|item| item.start),
                    );
                }
            } else {
                let mut cursor = 0;
                for (i, tag) in tags.iter().enumerate() {
                    let (from, to) = if numeric.is_some() {
                        (cursor, tag.from)
                    } else {
                        (
                            tag.to,
                            tags.get(i + 1).map_or(words.len(), |item| item.from),
                        )
                    };
                    piece(
                        &mut output,
                        base,
                        from,
                        to,
                        tag.start,
                        tag.start
                            .zip(tag.length)
                            .map(|(start, length)| start + length),
                    );
                    cursor = tag.to;
                }
                if numeric.is_some() {
                    piece(&mut output, base, cursor, words.len(), None, None);
                }
            }
        }
        offset += source.len() + 1;
    }
    Some(output)
}

/// Project the existing LRC and QRC timing data into a bounded desktop view.
pub(crate) fn display(text: &str, qrc: bool) -> Option<serde_json::Value> {
    use serde_json::json;

    let text = text.trim_start_matches('\u{feff}');
    if text.len() > MAX_INPUT || text.trim().is_empty() {
        return None;
    }
    let input: Vec<u16> = text.encode_utf16().collect();
    let format = if qrc {
        TimingFormat::Qrc
    } else {
        TimingFormat::Lrc
    };
    let encoded = timing(&input, format).unwrap_or_default();
    let mut rest = encoded.as_slice();
    let mut cues = Vec::new();
    let mut bytes = 0;
    let mut timing_bytes = 0;
    while let [count, pieces, tail @ ..] = rest {
        let (times, tail) = tail.split_at(*count as usize);
        let (pieces, next) = tail.split_at(*pieces as usize * 4);
        let mut line = String::new();
        let mut segments = Vec::new();
        let timed = pieces.chunks_exact(4).any(|piece| piece[2] != UNTIMED);
        for piece in pieces.chunks_exact(4) {
            let text = String::from_utf16_lossy(&input[piece[0] as usize..piece[1] as usize]);
            line.push_str(&text);
            if timed && !text.is_empty() {
                segments.push((text, piece[2], piece[3]));
            }
        }
        bytes += line.len().max(1) * times.len();
        if bytes > 1024 * 1024 {
            return None;
        }
        if timed {
            timing_bytes += (segments.len() * 72 + line.len()) * times.len();
            if timing_bytes > 1024 * 1024 {
                segments.clear();
            }
        }
        for &time in times {
            let shift = if qrc {
                0
            } else {
                i64::from(time) - i64::from(times[0])
            };
            let adjust = |stamp| (stamp != UNTIMED).then(|| (i64::from(stamp) + shift).max(0));
            let segments: Vec<_> = segments
                .iter()
                .map(|(text, start, end)| {
                    json!({
                        "text":text,"start_ms":adjust(*start),"end_ms":adjust(*end),
                    })
                })
                .collect();
            let mut cue = json!({"position_ms":time,"text":line});
            if !segments.is_empty() {
                cue["segments"] = json!(segments);
            }
            cues.push((time, cue));
        }
        rest = next;
    }
    cues.sort_by_key(|(time, _)| *time);
    let has_cues = !cues.is_empty();
    let lines: Vec<_> = cues.into_iter().map(|(_, line)| line).collect();
    Some(json!({"found":true,"lines":lines,"plain":(!has_cues).then_some(text)}))
}

// Flutter's edited lyrics use UTF-16 character ranges and absolute
// syllable timestamps. Render them in the enhanced LRC already used by native playback.
pub(crate) fn portable_lrc(payload: &serde_json::Value) -> Option<String> {
    use std::fmt::Write;
    let lines = payload["lines"].as_array()?;
    if lines.len() > 2000 {
        return None;
    }
    if lines.is_empty() {
        let plain = payload["plain"].as_str()?;
        return (plain.len() <= MAX_INPUT && !plain.trim().is_empty()).then(|| plain.to_owned());
    }
    let write_stamp = |text: &mut String, open: char, end: char, stamp: u64| {
        let _ = write!(
            text,
            "{open}{:02}:{:02}.{:03}{end}",
            stamp / 60_000,
            stamp / 1000 % 60,
            stamp % 1000
        );
    };
    let mut result = String::new();
    for line in lines {
        let time = line[0].as_u64().filter(|time| *time <= 86_400_000)?;
        let text = line[1]
            .as_str()
            .filter(|text| text.len() <= MAX_INPUT && !text.contains(['\r', '\n']))?;
        write_stamp(&mut result, '[', ']', time);
        let mut cursor = 0;
        if let Some(parts) = line[2].as_array().filter(|parts| parts.len() <= 512) {
            let mut boundaries = Vec::new();
            let mut units = 0;
            for (byte, ch) in text.char_indices() {
                boundaries.push((units, byte));
                units += ch.len_utf16();
            }
            boundaries.push((units, text.len()));
            let boundary = |offset: &serde_json::Value| {
                let offset = usize::try_from(offset.as_u64()?).ok()?;
                boundaries
                    .binary_search_by_key(&offset, |(units, _)| *units)
                    .ok()
                    .map(|index| boundaries[index].1)
            };
            for part in parts {
                let Some((from, to, start)) = boundary(&part[0])
                    .zip(boundary(&part[1]))
                    .zip(part[2].as_u64())
                    .map(|((from, to), start)| (from, to, start))
                    .filter(|(from, to, start)| {
                        *from >= cursor && *to > *from && *start <= 86_400_000
                    })
                else {
                    continue;
                };
                result.push_str(&text[cursor..from]);
                write_stamp(&mut result, '<', '>', start);
                result.push_str(&text[from..to]);
                if let Some(end) = part[3]
                    .as_u64()
                    .filter(|end| *end > start && *end <= 86_400_000)
                {
                    write_stamp(&mut result, '<', '>', end);
                }
                cursor = to;
            }
        }
        result.push_str(&text[cursor..]);
        result.push('\n');
        if result.len() > MAX_INPUT {
            return None;
        }
    }
    Some(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn utf16(text: &str) -> Vec<u16> {
        text.encode_utf16().collect()
    }

    #[test]
    fn word_timing_keeps_shared_origins_and_utf16_offsets() {
        let input = utf16("[ar:Artist]\r\n[00:01][00:05]🎵<00:01.2>日<00:01.5>本");
        let result = timing(&input, TimingFormat::Lrc).unwrap();
        assert_eq!(&result[..4], [2, 3, 1_000, 5_000]);
        let pieces = result[4..].chunks_exact(4).collect::<Vec<_>>();
        assert_eq!(
            &input[pieces[0][0] as usize..pieces[0][1] as usize],
            utf16("🎵")
        );
        assert_eq!(pieces[1][2..], [1_200, 1_500]);
        assert_eq!(pieces[2][2..], [1_500, UNTIMED]);
        assert!(timing(&utf16("\u{a0}[00:01]text"), TimingFormat::Lrc).is_none());
    }

    #[test]
    fn qrc_word_timing_supports_both_timestamp_orders() {
        let numeric = timing(
            &utf16("[2400,500]日(2400,100)本(2600,200)"),
            TimingFormat::Qrc,
        )
        .unwrap();
        let clock = timing(
            &utf16("[00:02.400](2400,100)日(2600,200)本"),
            TimingFormat::Qrc,
        )
        .unwrap();
        for result in [&numeric, &clock] {
            assert_eq!(result[2], 2400);
            assert_eq!(result[5..7], [2400, 2500]);
            assert_eq!(result[9..11], [2600, 2800]);
        }
    }

    #[test]
    fn preserves_original_utf16_spans_and_timestamp_order() {
        let input = utf16("[ar:artist]\r\n\t[01:99][00:04][01:02:3] 日本語 🎵 \r\n[999:00.123]");
        let mut cues = Vec::new();
        assert!(scan(&input, |cue| cues.push(cue)));
        assert_eq!(
            cues.iter().map(|cue| cue.milliseconds).collect::<Vec<_>>(),
            [4_000, 62_300, 59_940_123]
        );
        assert_eq!(&input[cues[0].text.clone()], utf16(" 日本語 🎵 "));
        assert!(input[cues[2].text.clone()].is_empty());
        assert!(!scan(&utf16("[00:01]<00:02>music"), |_| {}));
        assert!(!scan(&utf16(&"[00:01]\n".repeat(MAX_CUES)), |_| {}));
        assert!(!scan(&utf16("\u{feff}[00:01]Other"), |_| {}));
    }
}
