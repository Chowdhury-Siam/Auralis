//! Durable playback order for a Music query, stored in the account repository.
use super::{Result, open, query};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::path::Path;

pub(crate) const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS music_queue(
    queue INTEGER PRIMARY KEY, selected INTEGER NOT NULL,
    shuffled INTEGER NOT NULL DEFAULT 0, count INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS music_queue_row(
    queue INTEGER NOT NULL, position INTEGER NOT NULL, original INTEGER NOT NULL,
    id TEXT NOT NULL, body TEXT NOT NULL, PRIMARY KEY(queue,position)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS music_queue_id ON music_queue_row(queue,id,position);
CREATE TABLE IF NOT EXISTS music_queue_current(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1), queue INTEGER NOT NULL
);";

#[derive(Deserialize)]
#[serde(tag = "operation", deny_unknown_fields)]
pub(crate) enum Command {
    #[serde(rename = "queue_create")]
    Create {
        query: Value,
        selected: usize,
        id: String,
    },
    #[serde(rename = "queue_current")]
    Current,
    #[serde(rename = "queue_info")]
    Info { queue: i64 },
    #[serde(rename = "queue_window")]
    Window {
        queue: i64,
        offset: usize,
        limit: usize,
    },
    #[serde(rename = "queue_select")]
    Select { queue: i64, position: usize },
    #[serde(rename = "queue_find")]
    Find { queue: i64, id: String },
    #[serde(rename = "queue_insert")]
    Insert {
        queue: i64,
        position: usize,
        track: Value,
    },
    #[serde(rename = "queue_remove")]
    Remove { queue: i64, position: usize },
    #[serde(rename = "queue_move")]
    Move { queue: i64, from: usize, to: usize },
    #[serde(rename = "queue_order_ids")]
    OrderIds { queue: i64, ids: Vec<String> },
    #[serde(rename = "queue_shuffle")]
    Shuffle { queue: i64, enabled: bool },
    #[serde(rename = "queue_activate")]
    Activate { queue: i64 },
    #[serde(rename = "queue_clear")]
    Clear,
}

fn state(db: &Connection, queue: i64) -> Result<(i64, i64, bool)> {
    db.query_row(
        "SELECT count,selected,shuffled FROM music_queue WHERE queue=?1",
        [queue],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )
}

fn info(db: &Connection, queue: i64) -> Result<Value> {
    let (count, selected, shuffled) = state(db, queue)?;
    Ok(json!({"queue":queue,"count":count,"selected":selected,"shuffled":shuffled}))
}

fn activate(db: &Connection, queue: i64) -> Result<()> {
    state(db, queue)?;
    db.execute(
        "INSERT INTO music_queue_current VALUES(1,?1)
         ON CONFLICT(singleton) DO UPDATE SET queue=excluded.queue",
        [queue],
    )?;
    Ok(())
}

fn allocate(tx: &Transaction<'_>, selected: usize) -> Result<i64> {
    // Keep the previous snapshot for dismiss/undo. Publication pruning and live
    // updates can now proceed independently of either queue.
    tx.execute(
        "DELETE FROM music_queue_row WHERE queue NOT IN
         (SELECT queue FROM music_queue ORDER BY queue DESC LIMIT 2)
         AND queue NOT IN (SELECT queue FROM music_queue_current)",
        [],
    )?;
    tx.execute(
        "DELETE FROM music_queue WHERE queue NOT IN
         (SELECT queue FROM music_queue ORDER BY queue DESC LIMIT 2)
         AND queue NOT IN (SELECT queue FROM music_queue_current)",
        [],
    )?;
    tx.execute(
        "INSERT INTO music_queue(selected,count) VALUES(?1,0)",
        [selected],
    )?;
    Ok(tx.last_insert_rowid())
}

fn finish_capture(
    tx: &Transaction<'_>,
    queue: i64,
    selected: usize,
    id: &str,
    count: usize,
) -> Result<Value> {
    let actual: String = tx.query_row(
        "SELECT id FROM music_queue_row WHERE queue=?1 AND position=?2",
        params![queue, selected],
        |r| r.get(0),
    )?;
    if actual != id {
        return Err(rusqlite::Error::InvalidQuery);
    }
    tx.execute(
        "UPDATE music_queue SET count=?2 WHERE queue=?1",
        params![queue, count],
    )?;
    info(tx, queue)
}

pub(super) fn capture(
    tx: &Transaction<'_>,
    prefix: &str,
    columns: &str,
    order: &str,
    values: impl rusqlite::Params,
    selected: Option<usize>,
    id: &str,
) -> Result<Value> {
    let queue = allocate(tx, selected.unwrap_or(0))?;
    let sql = format!(
        "{prefix}, ordered AS (
           SELECT row_number() OVER(ORDER BY {order})-1 position,id,body FROM fields {columns}
         )
         INSERT INTO music_queue_row(queue,position,original,id,body)
         SELECT {queue},position,position,id,body FROM ordered
         WHERE ?4=1 AND ?5=0"
    );
    let count = tx.execute(&sql, values)?;
    let selected = match selected {
        Some(position) => position,
        None => {
            let position = tx.query_row(
                "SELECT position FROM music_queue_row WHERE queue=?1 AND id=?2 ORDER BY position LIMIT 1",
                params![queue, id],
                |row| row.get::<_, usize>(0),
            )?;
            tx.execute(
                "UPDATE music_queue SET selected=?2 WHERE queue=?1",
                params![queue, position],
            )?;
            position
        }
    };
    finish_capture(tx, queue, selected, id, count)
}

