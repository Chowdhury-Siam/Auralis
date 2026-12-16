//! Converts native activity to Flutter's per-origin merge counters.
use super::{Result, worker};
use rusqlite::{Connection, params};
use serde::Serialize;
use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

const WATCH_LIMIT: i64 = 1 << 42;
const MAX_COUNTER: i64 = (1 << 53) - 1;

fn watch_origin(device: &str, scope: &str, telegram: bool) -> String {
    let hash = Sha256::digest(format!("native-watch-v1:{device}:{scope}:{telegram}"));
    hash[..16]
        .iter()
        .fold(String::with_capacity(32), |mut id, byte| {
            use std::fmt::Write;
            let _ = write!(id, "{byte:02x}");
            id
        })
}

pub(super) fn read(
    db: &Connection,
    device: &str,
    installation: &str,
    telegram_scope: Option<&str>,
) -> Result<Vec<(Vec<String>, Value)>> {
    let mut result = Vec::new();
    let mut tracks = db.prepare_cached(
        "SELECT id,title,artist,telegram,milliseconds,plays,
         strftime('%Y-%m-%dT%H:%M:%fZ',played_at_ms/1000.0,'unixepoch')
         FROM native_playback_activity
         WHERE video=0 AND ((scope=?1 AND telegram=0) OR (scope=?2 AND telegram=1))
         AND (milliseconds>0 OR plays>0)
         ORDER BY played_at_ms DESC,id LIMIT 5000",
    )?;
    let mut rows = tracks.query(params![installation, telegram_scope])?;
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        let telegram: bool = row.get(3)?;
        let id = if telegram && super::replica::portable_id(&id) {
            id
        } else {
            format!("legacyTrack:{}", worker::id(&id)?)
        };
        let title: String = row.get(1)?;
        let artist: String = row.get(2)?;
        let label = |value: &str| {
            let mut width = 0;
            value
                .chars()
                .take_while(|ch| {
                    width += ch.len_utf16();
                    width <= 1000
                })
                .collect::<String>()
        };
        result.push((vec!["listenTrack".into(), id, device.into()], json!({
            "title":label(&title),"artist":label(&artist),"source":if telegram {"Telegram"} else {"Local"},
            "milliseconds":row.get::<_,i64>(4)?,"plays":row.get::<_,i64>(5)?,
            "lastListened":row.get::<_,Option<String>>(6)?
        })));
    }

    let mut days = db.prepare_cached(
        "SELECT date(day*86400,'unixepoch'),CAST(min(total(milliseconds),9007199254740991) AS INTEGER),
         CAST(min(total(plays),9007199254740991) AS INTEGER)
         FROM native_playback_day WHERE video=0
         AND ((scope=?1 AND telegram=0) OR (scope=?2 AND telegram=1))
         GROUP BY day ORDER BY day DESC LIMIT 3660",
    )?;
    let mut rows = days.query(params![installation, telegram_scope])?;
    while let Some(row) = rows.next()? {
        if let Some(date) = row
            .get::<_, Option<String>>(0)?
            .filter(|date| date_key(date))
        {
            result.push((
                vec!["listenDay".into(), date, device.into()],
                json!({"milliseconds":row.get::<_,i64>(1)?,"plays":row.get::<_,i64>(2)?}),
            ));
        }
    }

    for (scope, telegram) in [(Some(installation), false), (telegram_scope, true)] {
        let Some(scope) = scope else { continue };
        let source = if telegram { "telegram" } else { "local" };
        let origin = watch_origin(device, scope, telegram);
        let (time, plays): (i64, i64) = db.query_row(
            "SELECT CAST(min(total(milliseconds),?3) AS INTEGER),CAST(min(total(plays),?3) AS INTEGER)
             FROM native_playback_activity WHERE scope=?1 AND telegram=?2 AND video=1",
            params![scope, telegram, WATCH_LIMIT], |row| Ok((row.get(0)?,row.get(1)?)))?;
        if time > 0 || plays > 0 {
            result.push((
                vec!["watch".into(), origin.clone()],
                json!({"source":source,"milliseconds":time,"plays":plays}),
            ));
        }
        let mut days = db.prepare_cached(
            "SELECT date(day*86400,'unixepoch'),milliseconds,plays FROM native_playback_day
             WHERE scope=?1 AND telegram=?2 AND video=1 ORDER BY day DESC LIMIT 3660",
        )?;
        let mut rows = days.query(params![scope, telegram])?;
        while let Some(row) = rows.next()? {
            if let Some(date) = row
                .get::<_, Option<String>>(0)?
                .filter(|date| date_key(date))
            {
                result.push((
                    vec!["watchDay".into(), format!("{date}:{origin}")],
                    json!({
                        "source":source,"milliseconds":row.get::<_,i64>(1)?.min(WATCH_LIMIT),
                        "plays":row.get::<_,i64>(2)?.min(WATCH_LIMIT)
                    }),
                ));
            }
        }
    }
    Ok(result)
}

