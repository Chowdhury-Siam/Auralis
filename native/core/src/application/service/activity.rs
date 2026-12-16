//! Shared playback measurements and desktop activity history.
use super::{Error, Result, valid_key};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Frame {
    pub clock_ms: u64,
    pub position_ms: u64,
    pub duration_ms: u64,
    pub speed: f64,
}

#[derive(Clone, Copy, Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Count {
    pub milliseconds: u64,
    pub counted: bool,
}

#[derive(Serialize)]
pub struct Measurement {
    pub count: Count,
    pub milliseconds: u64,
    pub new_play: bool,
}

pub fn measure(
    video: bool,
    previous: Option<Frame>,
    frame: Frame,
    mut count: Count,
) -> Measurement {
    let amount = previous
        .and_then(|previous| {
            let gap = frame.clock_ms.checked_sub(previous.clock_ms)?;
            let advancing = frame.position_ms.checked_sub(previous.position_ms)?;
            if !(1..=5000).contains(&gap) || frame.speed <= 0.0 || !frame.speed.is_finite() {
                return None;
            }
            let elapsed = advancing as f64 / frame.speed;
            if elapsed > (gap + 500) as f64 {
                return None;
            }
            Some(gap.min(elapsed.round() as u64))
        })
        .unwrap_or(0);
    count.milliseconds = count.milliseconds.saturating_add(amount);
    let threshold = if video {
        1
    } else if frame.duration_ms == 0 {
        30_000
    } else {
        (frame.duration_ms / 2).clamp(1, 30_000)
    };
    let new_play = amount > 0 && !count.counted && count.milliseconds >= threshold;
    count.counted |= new_play;
    Measurement {
        count,
        milliseconds: amount,
        new_play,
    }
}

#[derive(Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Media {
    id: String,
    title: String,
    artist: String,
    pub telegram: bool,
    pub video: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Input {
    serial: u64,
    pub media: Media,
    pub expected_account: Option<String>,
    frame: Option<Frame>,
    at_ms: u64,
}

pub struct Session {
    serial: u64,
    media: Media,
    scope: String,
    previous: Option<Frame>,
    count: Count,
}