/// Capture catalogue order from one read revision of the account history.
pub(crate) fn capture_ordered(
    path: &Path,
    chat: i64,
    ids: &[&str],
    selected: usize,
    expected_revision: Option<i64>,
) -> Result<Option<Value>> {
    let id = ids.get(selected).ok_or(rusqlite::Error::InvalidQuery)?;
    let ordered = serde_json::to_string(ids).map_err(|_| rusqlite::Error::InvalidQuery)?;
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let publication = super::Publication::open(&tx, chat)?.ok_or(rusqlite::Error::InvalidQuery)?;
    if expected_revision.is_some_and(|expected| publication.revision != expected) {
        return Ok(None);
    }
    let queue = allocate(&tx, selected)?;
    let count = tx.execute(
        "INSERT INTO music_queue_row(queue,position,original,id,body)
         SELECT ?1,j.key,j.key,j.value,
                CASE WHEN l.id IS NOT NULL THEN l.body ELSE t.body END
         FROM json_each(?2) j
         LEFT JOIN music_live l ON l.chat=?3 AND l.id=j.value AND ?5
         LEFT JOIN music_track t ON t.chat=?3 AND t.revision=?4 AND t.id=j.value
         WHERE CASE WHEN l.id IS NOT NULL THEN l.body IS NOT NULL ELSE t.body IS NOT NULL END",
        params![
            queue,
            ordered,
            chat,
            publication.published,
            publication.live
        ],
    )?;
    if count != ids.len() {
        return Err(rusqlite::Error::InvalidQuery);
    }
    let info = finish_capture(&tx, queue, selected, id, count)?;
    tx.commit()?;
    Ok(Some(info))
}

/// Persist a revision-pinned Video query in SQLite without serializing its IDs.
pub(super) fn capture_ranked_video(
    tx: &Transaction<'_>,
    publication: &super::Publication,
    ranked: &str,
    values: impl rusqlite::Params,
    media: &str,
    expected_count: usize,
) -> Result<Value> {
    let queue = allocate(tx, 0)?;
    let chat = publication.chat;
    let published = publication.published;
    let from = if publication.live {
        format!(
            "SELECT {queue},r.position,r.position,r.id,
                    CASE WHEN l.id IS NOT NULL THEN l.body ELSE t.body END
             FROM ranked r
             LEFT JOIN music_live l ON l.chat={chat} AND l.id=r.id
             LEFT JOIN music_track t ON t.chat={chat} AND t.revision={published} AND t.id=r.id
             WHERE CASE WHEN l.id IS NOT NULL THEN l.body IS NOT NULL ELSE t.body IS NOT NULL END"
        )
    } else {
        format!(
            "SELECT {queue},r.position,r.position,r.id,t.body
             FROM ranked r
             CROSS JOIN music_track t ON t.chat={chat} AND t.revision={published} AND t.id=r.id"
        )
    };
    let count = tx.execute(
        &format!(
            "WITH ranked AS ({ranked})
                  INSERT INTO music_queue_row(queue,position,original,id,body) {from}"
        ),
        values,
    )?;
    if count != expected_count {
        return Err(rusqlite::Error::InvalidQuery);
    }
    let selected = tx.query_row(
        "SELECT position FROM music_queue_row WHERE queue=?1 AND id=?2 ORDER BY position LIMIT 1",
        params![queue, media],
        |row| row.get::<_, usize>(0),
    )?;
    tx.execute(
        "UPDATE music_queue SET selected=?2 WHERE queue=?1",
        params![queue, selected],
    )?;
    finish_capture(tx, queue, selected, media, count)
}

