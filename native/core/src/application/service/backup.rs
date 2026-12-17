//! Exchange supported sections of the Flutter partial backup format.
use super::{
    Error, Result,
    repository::{Preferences, Repository},
};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, value::RawValue};
use sha2::{Digest, Sha256};

pub(super) const FIELDS: &[(&str, &str)] = &[
    ("volume", "volume"),
    ("repeatMode", "repeat"),
    ("automaticLyrics", "automatic_lyrics"),
    ("automaticTranslation", "automatic_translation"),
    ("reducedMotion", "reduced_motion"),
    ("automaticUpdates", "automatic_updates"),
    ("autoMix", "auto_mix"),
    ("lyricsFirst", "lyrics_first"),
    ("lyricsFallback", "lyrics_fallback"),
    ("translationFirst", "translation_first"),
    ("translationFallback", "translation_fallback"),
    ("translationDirection", "translation_direction"),
    ("defaultInterface", "default_interface"),
    ("navigationStyle", "navigation_style"),
    ("navigationRadius", "navigation_radius"),
    ("librarySort", "library_sort"),
    ("libraryScrollDirection", "library_scroll_direction"),
    ("videoChannelId", "video_channel_id"),
];

pub(super) const VIDEO_FIELDS: &[(&str, &str)] = &[
    ("librarySort", "video_library_sort"),
    ("defaultVideoSpeed", "video_speed"),
    ("seekSeconds", "video_seek_seconds"),
    ("autoSkip", "video_auto_skip"),
    ("autoplay", "video_autoplay"),
    ("autoAdvance", "video_auto_advance"),
    ("audioPitchCorrection", "video_pitch_correction"),
];

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Envelope<'a> {
    format: &'a str,
    version: u8,
    created_at: &'a str,
    #[serde(borrow)]
    data: &'a RawValue,
    sha256: String,
}

#[derive(Deserialize, Serialize)]
pub(super) struct RestorePoint {
    pub before: Preferences,
    pub after: Preferences,
}

impl RestorePoint {
    pub fn undo(&self, current: &Preferences) -> Result<(Preferences, usize)> {
        let to_fields = |preferences: &Preferences| match serde_json::to_value(preferences) {
            Ok(Value::Object(map)) => Ok(map),
            _ => Err(Error::Storage),
        };
        let before = to_fields(&self.before)?;
        let after = to_fields(&self.after)?;
        let mut candidate = to_fields(current)?;
        let mut undone = 0;
        for (key, previous) in before {
            if let Some(value) = candidate.get_mut(&key)
                && after.get(&key) == Some(&*value)
                && *value != previous
            {
                *value = previous;
                undone += 1;
            }
        }
        let preferences: Preferences =
            serde_json::from_value(Value::Object(candidate)).map_err(|_| Error::Storage)?;
        preferences.validate()?;
        Ok((preferences, undone))
    }
}

fn stamp_valid(stamp: &str) -> bool {
    let bytes = stamp.as_bytes();
    matches!(bytes.len(), 20 | 24 | 27)
        && bytes.last() == Some(&b'Z')
        && bytes[..bytes.len() - 1]
            .iter()
            .enumerate()
            .all(|(index, byte)| match index {
                4 | 7 => *byte == b'-',
                10 => *byte == b'T',
                13 | 16 => *byte == b':',
                19 => *byte == b'.',
                _ => byte.is_ascii_digit(),
            })
}

// Whitespace is the only difference between Flutter's compact digest input and
// its pretty-printed envelope. Keep key order and all bytes inside JSON strings.
fn digest(data: &str) -> String {
    let mut quoted = false;
    let mut escaped = false;
    let mut hash = Sha256::new();
    let mut compact = Vec::with_capacity(data.len());
    for byte in data.bytes() {
        if quoted || !byte.is_ascii_whitespace() {
            compact.push(byte);
        }
        if escaped {
            escaped = false;
        } else if quoted && byte == b'\\' {
            escaped = true;
        } else if byte == b'"' {
            quoted = !quoted;
        }
    }
    hash.update(&compact);
    format!("{:x}", hash.finalize())
}

pub fn export(preferences: &Preferences, created_at: &str) -> Result<Value> {
    let settings = serde_json::to_value(preferences).map_err(|_| Error::InvalidInput)?;
    let mut data = Map::new();
    for &(wire, native) in FIELDS {
        let value = match wire {
            "lyricsFallback" if settings[native] == settings["lyrics_first"] => Value::Null,
            "translationFallback" if settings[native] == settings["translation_first"] => {
                Value::Null
            }
            _ => settings[native].clone(),
        };
        data.insert(wire.into(), value);
    }
    let video: Map<String, Value> = VIDEO_FIELDS
        .iter()
        .map(|&(wire, native)| (wire.to_owned(), settings[native].clone()))
        .collect();
    data.insert("_videoPlayback".into(), Value::Object(video));
    encode_backup(&data, created_at)
}