pub(super) const TABLE: &str = "
    CREATE TABLE IF NOT EXISTS native_playback_activity(
        scope TEXT NOT NULL, telegram INTEGER NOT NULL, video INTEGER NOT NULL, id TEXT NOT NULL,
        title TEXT NOT NULL, artist TEXT NOT NULL, milliseconds INTEGER NOT NULL,
        plays INTEGER NOT NULL, played_at_ms INTEGER NOT NULL, position_ms INTEGER NOT NULL,
        duration_ms INTEGER NOT NULL,
        PRIMARY KEY(scope, telegram, video, id)
    ) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS native_playback_activity_recent
        ON native_playback_activity(scope, telegram, video, played_at_ms DESC, id);
    CREATE TABLE IF NOT EXISTS native_video_watched(
        scope TEXT NOT NULL, telegram INTEGER NOT NULL, id TEXT NOT NULL,
        PRIMARY KEY(scope,telegram,id)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS imported_video_recent(
        scope TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL, channel TEXT NOT NULL,
        opened_at INTEGER NOT NULL, position_ms INTEGER NOT NULL, batch INTEGER NOT NULL,
        PRIMARY KEY(scope,id)
    ) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS imported_video_order ON imported_video_recent(scope,opened_at DESC,id);
    CREATE TABLE IF NOT EXISTS imported_video_watched(
        scope TEXT NOT NULL, id TEXT NOT NULL, batch INTEGER NOT NULL,
        PRIMARY KEY(scope,id)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS imported_video_batch(
        scope TEXT PRIMARY KEY, batch INTEGER NOT NULL, undo INTEGER NOT NULL
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS synced_video_recent(
        scope TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL, channel TEXT NOT NULL,
        opened_at INTEGER NOT NULL, position_ms INTEGER NOT NULL, PRIMARY KEY(scope,id)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS synced_video_watched(
        scope TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(scope,id)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS sync_video_capture(
        account TEXT NOT NULL, id TEXT NOT NULL, body TEXT NOT NULL, PRIMARY KEY(account,id)
    ) WITHOUT ROWID;
    CREATE VIEW IF NOT EXISTS fallback_video_recent AS
        SELECT i.scope,i.id,i.title,i.channel,i.opened_at,i.position_ms FROM imported_video_recent i
          WHERE NOT EXISTS(SELECT 1 FROM synced_video_recent s WHERE s.scope=i.scope AND s.id=i.id AND s.opened_at>i.opened_at)
        UNION ALL SELECT s.scope,s.id,s.title,s.channel,s.opened_at,s.position_ms FROM synced_video_recent s
          WHERE NOT EXISTS(SELECT 1 FROM imported_video_recent i WHERE i.scope=s.scope AND i.id=s.id AND i.opened_at>=s.opened_at);
    CREATE VIEW IF NOT EXISTS fallback_video_watched AS
        SELECT scope,id FROM imported_video_watched UNION SELECT scope,id FROM synced_video_watched;
    CREATE TABLE IF NOT EXISTS native_activity_batches(
        scope TEXT NOT NULL, batch TEXT NOT NULL, PRIMARY KEY(scope, batch)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS native_playback_day(
        scope TEXT NOT NULL, telegram INTEGER NOT NULL, video INTEGER NOT NULL,
        day INTEGER NOT NULL, milliseconds INTEGER NOT NULL, plays INTEGER NOT NULL,
        PRIMARY KEY(scope, telegram, video, day)
    ) WITHOUT ROWID;
";
const DAY_MS: u64 = 86_400_000;

pub fn record(
    connection: &Connection,
    session: &mut Option<Session>,
    scope: String,
    input: Input,
) -> Result<Value> {
    valid_key(&input.media.id, 512)?;
    if input.media.title.len() > 4096
        || input.media.artist.len() > 4096
        || input.at_ms > 8_640_000_000_000_000
    {
        return Err(Error::InvalidInput);
    }
    if session
        .as_ref()
        .is_some_and(|state| input.serial < state.serial)
    {
        return Err(Error::StaleGeneration);
    }
    let current = session
        .as_ref()
        .filter(|state| state.serial == input.serial);
    if current.is_some_and(|state| state.media != input.media || state.scope != scope) {
        return Err(Error::InvalidInput);
    }
    let count = current.map_or(Count::default(), |state| state.count);
    let previous = current.and_then(|state| state.previous);
    if let (Some(old), Some(new)) = (previous, input.frame)
        && new.clock_ms <= old.clock_ms
    {
        return Err(Error::StaleGeneration);
    }
    let measured = input
        .frame
        .map(|frame| measure(input.media.video, previous, frame, count));
    if let (Some(measured), Some(frame)) = (&measured, input.frame)
        && measured.milliseconds > 0
    {
        let transaction = connection.unchecked_transaction()?;
        record_sample(
            &transaction,
            &scope,
            &Sample {
                media: input.media.clone(),
                at_ms: input.at_ms,
                milliseconds: measured.milliseconds,
                new_play: measured.new_play,
                position_ms: frame.position_ms,
                duration_ms: frame.duration_ms,
            },
        )?;
        transaction.commit()?;
    }
    *session = Some(Session {
        serial: input.serial,
        media: input.media,
        scope,
        previous: input.frame,
        count: measured.as_ref().map_or(count, |result| result.count),
    });
    Ok(json!({"measurement":measured}))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Sample {
    pub media: Media,
    at_ms: u64,
    milliseconds: u64,
    new_play: bool,
    position_ms: u64,
    duration_ms: u64,
}

pub(super) fn record_samples(
    db: &Connection,
    scope: &str,
    batch: &str,
    samples: &[Sample],
) -> Result<Value> {
    valid_key(batch, 128)?;
    if samples.is_empty() || samples.len() > 100 {
        return Err(Error::Limit);
    }
    let transaction = db.unchecked_transaction()?;
    let inserted = transaction.execute(
        "INSERT OR IGNORE INTO native_activity_batches VALUES(?1,?2)",
        params![scope, batch],
    )?;
    if inserted != 0 {
        for sample in samples {
            valid_key(&sample.media.id, 512)?;
            if sample.media.title.len() > 4096
                || sample.media.artist.len() > 4096
                || sample.at_ms > 8_640_000_000_000_000
                || !(1..=5000).contains(&sample.milliseconds)
            {
                return Err(Error::InvalidInput);
            }
            record_sample(&transaction, scope, sample)?;
        }
    }
    transaction.commit()?;
    Ok(json!({"recorded":inserted != 0}))
}

fn record_sample(db: &Connection, scope: &str, sample: &Sample) -> Result<()> {
    db.execute(
        "INSERT INTO native_playback_activity VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11)
        ON CONFLICT(scope,telegram,video,id) DO UPDATE SET
          title=CASE WHEN excluded.played_at_ms>=native_playback_activity.played_at_ms THEN excluded.title ELSE native_playback_activity.title END,
          artist=CASE WHEN excluded.played_at_ms>=native_playback_activity.played_at_ms THEN excluded.artist ELSE native_playback_activity.artist END,
          milliseconds=min(native_playback_activity.milliseconds+excluded.milliseconds,9007199254740991),
          plays=min(native_playback_activity.plays+excluded.plays,9007199254740991),
          played_at_ms=max(native_playback_activity.played_at_ms,excluded.played_at_ms),
          position_ms=CASE WHEN excluded.played_at_ms>=native_playback_activity.played_at_ms THEN excluded.position_ms ELSE native_playback_activity.position_ms END,
          duration_ms=CASE WHEN excluded.played_at_ms>=native_playback_activity.played_at_ms THEN excluded.duration_ms ELSE native_playback_activity.duration_ms END",
        params![scope, sample.media.telegram, sample.media.video, sample.media.id, sample.media.title,
            sample.media.artist, sample.milliseconds, sample.new_play, sample.at_ms,
            sample.position_ms.min(31_536_000_000), sample.duration_ms.min(31_536_000_000)],
    )?;
    if sample.media.video
        && (1..=31_536_000_000).contains(&sample.duration_ms)
        && sample.position_ms.saturating_mul(100) >= sample.duration_ms * 85
    {
        db.execute(
            "INSERT OR IGNORE INTO native_video_watched VALUES(?1,?2,?3)",
            params![scope, sample.media.telegram, sample.media.id],
        )?;
    }
    let end_day = sample.at_ms / DAY_MS;
    let other_day = sample.at_ms.saturating_sub(sample.milliseconds) / DAY_MS;
    let end_ms = if other_day != end_day {
        sample.at_ms % DAY_MS
    } else {
        sample.milliseconds
    };
    let mut days = db.prepare_cached(
        "INSERT INTO native_playback_day VALUES(?1,?2,?3,?4,?5,?6)
         ON CONFLICT(scope,telegram,video,day) DO UPDATE SET
          milliseconds=min(native_playback_day.milliseconds+excluded.milliseconds,9007199254740991),
          plays=min(native_playback_day.plays+excluded.plays,9007199254740991)",
    )?;
    if other_day != end_day {
        days.execute(params![
            scope,
            sample.media.telegram,
            sample.media.video,
            other_day,
            sample.milliseconds - end_ms,
            false
        ])?;
    }
    days.execute(params![
        scope,
        sample.media.telegram,
        sample.media.video,
        end_day,
        end_ms,
        sample.new_play
    ])?;
    drop(days);
    Ok(())
}

/// Android keeps Flutter's activity file current. Store its scoped video samples
/// here too so portable exports never have to read mixed-account legacy history.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct VideoProgress {
    id: String,
    title: String,
    channel: String,
    at_ms: u64,
    position_ms: u64,
    duration_ms: u64,
}

pub(super) fn save_video_progress(
    db: &Connection,
    scope: &str,
    samples: Vec<VideoProgress>,
) -> Result<Value> {
    if samples.len() > 100 {
        return Err(Error::Limit);
    }
    let tx = db.unchecked_transaction()?;
    for sample in samples {
        if !super::backup::telegram_message_id(&sample.id)
            || sample.title.len() > 4096
            || sample.channel.len() > 4096
            || sample.at_ms > 8_640_000_000_000_000
        {
            return Err(Error::InvalidInput);
        }
        tx.execute(
            "INSERT INTO native_playback_activity VALUES(?1,1,1,?2,?3,?4,0,0,?5,?6,?7)
             ON CONFLICT(scope,telegram,video,id) DO UPDATE SET title=excluded.title, artist=excluded.artist,
                 played_at_ms=excluded.played_at_ms, position_ms=excluded.position_ms, duration_ms=excluded.duration_ms
             WHERE excluded.played_at_ms >= native_playback_activity.played_at_ms",
            params![scope, sample.id, sample.title, sample.channel, sample.at_ms,
                sample.position_ms.min(31_536_000_000), sample.duration_ms.min(31_536_000_000)],
        )?;
        if (1..=31_536_000_000).contains(&sample.duration_ms)
            && sample.position_ms.saturating_mul(100) >= sample.duration_ms * 85
        {
            tx.execute(
                "INSERT OR IGNORE INTO native_video_watched VALUES(?1,1,?2)",
                params![scope, sample.id],
            )?;
        }
    }
    tx.commit()?;
    Ok(json!({}))
}

pub(super) fn sync_video_fields(db: &Connection, scope: &str) -> Result<Vec<(Vec<String>, Value)>> {
    let mut query = db.prepare_cached(
        "SELECT a.id,title,artist,played_at_ms,coalesce(json_extract(b.body,'$.position_ms'),a.position_ms)
         FROM native_playback_activity a LEFT JOIN app_document b
         ON b.account=a.scope AND b.service='video_position:' || a.id
         WHERE a.scope=?1 AND a.telegram=1 AND a.video=1
         ORDER BY played_at_ms DESC,a.id LIMIT 300",
    )?;
    let mut rows = query.query([scope])?;
    let mut fields = Vec::new();
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        if super::backup::telegram_message_id(&id) {
            let title: String = row.get(1)?;
            let channel: String = row.get(2)?;
            let clip = |value: &str, limit| {
                let mut units = 0;
                value
                    .chars()
                    .take_while(|ch| {
                        units += ch.len_utf16();
                        units <= limit
                    })
                    .collect::<String>()
            };
            let value = json!({"title":clip(&title, 512),"channel":clip(&channel, 256),
                "openedAt":row.get::<_, u64>(3)?.min(8_640_000_000_000_000),
                "position":row.get::<_, u64>(4)?.min(31_536_000_000)});
            fields.push((vec!["videoRecent".into(), id], value));
        }
    }
    let mut query = db.prepare_cached(
        "SELECT id FROM native_video_watched WHERE scope=?1 AND telegram=1 LIMIT 50000",
    )?;
    let watched = query.query_map([scope], |row| row.get::<_, String>(0))?;
    for id in watched {
        let id = id?;
        if super::backup::telegram_message_id(&id) {
            fields.push((vec!["videoWatched".into(), id], json!(true)));
        }
    }
    Ok(fields)
}

pub(super) fn project_video(
    db: &Connection,
    scope: &str,
    path: &[String],
    value: Option<&Value>,
) -> Result<()> {
    let [kind, id] = path else { return Ok(()) };
    if !matches!(kind.as_str(), "videoRecent" | "videoWatched")
        || !super::backup::telegram_message_id(id)
    {
        return Ok(());
    }
    if kind == "videoWatched" {
        if value == Some(&Value::Bool(true)) {
            db.execute(
                "INSERT OR IGNORE INTO synced_video_watched VALUES(?1,?2)",
                params![scope, id],
            )?;
        } else {
            db.execute(
                "DELETE FROM synced_video_watched WHERE scope=?1 AND id=?2",
                params![scope, id],
            )?;
        }
    } else if let Some(value) = value {
        let item: super::backup::VideoRecent =
            serde_json::from_value(value.clone()).map_err(|_| Error::InvalidInput)?;
        if item.title.encode_utf16().count() > 512
            || item.channel.encode_utf16().count() > 256
            || item.opened_at > 8_640_000_000_000_000
            || item.position > 31_536_000_000
        {
            return Err(Error::Limit);
        }
        db.execute(
            "INSERT INTO synced_video_recent VALUES(?1,?2,?3,?4,?5,?6)
            ON CONFLICT(scope,id) DO UPDATE SET title=excluded.title,channel=excluded.channel,
            opened_at=excluded.opened_at,position_ms=excluded.position_ms",
            params![
                scope,
                id,
                item.title,
                item.channel,
                item.opened_at,
                item.position
            ],
        )?;
    } else {
        db.execute(
            "DELETE FROM synced_video_recent WHERE scope=?1 AND id=?2",
            params![scope, id],
        )?;
    }
    Ok(())
}

pub(super) fn export_video(db: &Connection, scope: &str, created_at: &str) -> Result<Value> {
    use super::backup::{VideoHistory, VideoRecent, telegram_message_id};
    fn clip(text: String, limit: usize) -> String {
        let mut length = 0;
        text.chars()
            .take_while(|ch| {
                length += ch.len_utf16();
                length <= limit
            })
            .collect()
    }

    let mut stmt = db.prepare_cached(
        "SELECT r.id,title,channel,opened_at,
             COALESCE(json_extract(b.body,'$.position_ms'), r.position_ms)
         FROM (
             SELECT id,title,artist AS channel,played_at_ms AS opened_at,position_ms
             FROM native_playback_activity WHERE scope=?1 AND telegram=1 AND video=1
             UNION ALL
             SELECT id,title,channel,opened_at,position_ms FROM fallback_video_recent i
             WHERE scope=?1 AND NOT EXISTS(SELECT 1 FROM native_playback_activity a
                 WHERE a.scope=?1 AND a.telegram=1 AND a.video=1 AND a.id=i.id)
         ) r LEFT JOIN app_document b ON b.account=?1 AND b.service='video_position:' || r.id
         ORDER BY opened_at DESC,r.id",
    )?;
    let mut rows = stmt.query([scope])?;
    let mut recent = std::collections::BTreeMap::new();
    while recent.len() < 300
        && let Some(row) = rows.next()?
    {
        let id: String = row.get(0)?;
        if telegram_message_id(&id) {
            recent.insert(
                id,
                VideoRecent {
                    title: clip(row.get(1)?, 512),
                    channel: clip(row.get(2)?, 256),
                    opened_at: row.get(3)?,
                    position: row.get(4)?,
                },
            );
        }
    }

    let mut stmt = db.prepare_cached(
        "SELECT id FROM native_video_watched WHERE scope=?1 AND telegram=1
         UNION SELECT id FROM fallback_video_watched WHERE scope=?1 ORDER BY id",
    )?;
    let mut rows = stmt.query([scope])?;
    let mut watched = Vec::new();
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        if telegram_message_id(&id) {
            if watched.len() == 50_000 {
                return Err(Error::Limit);
            }
            watched.push(id);
        }
    }
    super::backup::export_video(&VideoHistory { recent, watched }, created_at)
}

pub(super) fn import_video(
    db: &Connection,
    scope: &str,
    history: super::backup::VideoHistory,
) -> Result<Value> {
    let tx = db.unchecked_transaction()?;
    let batch: i64 = tx.query_row(
        "SELECT COALESCE((SELECT batch FROM imported_video_batch WHERE scope=?1),0)+1",
        [scope],
        |row| row.get(0),
    )?;
    let mut recent = 0;
    let mut watched = 0;
    {
        let mut insert = tx.prepare_cached(
            "INSERT OR IGNORE INTO imported_video_recent VALUES(?1,?2,?3,?4,?5,?6,?7)",
        )?;
        for (id, item) in history.recent {
            recent += insert.execute(params![
                scope,
                id,
                item.title,
                item.channel,
                item.opened_at,
                item.position,
                batch
            ])?;
        }
        let mut insert =
            tx.prepare_cached("INSERT OR IGNORE INTO imported_video_watched VALUES(?1,?2,?3)")?;
        for id in history.watched {
            watched += insert.execute(params![scope, id, batch])?;
        }
    }
    if recent != 0 || watched != 0 {
        tx.execute(
            "INSERT INTO imported_video_batch VALUES(?1,?2,1)
            ON CONFLICT(scope) DO UPDATE SET batch=excluded.batch,undo=1",
            params![scope, batch],
        )?;
    }
    tx.commit()?;
    Ok(json!({"recent":recent,"watched":watched}))
}

pub(super) fn undo_video_import(db: &Connection, scope: &str) -> Result<Value> {
    let tx = db.unchecked_transaction()?;
    let delete_recent = "DELETE FROM imported_video_recent WHERE scope=?1 AND batch=
        (SELECT batch FROM imported_video_batch WHERE scope=?1 AND undo=1)";
    let delete_watched = "DELETE FROM imported_video_watched WHERE scope=?1 AND batch=
        (SELECT batch FROM imported_video_batch WHERE scope=?1 AND undo=1)";
    let recent = tx.execute(delete_recent, [scope])?;
    let watched = tx.execute(delete_watched, [scope])?;
    tx.execute(
        "UPDATE imported_video_batch SET undo=0 WHERE scope=?1 AND undo=1",
        [scope],
    )?;
    tx.commit()?;
    Ok(json!({"recent":recent,"watched":watched}))
}

pub(super) fn imported_position(db: &Connection, scope: &str, id: &str) -> Result<u64> {
    Ok(db
        .query_row(
            "SELECT position_ms FROM fallback_video_recent WHERE scope=?1 AND id=?2",
            params![scope, id],
            |row| row.get(0),
        )
        .optional()?
        .unwrap_or_default())
}

pub fn history(
    connection: &Connection,
    scope: &str,
    telegram: bool,
    video: bool,
    limit: usize,
) -> Result<Value> {
    if !(1..=100).contains(&limit) {
        return Err(Error::Limit);
    }
    let (time, plays): (i64, i64) = connection.query_row(
        "SELECT CAST(COALESCE(total(milliseconds),0) AS INTEGER), CAST(COALESCE(total(plays),0) AS INTEGER)
         FROM native_playback_activity WHERE scope=?1 AND telegram=?2 AND video=?3",
        params![scope, telegram, video], |row| Ok((row.get(0)?, row.get(1)?)))?;
    let mut statement = connection.prepare_cached(
        "SELECT id,title,artist,milliseconds,plays,played_at_ms,position_ms,duration_ms
         , EXISTS(SELECT 1 FROM native_video_watched w WHERE w.scope=?1 AND w.telegram=?2 AND w.id=a.id)
           OR (?2 AND EXISTS(SELECT 1 FROM fallback_video_watched w WHERE w.scope=?1 AND w.id=a.id))
         FROM native_playback_activity a WHERE scope=?1 AND telegram=?2 AND video=?3
         ORDER BY played_at_ms DESC,id LIMIT ?4",
    )?;
    let mut rows = statement.query_map(params![scope, telegram, video, limit], |row| Ok(json!({
        "id":row.get::<_,String>(0)?, "title":row.get::<_,String>(1)?, "artist":row.get::<_,String>(2)?,
        "milliseconds":row.get::<_,i64>(3)?, "plays":row.get::<_,i64>(4)?, "played_at_ms":row.get::<_,i64>(5)?,
        "position_ms":row.get::<_,i64>(6)?, "duration_ms":row.get::<_,i64>(7)?,
        "watched":video && row.get::<_,bool>(8)?
    })))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let mut imported_watched = 0;
    if telegram && video {
        imported_watched = connection.query_row(
            "SELECT count(*) FROM fallback_video_watched WHERE scope=?1",
            [scope],
            |row| row.get::<_, i64>(0),
        )?;
        let mut imported = connection.prepare_cached(
            "SELECT id,title,channel,opened_at,position_ms,
               EXISTS(SELECT 1 FROM fallback_video_watched w WHERE w.scope=?1 AND w.id=r.id)
               OR EXISTS(SELECT 1 FROM native_video_watched w WHERE w.scope=?1 AND w.telegram=1 AND w.id=r.id)
             FROM fallback_video_recent AS r
             WHERE scope=?1 AND NOT EXISTS(
                SELECT 1 FROM native_playback_activity a WHERE a.scope=?1 AND a.telegram=1 AND a.video=1 AND a.id=r.id
             ) ORDER BY opened_at DESC,id LIMIT ?2",
        )?;
        let imported = imported.query_map(params![scope,limit], |row| Ok(json!({
            "id":row.get::<_,String>(0)?, "title":row.get::<_,String>(1)?, "artist":row.get::<_,String>(2)?,
            "played_at_ms":row.get::<_,i64>(3)?, "position_ms":row.get::<_,i64>(4)?,
            "duration_ms":0, "milliseconds":0, "plays":0, "watched":row.get::<_,bool>(5)?, "imported":true
        })))?.collect::<rusqlite::Result<Vec<_>>>()?;
        rows.extend(imported);
        rows.sort_by(|left, right| {
            right["played_at_ms"]
                .as_i64()
                .cmp(&left["played_at_ms"].as_i64())
                .then_with(|| left["id"].as_str().cmp(&right["id"].as_str()))
        });
        rows.truncate(limit);
    }
    let mut statement = connection.prepare_cached(
        "SELECT date(day * 86400, 'unixepoch'), milliseconds, plays
         FROM native_playback_day WHERE scope=?1 AND telegram=?2 AND video=?3
         ORDER BY day DESC LIMIT 7",
    )?;
    let days = statement
        .query_map(params![scope, telegram, video], |row| {
            Ok(json!({
                "date":row.get::<_, Option<String>>(0)?, "milliseconds":row.get::<_, i64>(1)?,
                "plays":row.get::<_, i64>(2)?,
            }))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(
        json!({"milliseconds":time,"plays":plays,"recent":rows,"days":days,"imported_watched":imported_watched}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn video_watched_threshold_persists_after_rewinding() {
        let db = Connection::open_in_memory().unwrap();
        db.execute_batch(TABLE).unwrap();
        let mut session = None;
        for (clock, position) in [
            (1_000, 83_000),
            (2_000, 84_000),
            (3_000, 85_000),
            (4_000, 12_000),
            (5_000, 13_000),
        ] {
            let input = Input {
                serial: 1,
                expected_account: None,
                at_ms: clock,
                media: Media {
                    id: "episode".into(),
                    title: "Episode".into(),
                    artist: "".into(),
                    telegram: false,
                    video: true,
                },
                frame: Some(Frame {
                    clock_ms: clock,
                    position_ms: position,
                    duration_ms: 100_000,
                    speed: 1.0,
                }),
            };
            record(&db, &mut session, "scope".into(), input).unwrap();
            if clock >= 2_000 {
                let row = &history(&db, "scope", false, true, 20).unwrap()["recent"][0];
                assert_eq!(row["watched"], clock >= 3_000);
            }
        }
    }

    #[test]
    fn playback_activity_tracks_elapsed_time_without_counting_seeks_or_crossing_accounts() {
        let connection = Connection::open_in_memory().unwrap();
        connection.execute_batch(TABLE).unwrap();
        let mut session = None;
        let mut report = |clock, position, serial, scope: &str| {
            let record_data = json!({"serial":serial,"media":{"id":"song","title":"Title","artist":"Artist",
                "telegram":false,"video":false},"at_ms":1700000000000u64,"frame":
                {"clock_ms":clock,"position_ms":position,"duration_ms":5000,"speed":2.0}});
            record(
                &connection,
                &mut session,
                scope.into(),
                serde_json::from_value(record_data).unwrap(),
            )
        };
        report(0, 0, 1, "a").unwrap();
        report(1000, 2000, 1, "a").unwrap();
        report(2000, 10_000, 1, "a").unwrap();
        report(3000, 12_000, 1, "a").unwrap();
        report(4000, 14_000, 1, "a").unwrap();
        assert!(matches!(
            report(5000, 16_000, 1, "b"),
            Err(Error::InvalidInput)
        ));
        assert!(matches!(
            report(3500, 13_000, 1, "a"),
            Err(Error::StaleGeneration)
        ));
        assert_eq!(
            history(&connection, "a", false, false, 10).unwrap()["milliseconds"],
            3000
        );
        assert_eq!(
            history(&connection, "a", false, false, 10).unwrap()["plays"],
            1
        );
        let report = history(&connection, "a", false, false, 10).unwrap();
        assert_eq!(
            report["days"][0],
            json!({"date":"2023-11-14","milliseconds":3000,"plays":1})
        );
        assert_eq!(
            history(&connection, "b", false, false, 10).unwrap()["plays"],
            0
        );
        assert_eq!(
            history(&connection, "a", false, true, 10).unwrap()["plays"],
            0
        );
    }
}
