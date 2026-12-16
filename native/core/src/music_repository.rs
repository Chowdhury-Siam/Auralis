//! Account-directory Music history. Only a completed scan replaces its predecessor.
use rusqlite::{Connection, OpenFlags, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json, value::RawValue};
use std::{path::Path, time::Duration};

#[path = "music_live.rs"]
mod live;
pub(crate) use live::{Changes, Live};

#[path = "music_query.rs"]
mod query;
pub(crate) use query::register_keys;
pub(crate) use query::request;

#[path = "music_queue.rs"]
pub(crate) mod queue;

#[path = "music_index.rs"]
mod index;

#[path = "music_collections.rs"]
pub(crate) mod collections;

#[path = "video_publication.rs"]
mod video;

#[path = "music_repair.rs"]
mod repair;
pub(crate) use repair::Repair;

const APPLICATION_ID: i32 = 0x41554d31;
const MAX_ROWS: i64 = 250_000;

type Result<T> = rusqlite::Result<T>;

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Position {
    pub documents: bool,
    pub cursor: i64,
    pub count: i64,
}

pub(crate) struct Stage {
    db: Connection,
    chat: i64,
    revision: i64,
    pub position: Position,
}

#[derive(Serialize)]
pub(crate) struct Page {
    pub revision: i64,
    pub title: String,
    pub count: i64,
    pub after: i64,
    pub tracks: Vec<Box<RawValue>>,
}

pub(crate) fn open(path: &Path, write: bool) -> Result<Connection> {
    if !path.is_absolute() {
        return Err(rusqlite::Error::InvalidPath(path.into()));
    }
    #[cfg(unix)]
    if write {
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
    let flags = if write {
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE
    } else {
        OpenFlags::SQLITE_OPEN_READ_ONLY
    };
    let mut db = Connection::open_with_flags(path, flags)?;
    db.busy_timeout(Duration::from_millis(75))?;
    db.execute_batch("PRAGMA trusted_schema=OFF;")?;
    if write {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let id: i32 = tx.pragma_query_value(None, "application_id", |row| row.get(0))?;
        if id == 0 {
            let existing: i64 =
                tx.query_row("SELECT count(*) FROM sqlite_schema", [], |row| row.get(0))?;
            if existing != 0 {
                return Err(rusqlite::Error::InvalidQuery);
            }
            tx.pragma_update(None, "application_id", APPLICATION_ID)?;
            tx.pragma_update(None, "user_version", 1)?;
            tx.execute_batch(
                "CREATE TABLE music_channel(
                   chat INTEGER PRIMARY KEY, revision INTEGER NOT NULL,
                   published INTEGER NOT NULL DEFAULT 0, published_title TEXT NOT NULL DEFAULT '',
                   published_count INTEGER NOT NULL DEFAULT 0, title TEXT NOT NULL,
                   running INTEGER NOT NULL, documents INTEGER NOT NULL, cursor INTEGER NOT NULL,
                   count INTEGER NOT NULL
                 );
                 CREATE TABLE music_track(
                   chat INTEGER NOT NULL, revision INTEGER NOT NULL, ordinal INTEGER NOT NULL,
                   id TEXT NOT NULL, body TEXT NOT NULL, PRIMARY KEY(chat,revision,ordinal),
                   UNIQUE(chat,revision,id)
                 ) WITHOUT ROWID;",
            )?;
        } else if id != APPLICATION_ID {
            return Err(rusqlite::Error::InvalidQuery);
        }
        tx.execute_batch(live::SCHEMA)?;
        tx.execute_batch(repair::SCHEMA)?;
        tx.execute_batch(queue::SCHEMA)?;
        tx.execute_batch(index::SCHEMA)?;
        tx.execute_batch(collections::SCHEMA)?;
        tx.commit()?;
        db.execute_batch(
            "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA max_page_count=131072;",
        )?;
    }
    let id: i32 = db.pragma_query_value(None, "application_id", |row| row.get(0))?;
    let version: i32 = db.pragma_query_value(None, "user_version", |row| row.get(0))?;
    if id != APPLICATION_ID || version != 1 {
        return Err(rusqlite::Error::InvalidQuery);
    }
    Ok(db)
}

#[derive(Deserialize)]
struct LegacyImport {
    database: String,
    file: String,
    stamp: i64,
    channels: Vec<(i64, String)>,
}

