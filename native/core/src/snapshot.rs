use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use std::{path::Path, time::Duration};

pub const MAX_BYTES: usize = 128 * 1024 * 1024;
const VERSION: i32 = 1;

#[derive(Debug)]
pub enum SnapshotError {
    Input,
    Schema,
    Sqlite(rusqlite::Error),
}

impl From<rusqlite::Error> for SnapshotError {
    fn from(error: rusqlite::Error) -> Self {
        Self::Sqlite(error)
    }
}

pub(crate) fn open(path: &Path, write: bool) -> Result<Connection, SnapshotError> {
    let flags = if write {
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE
    } else {
        OpenFlags::SQLITE_OPEN_READ_ONLY
    };
    let mut connection = Connection::open_with_flags(path, flags)?;
    connection.busy_timeout(Duration::from_millis(350))?;
    let version = |connection: &Connection| {
        connection.pragma_query_value(None, "user_version", |row| row.get::<_, i32>(0))
    };
    match version(&connection)? {
        VERSION => {}
        0 if write => {
            // Recheck under a writer lock in case another snapshot initialized the file.
            let tx =
                connection.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            match version(&tx)? {
                VERSION => {}
                0 => {
                    tx.execute_batch(
                        "PRAGMA auto_vacuum=INCREMENTAL;
                         CREATE TABLE snapshot (name TEXT PRIMARY KEY, data BLOB NOT NULL,
                          legacy_stamp INTEGER NOT NULL) WITHOUT ROWID;
                         PRAGMA user_version = 1;",
                    )?;
                }
                _ => return Err(SnapshotError::Schema),
            }
            tx.commit()?;
        }
        _ => return Err(SnapshotError::Schema),
    }
    Ok(connection)
}

pub fn read(path: &Path, key: &str, legacy_stamp: i64) -> Result<Option<Vec<u8>>, SnapshotError> {
    let connection = open(path, false)?;
    Ok(connection
        .query_row(
            "SELECT data FROM snapshot WHERE name = ?1 AND legacy_stamp = ?2
             AND length(data) BETWEEN 1 AND ?3",
            params![key, legacy_stamp, MAX_BYTES as u32],
            |row| row.get(0),
        )
        .optional()?)
}

/// Identify the Music mirror independently of Video writes in the same file.
pub(crate) fn music_fingerprint(path: &Path) -> Result<String, SnapshotError> {
    use sha2::{Digest, Sha256};
    let connection = open(path, false)?;
    let digest = connection
        .query_row(
            "SELECT data, legacy_stamp FROM snapshot WHERE name='music'",
            [],
            |row| {
                let data = row
                    .get_ref(0)?
                    .as_blob()
                    .map_err(|_| rusqlite::Error::InvalidQuery)?;
                let stamp = row.get::<_, i64>(1)?;
                let mut hash = Sha256::new();
                hash.update(stamp.to_le_bytes());
                hash.update(data);
                Ok(format!("{:x}", hash.finalize()))
            },
        )
        .optional()?;
    Ok(digest.unwrap_or_default())
}

pub fn write(path: &Path, key: &str, data: &[u8], legacy_stamp: i64) -> Result<(), SnapshotError> {
    if data.is_empty() || data.len() > MAX_BYTES || key.is_empty() || key.len() > 64 {
        return Err(SnapshotError::Input);
    }
    let connection = open(path, true)?;
    connection.execute(
        "INSERT INTO snapshot(name, data, legacy_stamp) VALUES (?1, ?2, ?3)
         ON CONFLICT(name) DO UPDATE SET data = excluded.data, legacy_stamp = excluded.legacy_stamp",
        params![key, data, legacy_stamp],
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn music_fingerprint_survives_other_cache_writes_and_detects_legacy_changes() {
        let root =
            std::env::temp_dir().join(format!("auralis-mirror-fingerprint-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let db = root.join("snapshot.sqlite3");
        write(&db, "music", b"first", 0).unwrap();
        let first = music_fingerprint(&db).unwrap();
        write(&db, "video-1", b"other", 0).unwrap();
        assert_eq!(first, music_fingerprint(&db).unwrap());
        write(&db, "music", b"later", 0).unwrap();
        assert_ne!(first, music_fingerprint(&db).unwrap());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn snapshot_round_trip_checks_legacy_changes_and_unknown_schema() {
        let directory = std::env::temp_dir().join(format!(
            "auralis-snapshot-test-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("index.sqlite3");
        let other = directory.join("previous-account.sqlite3");
        let threads = ["music", "video-17"].map(|key| {
            let path = path.clone();
            std::thread::spawn(move || write(&path, key, key.as_bytes(), 17).unwrap())
        });
        for thread in threads {
            thread.join().unwrap();
        }
        assert_eq!(read(&path, "music", 17).unwrap().unwrap(), b"music");
        assert_eq!(read(&path, "video-17", 17).unwrap().unwrap(), b"video-17");
        assert!(read(&path, "music", 18).unwrap().is_none());
        assert!(read(&other, "music", 17).is_err());
        assert!(!other.exists());
        write(&path, "music", b"updated", 18).unwrap();
        let foreign = Connection::open(&path).unwrap();
        foreign.pragma_update(None, "user_version", 99).unwrap();
        assert!(matches!(
            write(&path, "music", b"bad", 18),
            Err(SnapshotError::Schema)
        ));
        foreign
            .pragma_update(None, "user_version", VERSION)
            .unwrap();
        assert_eq!(read(&path, "music", 18).unwrap().unwrap(), b"updated");
        drop(foreign);
        std::fs::remove_dir_all(directory).unwrap();
    }
}