fn date_key(value: &str) -> bool {
    value.len() == 10
        && value.bytes().enumerate().all(|(index, byte)| {
            if matches!(index, 4 | 7) {
                byte == b'-'
            } else {
                byte.is_ascii_digit()
            }
        })
}

#[derive(Default, Serialize)]
struct Totals {
    milliseconds: i64,
    plays: i64,
}

impl Totals {
    fn add(&mut self, value: &Value) {
        self.milliseconds = self
            .milliseconds
            .saturating_add(value["milliseconds"].as_i64().unwrap_or_default().max(0))
            .min(MAX_COUNTER);
        self.plays = self
            .plays
            .saturating_add(value["plays"].as_i64().unwrap_or_default().max(0))
            .min(MAX_COUNTER);
    }
}

pub(super) fn summary(db: &Connection, account: &str) -> Result<Value> {
    let mut query = db.prepare_cached(
        "SELECT body FROM app_record WHERE account=?1 AND body IS NOT NULL
         AND json_extract(body,'$.path[0]') IN ('listenTrack','listenDay','watch','watchDay')",
    )?;
    let mut rows = query.query([account])?;
    let mut listening = (Totals::default(), BTreeMap::<String, Totals>::new());
    let mut watching = (Totals::default(), BTreeMap::<String, Totals>::new());
    while let Some(row) = rows.next()? {
        let value: Value = super::decode(&row.get::<_, String>(0)?)?;
        let domain = value["path"][0].as_str().unwrap_or_default();
        let key = value["path"][1].as_str().unwrap_or_default();
        match domain {
            "listenTrack" => listening.0.add(&value["value"]),
            "watch" => watching.0.add(&value["value"]),
            "listenDay" if date_key(key) => listening
                .1
                .entry(key.into())
                .or_default()
                .add(&value["value"]),
            "watchDay" => {
                if let Some((date, _)) = key.split_once(':').filter(|(date, _)| date_key(date)) {
                    watching
                        .1
                        .entry(date.into())
                        .or_default()
                        .add(&value["value"]);
                }
            }
            _ => {}
        }
    }
    let recent = recent_listening(db, account)?;
    let watched = recent_watching(db, account)?;
    Ok(
        json!({"available":true,"listening":report(listening, recent),"watching":report(watching, watched)}),
    )
}

fn report((total, days): (Totals, BTreeMap<String, Totals>), recent: Vec<Value>) -> Value {
    json!({
        "milliseconds":total.milliseconds,"plays":total.plays,"recent":recent,"imported_watched":0,
        "days":days.into_iter().rev().take(7).map(|(date, total)| json!({
            "date":date,"milliseconds":total.milliseconds,"plays":total.plays
        })).collect::<Vec<_>>()
    })
}

