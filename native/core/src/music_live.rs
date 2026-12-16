//! Live Music changes layered over immutable, downgrade-compatible history revisions.
use super::{MAX_ROWS, Result, open};
use crate::telegram_scan::music_track;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::Serialize;
use serde_json::{Value, json, value::RawValue};
use std::path::{Path, PathBuf};

pub(super) const STRIDE: i64 = 1 << 31;

pub(super) const SCHEMA: &str = "
 CREATE TABLE IF NOT EXISTS music_live_clock(
   chat INTEGER PRIMARY KEY, published INTEGER NOT NULL, seq INTEGER NOT NULL,
   stage_revision INTEGER NOT NULL, stage_floor INTEGER NOT NULL, delta INTEGER NOT NULL
 );
 CREATE TABLE IF NOT EXISTS music_live(
   chat INTEGER NOT NULL, id TEXT NOT NULL, seq INTEGER NOT NULL, body TEXT,
   PRIMARY KEY(chat,id), UNIQUE(chat,seq)
 ) WITHOUT ROWID;
 CREATE TABLE IF NOT EXISTS music_live_replay(
   singleton INTEGER PRIMARY KEY CHECK(singleton=1), journal TEXT NOT NULL, sequence INTEGER NOT NULL
 );";

pub(super) fn start(db: &Connection, chat: i64, revision: i64, resume: bool) -> Result<()> {
    let published: i64 = db.query_row(
        "SELECT published FROM music_channel WHERE chat=?1",
        [chat],
        |row| row.get(0),
    )?;
    let seq = align(db, chat, published)?;
    db.execute(
        "UPDATE music_live_clock SET stage_revision=?2,stage_floor=?3
         WHERE chat=?1 AND (?4=0 OR stage_revision<>?2)",
        params![chat, revision, if resume { 0 } else { seq }, resume],
    )?;
    Ok(())
}

pub(super) fn finish(db: &Connection, chat: i64, revision: i64) -> Result<()> {
    db.execute(
        "DELETE FROM music_live WHERE chat=?1 AND seq<=COALESCE((
           SELECT stage_floor FROM music_live_clock WHERE chat=?1 AND stage_revision=?2
         ),0)",
        params![chat, revision],
    )?;
    db.execute(
        "UPDATE music_live_clock SET published=?2,delta=?3 WHERE chat=?1",
        params![chat, revision, count_delta(db, chat, revision)?],
    )?;
    Ok(())
}

pub(super) fn align(db: &Connection, chat: i64, published: i64) -> Result<i64> {
    let current: Option<(i64, i64)> = db
        .query_row(
            "SELECT published,seq FROM music_live_clock WHERE chat=?1",
            [chat],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?;
    if let Some((anchor, seq)) = current
        && anchor == published
    {
        return Ok(seq);
    }
    // An older writer can publish the immutable base without updating this
    // clock. Do not apply changes belonging to a superseded base over it.
    db.execute("DELETE FROM music_live WHERE chat=?1", [chat])?;
    db.execute(
        "INSERT INTO music_live_clock VALUES(?1,?2,0,0,0,0)
         ON CONFLICT(chat) DO UPDATE SET published=?2,seq=0,stage_revision=0,stage_floor=0,delta=0",
        params![chat, published],
    )?;
    Ok(0)
}

pub(super) fn clock(db: &Connection, chat: i64, published: i64) -> Result<Option<(i64, i64)>> {
    let exists: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='music_live_clock')",
        [],
        |row| row.get(0),
    )?;
    if !exists {
        return Ok(None);
    }
    db.query_row(
        "SELECT seq,delta FROM music_live_clock WHERE chat=?1 AND published=?2 AND seq>0",
        params![chat, published],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .optional()
}