// Same section ownership as Flutter BackupSection. Never export fields from
// an unselected section, even if the complete account snapshot contains them.
pub(super) fn select_sections(data: &mut Map<String, Value>, sections: &[String]) -> Result<()> {
    use std::collections::BTreeSet;
    if sections.len() > 16 {
        return Err(Error::InvalidInput);
    }
    let mut top = BTreeSet::new();
    let mut video = BTreeSet::new();
    for section in sections {
        let (fields, video_fields): (&[&str], &[&str]) = match section.as_str() {
            "playlists" => (&["playlists"], &[]),
            "favorites" => (&["favoriteIds"], &[]),
            "recent" => (&["recentIds"], &[]),
            "listening" => (&["listening"], &[]),
            "channels" => (&["selectedChannels", "videoChannelId"], &[]),
            "hiddenChannels" => (&["_hiddenMusicChannelIds", "_hiddenVideoChannelIds"], &[]),
            "videoHistory" => (&["videoActivity"], &[]),
            "watching" => (&["videoWatching"], &["watchingDays"]),
            "videoBookmarks" => (&[], &["bookmarks", "skipSegments"]),
            "visualizer" => (&["_musicVisualizer"], &[]),
            "preferences" => (
                &[
                    "defaultInterface",
                    "navigationStyle",
                    "navigationRadius",
                    "libraryScrollDirection",
                    "reducedMotion",
                    "automaticUpdates",
                ],
                &[],
            ),
            "musicPlayback" => (&["volume", "autoMix", "librarySort", "repeatMode"], &[]),
            "lyrics" => (
                &[
                    "automaticLyrics",
                    "automaticTranslation",
                    "keepArtwork",
                    "artworkPreload",
                    "lyricsFirst",
                    "lyricsFallback",
                    "translationFirst",
                    "translationFallback",
                    "translationDirection",
                ],
                &[],
            ),
            "videoPlayback" => (
                &[],
                &[
                    "librarySort",
                    "autoAdvance",
                    "background",
                    "autoPip",
                    "volumeBoost",
                    "autoplay",
                    "audioPitchCorrection",
                    "defaultVideoSpeed",
                    "autoSkip",
                    "gpuNext",
                    "matchRefreshRate",
                    "hdrProfile",
                    "ambientMode",
                ],
            ),
            "videoControls" => (
                &[],
                &[
                    "seekSeconds",
                    "gestures",
                    "gestureOptions",
                    "strictDoubleTap",
                    "transparentControls",
                    "animation",
                    "controlLayouts",
                    "orientations",
                ],
            ),
            "videoSubtitles" => (
                &[],
                &["subtitleStyle", "snapshotSubtitles", "channelSettings"],
            ),
            _ => return Err(Error::InvalidInput),
        };
        top.extend(fields.iter().copied());
        video.extend(video_fields.iter().copied());
    }
    if let Some(value) = data
        .get_mut("_videoPlayback")
        .and_then(Value::as_object_mut)
    {
        value.retain(|key, _| video.contains(key.as_str()));
        if !value.is_empty() {
            top.insert("_videoPlayback");
        }
    }
    data.retain(|key, _| top.contains(key.as_str()));
    Ok(())
}

pub(super) fn merge_recent_ids(
    repository: &Repository,
    installation: &str,
    telegram: Option<&str>,
    data: &mut Map<String, Value>,
) -> Result<()> {
    let local = super::activity::history(&repository.db, installation, false, false, 100)?;
    let remote = telegram
        .map(|scope| super::activity::history(&repository.db, scope, true, false, 100))
        .transpose()?;
    let mut recent: Vec<_> = local["recent"]
        .as_array()
        .into_iter()
        .flatten()
        .chain(
            remote
                .iter()
                .flat_map(|value| value["recent"].as_array().into_iter().flatten()),
        )
        .filter_map(|row| Some((row["played_at_ms"].as_i64()?, row["id"].as_str()?)))
        .collect();
    recent.sort_by_key(|entry| std::cmp::Reverse(entry.0));
    let mut seen = std::collections::BTreeSet::new();
    let mut ids: Vec<_> = recent
        .into_iter()
        .filter(|(_, id)| seen.insert((*id).to_owned()))
        .map(|(_, id)| Value::String(id.to_owned()))
        .take(100)
        .collect();
    if let Some(old) = data.get("recentIds").and_then(Value::as_array) {
        for id in old.iter().filter_map(Value::as_str) {
            if ids.len() == 100 {
                break;
            }
            if seen.insert(id.to_owned()) {
                ids.push(Value::String(id.to_owned()));
            }
        }
    }
    data.insert("recentIds".into(), Value::Array(ids));
    Ok(())
}

pub(super) fn encode_backup(data: &Map<String, Value>, created_at: &str) -> Result<Value> {
    if !stamp_valid(created_at) {
        return Err(Error::InvalidInput);
    }
    let raw = RawValue::from_string(serde_json::to_string(data).map_err(|_| Error::InvalidInput)?)
        .map_err(|_| Error::InvalidInput)?;
    let backup = Envelope {
        format: "auralis-backup",
        version: 3,
        created_at,
        data: &raw,
        sha256: digest(raw.get()),
    };
    Ok(
        serde_json::json!({"text":serde_json::to_string_pretty(&backup).map_err(|_| Error::InvalidInput)?}),
    )
}