#[derive(Deserialize)]
struct LegacySnapshot<'a> {
    version: i64,
    title: String,
    #[serde(borrow)]
    tracks: Vec<&'a RawValue>,
}

/// Import a downgrade snapshot atomically, consulting its matched per-row
/// index first. A legacy flat file is decoded within Rust during migration.
fn import_legacy(path: &Path, value: Value) -> Result<Value> {
    let LegacyImport {
        database,
        file,
        stamp,
        channels,
    } = serde_json::from_value(value).map_err(|_| rusqlite::Error::InvalidQuery)?;
    if channels.is_empty() || channels.len() > 512 {
        return Err(rusqlite::Error::InvalidQuery);
    }
    let database = Path::new(&database);
    let legacy = crate::snapshot::open(database, false).ok();
    let source = legacy
        .as_ref()
        .and_then(|db| db.unchecked_transaction().ok());
    let selection = serde_json::to_string(&channels).map_err(|_| rusqlite::Error::InvalidQuery)?;
    let structured: Option<(String, usize)> =
        source.as_ref().and_then(|db| {
            db.query_row(
            "SELECT title,row_count FROM media_scope WHERE name='music' AND stamp=?1 AND valid=1",
            [stamp], |r| Ok((r.get(0)?,r.get(1)?)),
        ).optional().ok().flatten()
        });
    let flat = if structured.is_none() {
        let mirror = crate::snapshot::read(database, "music", stamp)
            .ok()
            .flatten();
        if mirror.is_some() {
            mirror
        } else {
            let file = std::fs::File::open(file).ok();
            if let Some(file) = file {
                use std::io::Read;
                let mut data = Vec::new();
                file.take(crate::snapshot::MAX_BYTES as u64 + 1)
                    .read_to_end(&mut data)
                    .map_err(|_| rusqlite::Error::InvalidQuery)?;
                if data.len() > crate::snapshot::MAX_BYTES {
                    return Err(rusqlite::Error::InvalidQuery);
                }
                Some(data)
            } else {
                None
            }
        }
    } else {
        None
    };
    let snapshot = flat
        .as_ref()
        .and_then(|bytes| serde_json::from_slice::<LegacySnapshot>(bytes).ok());
    let total = if let Some((title, total)) =
        structured.as_ref().filter(|(title, _)| title == &selection)
    {
        let _ = title;
        *total
    } else if let Some(snapshot) = snapshot
        .as_ref()
        .filter(|snapshot| snapshot.version == 1 && snapshot.title == selection)
    {
        snapshot.tracks.len()
    } else {
        return Ok(json!({"imported":false}));
    };
    if total > MAX_ROWS as usize {
        return Err(rusqlite::Error::InvalidQuery);
    }
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let mut revisions = std::collections::HashMap::new();
    for (chat, title) in &channels {
        if *chat == 0 || revisions.contains_key(chat) {
            return Err(rusqlite::Error::InvalidQuery);
        }
        tx.execute(
            "INSERT INTO music_channel(chat,revision,title,running,documents,cursor,count)
             VALUES(?1,1,?2,0,1,0,0) ON CONFLICT(chat) DO UPDATE
             SET revision=revision+1,title=excluded.title,running=0,documents=1,cursor=0,count=0",
            params![chat, title],
        )?;
        let revision: i64 = tx.query_row(
            "SELECT revision FROM music_channel WHERE chat=?1",
            [chat],
            |r| r.get(0),
        )?;
        repair::cancel(&tx, *chat)?;
        live::start(&tx, *chat, revision, false)?;
        revisions.insert(*chat, (revision, 0_i64));
    }
    {
        let mut put = tx.prepare(
            "INSERT INTO music_track VALUES(?1,?2,?3,?4,?5)
             ON CONFLICT(chat,revision,id) DO NOTHING",
        )?;
        let mut append = |id: &str, body: String| -> Result<()> {
            let chat: i64 = id
                .split_once(':')
                .and_then(|(chat, message)| {
                    message.parse::<i64>().ok()?;
                    chat.parse().ok()
                })
                .ok_or(rusqlite::Error::InvalidQuery)?;
            let (revision, count) = revisions
                .get_mut(&chat)
                .ok_or(rusqlite::Error::InvalidQuery)?;
            *count += put.execute(params![chat, *revision, *count + 1, id, body])? as i64;
            Ok(())
        };
        if let Some(snapshot) = snapshot {
            for track in snapshot.tracks {
                let mut row: Value =
                    serde_json::from_str(track.get()).map_err(|_| rusqlite::Error::InvalidQuery)?;
                let id = row["id"]
                    .as_str()
                    .ok_or(rusqlite::Error::InvalidQuery)?
                    .to_owned();
                let duration = row["duration"].as_i64().unwrap_or(0) / 1000;
                row["duration_seconds"] = json!(duration);
                append(&id, row.to_string())?;
            }
        } else if let Some(source) = source.as_ref() {
            let mut read = source.prepare(
                "SELECT ordinal,id,json_object('id',id,'title',title,'artist',artist,'source',source,
                  'mime',mime,'date',date,'size',size,'duration_seconds',duration/1000,
                  'file',file,'remote',remote,'cover',cover,'preview',preview)
                 FROM media_row WHERE name='music' ORDER BY ordinal"
            )?;
            let mut rows = read.query([])?;
            let mut offset = 0;
            while let Some(row) = rows.next()? {
                if row.get::<_, usize>(0)? != offset {
                    return Err(rusqlite::Error::InvalidQuery);
                }
                append(
                    row.get_ref(1)?
                        .as_str()
                        .map_err(|_| rusqlite::Error::InvalidQuery)?,
                    row.get(2)?,
                )?;
                offset += 1;
            }
            if offset != total {
                return Err(rusqlite::Error::InvalidQuery);
            }
        }
    }
    for (chat, (revision, count)) in revisions {
        tx.execute(
            "UPDATE music_channel SET published=revision,published_title=title,published_count=?2,count=?2
             WHERE chat=?1",params![chat,count],
        )?;
        live::finish(&tx, chat, revision)?;
    }
    tx.commit()?;
    Ok(json!({"imported":true}))
}