fn recent_watching(db: &Connection, account: &str) -> Result<Vec<Value>> {
    let mut query = db.prepare_cached(
        "WITH saved AS (
            SELECT json_extract(body,'$.path[0]') AS domain, json_extract(body,'$.path[1]') AS media,
                   json_extract(body,'$.value') AS info
            FROM app_record WHERE account=?1 AND body IS NOT NULL
             AND json_extract(body,'$.path[0]') IN ('videoRecent','videoWatched')
        )
        SELECT CAST(coalesce(json_extract(r.info,'$.title'),'') AS TEXT),
               CAST(coalesce(json_extract(r.info,'$.channel'),'') AS TEXT),
               EXISTS (SELECT 1 FROM saved w WHERE w.domain='videoWatched' AND w.media=r.media AND w.info=1)
        FROM saved r WHERE r.domain='videoRecent' AND json_valid(r.info)
        ORDER BY CAST(json_extract(r.info,'$.openedAt') AS INTEGER) DESC, r.media LIMIT 20",
    )?;
    let mut rows = query.query([account])?;
    let mut recent = Vec::new();
    while let Some(row) = rows.next()? {
        recent.push(
            json!({"title":row.get::<_,String>(0)?,"artist":row.get::<_,String>(1)?,
            "watched":row.get::<_,bool>(2)?}),
        );
    }
    Ok(recent)
}

pub(super) fn merge_backup(data: &mut Map<String, Value>, fields: Vec<(Vec<String>, Value)>) {
    fn merge(map: &mut Value, id: &str, mut value: Value) {
        if !map.is_object() {
            *map = json!({});
        }
        if let Some(old) = map.get(id) {
            for name in ["milliseconds", "plays"] {
                value[name] = json!(
                    old[name]
                        .as_i64()
                        .unwrap_or_default()
                        .max(value[name].as_i64().unwrap_or_default())
                );
            }
            if old["lastListened"].as_str() > value["lastListened"].as_str() {
                for name in ["lastListened", "title", "artist", "source"] {
                    value[name] = old[name].clone();
                }
            }
        }
        if let Some(map) = map.as_object_mut() {
            map.insert(id.to_owned(), value);
        }
    }
    for (path, value) in fields {
        let id = &path[1];
        match path[0].as_str() {
            domain @ ("listenTrack" | "listenDay") => {
                let listening = data
                    .entry("listening")
                    .or_insert_with(|| json!({"tracks":{},"days":{}}));
                let key = if domain == "listenTrack" {
                    "tracks"
                } else {
                    "days"
                };
                if !listening.is_object() {
                    *listening = json!({});
                }
                if let Some(groups) = listening.as_object_mut() {
                    merge(groups.entry(key).or_insert_with(|| json!({})), id, value);
                }
            }
            "watch" => merge(
                data.entry("videoWatching").or_insert_with(|| json!({})),
                id,
                value,
            ),
            "watchDay" => {
                if let Some(video) = data
                    .get_mut("_videoPlayback")
                    .and_then(Value::as_object_mut)
                {
                    merge(
                        video.entry("watchingDays").or_insert_with(|| json!({})),
                        id,
                        value,
                    );
                }
            }
            _ => {}
        }
    }
}

