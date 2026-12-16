use super::{Error, Result};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::fmt::Write;

#[derive(Clone, Copy, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum LyricsSource {
    Lrclib,
    LyricsOvh,
    JapaneseCatalogs,
}

pub fn lyric_sources(first: Option<LyricsSource>, fallback: Option<LyricsSource>) -> Value {
    let selected = first.unwrap_or(LyricsSource::Lrclib);
    let mut order = vec![selected];
    for candidate in [
        first.is_none().then_some(LyricsSource::LyricsOvh),
        fallback,
        fallback.map(|_| LyricsSource::JapaneseCatalogs),
    ]
    .into_iter()
    .flatten()
    {
        if !order.contains(&candidate) {
            order.push(candidate);
        }
    }
    json!({"sources": order})
}

pub(super) fn escape(text: &str) -> String {
    let mut escaped = String::new();
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            escaped.push(char::from(byte));
        } else {
            let _ = write!(escaped, "%{byte:02X}");
        }
    }
    escaped
}

pub(super) fn lyric_url(
    source: LyricsSource,
    title: &str,
    artist: &str,
    duration_ms: u64,
) -> Result<Value> {
    if title.trim().is_empty() || title.len() > 4096 || artist.len() > 4096 {
        return Err(Error::InvalidInput);
    }
    let title = escape(&title.trim().chars().take(1000).collect::<String>());
    let artist = escape(&artist.trim().chars().take(1000).collect::<String>());
    let duration = if (1000..=3_600_000).contains(&duration_ms) {
        format!("&duration={}", duration_ms / 1000)
    } else {
        String::new()
    };
    let url = match source {
        LyricsSource::Lrclib => {
            format!("https://lrclib.net/api/get?track_name={title}&artist_name={artist}{duration}")
        }
        LyricsSource::LyricsOvh if !artist.is_empty() => {
            format!("https://api.lyrics.ovh/v1/{artist}/{title}")
        }
        LyricsSource::LyricsOvh => return Ok(json!({"url":null})),
        LyricsSource::JapaneseCatalogs => format!(
            "https://api.liriqo-alfarrizi.my.id/v1/lyrics?title={title}&artist={artist}&fast=1{duration}"
        ),
    };
    Ok(json!({"url":url}))
}

pub(super) fn lyric_response(
    source: LyricsSource,
    title: &str,
    artist: &str,
    duration_ms: u64,
    response: &Value,
) -> Result<Value> {
    let fields: &[&str] = match source {
        LyricsSource::Lrclib => &["syncedLyrics", "plainLyrics"],
        LyricsSource::LyricsOvh => &["lyrics"],
        LyricsSource::JapaneseCatalogs => {
            return catalog_lyrics(title, artist, duration_ms, response);
        }
    };
    let lyrics = fields
        .iter()
        .filter_map(|key| response[*key].as_str())
        .find(|text| !text.trim().is_empty() && text.len() <= crate::lyrics::MAX_INPUT);
    Ok(json!({"lyrics":lyrics}))
}