pub(super) fn migration_fields(
    text: &str,
    db: &rusqlite::Connection,
) -> Result<Map<String, Value>> {
    if text.len() > 64 * 1024 * 1024 {
        return Err(Error::Limit);
    }
    // Installed Flutter settings contain private runtime state alongside
    // preferences. Only the known portable fields are allowed past this point.
    let keys: std::collections::BTreeMap<String, &RawValue> =
        serde_json::from_str(text).map_err(|_| Error::InvalidInput)?;
    if keys.contains_key("format") {
        return verify(text);
    }
    let raw: Map<String, Value> = serde_json::from_str(text).map_err(|_| Error::InvalidInput)?;
    if !raw.contains_key("volume")
        || !raw.contains_key("repeatMode")
        || !raw.contains_key("playlists")
        || !raw.contains_key("selectedChannels")
    {
        return Err(Error::InvalidInput);
    }
    let history = raw
        .get("_videoPlayback")
        .and_then(Value::as_object)
        .map(|video| legacy_history(db, video))
        .transpose()?
        .flatten();
    let mut fields = raw;
    if let Some(value) = fields.remove("_reduceAnimations").filter(Value::is_boolean) {
        fields.insert("reducedMotion".into(), value);
    }
    fields.retain(|key, _| {
        FIELDS.iter().any(|(wire, _)| *wire == key.as_str())
            || RETAINED.contains(&key.as_str())
            || matches!(
                key.as_str(),
                "_videoPlayback"
                    | "favoriteIds"
                    | "playlists"
                    | "videoActivity"
                    | "_nativeMusicCollectionScope"
                    | "_localMediaLinks"
                    | "_portableMedia"
            )
    });
    if let Some(video) = fields
        .get_mut("_videoPlayback")
        .and_then(Value::as_object_mut)
    {
        if let Some(counters) = video.remove("videoWatching").filter(Value::is_object) {
            fields.entry("videoWatching").or_insert(counters);
        }
    }
    if let Some(video) = fields
        .get_mut("_videoPlayback")
        .and_then(Value::as_object_mut)
    {
        video.retain(|key, _| {
            RETAINED_VIDEO.contains(&key.as_str())
                || matches!(key.as_str(), "mpvConfig" | "inputConfig" | "commands")
                || VIDEO_FIELDS.iter().any(|(wire, _)| *wire == key.as_str())
        });
    }
    if let Some(history) = history {
        fields
            .entry("videoActivity")
            .or_insert(serde_json::to_value(history).map_err(|_| Error::Storage)?);
    }
    Ok(fields)
}

fn legacy_history(
    db: &rusqlite::Connection,
    video: &Map<String, Value>,
) -> Result<Option<VideoHistory>> {
    let mut recent = std::collections::BTreeMap::<String, VideoRecent>::new();
    let positions = video.get("positions").and_then(Value::as_object);
    let mut date =
        db.prepare_cached("SELECT CAST(round((julianday(?1) - 2440587.5) * 86400000) AS INTEGER)")?;
    if let Some(entries) = video.get("history").and_then(Value::as_array) {
        for entry in entries.iter().rev() {
            if recent.len() == 300 {
                break;
            }
            let source = &entry["source"];
            let Some(id) = source["message"]
                .as_str()
                .filter(|id| telegram_message_id(id))
            else {
                continue;
            };
            let Some(title) = source["title"]
                .as_str()
                .filter(|text| text.encode_utf16().count() <= 512)
            else {
                continue;
            };
            let Some(at) = entry["at"].as_str().filter(|text| text.len() <= 35) else {
                continue;
            };
            let opened_at = date.query_row([at], |row| row.get::<_, Option<i64>>(0))?;
            let Some(opened_at) =
                opened_at.filter(|value| (0..=8_640_000_000_000_000).contains(value))
            else {
                continue;
            };
            let channel = source["channel"]
                .as_str()
                .filter(|text| text.encode_utf16().count() <= 256)
                .unwrap_or_default();
            let position = positions
                .and_then(|map| map.get(&format!("telegram:{id}")))
                .and_then(Value::as_u64)
                .unwrap_or_default()
                .min(31_536_000_000);
            let item = VideoRecent {
                title: title.into(),
                channel: channel.into(),
                opened_at: opened_at as u64,
                position,
            };
            if recent
                .get(id)
                .is_none_or(|old| old.opened_at < item.opened_at)
            {
                recent.insert(id.into(), item);
            }
        }
    }
    let watched: Vec<String> = video
        .get("watched")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .filter(|id| telegram_message_id(id))
        .take(50_000)
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .map(str::to_owned)
        .collect();
    Ok((!recent.is_empty() || !watched.is_empty()).then_some(VideoHistory { recent, watched }))
}