fn count_delta(db: &Connection, chat: i64, published: i64) -> Result<i64> {
    db.query_row(
        "SELECT COALESCE(SUM(CASE
            WHEN l.body IS NULL AND t.id IS NOT NULL THEN -1
            WHEN l.body IS NOT NULL AND t.id IS NULL THEN 1 ELSE 0 END),0)
         FROM music_live l LEFT JOIN music_track t
         ON t.chat=l.chat AND t.revision=?2 AND t.id=l.id WHERE l.chat=?1",
        params![chat, published],
        |row| row.get(0),
    )
}

pub(super) fn rows(
    db: &Connection,
    chat: i64,
    published: i64,
    after: i64,
    limit: usize,
) -> Result<(i64, Vec<Box<RawValue>>)> {
    let mut tracks = Vec::new();
    let mut ordinal = after;
    if after < MAX_ROWS {
        let mut query = db.prepare_cached(
            "SELECT t.ordinal, CASE WHEN l.id IS NULL THEN t.body ELSE l.body END
             FROM music_track t LEFT JOIN music_live l ON l.chat=t.chat AND l.id=t.id
             WHERE t.chat=?1 AND t.revision=?2 AND t.ordinal>?3
               AND (l.id IS NULL OR l.body IS NOT NULL)
             ORDER BY t.ordinal LIMIT ?4",
        )?;
        let mut rows = query.query(params![chat, published, after, limit])?;
        while let Some(row) = rows.next()? {
            ordinal = row.get(0)?;
            tracks.push(super::raw(row.get(1)?)?);
        }
    }
    if tracks.len() < limit {
        let mut query = db.prepare_cached(
            "SELECT l.seq,l.body FROM music_live l
             WHERE l.chat=?1 AND l.seq>?3 AND l.body IS NOT NULL AND NOT EXISTS(
               SELECT 1 FROM music_track t WHERE t.chat=l.chat AND t.revision=?2 AND t.id=l.id
             ) ORDER BY l.seq LIMIT ?4",
        )?;
        let mut rows = query.query(params![
            chat,
            published,
            (after - MAX_ROWS).max(0),
            limit - tracks.len()
        ])?;
        while let Some(row) = rows.next()? {
            ordinal = MAX_ROWS + row.get::<_, i64>(0)?;
            tracks.push(super::raw(row.get(1)?)?);
        }
    }
    Ok((ordinal, tracks))
}

pub(crate) struct Live {
    db: Connection,
    video: bool,
    pending_path: PathBuf,
    pending: Option<Connection>,
    has_pending: bool,
}

#[derive(Serialize)]
pub(crate) struct Changes {
    #[serde(rename = "@type")]
    kind: &'static str,
    chat: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    revision: Option<i64>,
    tracks: Vec<Value>,
    removed: Vec<String>,
}

pub(super) fn reconcile(
    db: &Connection,
    chat: i64,
    revision: i64,
    after: i64,
) -> Result<(Changes, i64, bool)> {
    let mut query = db.prepare_cached(
        "SELECT l.seq,l.id,l.body FROM music_live l JOIN music_live_clock c USING(chat)
         WHERE l.chat=?1 AND c.published=?2 AND l.seq>?3 ORDER BY l.seq LIMIT 33",
    )?;
    let mut rows = query.query(params![chat, revision, after])?;
    let mut changes = Changes {
        kind: "auralisMusicChanges",
        chat,
        revision: None,
        tracks: Vec::new(),
        removed: Vec::new(),
    };
    let mut cursor = after;
    while let Some(row) = rows.next()? {
        if changes.tracks.len() + changes.removed.len() == 32 {
            return Ok((changes, cursor, false));
        }
        cursor = row.get(0)?;
        if let Some(body) = row.get::<_, Option<String>>(2)? {
            changes.tracks.push(
                serde_json::from_str(&body)
                    .map_err(|error| rusqlite::Error::ToSqlConversionFailure(error.into()))?,
            );
        } else {
            changes.removed.push(row.get(1)?);
        }
    }
    Ok((changes, cursor, true))
}

impl Changes {
    pub(crate) fn set_video(&mut self) {
        self.kind = "auralisVideoChanges";
    }
}