/// Match a recording before materializing provider timestamps for the shared LRC parser.
pub fn catalog_lyrics(
    title: &str,
    artist: &str,
    duration_ms: u64,
    response: &Value,
) -> Result<Value> {
    if title.len() > 4096 || artist.len() > 4096 || !response.is_object() {
        return Err(Error::InvalidInput);
    }
    if !response["error"].is_null() {
        return Err(Error::InvalidInput);
    }
    let fold = |name: &str| {
        name.chars()
            .filter(|c| c.is_alphanumeric())
            .flat_map(char::to_lowercase)
            .collect::<String>()
    };
    let title = fold(title);
    let artists = |name: &str| {
        name.split([',', '、', ';'])
            .map(fold)
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
    };
    let artist = artists(artist);
    let unavailable = json!({"lyrics":null});
    if title.is_empty() || artist.is_empty() {
        return Ok(unavailable);
    }
    let metadata = &response["metadata"];
    let field = |row: &Value, name: &str| {
        let value = &row[name];
        if value.is_null() {
            metadata[name].clone()
        } else {
            value.clone()
        }
    };
    let candidates = response
        .get("primary")
        .into_iter()
        .chain(response["tracks"].as_array().into_iter().flatten().take(12));
    let mut fallback = None;
    let mut line_synced = None;
    for row in candidates {
        if field(row, "title")
            .as_str()
            .is_none_or(|value| fold(value) != title)
            || field(row, "artist")
                .as_str()
                .is_none_or(|value| !artists(value).iter().any(|part| artist.contains(part)))
        {
            continue;
        }
        let duration = field(row, "duration");
        let seconds = duration.as_f64().or_else(|| {
            let (minutes, seconds) = duration.as_str()?.split_once(':')?;
            let seconds = seconds.parse::<u16>().ok().filter(|v| *v < 60)?;
            Some(f64::from(minutes.parse::<u16>().ok()?) * 60.0 + f64::from(seconds))
        });
        if duration_ms > 0
            && seconds
                .filter(|value| value.is_finite() && *value > 0.0)
                .is_some_and(|value| (value * 1000.0 - duration_ms as f64).abs() > 5000.0)
        {
            continue;
        }
        const LIMIT: usize = 256 * 1024;
        if row["syncLevel"].as_str() != Some("plain")
            && let Some(lines) = row["timed"].as_array().filter(|lines| lines.len() <= 2000)
        {
            use std::fmt::Write;
            let mut lrc = String::new();
            let mut fine = false;
            for (index, line) in lines.iter().enumerate() {
                let (Some(start), Some(text)) = (line["start"].as_f64(), line["text"].as_str())
                else {
                    continue;
                };
                let text = text.trim();
                if !(0.0..=3_599_999.0).contains(&start)
                    || text.is_empty()
                    || duration_ms > 0 && start > duration_ms.saturating_add(5000) as f64
                    || lrc.len() + text.len() + 16 > LIMIT
                {
                    continue;
                }
                let ms = start.round() as u64;
                let text = text.replace(['\r', '\n'], " ");
                let rendered = catalog_word_timing(row, line, index, &text, ms, duration_ms);
                let text = match rendered {
                    Some(timed) if lrc.len() + timed.len() + 16 <= LIMIT => {
                        fine = true;
                        timed
                    }
                    _ => text,
                };
                let _ = writeln!(
                    lrc,
                    "[{:02}:{:02}.{:03}]{}",
                    ms / 60_000,
                    ms / 1000 % 60,
                    ms % 1000,
                    text
                );
            }
            if fine {
                return Ok(json!({"lyrics":lrc}));
            }
            if !lrc.is_empty() && line_synced.is_none() {
                line_synced = Some(lrc);
            }
        }
        if fallback.is_none() {
            fallback = row["plain"]
                .as_str()
                .map(str::trim)
                .filter(|text| !text.is_empty() && text.len() <= LIMIT);
        }
    }
    Ok(json!({"lyrics":line_synced.as_deref().or(fallback)}))
}