pub(super) fn verify(text: &str) -> Result<Map<String, Value>> {
    if text.len() > 64 * 1024 * 1024 {
        return Err(Error::Limit);
    }
    let envelope: Envelope<'_> = serde_json::from_str(text).map_err(|_| Error::InvalidInput)?;
    if envelope.format != "auralis-backup"
        || !matches!(envelope.version, 1..=3)
        || !stamp_valid(envelope.created_at)
        || digest(envelope.data.get()) != envelope.sha256
    {
        return Err(Error::InvalidInput);
    }
    serde_json::from_str(envelope.data.get()).map_err(|_| Error::InvalidInput)
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(super) struct VideoHistory {
    pub recent: std::collections::BTreeMap<String, VideoRecent>,
    pub watched: Vec<String>,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct VideoRecent {
    pub title: String,
    pub channel: String,
    pub opened_at: u64,
    pub position: u64,
}

pub(super) fn video_history(text: &str) -> Result<VideoHistory> {
    let mut fields = verify(text)?;
    video_history_fields(&mut fields)
}

pub(super) fn video_history_fields(fields: &mut Map<String, Value>) -> Result<VideoHistory> {
    let payload = fields.remove("videoActivity").ok_or(Error::NotFound)?;
    let history: VideoHistory = serde_json::from_value(payload).map_err(|_| Error::InvalidInput)?;
    if history.recent.len() > 300
        || history.watched.len() > 50_000
        || history
            .watched
            .iter()
            .collect::<std::collections::BTreeSet<_>>()
            .len()
            != history.watched.len()
        || history.watched.iter().any(|id| !telegram_message_id(id))
        || history.recent.iter().any(|(id, item)| {
            !telegram_message_id(id)
                || item.title.encode_utf16().count() > 512
                || item.channel.encode_utf16().count() > 256
                || item.opened_at > 8_640_000_000_000_000
                || item.position > 31_536_000_000
        })
    {
        return Err(Error::InvalidInput);
    }
    Ok(history)
}

pub(super) fn telegram_message_id(id: &str) -> bool {
    let digits =
        |value: &str| (1..=19).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_digit());
    id.split_once(':')
        .is_some_and(|(chat, item)| digits(chat.strip_prefix('-').unwrap_or(chat)) && digits(item))
}

pub(super) fn export_video(history: &VideoHistory, created_at: &str) -> Result<Value> {
    let value = serde_json::to_value(history).map_err(|_| Error::Storage)?;
    encode_backup(
        &Map::from_iter([("videoActivity".into(), value)]),
        created_at,
    )
}

pub(super) fn import_collections(
    text: &str,
) -> Result<crate::music_repository::collections::PortableCollections> {
    let mut fields = verify(text)?;
    collections_fields(&mut fields)
}

pub(super) fn collections_fields(
    fields: &mut Map<String, Value>,
) -> Result<crate::music_repository::collections::PortableCollections> {
    let favorites = fields.remove("favoriteIds");
    let playlists = fields.remove("playlists");
    if favorites.is_none() && playlists.is_none() {
        return Err(Error::NotFound);
    }
    let collections = crate::music_repository::collections::PortableCollections {
        favorites: favorites
            .map(serde_json::from_value)
            .transpose()
            .map_err(|_| Error::InvalidInput)?
            .unwrap_or_default(),
        playlists: playlists
            .map(serde_json::from_value)
            .transpose()
            .map_err(|_| Error::InvalidInput)?
            .unwrap_or_default(),
    };
    collections.validate().map_err(|_| Error::InvalidInput)?;
    Ok(collections)
}

pub(super) fn export_collections(
    collections: crate::music_repository::collections::PortableCollections,
    stamp: &str,
) -> Result<Value> {
    let backup = encode_backup(
        &Map::from_iter([
            (
                "favoriteIds".into(),
                serde_json::json!(collections.favorites),
            ),
            ("playlists".into(), serde_json::json!(collections.playlists)),
        ]),
        stamp,
    )?;
    if backup["text"]
        .as_str()
        .is_none_or(|text| text.len() > 8 * 1024 * 1024)
    {
        return Err(Error::Limit);
    }
    Ok(backup)
}

pub fn import(current: &Preferences, text: &str) -> Result<(Preferences, usize)> {
    let fields = verify(text)?;
    let (preferences, count) = preferences(current, &fields)?;
    if count == 0 {
        return Err(Error::NotFound);
    }
    Ok((preferences, count))
}

pub(super) fn preferences(
    current: &Preferences,
    fields: &Map<String, Value>,
) -> Result<(Preferences, usize)> {
    let mut candidate = serde_json::to_value(current).map_err(|_| Error::InvalidInput)?;
    let mut imported = 0;
    for &(wire, native) in FIELDS {
        if let Some(value) = fields.get(wire) {
            candidate[native] = value.clone();
            imported += 1;
        }
    }
    if let Some(video) = fields.get("_videoPlayback") {
        for &(wire, native) in VIDEO_FIELDS {
            if let Some(value) = video.get(wire) {
                candidate[native] = value.clone();
                imported += 1;
            }
        }
    }
    let preferences: Preferences =
        serde_json::from_value(candidate).map_err(|_| Error::InvalidInput)?;
    preferences.validate()?;
    Ok((preferences, imported))
}

// Keep currently unprojected Flutter sections in the selected account. The
// allowlist is the Flutter v3 backup schema, excluding fields native owns.
const RETAINED: &[&str] = &[
    "keepArtwork",
    "artworkPreload",
    "recentIds",
    "selectedChannels",
    "listening",
    "videoWatching",
    "_hiddenMusicChannelIds",
    "_hiddenVideoChannelIds",
    "_musicVisualizer",
];
const RETAINED_VIDEO: &[&str] = &[
    "watchingDays",
    "bookmarks",
    "skipSegments",
    "positions",
    "watchedFiles",
    "background",
    "autoPip",
    "volumeBoost",
    "gpuNext",
    "matchRefreshRate",
    "hdrProfile",
    "ambientMode",
    "gestures",
    "gestureOptions",
    "strictDoubleTap",
    "transparentControls",
    "animation",
    "controlLayouts",
    "orientations",
    "subtitleStyle",
    "snapshotSubtitles",
    "channelSettings",
];

pub(super) fn retained(fields: &Map<String, Value>) -> Vec<(String, &Value)> {
    let mut result = Vec::new();
    for key in RETAINED {
        if let Some(value) = fields.get(*key).filter(|value| match *key {
            "listening" => value.as_object().is_some_and(|map| {
                map.get("tracks")
                    .and_then(Value::as_object)
                    .is_none_or(|tracks| tracks.len() <= 100_000)
                    && map
                        .get("days")
                        .and_then(Value::as_object)
                        .is_none_or(|days| days.len() <= 36_600)
            }),
            "videoWatching" => value.as_object().is_some_and(|map| map.len() <= 50_000),
            _ => true,
        }) {
            result.push((format!("flutter_backup:{key}"), value));
        }
    }
    if let Some(video) = fields.get("_videoPlayback").and_then(Value::as_object) {
        for key in RETAINED_VIDEO {
            if let Some(value) = video
                .get(*key)
                .filter(|value| *key != "watchingDays" || value.is_object())
            {
                result.push((format!("flutter_backup:video:{key}"), value));
            }
        }
    }
    result
}

pub(super) fn fingerprint(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

/// Content-derived identity across platforms. No file path or metadata is synchronized.
pub(super) fn media_fingerprint(
    mut file: std::fs::File,
    start: u64,
    length: Option<u64>,
) -> Result<String> {
    use sha2::{Digest, Sha256};
    use std::io::{Read, Seek, SeekFrom};
    let metadata = file.metadata().map_err(|_| Error::Storage)?;
    if !metadata.is_file() {
        return Err(Error::InvalidInput);
    }
    let size = metadata
        .len()
        .checked_sub(start)
        .ok_or(Error::InvalidInput)?;
    let length = length.unwrap_or(size);
    if length == 0 || length > size {
        return Err(Error::InvalidInput);
    }
    let mut hash = Sha256::new();
    hash.update(b"auralis-local-media-v1");
    hash.update(length.to_be_bytes());
    // ponytail: Bounded sampling keeps first playback responsive on large or remote
    // files. Copy identity is based on size and these three content ranges.
    let mut sample = vec![0; (128 * 1024).min(length) as usize];
    let remaining = length - sample.len() as u64;
    for offset in [0, remaining / 2, remaining] {
        file.seek(SeekFrom::Start(start + offset))
            .map_err(|_| Error::Storage)?;
        file.read_exact(&mut sample).map_err(|_| Error::Storage)?;
        hash.update(&sample);
    }
    Ok(format!("{:x}", hash.finalize()))
}

pub(super) fn local_identity(
    repository: &Repository,
    scope: &str,
    id: &str,
    video: bool,
) -> Result<Option<String>> {
    let links: Value = repository.load_document(scope, "flutter_backup:local_media_links")?;
    if let Some(digest) = linked_identity(&links, id, video) {
        return Ok(Some(digest.to_owned()));
    }
    repository.load_document(scope, &format!("local_media_identity:{id}"))
}

pub(super) fn linked_identity<'a>(links: &'a Value, id: &str, video: bool) -> Option<&'a str> {
    let legacy_id = id
        .strip_prefix("device:")
        .filter(|id| fingerprint(id))
        .map(|hash| {
            if video {
                format!("file:{hash}")
            } else {
                format!("device:{hash}")
            }
        });
    let digest = links[id]
        .as_str()
        .or_else(|| legacy_id.as_ref().and_then(|key| links[key].as_str()));
    digest.filter(|value| fingerprint(value))
}

