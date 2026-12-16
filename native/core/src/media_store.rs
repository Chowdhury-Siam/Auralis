//! Row-level Library cache with a transactional Phase 1 compatibility mirror.
use crate::snapshot::{MAX_BYTES, SnapshotError, open};
use rusqlite::{OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use std::path::Path;

const MAX_ROWS: usize = 250_000;
const STRUCTURED_BUDGET: i64 = 256 * 1024 * 1024;
const MAX_SCOPES: usize = 128;
const TOTAL_BUDGET: u64 = 512 * 1024 * 1024;

#[derive(Deserialize, Serialize)]
pub struct Snapshot {
    version: u32,
    title: String,
    tracks: Vec<Track>,
}

// Borrow each encoded row from the compatibility mirror so ordinary refreshes
// can leave identical row data and secondary indexes untouched.
#[derive(Deserialize)]
struct RawSnapshot<'a> {
    version: u32,
    title: String,
    #[serde(borrow)]
    tracks: Vec<&'a serde_json::value::RawValue>,
}

#[derive(Deserialize, Serialize)]
struct Track {
    id: String,
    title: String,
    artist: String,
    source: String,
    mime: String,
    date: i64,
    size: i64,
    duration: i64,
    file: Option<i64>,
    remote: Option<String>,
    cover: Option<i64>,
    preview: Option<String>,
    width: Option<i64>,
    height: Option<i64>,
    filename: Option<String>,
    caption: Option<String>,
}

impl Track {
    fn from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            id: row.get(0)?,
            title: row.get(1)?,
            artist: row.get(2)?,
            source: row.get(3)?,
            mime: row.get(4)?,
            date: row.get(5)?,
            size: row.get(6)?,
            duration: row.get(7)?,
            file: row.get(8)?,
            remote: row.get(9)?,
            cover: row.get(10)?,
            preview: row.get(11)?,
            width: row.get(12)?,
            height: row.get(13)?,
            filename: row.get(14)?,
            caption: row.get(15)?,
        })
    }
}

const SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS media_scope(
        name TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        stamp INTEGER NOT NULL,
        bytes INTEGER NOT NULL,
        row_count INTEGER NOT NULL,
        touched INTEGER NOT NULL,
        valid INTEGER NOT NULL
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS media_row(
        name TEXT NOT NULL,
        ordinal INTEGER NOT NULL,
        id TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        source TEXT NOT NULL,
        mime TEXT NOT NULL,
        date INTEGER NOT NULL,
        size INTEGER NOT NULL,
        duration INTEGER NOT NULL,
        file INTEGER,
        remote TEXT,
        cover INTEGER,
        preview TEXT,
        width INTEGER,
        height INTEGER,
        filename TEXT,
        caption TEXT,
        PRIMARY KEY(name, ordinal)
    ) WITHOUT ROWID;
    CREATE TRIGGER IF NOT EXISTS library_v1_update AFTER UPDATE ON snapshot
      BEGIN UPDATE media_scope SET valid=0 WHERE name = NEW.name; END;
    CREATE TRIGGER IF NOT EXISTS library_v1_insert AFTER INSERT ON snapshot
      BEGIN UPDATE media_scope SET valid=0 WHERE name = NEW.name; END;
    CREATE TRIGGER IF NOT EXISTS library_v1_remove AFTER DELETE ON snapshot
      BEGIN UPDATE media_scope SET valid=0 WHERE name = OLD.name; END;";

const INDEXES: &str = "
    CREATE INDEX IF NOT EXISTS media_by_id ON media_row(name, id);
    CREATE INDEX IF NOT EXISTS media_by_date ON media_row(name, date, ordinal);";

const UPSERT: &str = "
  INSERT INTO media_row VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18)
  ON CONFLICT(name,ordinal) DO UPDATE SET id=excluded.id, title=excluded.title,
    artist=excluded.artist, source=excluded.source, mime=excluded.mime,
    date=excluded.date, size=excluded.size, duration=excluded.duration, file=excluded.file,
    remote=excluded.remote, cover=excluded.cover, preview=excluded.preview,
    width=excluded.width, height=excluded.height, filename=excluded.filename, caption=excluded.caption
  WHERE (id,title,artist,source,mime,date,size,duration,file,remote,cover,preview,width,height,filename,caption)
     IS NOT (excluded.id,excluded.title,excluded.artist,excluded.source,excluded.mime,
       excluded.date,excluded.size,excluded.duration,excluded.file,excluded.remote,
       excluded.cover,excluded.preview,excluded.width,excluded.height,excluded.filename,excluded.caption)";