impl Live {
    pub fn open(path: &Path) -> Result<Self> {
        Self::open_for(path, false)
    }

    pub fn open_for(path: &Path, video: bool) -> Result<Self> {
        let pending_path = path.with_extension("pending.sqlite3");
        let pending = pending_path
            .is_file()
            .then(|| open_pending(&pending_path))
            .transpose()?;
        let has_pending = if let Some(db) = &pending {
            db.query_row("SELECT EXISTS(SELECT 1 FROM telegram_pending)", [], |row| {
                row.get(0)
            })?
        } else {
            false
        };
        Ok(Self {
            db: open(path, true)?,
            video,
            pending_path,
            pending,
            has_pending,
        })
    }

    pub fn accept(&mut self, kind: &str, raw: &[u8]) -> Result<Option<Changes>> {
        if !self.has_pending {
            match self.update(kind, raw) {
                Err(error)
                    if matches!(
                        error.sqlite_error_code(),
                        Some(
                            rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked
                        )
                    ) => {}
                result => return result,
            }
        }
        let Some(record) = pending_payload(kind, raw, self.video) else {
            return Ok(None);
        };
        if self.pending.is_none() {
            self.pending = Some(open_pending(&self.pending_path)?);
        }
        let db = self.pending.as_ref().unwrap();
        let added = db.execute(
            "INSERT INTO telegram_pending(kind,body)
             SELECT ?1,?2 WHERE (SELECT count(*) FROM telegram_pending)<2048",
            params![kind, record.to_string()],
        )?;
        if added == 0 {
            return Err(rusqlite::Error::InvalidQuery);
        }
        self.has_pending = true;
        Ok(None)
    }

    /// Replay one ordered event. Its sequence is committed with the media
    /// change so reopening after a crash cannot replay it twice.
    pub fn replay_one(&mut self) -> Result<Option<Option<Changes>>> {
        if !self.has_pending {
            return Ok(None);
        }
        let entry: Option<(String, i64, String, String)> = self.pending.as_ref().unwrap()
            .query_row(
                "SELECT j.identity,p.sequence,p.kind,p.body FROM telegram_journal j, telegram_pending p
                 ORDER BY p.sequence LIMIT 1",
                [], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
            ).optional()?;
        let Some((journal, sequence, kind, body)) = entry else {
            self.has_pending = false;
            return Ok(None);
        };
        let change = self.update_inner(&kind, body.as_bytes(), Some((&journal, sequence)))?;
        self.pending
            .as_ref()
            .unwrap()
            .execute("DELETE FROM telegram_pending WHERE sequence=?1", [sequence])?;
        Ok(Some(change))
    }

    pub fn update(&mut self, kind: &str, raw: &[u8]) -> Result<Option<Changes>> {
        self.update_inner(kind, raw, None)
    }