pub(super) fn imported(repository: &super::repository::Repository, scope: &str) -> Result<Value> {
    let listening = repository.load_document::<Option<Value>>(scope, "flutter_backup:listening")?;
    let recent_ids: Value = repository.load_document(scope, "flutter_backup:recentIds")?;
    let watching =
        repository.load_document::<Option<Value>>(scope, "flutter_backup:videoWatching")?;
    let watching_days =
        repository.load_document::<Option<Value>>(scope, "flutter_backup:video:watchingDays")?;
    let available = listening.is_some()
        || watching.is_some()
        || watching_days.is_some()
        || recent_ids.as_array().is_some_and(|rows| !rows.is_empty());
    let mut listen = (Totals::default(), BTreeMap::<String, Totals>::new());
    let mut watch = (Totals::default(), BTreeMap::<String, Totals>::new());
    let mut recent = Vec::new();
    let track_row = |id: &str, item: &Value| {
        json!({"id":id,
        "title":item["title"].as_str().filter(|title| !title.is_empty()).unwrap_or(id),
        "artist":item["artist"].as_str().unwrap_or_default(),
        "milliseconds":item["milliseconds"].as_i64().unwrap_or_default().max(0),
        "plays":item["plays"].as_i64().unwrap_or_default().max(0),"watched":false})
    };
    let tracks = listening
        .as_ref()
        .and_then(|item| item["tracks"].as_object());
    let mut seen = std::collections::BTreeSet::new();
    let mut explicit = Vec::new();
    for id in recent_ids
        .as_array()
        .into_iter()
        .flatten()
        .take(100)
        .filter_map(Value::as_str)
    {
        if id.is_empty() || id.len() > 512 || !seen.insert(id) {
            continue;
        }
        explicit.push(track_row(
            id,
            tracks
                .and_then(|tracks| tracks.get(id))
                .unwrap_or(&Value::Null),
        ));
    }
    if let Some(listening) = &listening {
        for (id, item) in tracks.into_iter().flatten() {
            listen.0.add(item);
            if !seen.contains(id.as_str())
                && let Some(time) = item["lastListened"]
                    .as_str()
                    .filter(|time| time.len() <= 35)
            {
                recent.push((time.to_owned(), track_row(id, item)));
            }
        }
        for (date, value) in listening["days"].as_object().into_iter().flatten() {
            if date_key(date) {
                listen.1.entry(date.to_owned()).or_default().add(value);
            }
        }
    }
    for value in watching
        .as_ref()
        .and_then(Value::as_object)
        .into_iter()
        .flat_map(|map| map.values())
    {
        watch.0.add(value);
    }
    for (id, value) in watching_days
        .as_ref()
        .and_then(Value::as_object)
        .into_iter()
        .flatten()
    {
        if let Some((date, _)) = id.split_once(':').filter(|(date, _)| date_key(date)) {
            watch.1.entry(date.to_owned()).or_default().add(value);
        }
    }
    recent.sort_by(|a, b| b.0.cmp(&a.0));
    explicit.extend(recent.into_iter().take(20).map(|(_, item)| item));
    explicit.truncate(20);
    Ok(
        json!({"available":available,"listening":report(listen,explicit),
        "watching":report(watch,Vec::new())}),
    )
}

fn recent_listening(db: &Connection, account: &str) -> Result<Vec<Value>> {
    let mut query = db.prepare_cached(
        "WITH tracks AS (
            SELECT id AS record_id, json_extract(body,'$.path[1]') AS track,
                   json_extract(body,'$.value.title') AS title,
                   json_extract(body,'$.value.artist') AS artist,
                   julianday(json_extract(body,'$.value.lastListened')) AS listened,
                   json_extract(body,'$.value.milliseconds') AS milliseconds,
                   json_extract(body,'$.value.plays') AS plays
            FROM app_record WHERE account=?1 AND body IS NOT NULL
              AND json_extract(body,'$.path[0]')='listenTrack'
        ), ranked AS (
            SELECT *, ROW_NUMBER() OVER(PARTITION BY track ORDER BY listened DESC, record_id) AS rank,
                   total(milliseconds) OVER(PARTITION BY track) AS time_total,
                   total(plays) OVER(PARTITION BY track) AS play_total
            FROM tracks
        )
        SELECT coalesce(title,''), coalesce(artist,''),
               CAST(min(time_total, ?2) AS INTEGER), CAST(min(play_total, ?2) AS INTEGER)
        FROM ranked WHERE rank=1 AND listened IS NOT NULL
        ORDER BY listened DESC, track LIMIT 20",
    )?;
    let mut rows = query.query(params![account, MAX_COUNTER])?;
    let mut recent = Vec::new();
    while let Some(row) = rows.next()? {
        recent.push(
            json!({"title":row.get::<_,String>(0)?,"artist":row.get::<_,String>(1)?,
            "milliseconds":row.get::<_,i64>(2)?,"plays":row.get::<_,i64>(3)?,"watched":false}),
        );
    }
    Ok(recent)
}