pub fn write(
    path: &Path,
    name: &str,
    input: &[u8],
    legacy_stamp: i64,
) -> Result<(), SnapshotError> {
    write_with_budget(path, name, input, legacy_stamp, TOTAL_BUDGET)
}

pub fn write_with_budget(
    path: &Path,
    name: &str,
    input: &[u8],
    legacy_stamp: i64,
    budget: u64,
) -> Result<(), SnapshotError> {
    if input.len() > MAX_BYTES || name.is_empty() || name.len() > 64 {
        return Err(SnapshotError::Input);
    }
    let mut connection = open(path, true)?;
    // Cached readers can release pages gradually while a newer snapshot commits.
    // Old versions can still use the same SQLite database and snapshot table.
    let _: Result<String, _> =
        connection.query_row("PRAGMA journal_mode=WAL", [], |row| row.get(0));
    let tx = connection.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute_batch(SCHEMA)?;
    let unchanged = tx
        .query_row(
            "SELECT 1 FROM snapshot INNER JOIN media_scope USING(name)
         WHERE name=?1 AND legacy_stamp=?2 AND stamp=?2 AND valid=1 AND data=?3
           AND row_count=(SELECT count(*) FROM media_row WHERE name=?1)",
            params![name, legacy_stamp, input],
            |row| row.get::<_, bool>(0),
        )
        .optional()?
        .unwrap_or(false);
    if unchanged {
        tx.execute(
            "UPDATE media_scope SET touched=unixepoch() WHERE name=?1",
            [name],
        )?;
        let pruned = prune(&tx, name, budget)?;
        tx.execute_batch(INDEXES)?;
        tx.commit()?;
        if pruned {
            reclaim(&connection);
        }
        return Ok(());
    }
    let snapshot: RawSnapshot<'_> =
        serde_json::from_slice(input).map_err(|_| SnapshotError::Input)?;
    if snapshot.version != 1 || snapshot.tracks.len() > MAX_ROWS {
        return Err(SnapshotError::Input);
    }
    let unchanged_rows = tx
        .query_row(
            "SELECT snapshot.data,media_scope.row_count
         FROM snapshot INNER JOIN media_scope USING(name)
         WHERE name=?1 AND valid=1 AND media_scope.stamp=?2 AND snapshot.legacy_stamp=?2
           AND row_count=(SELECT count(*) FROM media_row WHERE name=?1)",
            params![name, legacy_stamp],
            |row| {
                let raw = row
                    .get_ref(0)?
                    .as_blob()
                    .map_err(|_| rusqlite::Error::InvalidQuery)?;
                let count = row.get::<_, usize>(1)?;
                let Some(previous) = serde_json::from_slice::<RawSnapshot<'_>>(raw)
                    .ok()
                    .filter(|old| old.version == 1 && old.tracks.len() == count)
                else {
                    return Ok(Vec::new());
                };
                Ok(previous
                    .tracks
                    .iter()
                    .zip(&snapshot.tracks)
                    .map(|(before, after)| before.get() == after.get())
                    .collect::<Vec<_>>())
            },
        )
        .optional()?
        .unwrap_or_default();
    tx.execute(
        "INSERT INTO snapshot(name,data,legacy_stamp) VALUES (?1,?2,?3)
         ON CONFLICT(name) DO UPDATE SET data=excluded.data, legacy_stamp=excluded.legacy_stamp
         WHERE data IS NOT excluded.data OR legacy_stamp IS NOT excluded.legacy_stamp",
        params![name, input, legacy_stamp],
    )?;
    {
        let mut upsert = tx.prepare(UPSERT)?;
        for (ordinal, raw) in snapshot.tracks.iter().enumerate() {
            if unchanged_rows.get(ordinal) == Some(&true) {
                continue;
            }
            let row: Track = serde_json::from_str(raw.get()).map_err(|_| SnapshotError::Input)?;
            upsert.execute(params![
                name,
                ordinal as i64,
                row.id,
                row.title,
                row.artist,
                row.source,
                row.mime,
                row.date,
                row.size,
                row.duration,
                row.file,
                row.remote,
                row.cover,
                row.preview,
                row.width,
                row.height,
                row.filename,
                row.caption,
            ])?;
        }
    }
    tx.execute(
        "DELETE FROM media_row WHERE name=?1 AND ordinal>=?2",
        params![name, snapshot.tracks.len() as i64],
    )?;
    tx.execute(
        "INSERT INTO media_scope VALUES (?1,?2,?3,?4,?5,unixepoch(),1)
         ON CONFLICT(name) DO UPDATE SET title=excluded.title, stamp=excluded.stamp,
           bytes=excluded.bytes, row_count=excluded.row_count, touched=excluded.touched, valid=1",
        params![
            name,
            snapshot.title,
            legacy_stamp,
            input.len() as i64,
            snapshot.tracks.len() as i64
        ],
    )?;
    // Invalid structured rows can be dropped immediately. Keep recent valid
    // scopes within budget. Their compatibility snapshots remain readable.
    let obsolete = {
        let mut stmt = tx.prepare(
            "SELECT name, bytes, valid FROM media_scope
             ORDER BY (name=?1) DESC, touched DESC, name",
        )?;
        let rows = stmt.query_map([name], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, bool>(2)?,
            ))
        })?;
        let mut obsolete = Vec::new();
        let (mut used, mut scopes) = (0, 0);
        for row in rows {
            let (key, bytes, valid) = row?;
            if !valid || used + bytes > STRUCTURED_BUDGET || scopes >= MAX_SCOPES {
                obsolete.push(key);
            } else {
                used += bytes;
                scopes += 1;
            }
        }
        obsolete
    };
    for key in obsolete {
        tx.execute("DELETE FROM media_row WHERE name=?1", [&key])?;
        tx.execute("DELETE FROM media_scope WHERE name=?1", [&key])?;
    }
    let pruned = prune(&tx, name, budget)?;
    // A fresh database builds secondary indexes in bulk before publishing
    // the snapshot. An existing database already has the same indexes.
    tx.execute_batch(INDEXES)?;
    tx.commit()?;
    if pruned {
        reclaim(&connection);
    }
    Ok(())
}

