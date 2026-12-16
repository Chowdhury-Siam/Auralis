//! Editable Music Library records in the account's publication database.
use super::{Result, open};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashSet},
    path::Path,
};

pub(super) const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS music_collection(
    name TEXT PRIMARY KEY, normalized TEXT NOT NULL UNIQUE, ordinal INTEGER NOT NULL
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS music_collection_item(
    name TEXT NOT NULL, ordinal INTEGER NOT NULL, id TEXT NOT NULL,
    PRIMARY KEY(name,ordinal), UNIQUE(name,id)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS music_collection_revision(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1), revision INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS music_collection_seed(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1)
);
CREATE TABLE IF NOT EXISTS music_override(
    id TEXT PRIMARY KEY, patch TEXT NOT NULL
) WITHOUT ROWID;";

#[derive(Deserialize)]
#[serde(tag = "operation", rename_all = "snake_case", deny_unknown_fields)]
enum Command {
    CollectionsRead,
    CollectionsNames,
    CollectionsImport {
        favorites: Vec<String>,
        playlists: Vec<(String, Vec<String>)>,
        only_missing: bool,
    },
    CollectionsFavorite {
        id: String,
        legacy: String,
    },
    CollectionsCreate {
        name: String,
    },
    CollectionsRename {
        name: String,
        next: String,
    },
    CollectionsDelete {
        name: String,
    },
    CollectionsAdd {
        name: String,
        id: String,
    },
    CollectionsRemove {
        name: String,
        id: String,
    },
    MetadataOverride {
        id: String,
        title: Option<String>,
        artist: Option<String>,
        album: Option<String>,
    },
}

fn normalize(name: &str) -> Result<String> {
    if name.is_empty() || name.trim() != name || name.encode_utf16().count() > 60 {
        return Err(rusqlite::Error::InvalidQuery);
    }
    Ok(name.to_lowercase())
}

fn insert(db: &Connection, name: &str, id: &str) -> Result<()> {
    if id.is_empty() || id.len() > 512 {
        return Err(rusqlite::Error::InvalidQuery);
    }
    db.execute(
        "INSERT INTO music_collection_item
         SELECT ?1,coalesce(max(ordinal),-1)+1,?2 FROM music_collection_item WHERE name=?1
         ON CONFLICT(name,id) DO NOTHING",
        params![name, id],
    )?;
    Ok(())
}

fn contains(db: &Connection, name: &str) -> Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM music_collection WHERE name=?1)",
        [name],
        |r| r.get(0),
    )
}

fn size(db: &Connection, name: &str) -> Result<usize> {
    db.query_row(
        "SELECT count(*) FROM music_collection_item WHERE name=?1",
        [name],
        |r| r.get(0),
    )
}

fn define(db: &Connection, name: &str) -> Result<()> {
    db.execute(
        "INSERT INTO music_collection SELECT ?1,?2,coalesce(max(ordinal),-1)+1 FROM music_collection",
        params![name, normalize(name)?],
    )?;
    Ok(())
}

fn items(db: &Connection, name: &str) -> Result<Vec<String>> {
    db.prepare("SELECT id FROM music_collection_item WHERE name=?1 ORDER BY ordinal")?
        .query_map([name], |r| r.get(0))?
        .collect()
}

pub(super) fn exists(db: &Connection) -> Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='music_collection_revision')",
        [],
        |r| r.get(0),
    )
}

pub(super) fn revision(db: &Connection) -> Result<Option<i64>> {
    db.query_row(
        "SELECT revision FROM music_collection_revision WHERE singleton=1",
        [],
        |r| r.get(0),
    )
    .optional()
}

fn initialized(db: &Connection) -> Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM music_collection_seed)",
        [],
        |r| r.get(0),
    )
}

fn snapshot(db: &Connection) -> Result<Value> {
    let Some(revision) = revision(db)? else {
        return Ok(json!({}));
    };
    if !initialized(db)? {
        return Ok(json!({}));
    }
    let names = db
        .prepare("SELECT name FROM music_collection ORDER BY ordinal")?
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<Result<Vec<_>>>()?;
    let mut lists = Vec::with_capacity(names.len());
    for name in names {
        lists.push(json!([name, items(db, &name)?]));
    }
    Ok(json!({"revision":revision,"favorites":items(db,"")?,"playlists":lists}))
}