fn catalog_word_timing(
    row: &Value,
    line: &Value,
    index: usize,
    text: &str,
    at: u64,
    duration: u64,
) -> Option<String> {
    use std::fmt::Write;
    let id = line["id"].as_u64().unwrap_or(index as u64);
    let words = &row["words"];
    let words = line["syllables"]
        .as_array()
        .or_else(|| line["words"].as_array())
        .or_else(|| {
            let index = u64::try_from(index).ok()?;
            words
                .get(id.to_string())
                .or_else(|| words.get(index.to_string()))
                .or_else(|| words.get(id as usize))
                .or_else(|| words.get(index as usize))?
                .as_array()
        })?;
    let ceiling = if duration == 0 {
        3_599_999
    } else {
        duration.saturating_add(5000).min(3_599_999)
    };
    let mut clock = at;
    let mut cursor = 0;
    let mut output = String::new();
    for word in words
        .iter()
        .take(512)
        .flat_map(|word| {
            word["syllables"]
                .as_array()
                .map_or_else(|| std::slice::from_ref(word), Vec::as_slice)
        })
        .take(256)
    {
        let Some(fragment) = word["text"]
            .as_str()
            .or_else(|| word["word"].as_str())
            .map(str::trim)
            .filter(|value| !value.is_empty())
        else {
            continue;
        };
        let Some(start) = word["start"]
            .as_f64()
            .filter(|time| (*time >= clock as f64) && *time <= ceiling as f64)
        else {
            continue;
        };
        let Some(offset) = text[cursor..].find(fragment) else {
            continue;
        };
        let position = cursor + offset;
        let end = word["end"]
            .as_f64()
            .or_else(|| word["duration"].as_f64().map(|length| start + length))
            .filter(|end| *end > start && *end <= ceiling as f64);
        output.push_str(&text[cursor..position]);
        clock = start.round() as u64;
        let _ = write!(
            output,
            "<{:02}:{:02}.{:03}>",
            clock / 60_000,
            clock / 1000 % 60,
            clock % 1000
        );
        output.push_str(fragment);
        cursor = position + fragment.len();
        if let Some(end) = end {
            clock = end.round() as u64;
            let _ = write!(
                output,
                "<{:02}:{:02}.{:03}>",
                clock / 60_000,
                clock / 1000 % 60,
                clock % 1000
            );
        }
    }
    if cursor == 0 {
        return None;
    }
    output.push_str(&text[cursor..]);
    Some(output)
}

#[derive(Clone, Copy, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Translator {
    DeepL,
    Google,
    MyMemory,
}

pub fn translation_batches(provider: Translator, lengths: &[usize]) -> Result<Value> {
    Ok(json!({"batches":batch_indices(provider, lengths)?}))
}

fn batch_indices(provider: Translator, lengths: &[usize]) -> Result<Vec<Vec<usize>>> {
    if lengths.len() > 500 {
        return Err(Error::Limit);
    }
    let limit = match provider {
        Translator::DeepL => 112 * 1024,
        Translator::Google => 5800,
        Translator::MyMemory => 480,
    };
    let mut size = 0;
    let mut current = Vec::new();
    let mut result = Vec::new();
    for (index, &bytes) in lengths.iter().enumerate() {
        if bytes > limit {
            continue;
        }
        if !current.is_empty() && (current.len() == 50 || size + bytes + 3 > limit) {
            result.push(std::mem::take(&mut current));
            size = 0;
        }
        current.push(index);
        size += bytes + 3;
    }
    if !current.is_empty() {
        result.push(current);
    }
    Ok(result)
}