fn reclaim(connection: &rusqlite::Connection) {
    // Phase 3 files can keep using their freelist. Incremental-vacuum files
    // return a bounded number of unused pages without rewriting the cache.
    let _ = connection.execute_batch("PRAGMA incremental_vacuum(128);");
}

fn prune(tx: &rusqlite::Transaction<'_>, active: &str, budget: u64) -> Result<bool, SnapshotError> {
    // Never evict the snapshot being committed or the last selected Music
    // Library. Older mirrors and their duplicate structured rows share this budget.
    let ordered = {
        let mut select = tx.prepare(
            "SELECT s.name,length(s.data)+coalesce(m.bytes,0)
             FROM snapshot AS s LEFT JOIN media_scope AS m ON s.name=m.name
             ORDER BY (s.name=?1 OR s.name='music') DESC, coalesce(m.touched,0) DESC, s.name",
        )?;
        let items = select.query_map([active], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, u64>(1)?))
        })?;
        items.collect::<rusqlite::Result<Vec<_>>>()?
    };
    let mut bytes = 0u64;
    let mut pruned = false;
    for (scope, size) in ordered {
        if scope == active || scope == "music" || bytes.saturating_add(size) <= budget {
            bytes = bytes.saturating_add(size);
        } else {
            pruned = true;
            tx.execute("DELETE FROM snapshot WHERE name=?1", [&scope])?;
            tx.execute("DELETE FROM media_row WHERE name=?1", [&scope])?;
            tx.execute("DELETE FROM media_scope WHERE name=?1", [&scope])?;
        }
    }
    Ok(pruned)
}