fn catalogue_edits(media: &Map<String, Value>) -> Option<Map<String, Value>> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    let manifests = media.get("content")?.as_object()?;
    let parts = media.get("contentPart").and_then(Value::as_object);
    let mut edits = Map::new();
    let mut total = 0;
    for (key, header) in manifests {
        if !crate::catalogue_store::portable_edit_key(key) || header["parts"] != 1 {
            continue;
        }
        let Some(digest) = header["digest"]
            .as_str()
            .filter(|digest| fingerprint(digest))
        else {
            continue;
        };
        let Some(encoded) = parts
            .and_then(|parts| parts.get(&format!("{digest}:0")))
            .and_then(Value::as_str)
            .filter(|part| part.len() <= 10_000)
        else {
            continue;
        };
        let Ok(compressed) = STANDARD.decode(encoded) else {
            continue;
        };
        if format!("{:x}", Sha256::digest(&compressed)) != digest {
            continue;
        }
        let Some(raw) = super::gzip::decode(&compressed, 6000) else {
            continue;
        };
        let Ok(value) = serde_json::from_slice::<Value>(&raw) else {
            continue;
        };
        total += raw.len() + key.len();
        if total > 4 * 1024 * 1024 || edits.len() >= 50_000 {
            break;
        }
        edits.insert(key.clone(), value);
    }
    (!edits.is_empty()).then_some(edits)
}