    fn update_inner(
        &mut self,
        kind: &str,
        raw: &[u8],
        replay: Option<(&str, i64)>,
    ) -> Result<Option<Changes>> {
        if !matches!(
            kind,
            "updateNewMessage"
                | "updateMessageSendSucceeded"
                | "updateMessageContent"
                | "updateDeleteMessages"
        ) || raw.len() > 8 * 1024 * 1024
        {
            return Ok(None);
        }
        let Ok(event) = serde_json::from_slice::<Value>(raw) else {
            return Ok(None);
        };
        let message = &event["message"];
        let Some(chat) = event["chat_id"]
            .as_i64()
            .or_else(|| message["chat_id"].as_i64())
        else {
            return Ok(None);
        };
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if let Some((journal, sequence)) = replay
            && tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM music_live_replay WHERE journal=?1 AND sequence>=?2)",
                params![journal, sequence],
                |row| row.get::<_, bool>(0),
            )?
        {
            return Ok(None);
        }
        let Some((published, title, running)) = tx
            .query_row(
                "SELECT published,CASE WHEN published>0 THEN published_title ELSE title END,
                    running OR EXISTS(SELECT 1 FROM music_repair WHERE chat=?1 AND active)
             FROM music_channel WHERE chat=?1",
                [chat],
                |row| {
                    Ok((
                        row.get::<_, i64>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, bool>(2)?,
                    ))
                },
            )
            .optional()?
        else {
            return Ok(None);
        };
        let normalize = if self.video {
            crate::telegram_scan::video_track
        } else {
            music_track
        };
        let seq = align(&tx, chat, published)?;
        let mut mutation = Mutation {
            db: &tx,
            chat,
            published,
            running,
            seq,
            delta: tx.query_row(
                "SELECT delta FROM music_live_clock WHERE chat=?1",
                [chat],
                |row| row.get(0),
            )?,
            changes: Changes {
                kind: if self.video {
                    "auralisVideoChanges"
                } else {
                    "auralisMusicChanges"
                },
                chat,
                revision: None,
                tracks: Vec::new(),
                removed: Vec::new(),
            },
        };
        if kind == "updateDeleteMessages" {
            if event["is_permanent"] != true || event["from_cache"] == true {
                return Ok(None);
            }
            if let Some(ids) = event["message_ids"].as_array() {
                for id in ids.iter().filter_map(Value::as_i64).filter(|id| *id > 0) {
                    mutation.record(id, None)?;
                }
            }
        } else if kind == "updateMessageContent" {
            if let (Some(id), Some(content)) = (
                event["message_id"].as_i64().filter(|id| *id > 0),
                event["new_content"].as_object(),
            ) {
                let key = format!("{chat}:{id}");
                let previous = visible(&tx, chat, published, &key)?;
                let date = previous
                    .as_deref()
                    .and_then(|body| serde_json::from_str::<Value>(body).ok())
                    .and_then(|row| row["date"].as_i64())
                    .unwrap_or_default();
                let edited = json!({"chat_id":chat,"id":id,"content":content,"date":date});
                let row = normalize(&edited, chat, &title);
                mutation.record(id, row)?;
            }
        } else if message["sending_state"].is_null()
            && let Some(id) = message["id"].as_i64().filter(|id| *id > 0)
            && let Some(track) = normalize(message, chat, &title)
        {
            mutation.record(id, Some(track))?;
        }
        tx.execute(
            "UPDATE music_live_clock SET seq=?2,delta=?3 WHERE chat=?1 AND seq<>?2",
            params![chat, mutation.seq, mutation.delta],
        )?;
        if let Some((journal, sequence)) = replay {
            tx.execute(
                "INSERT INTO music_live_replay VALUES(1,?1,?2)
                 ON CONFLICT(singleton) DO UPDATE SET journal=excluded.journal,sequence=excluded.sequence",
                params![journal, sequence],
            )?;
        }
        let mut changes = mutation.changes;
        changes.revision = published
            .checked_mul(STRIDE)
            .and_then(|base| base.checked_add(mutation.seq));
        tx.commit()?;
        Ok((!changes.tracks.is_empty() || !changes.removed.is_empty()).then_some(changes))
    }
}

fn open_pending(path: &Path) -> Result<Connection> {
    #[cfg(unix)]
    {
        use std::{fs::OpenOptions, io::ErrorKind, os::unix::fs::OpenOptionsExt};
        if let Err(error) = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(path)
            && error.kind() != ErrorKind::AlreadyExists
        {
            return Err(rusqlite::Error::InvalidPath(path.into()));
        }
    }
    let db = Connection::open(path)?;
    db.busy_timeout(std::time::Duration::from_millis(75))?;
    db.execute_batch(
        "PRAGMA trusted_schema=OFF;
         PRAGMA synchronous=FULL;
         PRAGMA max_page_count=16384;
         CREATE TABLE IF NOT EXISTS telegram_journal(
             singleton INTEGER PRIMARY KEY CHECK(singleton=1), identity TEXT NOT NULL
         );
         INSERT OR IGNORE INTO telegram_journal VALUES(1,lower(hex(randomblob(16))));
         CREATE TABLE IF NOT EXISTS telegram_pending(
             sequence INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, body TEXT NOT NULL
         );",
    )?;
    Ok(db)
}