pub fn read(
    path: &Path,
    name: &str,
    legacy_stamp: i64,
    offset: usize,
    limit: usize,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    if limit > MAX_ROWS || offset > MAX_ROWS || name.len() > 64 {
        return Err(SnapshotError::Input);
    }
    let mut connection = open(path, false)?;
    let tx = connection.transaction()?;
    let header = tx
        .query_row(
            "SELECT title,row_count FROM media_scope WHERE name=?1 AND stamp=?2 AND valid=1",
            params![name, legacy_stamp],
            |row| Ok((row.get::<_, String>(0)?, row.get::<_, usize>(1)?)),
        )
        .optional()?;
    let Some((title, total)) = header else {
        return Ok(None);
    };
    if total > MAX_ROWS {
        return Err(SnapshotError::Input);
    }
    let mut statement = tx.prepare(
        "SELECT id,title,artist,source,mime,date,size,duration,file,remote,cover,preview,width,height,filename,caption
         FROM media_row WHERE name=?1 AND ordinal>=?2 ORDER BY ordinal LIMIT ?3",
    )?;
    let tracks = statement
        .query_map(params![name, offset as i64, limit as i64], Track::from_row)?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if tracks.len() != total.saturating_sub(offset).min(limit) {
        return Ok(None);
    }
    serde_json::to_vec(&Snapshot {
        version: 1,
        title,
        tracks,
    })
    .ok()
    .filter(|bytes| bytes.len() <= MAX_BYTES)
    .map(Some)
    .ok_or(SnapshotError::Input)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn structured_pages_observe_commits_and_legacy_downgrades() {
        let path = std::env::temp_dir().join(format!("auralis-media-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let tracks = r#"{"version":1,"title":"Selected","tracks":[
          {"id":"v1","title":"One","artist":"A","source":"C","mime":"x","date":1,"size":2,"duration":3,"preview":"aGk="},
          {"id":"v2","title":"Deux","artist":"B","source":"C","mime":"x","date":4,"size":5,"duration":6}
        ]}"#;
        write(&path, "music", tracks.as_bytes(), 0).unwrap();
        let page = read(&path, "music", 0, 1, 1).unwrap().unwrap();
        let snapshot: Snapshot = serde_json::from_slice(&page).unwrap();
        assert_eq!(snapshot.tracks[0].title, "Deux");
        assert_eq!(
            crate::snapshot::read(&path, "music", 0).unwrap().unwrap(),
            tracks.as_bytes()
        );
        crate::snapshot::write(&path, "music", tracks.replace("Deux", "New").as_bytes(), 0)
            .unwrap();
        assert!(read(&path, "music", 0, 0, 2).unwrap().is_none());
        write(
            &path,
            "music",
            tracks.replace("Deux", "Changed").as_bytes(),
            2,
        )
        .unwrap();
        assert!(read(&path, "music", 0, 0, 2).unwrap().is_none());
        let latest = read(&path, "music", 2, 0, 2).unwrap().unwrap();
        assert!(String::from_utf8(latest).unwrap().contains("Changed"));
        std::fs::remove_file(path).unwrap();
    }
}