pub(super) fn command(path: &Path, value: Value) -> Result<Value> {
    let command: Command =
        serde_json::from_value(value).map_err(|_| rusqlite::Error::InvalidQuery)?;
    if let Command::Create {
        query: request,
        selected,
        id,
    } = command
    {
        return query::capture(path, &request, selected, &id);
    }
    let mut db = open(path, command.writes())?;
    command_in(&mut db, command)
}

impl Command {
    pub(crate) fn writes(&self) -> bool {
        !matches!(
            self,
            Self::Info { .. } | Self::Current | Self::Window { .. } | Self::Find { .. }
        )
    }
}

pub(crate) fn command_in(db: &mut Connection, command: Command) -> Result<Value> {
    let write = command.writes();
    let tx = if write {
        db.transaction_with_behavior(TransactionBehavior::Immediate)?
    } else {
        db.transaction()?
    };
    let result = match command {
        Command::Create { .. } => return Err(rusqlite::Error::InvalidQuery),
        Command::Info { queue } => info(&tx, queue)?,
        Command::Current => {
            let queue: Option<i64> = tx
                .query_row(
                    "SELECT queue FROM music_queue_current WHERE singleton=1",
                    [],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(queue) = queue {
                info(&tx, queue)?
            } else {
                json!({})
            }
        }
        Command::Window {
            queue,
            offset,
            limit,
        } => {
            if limit == 0 || limit > 128 {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let mut stmt = tx.prepare(
                "SELECT body FROM music_queue_row WHERE queue=?1 AND position>=?2
                 ORDER BY position LIMIT ?3",
            )?;
            let rows = stmt
                .query_map(params![queue, offset, limit], |r| super::raw(r.get(0)?))?
                .collect::<Result<Vec<_>>>()?;
            json!({"rows": rows})
        }
        Command::Find { queue, id } => {
            let position: Option<i64> = tx.query_row(
                "SELECT position FROM music_queue_row WHERE queue=?1 AND id=?2 ORDER BY position LIMIT 1",
                params![queue, id], |r| r.get(0),
            ).optional()?;
            json!({"position":position})
        }
        Command::Select { queue, position } => {
            tx.execute(
                "UPDATE music_queue SET selected=?2 WHERE queue=?1 AND ?2<count",
                params![queue, position],
            )?;
            info(&tx, queue)?
        }
        Command::Insert {
            queue,
            position,
            track,
        } => {
            let (count, selected, _) = state(&tx, queue)?;
            if position > count as usize || count >= 2_000_000 {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let id = track["id"].as_str().ok_or(rusqlite::Error::InvalidQuery)?;
            tx.execute(
                "UPDATE music_queue_row SET position=-position-1 WHERE queue=?1 AND position>=?2",
                params![queue, position],
            )?;
            tx.execute(
                "UPDATE music_queue_row SET position=-position WHERE queue=?1 AND position<0",
                [queue],
            )?;
            tx.execute(
                "INSERT INTO music_queue_row VALUES(?1,?2,
                     (SELECT coalesce(max(original),-1)+1 FROM music_queue_row WHERE queue=?1),?3,?4)",
                params![queue,position,id,track.to_string()],
            )?;
            let selected = selected + i64::from(selected >= position as i64);
            tx.execute(
                "UPDATE music_queue SET count=count+1, selected=?2 WHERE queue=?1",
                params![queue, selected],
            )?;
            info(&tx, queue)?
        }
        Command::Remove { queue, position } => {
            let (count, selected, _) = state(&tx, queue)?;
            if position >= count as usize || count < 2 {
                return Err(rusqlite::Error::InvalidQuery);
            }
            tx.execute(
                "DELETE FROM music_queue_row WHERE queue=?1 AND position=?2",
                params![queue, position],
            )?;
            tx.execute(
                "UPDATE music_queue_row SET position=-position WHERE queue=?1 AND position>?2",
                params![queue, position],
            )?;
            tx.execute(
                "UPDATE music_queue_row SET position=-position-1 WHERE queue=?1 AND position<0",
                [queue],
            )?;
            let selected = (selected - i64::from(selected > position as i64)).min(count - 2);
            tx.execute(
                "UPDATE music_queue SET count=count-1, selected=?2 WHERE queue=?1",
                params![queue, selected],
            )?;
            info(&tx, queue)?
        }
        Command::Move { queue, from, to } => {
            let (count, selected, _) = state(&tx, queue)?;
            if from >= count as usize || to >= count as usize {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let from = from as i64;
            let to = to as i64;
            tx.execute(
                "UPDATE music_queue_row SET position=-position-1
                 WHERE queue=?1 AND position BETWEEN min(?2,?3) AND max(?2,?3)",
                params![queue, from, to],
            )?;
            tx.execute(
                "UPDATE music_queue_row SET position=CASE WHEN -position-1=?2 THEN ?3
                 WHEN ?2<?3 THEN -position-2 ELSE -position END WHERE queue=?1 AND position<0",
                params![queue, from, to],
            )?;
            let selected = if selected == from {
                to
            } else if from < selected && selected <= to {
                selected - 1
            } else if to <= selected && selected < from {
                selected + 1
            } else {
                selected
            };
            tx.execute(
                "UPDATE music_queue SET selected=?2 WHERE queue=?1",
                params![queue, selected],
            )?;
            info(&tx, queue)?
        }
        Command::OrderIds { queue, ids } => {
            let (count, selected, _) = state(&tx, queue)?;
            if ids.len() > 250_000 || ids.iter().any(|id| id.is_empty() || id.len() > 128) {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let order = serde_json::to_string(&ids).map_err(|_| rusqlite::Error::InvalidQuery)?;
            tx.execute_batch(
                "CREATE TEMP TABLE queue_rank(id TEXT PRIMARY KEY, rank INTEGER NOT NULL);
                 CREATE TEMP TABLE queue_order(old INTEGER PRIMARY KEY, new INTEGER NOT NULL);",
            )?;
            tx.execute(
                "INSERT OR REPLACE INTO queue_rank SELECT value,key FROM json_each(?1)",
                [&order],
            )?;
            let matched = tx.execute(
                "INSERT INTO queue_order
                 SELECT q.position,row_number() OVER(ORDER BY r.rank,q.position)-1
                 FROM music_queue_row q JOIN queue_rank r ON r.id=q.id WHERE q.queue=?1",
                [queue],
            )?;
            if matched == count as usize && count > 0 {
                let selected = tx.query_row(
                    "SELECT new FROM queue_order WHERE old=?1",
                    [selected],
                    |row| row.get::<_, i64>(0),
                )?;
                tx.execute(
                    "UPDATE music_queue_row SET position=-position-1 WHERE queue=?1",
                    [queue],
                )?;
                tx.execute(
                    "UPDATE music_queue_row SET position=(SELECT new FROM queue_order WHERE old=-position-1)
                     WHERE queue=?1",
                    [queue],
                )?;
                tx.execute(
                    "UPDATE music_queue SET selected=?2 WHERE queue=?1",
                    params![queue, selected],
                )?;
            }
            info(&tx, queue)?
        }
        Command::Shuffle { queue, enabled } => {
            let (_, selected, shuffled) = state(&tx, queue)?;
            if enabled != shuffled {
                tx.execute_batch(
                    "CREATE TEMP TABLE queue_order(old INTEGER PRIMARY KEY, new INTEGER NOT NULL)",
                )?;
                let order = if enabled {
                    "random()"
                } else {
                    "original,position"
                };
                tx.execute(
                    &format!(
                    "INSERT INTO queue_order SELECT position,row_number() OVER(ORDER BY {order})+?2
                     FROM music_queue_row WHERE queue=?1 AND position>?2"),
                    params![queue, selected],
                )?;
                tx.execute(
                    "UPDATE music_queue_row SET position=-position-1
                     WHERE queue=?1 AND position>?2",
                    params![queue, selected],
                )?;
                tx.execute(
                    "UPDATE music_queue_row SET position=(SELECT new FROM queue_order WHERE old=-position-1)
                     WHERE queue=?1 AND position<0", [queue],
                )?;
                tx.execute(
                    "UPDATE music_queue SET shuffled=?2 WHERE queue=?1",
                    params![queue, enabled],
                )?;
            }
            info(&tx, queue)?
        }
        Command::Activate { queue } => {
            activate(&tx, queue)?;
            info(&tx, queue)?
        }
        Command::Clear => {
            tx.execute("DELETE FROM music_queue_current", [])?;
            json!({})
        }
    };
    tx.commit()?;
    Ok(result)
}