impl Stage {
    pub fn begin(path: &Path, chat: i64, title: &str, restart: bool) -> Result<Self> {
        let mut db = open(path, true)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute(
            "INSERT INTO music_channel(chat,revision,title,running,documents,cursor,count)
             VALUES(?1,0,?2,0,0,0,0) ON CONFLICT(chat) DO NOTHING",
            params![chat, title],
        )?;
        let (mut revision, resume, mut position) = tx.query_row(
            "SELECT revision,running=1 AND title=?2,documents,cursor,count
             FROM music_channel WHERE chat=?1",
            params![chat, title],
            |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, bool>(1)?,
                    Position {
                        documents: row.get(2)?,
                        cursor: row.get(3)?,
                        count: row.get(4)?,
                    },
                ))
            },
        )?;
        let resume = resume && !restart;
        if !resume {
            revision = revision
                .checked_add(1)
                .ok_or(rusqlite::Error::InvalidQuery)?;
            position = Position::default();
            tx.execute(
                "UPDATE music_channel SET revision=?2,title=?3,running=1,documents=0,cursor=0,count=0
                 WHERE chat=?1",
                params![chat, revision, title],
            )?;
        }
        repair::cancel(&tx, chat)?;
        live::start(&tx, chat, revision, resume)?;
        tx.commit()?;
        Ok(Self {
            db,
            chat,
            revision,
            position,
        })
    }

    pub fn has_publication_changes(&self) -> Result<bool> {
        self.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM music_live WHERE chat=?1)",
            [self.chat],
            |row| row.get(0),
        )
    }

    pub fn reconcile(&self, after: i64) -> Result<(Changes, i64, bool)> {
        live::reconcile(&self.db, self.chat, self.revision, after)
    }

    pub fn replay(&self, after: i64) -> Result<Vec<Box<RawValue>>> {
        let tx = self.db.unchecked_transaction()?;
        let revision: i64 = tx.query_row(
            "SELECT revision FROM music_channel WHERE chat=?1 AND running=1",
            [self.chat],
            |row| row.get(0),
        )?;
        if revision != self.revision {
            return Err(rusqlite::Error::InvalidQuery);
        }
        read_rows(&tx, self.chat, self.revision, after, 32)
    }

    pub fn commit(
        &mut self,
        documents: bool,
        cursor: i64,
        done: bool,
        tracks: Vec<Value>,
    ) -> Result<Vec<Value>> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut fresh = Vec::with_capacity(tracks.len());
        let mut count = self.position.count;
        {
            let mut put = tx.prepare_cached(
                "INSERT INTO music_track VALUES(?1,?2,?3,?4,?5)
                 ON CONFLICT(chat,revision,id) DO NOTHING",
            )?;
            for row in tracks {
                if count == MAX_ROWS {
                    return Err(rusqlite::Error::InvalidQuery);
                }
                let id = row["id"].as_str().ok_or(rusqlite::Error::InvalidQuery)?;
                if put.execute(params![
                    self.chat,
                    self.revision,
                    count + 1,
                    id,
                    row.to_string()
                ])? == 1
                {
                    fresh.push(row);
                    count += 1;
                }
            }
        }
        // A completed repair with the same order and bodies keeps the old
        // publication, including its derived indexes and pinned browse revision.
        // Concurrent live changes still go through the normal merge.
        let unchanged: Option<i64> = if done {
            tx.query_row(
                "SELECT c.published FROM music_channel c
                 WHERE c.chat=?1 AND c.published>0 AND c.published_count=?3
                   AND c.published_title=c.title
                   AND NOT EXISTS (SELECT 1 FROM music_live WHERE chat=c.chat)
                   AND NOT EXISTS (
                       SELECT 1 FROM music_track s
                       LEFT JOIN music_track p ON p.chat=s.chat AND p.revision=c.published
                         AND p.ordinal=s.ordinal
                       WHERE s.chat=c.chat AND s.revision=?2 AND
                         (p.id IS NULL OR p.id<>s.id OR p.body<>s.body)
                   )",
                params![self.chat, self.revision, count],
                |row| row.get(0),
            )
            .optional()?
        } else {
            None
        };
        let replace = done && unchanged.is_none();
        if tx.execute(
            "UPDATE music_channel SET documents=?3,cursor=?4,count=?5,running=NOT ?6,
             published=CASE WHEN ?10 THEN revision ELSE published END,
             published_title=CASE WHEN ?10 THEN title ELSE published_title END,
             published_count=CASE WHEN ?10 THEN ?5 ELSE published_count END
             WHERE chat=?1 AND revision=?2 AND running=1
               AND documents=?7 AND cursor=?8 AND count=?9",
            params![
                self.chat,
                self.revision,
                documents,
                cursor,
                count,
                done,
                self.position.documents,
                self.position.cursor,
                self.position.count,
                replace
            ],
        )? != 1
        {
            return Err(rusqlite::Error::InvalidQuery);
        }
        if done {
            if unchanged.is_some() {
                // Keep the live sequence stable for readers even if earlier
                // synchronization had no remaining overlay rows.
                tx.execute(
                    "UPDATE music_live_clock SET stage_revision=0,stage_floor=0 WHERE chat=?1",
                    [self.chat],
                )?;
            } else {
                live::finish(&tx, self.chat, self.revision)?;
            }
        }
        // Reclaim old versions in small batches. The current publication and
        // staging version are retained even while other channels are scanned.
        let published: i64 = tx.query_row(
            "SELECT published FROM music_channel WHERE chat=?1",
            [self.chat],
            |row| row.get(0),
        )?;
        let removed = remove_versions(&tx, self.chat, 1, published, 128)?;
        let prune_upper = self.revision + i64::from(unchanged.is_some());
        remove_versions(&tx, self.chat, published + 1, prune_upper, 128 - removed)?;
        tx.commit()?;
        self.position = Position {
            documents,
            cursor,
            count,
        };
        Ok(fresh)
    }
}