pub(super) fn lyric_translation_plan(
    document: &Value,
    direction: &str,
    providers: &[Translator],
) -> Result<Value> {
    let (source, target) = match direction {
        "japaneseEnglish" => ("ja", "en"),
        "englishJapanese" => ("en", "ja"),
        direction => direction.split_once(':').ok_or(Error::InvalidInput)?,
    };
    let lines: Vec<&str> = if let Some(text) = document["plain"].as_str() {
        text.lines().take(500).collect()
    } else {
        document["lines"]
            .as_array()
            .ok_or(Error::InvalidInput)?
            .iter()
            .take(500)
            .map(|line| line["text"].as_str().unwrap_or(""))
            .collect()
    };
    let cached = |index: usize| {
        document["translation"]
            .get(index)
            .and_then(Value::as_str)
            .is_some_and(|value| !value.is_empty())
    };
    let eligible: Vec<_> = lines.iter().enumerate().filter(|(index, line)| {
        let japanese_required = source == "ja" && target == "en";
        let missing_japanese = japanese_required && !line.chars().any(|ch| {
            matches!(ch, '\u{3040}'..='\u{30ff}' | '\u{3400}'..='\u{9fff}' | '\u{ff66}'..='\u{ff9f}')
        });
        !(cached(*index) || line.trim().is_empty() || missing_japanese)
    }).collect();
    let mut requests = Vec::new();
    for &provider in providers {
        let lengths: Vec<_> = eligible
            .iter()
            .map(|(_, line)| match provider {
                Translator::Google => escape(line).len(),
                Translator::DeepL => {
                    serde_json::to_string(line).map_or(usize::MAX, |value| value.len())
                }
                Translator::MyMemory => line.len(),
            })
            .collect();
        for batch in batch_indices(provider, &lengths)? {
            if provider == Translator::DeepL {
                let target = match target {
                    "en" => "EN-US".into(),
                    "pt" => "PT-BR".into(),
                    "zh" => "ZH-HANS".into(),
                    language => language.to_ascii_uppercase(),
                };
                let mut body = json!({"target_lang":target,"preserve_formatting":true,
                    "text":batch.iter().map(|&index| eligible[index].1).collect::<Vec<_>>()});
                if source != "auto" {
                    body["source_lang"] = json!(source.to_ascii_uppercase());
                }
                let indices = batch
                    .into_iter()
                    .map(|index| eligible[index].0)
                    .collect::<Vec<_>>();
                requests.push(
                    json!({"provider":provider,"url":"https://api-free.deepl.com/v2/translate",
                    "indices":indices,"body":body}),
                );
                continue;
            }
            let text = escape(
                &batch
                    .iter()
                    .map(|&index| *eligible[index].1)
                    .collect::<Vec<_>>()
                    .join("\n"),
            );
            let url = match provider {
                Translator::Google => format!(
                    "https://translate.googleapis.com/translate_a/single?client=gtx&sl={source}&tl={target}&dt=t&q={text}"
                ),
                Translator::MyMemory => format!(
                    "https://api.mymemory.translated.net/get?langpair={source}%7C{target}&mt=1&q={text}"
                ),
                Translator::DeepL => unreachable!(),
            };
            let indices: Vec<_> = batch.into_iter().map(|index| eligible[index].0).collect();
            requests.push(json!({"provider":provider,"url":url,"indices":indices}));
        }
    }
    Ok(json!({"requests": requests,"line_count":lines.len()}))
}

pub(super) fn lyric_translation_response(
    provider: Translator,
    response: &Value,
    count: usize,
) -> Result<Value> {
    if !(1..=50).contains(&count) {
        return Err(Error::InvalidInput);
    }
    let text = match provider {
        Translator::Google => {
            let rows = response
                .get(0)
                .and_then(Value::as_array)
                .ok_or(Error::InvalidInput)?;
            rows.iter()
                .map(|row| {
                    row.get(0)
                        .and_then(Value::as_str)
                        .ok_or(Error::InvalidInput)
                })
                .collect::<Result<String>>()?
        }
        Translator::MyMemory => {
            if response["responseStatus"].as_u64() != Some(200) || response["quotaFinished"] == true
            {
                return Err(Error::InvalidInput);
            }
            unescape_translation(
                response["responseData"]["translatedText"]
                    .as_str()
                    .ok_or(Error::InvalidInput)?,
            )
        }
        Translator::DeepL => {
            let translations = response["translations"]
                .as_array()
                .filter(|lines| lines.len() == count)
                .ok_or(Error::InvalidInput)?;
            let lines = translations
                .iter()
                .map(|sample| {
                    sample["text"]
                        .as_str()
                        .map(str::trim)
                        .filter(|text| {
                            !text.is_empty() && text.len() <= 8192 && !text.contains(['\r', '\n'])
                        })
                        .ok_or(Error::InvalidInput)
                })
                .collect::<Result<Vec<_>>>()?;
            return Ok(json!({"lines":lines}));
        }
    };
    let lines: Vec<_> = text.trim().lines().map(str::trim).collect();
    if lines.len() != count
        || lines
            .iter()
            .any(|line| line.is_empty() || line.len() > 8192)
    {
        return Err(Error::InvalidInput);
    }
    Ok(json!({"lines":lines}))
}