pub(super) fn installed_media(fields: &mut Map<String, Value>) -> Map<String, Value> {
    let mut retained = Map::new();
    if let Some(Value::Object(links)) = fields.remove("_localMediaLinks") {
        let entries: Map<String, Value> = links
            .into_iter()
            .filter(|(key, value)| key.len() <= 512 && value.as_str().is_some_and(fingerprint))
            .take(50_000)
            .collect();
        if !entries.is_empty() {
            retained.insert(
                "flutter_backup:local_media_links".into(),
                Value::Object(entries),
            );
        }
    }
    if let Some(Value::Object(mut media)) = fields.remove("_portableMedia") {
        if let Some(edits) = catalogue_edits(&media) {
            retained.insert("flutter_catalogue_edits".into(), Value::Object(edits));
        }
        if let Some(queue) = media
            .remove("musicSession")
            .and_then(|mut state| state.as_object_mut()?.remove("queue"))
            && let Some(rows) = queue["tracks"].as_array()
        {
            let rows: Vec<_> = rows
                .iter()
                .take(super::portable_queue::LIMIT)
                .filter_map(|row| {
                    let id = row[0].as_str().filter(|id| telegram_message_id(id))?;
                    Some(serde_json::json!({"id":id,"title":row[1],"artist":row[2]}))
                })
                .collect();
            let selected = queue["current"]
                .as_str()
                .and_then(|current| {
                    rows.iter()
                        .position(|track| track["id"].as_str() == Some(current))
                })
                .unwrap_or(0);
            if !rows.is_empty()
                && let Ok(queue) = super::portable_queue::Queue::from_rows(
                    &Value::Array(rows),
                    selected,
                    queue["shuffle"] == true,
                )
                && let Ok(value) = serde_json::to_value(queue)
            {
                retained.insert("portable_music_queue".into(), value);
            }
        }
        for key in ["localVideo", "musicPositions"] {
            if let Some(Value::Object(rows)) = media.remove(key) {
                let rows: Map<String, Value> = rows
                    .into_iter()
                    .filter(|(id, value)| {
                        let position = value.as_u64().is_some_and(|value| value <= 31_536_000_000);
                        if key == "musicPositions" {
                            return position && super::replica::portable_id(id);
                        }
                        match id.split_once(':') {
                            Some((digest, "position")) => fingerprint(digest) && position,
                            Some((digest, "watched")) => fingerprint(digest) && value.is_boolean(),
                            _ => false,
                        }
                    })
                    .take(50_000)
                    .collect();
                let mut rows = rows;
                if key == "musicPositions" {
                    let (telegram, local): (Map<String, Value>, Map<String, Value>) = rows
                        .into_iter()
                        .partition(|(id, _)| telegram_message_id(id));
                    rows = local;
                    if !telegram.is_empty() {
                        retained.insert(
                            "flutter_backup:portable:telegramMusicPositions".into(),
                            Value::Object(telegram),
                        );
                    }
                }
                if !rows.is_empty() {
                    retained.insert(
                        format!("flutter_backup:portable:{key}"),
                        Value::Object(rows),
                    );
                }
            }
        }
    }
    retained
}

pub(super) const VIDEO_ZONES: [&str; 8] = [
    "portrait:topStart",
    "portrait:topEnd",
    "portrait:bottomStart",
    "portrait:bottomEnd",
    "landscape:topStart",
    "landscape:topEnd",
    "landscape:bottomStart",
    "landscape:bottomEnd",
];
pub(super) const VIDEO_PRESENTATION: [&str; 13] = [
    "gestures",
    "gestureOptions",
    "strictDoubleTap",
    "transparentControls",
    "animation",
    "ambientMode",
    "background",
    "autoPip",
    "snapshotSubtitles",
    "volumeBoost",
    "gpuNext",
    "matchRefreshRate",
    "hdrProfile",
];

pub(super) fn valid_presentation(key: &str, slot: Option<&str>, value: &Value) -> bool {
    match (key, slot) {
        ("controlLayouts", Some(zone)) if VIDEO_ZONES.contains(&zone) => {
            value.as_array().is_some_and(|controls| {
                let mut unique = std::collections::BTreeSet::new();
                controls.len() <= (if zone.contains(":top") { 3 } else { 5 })
                    && controls.iter().all(|name| {
                        name.as_str().is_some_and(|name| {
                            matches!(
                                name,
                                "decoder"
                                    | "audio"
                                    | "subtitles"
                                    | "lock"
                                    | "orientation"
                                    | "speed"
                                    | "queue"
                                    | "zoom"
                                    | "screenshot"
                                    | "fullscreen"
                                    | "pip"
                                    | "skipBack"
                                    | "skipForward"
                                    | "stats"
                                    | "skipSegments"
                                    | "customOne"
                                    | "customTwo"
                                    | "customThree"
                            ) && unique.insert(name)
                        })
                    })
            })
        }
        (
            "gestures"
            | "strictDoubleTap"
            | "transparentControls"
            | "background"
            | "autoPip"
            | "snapshotSubtitles"
            | "volumeBoost",
            None,
        ) => value.is_boolean(),
        ("gestureOptions", None) => value.as_object().is_some_and(|fields| {
            fields.iter().all(|(field, value)| match field.as_str() {
                "disabled" => value.as_array().is_some_and(|names| {
                    names.len() <= 13
                        && names.iter().all(|name| {
                            name.as_str().is_some_and(|name| {
                                matches!(
                                    name,
                                    "tapControls"
                                        | "seekDoubleTap"
                                        | "pauseDoubleTap"
                                        | "swipeSeek"
                                        | "swipeVolume"
                                        | "swipeBrightness"
                                        | "pinchZoom"
                                        | "panZoom"
                                        | "holdSpeed"
                                        | "hoverControls"
                                        | "keyboard"
                                        | "spaceHold"
                                        | "tapTime"
                                )
                            })
                        })
                }),
                "seekZonePercent" => value
                    .as_u64()
                    .is_some_and(|n| [25, 30, 36, 40].contains(&n)),
                "swipeSeekSeconds" => value
                    .as_u64()
                    .is_some_and(|n| [30, 60, 120, 240, 600].contains(&n)),
                "spaceHoldMs" => value
                    .as_u64()
                    .is_some_and(|n| [250, 400, 600, 800].contains(&n)),
                "hideSeconds" => value
                    .as_u64()
                    .is_some_and(|n| [0, 2, 4, 6, 10].contains(&n)),
                "swipeSensitivity" | "zoomSensitivity" => value
                    .as_f64()
                    .is_some_and(|n| [0.5, 1.0, 1.5, 2.0].contains(&n)),
                "boostRate" => value
                    .as_f64()
                    .is_some_and(|n| [1.25, 1.5, 1.75, 2.0, 2.5, 3.0].contains(&n)),
                _ => false,
            })
        }),
        ("gpuNext" | "matchRefreshRate", None) => value.is_boolean(),
        ("hdrProfile", None) => value
            .as_str()
            .is_some_and(|profile| super::video_render::hdr(profile).is_some()),
        ("ambientMode", None) => value
            .as_str()
            .is_some_and(|mode| matches!(mode, "off" | "glow" | "frame")),
        ("animation", None) => value.as_str().is_some_and(|name| {
            matches!(name, "standard" | "scale" | "slide" | "fade" | "elastic")
        }),
        _ => false,
    }
}