fn remove_versions(
    db: &Connection,
    chat: i64,
    lower: i64,
    upper: i64,
    limit: usize,
) -> Result<usize> {
    if lower >= upper || limit == 0 {
        return Ok(0);
    }
    db.prepare_cached(
        "DELETE FROM music_track WHERE (chat,revision,ordinal) IN (
            SELECT chat,revision,ordinal FROM music_track
            WHERE chat=?1 AND revision>=?2 AND revision<?3 ORDER BY revision,ordinal LIMIT ?4
         )",
    )?
    .execute(params![chat, lower, upper, limit])
}

pub(crate) fn page(
    path: &Path,
    chat: i64,
    revision: i64,
    after: i64,
    limit: usize,
) -> Result<Option<Page>> {
    if limit > 32 || !(0..MAX_ROWS + live::STRIDE).contains(&after) || revision < 0 {
        return Err(rusqlite::Error::InvalidQuery);
    }
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    let Some(publication) = Publication::open(&tx, chat)? else {
        return Ok(None);
    };
    if revision != 0 && revision != publication.revision {
        return Ok(None);
    }
    publication.read(&tx, after, limit).map(Some)
}

struct Publication {
    chat: i64,
    published: i64,
    revision: i64,
    title: String,
    count: i64,
    live: bool,
}