fn pending_payload(kind: &str, raw: &[u8], video: bool) -> Option<Value> {
    if raw.len() > 8 * 1024 * 1024
        || !matches!(
            kind,
            "updateDeleteMessages"
                | "updateMessageContent"
                | "updateNewMessage"
                | "updateMessageSendSucceeded"
        )
    {
        return None;
    }
    let event: Value = serde_json::from_slice(raw).ok()?;
    let relevant = |content: &Value| {
        matches!(
            (video, content["@type"].as_str()),
            (false, Some("messageAudio" | "messageDocument"))
                | (true, Some("messageVideo" | "messageDocument"))
        )
    };
    if kind == "updateDeleteMessages" {
        return (event["is_permanent"] == true && event["from_cache"] != true).then(|| {
            json!({
                "chat_id":event["chat_id"],"message_ids":event["message_ids"],"is_permanent":true,
            })
        });
    }
    if kind == "updateMessageContent" {
        let content = &event["new_content"];
        return Some(json!({
            "chat_id":event["chat_id"],"message_id":event["message_id"],
            "new_content":if relevant(content) { content.clone() } else { json!({}) },
        }));
    }
    let message = &event["message"];
    (message["sending_state"].is_null()
        && message["scheduling_state"].is_null()
        && relevant(&message["content"])).then(|| json!({
        "message":{
            "chat_id":message["chat_id"],"id":message["id"],"content":message["content"],"date":message["date"],
        },
    }))
}

pub(super) fn visible(
    db: &Connection,
    chat: i64,
    published: i64,
    id: &str,
) -> Result<Option<String>> {
    if let Some(body) = db
        .prepare_cached("SELECT body FROM music_live WHERE chat=?1 AND id=?2")?
        .query_row(params![chat, id], |row| row.get(0))
        .optional()?
    {
        return Ok(body);
    }
    db.prepare_cached("SELECT body FROM music_track WHERE chat=?1 AND revision=?2 AND id=?3")?
        .query_row(params![chat, published, id], |row| row.get(0))
        .optional()
}

pub(super) fn repair_rows(
    db: &Connection,
    chat: i64,
    published: i64,
    floor: i64,
    rows: impl IntoIterator<Item = (String, Option<Value>)>,
) -> Result<()> {
    let (sequence, delta) = db.query_row(
        "SELECT seq,delta FROM music_live_clock WHERE chat=?1 AND published=?2",
        params![chat, published],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let mut mutation = Mutation {
        db,
        chat,
        published,
        running: false,
        seq: sequence,
        delta,
        changes: Changes {
            kind: "auralisMusicChanges",
            chat,
            revision: None,
            tracks: Vec::new(),
            removed: Vec::new(),
        },
    };
    let mut newer = db.prepare_cached(
        "SELECT EXISTS(SELECT 1 FROM music_live WHERE chat=?1 AND id=?2 AND seq>?3)",
    )?;
    for (id, body) in rows {
        let message = id
            .split_once(':')
            .and_then(|(source, message)| (source.parse::<i64>().ok()? == chat).then_some(message))
            .and_then(|message| message.parse::<i64>().ok())
            .filter(|message| *message > 0)
            .ok_or(rusqlite::Error::InvalidQuery)?;
        if !newer.query_row(params![chat, id, floor], |row| row.get::<_, bool>(0))? {
            mutation.record(message, body)?;
        }
    }
    if mutation.seq != sequence {
        db.execute(
            "UPDATE music_live_clock SET seq=?2,delta=?3 WHERE chat=?1",
            params![chat, mutation.seq, mutation.delta],
        )?;
    }
    Ok(())
}

struct Mutation<'a> {
    db: &'a Connection,
    chat: i64,
    published: i64,
    running: bool,
    seq: i64,
    delta: i64,
    changes: Changes,
}