pub(crate) const SUBTITLE_KEYS: &[&str] = &[
    "sub-scale",
    "secondary-sub-scale",
    "sub-pos",
    "secondary-sub-pos",
    "sub-border-size",
    "sub-shadow-offset",
    "sub-ass-override",
    "sub-bold",
    "sub-italic",
    "sub-delay",
    "secondary-sub-delay",
];

pub(crate) fn subtitle_value(key: &str, value: &str) -> bool {
    if value.len() > 24 {
        return false;
    }
    let range = match key {
        "sub-scale" | "secondary-sub-scale" => (0.4, 2.5),
        "sub-pos" | "secondary-sub-pos" => (0.0, 100.0),
        "sub-border-size" => (0.0, 10.0),
        "sub-shadow-offset" => (0.0, 8.0),
        "sub-delay" | "secondary-sub-delay" => (-8.0, 8.0),
        "sub-ass-override" => return matches!(value, "yes" | "force"),
        "sub-bold" | "sub-italic" => return matches!(value, "yes" | "no"),
        _ => return false,
    };
    value
        .parse::<f64>()
        .is_ok_and(|value| (range.0..=range.1).contains(&value))
}

pub(super) fn timeline(
    repository: &Repository,
    scope: &str,
    local: &str,
    id: &str,
    sync_account: Option<&str>,
) -> Result<Value> {
    let portable = if let Some(owner) = sync_account
        && let Some(hash) = id.strip_prefix("file:").filter(|hash| fingerprint(hash))
        && let Some(digest) = local_identity(repository, local, &format!("device:{hash}"), true)?
    {
        super::replica::stored_content(
            &repository.db,
            owner,
            super::replica::LOCAL_TIMELINE_KIND,
            &digest,
            256 * 1024,
        )?
        .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
    } else {
        None
    };
    let rows = |kind: &str| -> Result<Vec<Value>> {
        let remote = if id.starts_with("telegram:") {
            sync_account
                .map(|account| {
                    super::replica::live_field(
                        &repository.db,
                        account,
                        vec!["videoRecord".into(), kind.into(), id.into()],
                    )
                })
                .transpose()?
                .flatten()
        } else {
            portable.as_ref().and_then(|value| value.get(kind)).cloned()
        };
        let source = match remote {
            Some(value) => value,
            None => {
                let group: Value =
                    repository.load_document(scope, &format!("flutter_backup:video:{kind}"))?;
                group[id].clone()
            }
        };
        let limit = if kind == "bookmarks" { 100 } else { 30 };
        let millis = |value: &Value| value.as_u64().filter(|ms| *ms <= 31_536_000_000);
        let label = |value: &Value| {
            value
                .as_str()
                .filter(|text| text.encode_utf16().count() <= 512)
                .map(str::to_owned)
        };
        Ok(source.as_array().into_iter().flatten().take(limit).filter_map(|row| {
            if kind == "bookmarks" {
                return Some(serde_json::json!({"at":millis(&row["position"])?,"label":label(&row["name"])?}));
            }
            let start = millis(&row["start"])?;
            let end = millis(&row["end"])?;
            if end <= start { return None; }
            Some(serde_json::json!({"from":start,"at":end,"label":label(&row["label"])?}))
        }).collect())
    };
    let style = subtitle_style(repository, scope, local, sync_account)?;
    Ok(
        serde_json::json!({"bookmarks":rows("bookmarks")?,"segments":rows("skipSegments")?,"subtitle_style":style}),
    )
}