impl Publication {
    fn open(db: &Connection, chat: i64) -> Result<Option<Self>> {
        let Some((published, title, count)): Option<(i64, String, i64)> = db
            .query_row(
                "SELECT published,published_title,published_count FROM music_channel
                 WHERE chat=?1 AND published>0",
                [chat],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()?
        else {
            return Ok(None);
        };
        let clock = live::clock(db, chat, published)?;
        let (seq, delta) = clock.unwrap_or_default();
        let revision = published
            .checked_mul(live::STRIDE)
            .and_then(|base| base.checked_add(seq))
            .ok_or(rusqlite::Error::InvalidQuery)?;
        Ok(Some(Self {
            chat,
            published,
            revision,
            title,
            count: count + delta,
            live: clock.is_some(),
        }))
    }

    fn read(&self, db: &Connection, after: i64, limit: usize) -> Result<Page> {
        let (after, tracks) = if self.live {
            live::rows(db, self.chat, self.published, after, limit)?
        } else {
            let tracks = read_rows(db, self.chat, self.published, after, limit)?;
            (after + tracks.len() as i64, tracks)
        };
        Ok(Page {
            revision: self.revision,
            title: self.title.clone(),
            count: self.count,
            after,
            tracks,
        })
    }
}

/// A short-lived read transaction pins one channel while the host loads pages.
/// Closing the connection releases the transaction and lets WAL checkpoint.
pub(crate) fn published_track(db: &Connection, chat: i64, id: &str) -> Result<Option<Value>> {
    let Some(publication) = Publication::open(db, chat)? else {
        return Ok(None);
    };
    let body: Option<String> = if publication.live {
        live::visible(db, chat, publication.published, id)?
    } else {
        db.query_row(
            "SELECT body FROM music_track WHERE chat=?1 AND revision=?2 AND id=?3",
            params![chat, publication.published, id],
            |row| row.get(0),
        )
        .optional()?
    };
    body.map(|body| serde_json::from_str(&body).map_err(|_| rusqlite::Error::InvalidQuery))
        .transpose()
}

pub(crate) struct Reader {
    db: Connection,
    publication: Publication,
    after: i64,
    consumed: i64,
    finished: bool,
}

impl Reader {
    pub fn open(path: &Path, chat: i64) -> Result<Option<Self>> {
        let db = open(path, false)?;
        db.execute_batch("BEGIN DEFERRED TRANSACTION")?;
        let Some(publication) = Publication::open(&db, chat)? else {
            return Ok(None);
        };
        Ok(Some(Self {
            db,
            publication,
            after: 0,
            consumed: 0,
            finished: false,
        }))
    }