pub(super) fn command(path: &Path, value: Value) -> Result<Value> {
    let command: Command =
        serde_json::from_value(value).map_err(|_| rusqlite::Error::InvalidQuery)?;
    if matches!(
        command,
        Command::CollectionsRead | Command::CollectionsNames
    ) {
        let db = open(path, false)?;
        if !exists(&db)? {
            return Ok(json!({}));
        }
        let tx = db.unchecked_transaction()?;
        if matches!(command, Command::CollectionsNames) {
            let mut stmt = tx.prepare("SELECT name FROM music_collection ORDER BY ordinal")?;
            let names = stmt
                .query_map([], |row| row.get::<_, String>(0))?
                .collect::<Result<Vec<_>>>()?;
            return Ok(json!({"initialized":initialized(&tx)?, "names":names}));
        }
        return snapshot(&tx);
    }
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let current = revision(&tx)?;
    let mut result = match command {
        Command::CollectionsRead | Command::CollectionsNames => unreachable!(),
        Command::CollectionsImport {
            favorites,
            playlists,
            only_missing,
        } => {
            if only_missing && initialized(&tx)? {
                return snapshot(&tx);
            }
            tx.execute("INSERT OR IGNORE INTO music_collection_seed VALUES(1)", [])?;
            tx.execute_batch("DELETE FROM music_collection_item; DELETE FROM music_collection;")?;
            {
                let mut entry = tx.prepare_cached(
                    "INSERT OR IGNORE INTO music_collection_item VALUES(?1,?2,?3)",
                )?;
                for (rank, id) in favorites.iter().enumerate() {
                    entry.execute(params!["", rank, id])?;
                }
                for (name, ids) in playlists {
                    define(&tx, &name)?;
                    for (rank, id) in ids.iter().enumerate() {
                        entry.execute(params![name, rank, id])?;
                    }
                }
            }
            json!({})
        }
        Command::CollectionsFavorite { id, legacy } => {
            let removed = tx.execute(
                "DELETE FROM music_collection_item WHERE name='' AND id IN (?1,?2)",
                params![id, legacy],
            )?;
            if removed == 0 {
                if size(&tx, "")? >= 10_000 {
                    return Ok(json!({"error":"Favorites is full. Remove a track first."}));
                }
                insert(&tx, "", &id)?;
            }
            json!({"favorite":removed == 0})
        }
        Command::CollectionsCreate { name } => {
            let count: usize =
                tx.query_row("SELECT count(*) FROM music_collection", [], |r| r.get(0))?;
            if count >= 100 {
                return Ok(json!({"error":"You can save up to 100 playlists."}));
            }
            define(&tx, &name)?;
            json!({})
        }
        Command::CollectionsRename { name, next } => {
            let key = normalize(&next)?;
            if tx.execute(
                "UPDATE music_collection SET name=?2, normalized=?3 WHERE name=?1",
                params![name, next, key],
            )? != 1
            {
                return Ok(json!({"error":"Playlist no longer exists."}));
            }
            tx.execute(
                "UPDATE music_collection_item SET name=?2 WHERE name=?1",
                params![name, next],
            )?;
            json!({})
        }
        Command::CollectionsDelete { name } => {
            if !name.is_empty() {
                tx.execute("DELETE FROM music_collection WHERE name=?1", [&name])?;
                tx.execute("DELETE FROM music_collection_item WHERE name=?1", [name])?;
            }
            json!({})
        }
        Command::CollectionsAdd { name, id } => {
            if !contains(&tx, &name)? {
                return Ok(json!({"error":"Playlist no longer exists."}));
            }
            if size(&tx, &name)? >= 5_000 {
                return Ok(json!({"error":"This playlist is full."}));
            }
            insert(&tx, &name, &id)?;
            json!({})
        }
        Command::CollectionsRemove { name, id } => {
            if !name.is_empty() {
                tx.execute(
                    "DELETE FROM music_collection_item WHERE name=?1 AND id=?2",
                    params![name, id],
                )?;
            }
            json!({})
        }
        Command::MetadataOverride {
            id,
            title,
            artist,
            album,
        } => {
            let valid_id = id.split_once(':').is_some_and(|(chat, message)| {
                chat.parse::<i64>().is_ok() && message.parse::<i64>().is_ok()
            });
            if !valid_id {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let mut patch = serde_json::Map::new();
            for (field, value) in [("title", title), ("artist", artist), ("album", album)] {
                if let Some(value) = value {
                    if value.len() > 4096 {
                        return Err(rusqlite::Error::InvalidQuery);
                    }
                    patch.insert(field.into(), json!(value));
                }
            }
            if patch.is_empty() {
                tx.execute("DELETE FROM music_override WHERE id=?1", [id])?;
            } else {
                tx.execute(
                    "INSERT INTO music_override VALUES(?1,?2)
                     ON CONFLICT(id) DO UPDATE SET patch=excluded.patch",
                    params![id, Value::Object(patch).to_string()],
                )?;
            }
            json!({})
        }
    };
    let revision = current.unwrap_or(0) + 1;
    tx.execute(
        "INSERT INTO music_collection_revision VALUES(1,?1)
         ON CONFLICT(singleton) DO UPDATE SET revision=excluded.revision",
        [revision],
    )?;
    tx.commit()?;
    result["revision"] = json!(revision);
    Ok(result)
}

#[derive(Default)]
pub(crate) struct PortableCollections {
    pub favorites: Vec<String>,
    pub playlists: BTreeMap<String, Vec<String>>,
}

impl PortableCollections {
    pub(crate) fn validate(&self) -> Result<()> {
        let valid_ids = |ids: &[String], maximum| {
            let mut seen = HashSet::new();
            ids.len() <= maximum
                && ids.iter().all(|id| {
                    !id.trim().is_empty()
                        && id.len() <= 512
                        && id.encode_utf16().count() <= 200
                        && !id.chars().any(char::is_control)
                        && seen.insert(id)
                })
        };
        let mut names = HashSet::new();
        if !valid_ids(&self.favorites, 10_000)
            || self.playlists.len() > 100
            || !self.playlists.iter().all(|(name, ids)| {
                !name.chars().any(char::is_control)
                    && normalize(name).is_ok_and(|key| names.insert(key))
                    && valid_ids(ids, 5000)
            })
        {
            return Err(rusqlite::Error::InvalidQuery);
        }
        Ok(())
    }
}

const RESTORE_SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS music_collection_restore_point(
        singleton INTEGER PRIMARY KEY CHECK(singleton=1), revision INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS music_collection_restore_name(
        name TEXT PRIMARY KEY
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS music_collection_restore_item(
        name TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(name,id)
    ) WITHOUT ROWID;
";

pub(crate) fn export_portable(path: &Path) -> Result<PortableCollections> {
    if !path.is_file() {
        return Ok(PortableCollections::default());
    }
    let db = open(path, false)?;
    if !exists(&db)? {
        return Ok(PortableCollections::default());
    }
    let tx = db.unchecked_transaction()?;
    let bytes: i64 = tx.query_row(
        "SELECT coalesce(sum(length(CAST(id AS BLOB)) + 4),0) FROM music_collection_item",
        [],
        |row| row.get(0),
    )?;
    if bytes > 8 * 1024 * 1024 {
        return Err(rusqlite::Error::InvalidQuery);
    }
    let names = tx
        .prepare("SELECT name FROM music_collection ORDER BY ordinal")?
        .query_map([], |row| row.get::<_, String>(0))?
        .collect::<Result<Vec<_>>>()?;
    let mut playlists = BTreeMap::new();
    for name in names {
        let contents = items(&tx, &name)?;
        playlists.insert(name, contents);
    }
    let collections = PortableCollections {
        favorites: items(&tx, "")?,
        playlists,
    };
    collections.validate()?;
    Ok(collections)
}

pub(crate) fn merge_portable(path: &Path, backup: PortableCollections) -> Result<Value> {
    backup.validate()?;
    std::fs::create_dir_all(path.parent().ok_or(rusqlite::Error::InvalidQuery)?)
        .map_err(|_| rusqlite::Error::InvalidPath(path.into()))?;
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute_batch(RESTORE_SCHEMA)?;
    // Keep the previous undo point if the import adds no data.
    tx.execute_batch(
        "SAVEPOINT merge_collections;
        DELETE FROM music_collection_restore_name; DELETE FROM music_collection_restore_item;",
    )?;
    let mut added_lists = 0;
    let mut added_items = 0;
    let mut added_favorites = 0;
    {
        let mut lookup =
            tx.prepare_cached("SELECT name FROM music_collection WHERE normalized=?1")?;
        let mut journal =
            tx.prepare_cached("INSERT INTO music_collection_restore_item VALUES(?1,?2)")?;
        let mut append = |name: &str, ids: Vec<String>, limit: usize| -> Result<usize> {
            let mut rank: i64 = tx.query_row(
                "SELECT coalesce(max(ordinal),-1)+1 FROM music_collection_item WHERE name=?1",
                [name],
                |row| row.get(0),
            )?;
            let existing = size(&tx, name)?;
            let mut added = 0;
            let mut insert = tx.prepare_cached(
                "INSERT INTO music_collection_item VALUES(?1,?2,?3) ON CONFLICT(name,id) DO NOTHING",
            )?;
            for id in ids {
                if insert.execute(params![name, rank, id])? == 1 {
                    if existing + added >= limit {
                        return Err(rusqlite::Error::InvalidQuery);
                    }
                    journal.execute(params![name, id])?;
                    added += 1;
                    rank += 1;
                }
            }
            Ok(added)
        };
        added_favorites += append("", backup.favorites, 10_000)?;
        let existing_lists: usize =
            tx.query_row("SELECT count(*) FROM music_collection", [], |row| {
                row.get(0)
            })?;
        for (name, ids) in backup.playlists {
            let existing = lookup
                .query_row([normalize(&name)?], |row| row.get::<_, String>(0))
                .optional()?;
            let target = if let Some(existing) = existing {
                existing
            } else {
                if existing_lists + added_lists >= 100 {
                    return Err(rusqlite::Error::InvalidQuery);
                }
                define(&tx, &name)?;
                tx.execute(
                    "INSERT INTO music_collection_restore_name VALUES(?1)",
                    [&name],
                )?;
                added_lists += 1;
                name
            };
            added_items += append(&target, ids, 5000)?;
        }
    }
    if added_favorites + added_lists + added_items == 0 {
        tx.execute_batch("ROLLBACK TO merge_collections; RELEASE merge_collections;")?;
    } else {
        tx.execute_batch(
            "RELEASE merge_collections; INSERT OR IGNORE INTO music_collection_seed VALUES(1);",
        )?;
        let next = revision(&tx)?.unwrap_or(0) + 1;
        tx.execute(
            "INSERT INTO music_collection_revision VALUES(1,?1) ON CONFLICT(singleton) DO UPDATE SET revision=excluded.revision",
            [next],
        )?;
        tx.execute(
            "INSERT INTO music_collection_restore_point VALUES(1,?1) ON CONFLICT(singleton) DO UPDATE SET revision=excluded.revision",
            [next],
        )?;
    }
    tx.commit()?;
    Ok(json!({"favorites":added_favorites,"playlists":added_lists,"items":added_items}))
}

pub(crate) fn undo_portable(path: &Path) -> Result<Value> {
    if !path.is_file() {
        return Ok(json!({"favorites":0,"playlists":0,"items":0}));
    }
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute_batch(RESTORE_SCHEMA)?;
    let restored: Option<i64> = tx
        .query_row(
            "SELECT revision FROM music_collection_restore_point WHERE singleton=1",
            [],
            |row| row.get(0),
        )
        .optional()?;
    let Some(restored) = restored else {
        return Ok(json!({"favorites":0,"playlists":0,"items":0}));
    };
    if revision(&tx)? != Some(restored) {
        return Ok(json!({"changed_since_import":true}));
    }
    let favorites = tx.execute(
        "DELETE FROM music_collection_item WHERE name='' AND id IN (SELECT id FROM music_collection_restore_item WHERE name='')", [],
    )?;
    let items = tx.execute(
        "DELETE FROM music_collection_item WHERE name<>'' AND (name,id) IN (SELECT name,id FROM music_collection_restore_item)", [],
    )?;
    let playlists = tx.execute("DELETE FROM music_collection WHERE name IN (SELECT name FROM music_collection_restore_name)", [])?;
    tx.execute_batch(
        "DELETE FROM music_collection_restore_point;
        DELETE FROM music_collection_restore_item; DELETE FROM music_collection_restore_name;",
    )?;
    tx.execute(
        "UPDATE music_collection_revision SET revision=revision+1 WHERE singleton=1",
        [],
    )?;
    tx.commit()?;
    Ok(json!({"favorites":favorites,"playlists":playlists,"items":items}))
}

const SYNC_SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS music_collection_sync_base(
    account TEXT PRIMARY KEY, body TEXT NOT NULL
) WITHOUT ROWID;";

#[derive(serde::Deserialize, serde::Serialize, Default, PartialEq)]
pub(crate) struct SyncCollections {
    pub favorites: Vec<String>,
    pub lists: Vec<(String, Vec<String>)>,
}

pub(crate) struct SyncSnapshot {
    pub revision: Option<i64>,
    pub current: SyncCollections,
    pub base: Option<SyncCollections>,
}

fn sync_snapshot(db: &Connection) -> Result<SyncCollections> {
    let mut names = db.prepare("SELECT name FROM music_collection ORDER BY ordinal")?;
    let names = names
        .query_map([], |row| row.get::<_, String>(0))?
        .collect::<Result<Vec<_>>>()?;
    let mut lists = Vec::with_capacity(names.len());
    for name in names {
        lists.push((name.clone(), items(db, &name)?));
    }
    Ok(SyncCollections {
        favorites: items(db, "")?,
        lists,
    })
}

pub(crate) fn read_sync(path: &Path, account: &str) -> Result<SyncSnapshot> {
    let empty = SyncSnapshot {
        revision: None,
        current: SyncCollections::default(),
        base: None,
    };
    if !path.is_file() {
        return Ok(empty);
    }
    let db = open(path, false)?;
    let tx = db.unchecked_transaction()?;
    if !exists(&tx)? {
        return Ok(empty);
    }
    let has_base: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='music_collection_sync_base')",
        [],
        |row| row.get(0),
    )?;
    let base = if has_base {
        tx.query_row(
            "SELECT body FROM music_collection_sync_base WHERE account=?1",
            [account],
            |row| row.get::<_, String>(0),
        )
        .optional()?
        .map(|body| serde_json::from_str(&body).map_err(|_| rusqlite::Error::InvalidQuery))
        .transpose()?
    } else {
        None
    };
    Ok(SyncSnapshot {
        revision: revision(&tx)?,
        current: sync_snapshot(&tx)?,
        base,
    })
}

/// Compare the shelf revision observed during capture. A concurrent edit
/// cancels projection and is captured on the next pass. The baseline and
/// library change are written together so recovery never echoes cloud edits.
pub(crate) fn write_sync(
    path: &Path,
    account: &str,
    expected: Option<i64>,
    desired: SyncCollections,
    portable: impl Fn(&str) -> bool,
) -> Result<bool> {
    if !path.is_file() && desired.favorites.is_empty() && desired.lists.is_empty() {
        return Ok(true);
    }
    std::fs::create_dir_all(path.parent().ok_or(rusqlite::Error::InvalidQuery)?)
        .map_err(|_| rusqlite::Error::InvalidPath(path.into()))?;
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if revision(&tx)? != expected {
        return Ok(false);
    }
    tx.execute_batch(SYNC_SCHEMA)?;
    let current = sync_snapshot(&tx)?;
    let mut pending = desired.favorites.iter().collect::<HashSet<_>>();
    let mut favorites = current
        .favorites
        .iter()
        .filter(|id| pending.remove(id) || !portable(id))
        .cloned()
        .collect::<Vec<_>>();
    favorites.extend(
        desired
            .favorites
            .iter()
            .filter(|id| pending.contains(id))
            .cloned(),
    );
    let mut merged = SyncCollections {
        favorites,
        lists: Vec::new(),
    };
    let mut proposed = desired
        .lists
        .into_iter()
        .map(|(name, tracks)| Ok((normalize(&name)?, (name, tracks))))
        .collect::<Result<BTreeMap<_, _>>>()?;
    for (name, ids) in &current.lists {
        let key = normalize(name)?;
        let local = ids.iter().filter(|id| !portable(id)).cloned();
        if let Some((label, mut tracks)) = proposed.remove(&key) {
            tracks.extend(local);
            merged.lists.push((label, tracks));
        } else {
            let tracks = local.collect::<Vec<_>>();
            if !tracks.is_empty() {
                merged.lists.push((name.clone(), tracks));
            }
        }
    }
    merged.lists.extend(proposed.into_values());
    let candidate = PortableCollections {
        favorites: merged.favorites.clone(),
        playlists: merged.lists.iter().cloned().collect(),
    };
    candidate.validate()?;
    if current != merged {
        tx.execute_batch("DELETE FROM music_collection_item; DELETE FROM music_collection;")?;
        for id in &merged.favorites {
            insert(&tx, "", id)?;
        }
        for (name, ids) in &merged.lists {
            define(&tx, name)?;
            for id in ids {
                insert(&tx, name, id)?;
            }
        }
        tx.execute_batch("INSERT OR IGNORE INTO music_collection_seed VALUES(1);")?;
        tx.execute(
            "INSERT INTO music_collection_revision VALUES(1,?1)
             ON CONFLICT(singleton) DO UPDATE SET revision=excluded.revision",
            [expected.unwrap_or(0) + 1],
        )?;
    }
    let body = serde_json::to_string(&merged).map_err(|_| rusqlite::Error::InvalidQuery)?;
    tx.execute(
        "INSERT INTO music_collection_sync_base VALUES(?1,?2)
         ON CONFLICT(account) DO UPDATE SET body=excluded.body",
        params![account, body],
    )?;
    tx.commit()?;
    Ok(true)
}