pub(super) fn channel_preferences(
    repository: &Repository,
    scope: &str,
    chat: &str,
    owner: Option<&str>,
) -> Result<Map<String, Value>> {
    let stored: Value = repository.load_document(scope, "flutter_backup:video:channelSettings")?;
    let sync = owner
        .map(|account| {
            super::replica::live_field(
                &repository.db,
                account,
                vec!["videoRecord".into(), "channelSettings".into(), chat.into()],
            )
        })
        .transpose()?
        .flatten();
    let mut result = Map::new();
    for source in [stored.get(chat), sync.as_ref()].into_iter().flatten() {
        if let Some(source) = source.as_object() {
            for (key, value) in source {
                if valid_channel_preference(key, value) {
                    result.insert(key.clone(), value.clone());
                }
            }
        }
    }
    Ok(result)
}

pub(crate) fn valid_channel_preference(key: &str, value: &Value) -> bool {
    match key {
        "audio" | "subtitles" => value.as_object().is_some_and(|fields| {
            fields.len() <= 3
                && fields
                    .keys()
                    .all(|key| matches!(key.as_str(), "id" | "title" | "language"))
                && value["id"].as_str().is_some_and(|id| {
                    (id == "no" && key == "subtitles") || id.parse::<i64>().is_ok_and(|id| id > 0)
                })
                && ["title", "language"].iter().all(|field| {
                    value.get(*field).is_none_or(|field| {
                        field
                            .as_str()
                            .is_some_and(|text| text.encode_utf16().count() <= 128)
                    })
                })
        }),
        "volume" => value.as_f64().is_some_and(|n| (0.0..=130.0).contains(&n)),
        "brightness" => value.as_f64().is_some_and(|n| (0.01..=1.0).contains(&n)),
        "pictureBrightness" => value
            .as_f64()
            .is_some_and(|n| (-100.0..=100.0).contains(&n)),
        _ => false,
    }
}

pub(super) fn subtitle_style(
    repository: &Repository,
    scope: &str,
    local: &str,
    sync_account: Option<&str>,
) -> Result<Map<String, Value>> {
    let defaults: Value = repository.load_document(scope, "flutter_backup:video:subtitleStyle")?;
    let global: Value = repository.load_document(local, "flutter_backup:video:subtitleStyle")?;
    let mut style = Map::new();
    for &key in SUBTITLE_KEYS {
        let synced = sync_account
            .map(|account| {
                super::replica::live_field(
                    &repository.db,
                    account,
                    vec!["videoRecord".into(), "subtitleStyle".into(), key.into()],
                )
            })
            .transpose()?
            .flatten();
        if let Some(value) = [synced.as_ref(), global.get(key), defaults.get(key)]
            .into_iter()
            .flatten()
            .find(|value| {
                value
                    .as_str()
                    .is_some_and(|value| subtitle_value(key, value))
            })
        {
            style.insert(key.into(), value.clone());
        }
    }
    Ok(style)
}

pub(super) fn restore_retained(
    repository: &Repository,
    scope: &str,
    data: &mut Map<String, Value>,
) -> Result<()> {
    for &key in RETAINED {
        let value =
            repository.load_document::<Option<Value>>(scope, &format!("flutter_backup:{key}"))?;
        if let Some(value) = value {
            data.entry(key).or_insert(value);
        }
    }
    let video = data
        .get_mut("_videoPlayback")
        .and_then(Value::as_object_mut)
        .ok_or(Error::Storage)?;
    for &key in RETAINED_VIDEO {
        // Installed-only positions are represented by videoActivity in a Flutter v3 export.
        if matches!(key, "positions" | "watchedFiles") {
            continue;
        }
        let value = repository
            .load_document::<Option<Value>>(scope, &format!("flutter_backup:video:{key}"))?;
        if let Some(value) = value {
            video.entry(key).or_insert(value);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selected_sections_keep_only_their_owned_fields() {
        let mut fields = serde_json::json!({
            "volume":50,"favoriteIds":["1:2"],"recentIds":["1:3"],
            "_videoPlayback":{"seekSeconds":10,"transparentControls":true,"autoplay":true}
        })
        .as_object()
        .unwrap()
        .clone();
        select_sections(&mut fields, &["favorites".into(), "videoControls".into()]).unwrap();
        assert_eq!(
            Value::Object(fields),
            serde_json::json!({
                "favoriteIds":["1:2"],
                "_videoPlayback":{"seekSeconds":10,"transparentControls":true}
            })
        );
    }

    #[test]
    fn backup_roundtrip_and_flutter_order_preserving_restore() {
        let prefs = Preferences::default();
        let stamp = "2026-12-14T08:00:00.000Z";
        let exported = export(&prefs, stamp).unwrap();
        let (restored, _) = import(&prefs, exported["text"].as_str().unwrap()).unwrap();
        assert!(restored == prefs);
        let raw = r#"{ "volume": 38, "repeatMode": "one", "opaque": "keep \"quoted\" space" }"#;
        let text = format!(
            r#"{{"format":"auralis-backup","version":3,"createdAt":"{stamp}","data":{raw},"sha256":"{}"}}"#,
            digest(raw)
        );
        let (restored, imported) = import(&prefs, &text).unwrap();
        assert_eq!(imported, 2);
        assert_eq!(restored.volume, 38.0);
        assert_eq!(serde_json::to_value(restored).unwrap()["repeat"], "one");
        assert!(import(&prefs, &text.replace("38", "39")).is_err());
    }
}