    pub fn next(&mut self, limit: usize) -> Result<Option<Page>> {
        if self.finished || !(1..=128).contains(&limit) {
            return Ok(None);
        }
        let page = self.publication.read(&self.db, self.after, limit)?;
        self.consumed += page.tracks.len() as i64;
        self.after = page.after;
        self.finished = self.consumed == page.count;
        if self.consumed > page.count || (!self.finished && page.tracks.is_empty()) {
            self.finished = true;
            return Err(rusqlite::Error::InvalidQuery);
        }
        Ok(Some(page))
    }
}

fn raw(body: String) -> Result<Box<RawValue>> {
    RawValue::from_string(body)
        .map_err(|error| rusqlite::Error::ToSqlConversionFailure(error.into()))
}

fn read_rows(
    db: &Connection,
    chat: i64,
    revision: i64,
    after: i64,
    limit: usize,
) -> Result<Vec<Box<RawValue>>> {
    let mut query = db.prepare_cached(
        "SELECT body FROM music_track WHERE chat=?1 AND revision=?2 AND ordinal>?3
         ORDER BY ordinal LIMIT ?4",
    )?;
    let mut rows = query.query(params![chat, revision, after, limit])?;
    let mut tracks = Vec::new();
    while let Some(row) = rows.next()? {
        tracks.push(raw(row.get(0)?)?);
    }
    Ok(tracks)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn pinned_reader_keeps_its_rows_when_live_edits_commit_between_pages() {
        let root =
            std::env::temp_dir().join(format!("auralis-music-reader-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("repository.db");
        let mut stage = Stage::begin(&path, -77, "Music", false).unwrap();
        stage
            .commit(
                true,
                0,
                true,
                vec![json!({"id":"-77:1"}), json!({"id":"-77:2"})],
            )
            .unwrap();
        let mut reader = Reader::open(&path, -77).unwrap().unwrap();
        let first = reader.next(1).unwrap().unwrap();
        let mut live = Live::open(&path).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-77,"message_ids":[2],"is_permanent":true}"#,
        )
        .unwrap();
        assert!(page(&path, -77, first.revision, 0, 1).unwrap().is_none());
        let second = reader.next(1).unwrap().unwrap();
        assert_eq!(second.revision, first.revision);
        assert!(second.tracks[0].get().contains("-77:2"));
        assert!(reader.next(1).unwrap().is_none());
        drop((stage, reader, live));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn failed_native_music_writes_leave_the_prior_revision_readable() {
        let root =
            std::env::temp_dir().join(format!("auralis-music-write-fail-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("repository.db");
        let mut first = Stage::begin(&path, -88, "Music", false).unwrap();
        first
            .commit(true, 0, true, vec![json!({"id":"-88:1","title":"Prior"})])
            .unwrap();
        let pinned = page(&path, -88, 0, 0, 32).unwrap().unwrap().revision;
        let mut active = Stage::begin(&path, -88, "Music", false).unwrap();
        let mut live = Live::open(&path).unwrap();
        let lock = Connection::open(&path).unwrap();
        lock.execute_batch("BEGIN IMMEDIATE").unwrap();
        let deleted = br#"{"chat_id":-88,"message_ids":[1],"is_permanent":true}"#;
        assert!(live.update("updateDeleteMessages", deleted).is_err());
        assert!(active.commit(true, 0, true, Vec::new()).is_err());
        assert_eq!(page(&path, -88, pinned, 0, 32).unwrap().unwrap().count, 1);
        lock.execute_batch("ROLLBACK").unwrap();
        assert!(
            live.update("updateDeleteMessages", deleted)
                .unwrap()
                .is_some()
        );
        assert!(page(&path, -88, pinned, 0, 32).unwrap().is_none());
        drop((first, active, live, lock));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn unchanged_repair_keeps_pinned_publication_and_edits_invalidate_it() {
        let root =
            std::env::temp_dir().join(format!("auralis-music-identical-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("history.sqlite3");
        let old = json!({"id":"-5:1","title":"Old"});
        let publish = |row, restart| {
            let mut stage = Stage::begin(&path, -5, "Music", restart).unwrap();
            stage.commit(true, 0, true, vec![row]).unwrap();
            page(&path, -5, 0, 0, 32).unwrap().unwrap().revision
        };
        let revision = publish(old.clone(), false);
        assert_eq!(publish(old, true), revision);
        assert!(page(&path, -5, revision, 0, 32).unwrap().is_some());
        assert!(publish(json!({"id":"-5:1","title":"Edited"}), true) > revision);
        assert!(page(&path, -5, revision, 0, 32).unwrap().is_none());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn catch_up_restarts_an_interrupted_scan_without_discarding_the_publication() {
        let root =
            std::env::temp_dir().join(format!("auralis-music-catch-up-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("repository.db");
        let prior = json!({"id":"-99:1","title":"Prior"});
        let mut first = Stage::begin(&path, -99, "Music", false).unwrap();
        first.commit(true, 0, true, vec![prior]).unwrap();
        let pinned = page(&path, -99, 0, 0, 32).unwrap().unwrap().revision;
        let mut interrupted = Stage::begin(&path, -99, "Music", false).unwrap();
        interrupted
            .commit(false, 88, false, vec![json!({"id":"-99:2"})])
            .unwrap();
        let mut recovery = Stage::begin(&path, -99, "Music", true).unwrap();
        assert_eq!(recovery.position.cursor, 0);
        assert_eq!(recovery.position.count, 0);
        assert!(interrupted.commit(true, 0, true, Vec::new()).is_err());
        assert!(page(&path, -99, pinned, 0, 32).unwrap().is_some());
        recovery
            .commit(true, 0, true, vec![json!({"id":"-99:3"})])
            .unwrap();
        assert!(page(&path, -99, pinned, 0, 32).unwrap().is_none());
        let visible = page(&path, -99, 0, 0, 32).unwrap().unwrap();
        assert_eq!(visible.tracks.len(), 1);
        assert!(visible.tracks[0].get().contains("-99:3"));
        drop((first, interrupted, recovery));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn restart_preserves_publication_and_rejects_a_stale_checkpoint_commit() {
        let path =
            std::env::temp_dir().join(format!("auralis-music-stage-{}.db", std::process::id()));
        let mut first = Stage::begin(&path, -9, "Title", false).unwrap();
        let one = json!({"id":"-9:1","title":"First"});
        first
            .commit(false, 42, false, vec![one.clone(), one])
            .unwrap();
        assert!(page(&path, -9, 0, 0, 32).unwrap().is_none());
        drop(first);
        let mut resumed = Stage::begin(&path, -9, "Title", false).unwrap();
        assert_eq!(resumed.position.cursor, 42);
        assert_eq!(resumed.replay(0).unwrap().len(), 1);
        let mut stale = Stage::begin(&path, -9, "Title", false).unwrap();
        resumed.commit(true, 0, true, Vec::new()).unwrap();
        assert!(
            stale
                .commit(false, 41, false, vec![json!({"id":"-9:99"})])
                .is_err()
        );
        let old = page(&path, -9, 0, 0, 32).unwrap().unwrap();
        assert_eq!(old.count, 1);
        let mut replacement = Stage::begin(&path, -9, "Changed", false).unwrap();
        assert_eq!(
            page(&path, -9, old.revision, 0, 32).unwrap().unwrap().count,
            1
        );
        replacement.commit(true, 0, true, Vec::new()).unwrap();
        assert!(page(&path, -9, old.revision, 0, 32).unwrap().is_none());
        assert_eq!(page(&path, -9, 0, 0, 32).unwrap().unwrap().count, 0);
        assert!(page(&path, -10, 0, 0, 32).unwrap().is_none());
        drop((stale, resumed, replacement));
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn live_changes_reopen_and_survive_overlapping_history_publication() {
        let path =
            std::env::temp_dir().join(format!("auralis-music-live-{}.db", std::process::id()));
        let mut initial = Stage::begin(&path, -12, "Fixture", false).unwrap();
        initial
            .commit(
                true,
                0,
                true,
                vec![
                    json!({"id":"-12:1","title":"Old"}),
                    json!({"id":"-12:2","title":"Stay"}),
                ],
            )
            .unwrap();
        let pinned = page(&path, -12, 0, 0, 1).unwrap().unwrap().revision;
        let mut overlapping = Stage::begin(&path, -12, "Fixture", false).unwrap();
        let mut live = Live::open(&path).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-12,"is_permanent":true,"message_ids":[1]}"#,
        )
        .unwrap()
        .unwrap();
        live.update(
            "updateNewMessage",
            br#"{"message":{"chat_id":-12,"id":3,"date":7,"content":{
            "@type":"messageAudio","audio":{"title":"New","audio":{"id":11}}}}}"#,
        )
        .unwrap()
        .unwrap();
        assert!(page(&path, -12, pinned, 0, 1).unwrap().is_none());
        overlapping
            .commit(
                true,
                0,
                true,
                vec![
                    json!({"id":"-12:1","title":"Old"}),
                    json!({"id":"-12:2","title":"Stay"}),
                ],
            )
            .unwrap();
        drop((initial, overlapping, live));
        let first = page(&path, -12, 0, 0, 1).unwrap().unwrap();
        assert_eq!((first.count, first.after), (2, 2));
        assert!(first.tracks[0].get().contains("Stay"));
        let second = page(&path, -12, first.revision, first.after, 1)
            .unwrap()
            .unwrap();
        assert!(second.tracks[0].get().contains("New"));
        let db = open(&path, false).unwrap();
        let state: i64 = db
            .query_row(
                "SELECT published FROM music_channel WHERE chat=-12",
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert!(
            read_rows(&db, -12, state, 0, 2).unwrap()[0]
                .get()
                .contains("Old")
        );
        drop(db);
        std::fs::remove_file(path).unwrap();
    }
}