impl Mutation<'_> {
    fn record(&mut self, message: i64, track: Option<Value>) -> Result<()> {
        let id = format!("{}:{message}", self.chat);
        let previous = visible(self.db, self.chat, self.published, &id)?;
        let body = track.as_ref().map(Value::to_string);
        if previous == body {
            if !self.running {
                return Ok(());
            }
            // A same-value event during a scan can still supersede an older
            // version returned by the history request.
            let covered: bool = self
                .db
                .prepare_cached(
                    "SELECT EXISTS(SELECT 1 FROM music_live l JOIN music_live_clock c USING(chat)
                 WHERE l.chat=?1 AND l.id=?2 AND l.seq>c.stage_floor AND l.body IS ?3)",
                )?
                .query_row(params![self.chat, id, body], |row| row.get(0))?;
            if covered {
                return Ok(());
            }
        }
        if self.seq + 1 >= STRIDE {
            return Err(rusqlite::Error::InvalidQuery);
        }
        self.seq += 1;
        self.delta += i64::from(body.is_some()) - i64::from(previous.is_some());
        self.db
            .prepare_cached(
                "INSERT INTO music_live VALUES(?1,?2,?3,?4) ON CONFLICT(chat,id)
             DO UPDATE SET seq=excluded.seq,body=excluded.body",
            )?
            .execute(params![self.chat, id, self.seq, body])?;
        if let Some(row) = track {
            self.changes.tracks.push(row);
        } else {
            self.changes.removed.push(id);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music_repository::{Stage, page};

    #[test]
    fn replays_busy_publication_events_in_order_across_reopening() {
        let root = std::env::temp_dir().join(format!("auralis-live-replay-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("music.sqlite3");
        let mut stage = Stage::begin(&path, -12, "Music", false).unwrap();
        stage
            .commit(true, 0, true, vec![json!({"id":"-12:1","title":"First"})])
            .unwrap();
        drop(stage);

        let mut live = Live::open(&path).unwrap();
        let guard = open(&path, true).unwrap();
        guard.execute_batch("BEGIN IMMEDIATE").unwrap();
        let new = br#"{"message":{"id":2,"chat_id":-12,"date":100,"content":{"@type":"messageAudio","audio":{"title":"New","performer":"Artist","duration":60,"mime_type":"audio/mpeg","audio":{"id":31,"size":23}}}}}"#;
        let delete = br#"{"chat_id":-12,"message_ids":[1],"is_permanent":true}"#;
        assert!(live.accept("updateNewMessage", new).unwrap().is_none());
        assert!(
            live.accept("updateDeleteMessages", delete)
                .unwrap()
                .is_none()
        );
        assert!(live.replay_one().is_err());
        drop(live);
        drop(guard);

        let mut reopened = Live::open(&path).unwrap();
        let (journal, seq, body): (String, i64, String) = reopened.pending.as_ref().unwrap().query_row(
            "SELECT j.identity,p.sequence,p.body FROM telegram_journal j,telegram_pending p ORDER BY p.sequence LIMIT 1",
            [], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?)),
        ).unwrap();
        let committed = reopened
            .update_inner("updateNewMessage", body.as_bytes(), Some((&journal, seq)))
            .unwrap()
            .unwrap()
            .revision;
        drop(reopened); // The queue acknowledgement did not commit.
        let mut reopened = Live::open(&path).unwrap();
        assert!(reopened.replay_one().unwrap().unwrap().is_none());
        assert_eq!(
            page(&path, -12, 0, 0, 32).unwrap().unwrap().revision,
            committed.unwrap()
        );
        let removal = reopened.replay_one().unwrap().unwrap().unwrap();
        assert_eq!(removal.removed, vec!["-12:1"]);
        assert!(reopened.replay_one().unwrap().is_none());
        let visible = page(&path, -12, 0, 0, 32).unwrap().unwrap();
        assert_eq!(visible.count, 1);
        assert!(visible.tracks[0].get().contains("New"));
        drop(reopened);
        std::fs::remove_dir_all(root).unwrap();
    }
}