fn unescape_translation(text: &str) -> String {
    let mut result = String::with_capacity(text.len());
    let mut remainder = text;
    while let Some((prefix, entity)) = remainder.split_once('&') {
        result.push_str(prefix);
        let decoded = entity
            .as_bytes()
            .iter()
            .take(16)
            .position(|&byte| byte == b';')
            .map(|end| &entity[..end])
            .and_then(|name| {
                match name {
                    "amp" => Some('&'),
                    "lt" => Some('<'),
                    "gt" => Some('>'),
                    "quot" => Some('"'),
                    "apos" => Some('\''),
                    "nbsp" => Some(' '),
                    _ => {
                        let numeric = name.strip_prefix('#')?;
                        let code = if let Some(hex) = numeric.strip_prefix(['x', 'X']) {
                            u32::from_str_radix(hex, 16).ok()?
                        } else {
                            numeric.parse().ok()?
                        };
                        char::from_u32(code)
                    }
                }
                .map(|ch| (name.len() + 1, ch))
            });
        if let Some((length, ch)) = decoded {
            result.push(ch);
            remainder = &entity[length..];
        } else {
            result.push('&');
            remainder = entity;
        }
    }
    result.push_str(remainder);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalog_word_clocks_keep_unicode_and_ignore_unmatched_fragments() {
        let response = json!({"primary":{"title":"Song","artist":"Artist","timed":[{
            "start":1000, "text":"星 空", "syllables":[
                {"text":"星","start":1100,"end":1300}, {"text":"unused","start":1400},
                {"text":"空","start":1500,"end":1800}]}]}});
        let lyrics = catalog_lyrics("Song", "Artist", 20_000, &response).unwrap();
        assert_eq!(
            lyrics["lyrics"],
            "[00:01.000]<00:01.100>星<00:01.300> <00:01.500>空<00:01.800>\n"
        );
    }

    #[test]
    fn catalogue_rejects_other_recordings_and_prefers_valid_timing() {
        let response = json!({"primary":{"title":"Song","artist":"Other","plain":"wrong"},
            "tracks":[{"title":"Song","artist":"Artist","duration":"2:00","plain":"wrong edit"},
                {"title":"Song","artist":"Artist","duration":90,"plain":"untimed"},
                {"title":"Song","artist":"Artist、Guest","duration":"1:30",
                 "timed":[{"start":1234,"text":"Line"},{"start":99000,"text":"Out of range"}]}]});
        assert_eq!(
            catalog_lyrics("song", "artist", 90_000, &response).unwrap()["lyrics"],
            "[00:01.234]Line\n"
        );
        assert!(
            catalog_lyrics("song", "different artist", 90_000, &response).unwrap()["lyrics"]
                .is_null()
        );
    }

    #[test]
    fn provider_order_and_batch_limits_preserve_existing_semantics() {
        assert_eq!(
            lyric_sources(Some(LyricsSource::LyricsOvh), Some(LyricsSource::LyricsOvh))["sources"],
            json!(["lyrics_ovh", "japanese_catalogs"])
        );
        assert_eq!(
            lyric_sources(None, None)["sources"],
            json!(["lrclib", "lyrics_ovh"])
        );
        assert_eq!(
            translation_batches(Translator::MyMemory, &[480, 481, 0, 200, 276]).unwrap()["batches"],
            json!([[0], [2, 3], [4]])
        );
        assert_eq!(
            translation_batches(Translator::DeepL, &[1; 51]).unwrap()["batches"][1],
            json!([50])
        );
    }
}
