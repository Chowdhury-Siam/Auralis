//! A rebuildable index over files managed by the existing offline downloader.
use crate::music_repository::{queue, register_keys};
use crate::snapshot::{SnapshotError, open};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use serde_json::{json, value::RawValue};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
    time::UNIX_EPOCH,
};

pub(super) const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS offline_track (
    video INTEGER NOT NULL, id TEXT NOT NULL, folder TEXT NOT NULL UNIQUE,
    title_key BLOB NOT NULL, metadata_stamp INTEGER NOT NULL,
    media_stamp INTEGER NOT NULL, size INTEGER NOT NULL,
    body TEXT NOT NULL, PRIMARY KEY(video,id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS offline_title ON offline_track(video,title_key,id);
CREATE TABLE IF NOT EXISTS offline_revision (
    video INTEGER PRIMARY KEY, revision INTEGER NOT NULL
);
INSERT OR IGNORE INTO offline_revision VALUES (0,0),(1,0);
CREATE TABLE IF NOT EXISTS offline_queue (
    queue INTEGER PRIMARY KEY, video INTEGER NOT NULL
);";

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    Device {
        request: Box<Request>,
    },
    SetFolder {
        path: String,
    },
    Folder,
    Capabilities,
    BeginDocuments {
        folder: String,
    },
    AddDocuments {
        generation: i64,
        rows: Vec<crate::device_index::Document>,
    },
    AddDocumentMetadata {
        generation: i64,
        files: std::collections::BTreeMap<String, crate::device_index::DocumentFile>,
    },
    FinishDocuments {
        generation: i64,
    },
    Refresh,
    ReconcileFiles {
        folder: String,
        paths: Vec<String>,
    },
    Update {
        video: bool,
        id: String,
    },
    RemoveSaved {
        video: bool,
        id: String,
    },
    Locate {
        video: bool,
        id: String,
    },
    StoreTelegramFile {
        source_path: PathBuf,
        track: Track,
        #[serde(default)]
        installed_cache: bool,
    },
    RecoverInstalledDownloads,
    Find {
        video: bool,
        id: String,
    },
    Page {
        video: bool,
        offset: usize,
        limit: usize,
        revision: Option<i64>,
        #[serde(default)]
        search: String,
        #[serde(default)]
        sort: Order,
        #[serde(default)]
        plays: std::collections::BTreeMap<String, u64>,
    },
    Capture {
        video: bool,
        id: String,
        revision: i64,
        #[serde(default)]
        search: String,
        #[serde(default)]
        sort: Order,
        #[serde(default)]
        plays: std::collections::BTreeMap<String, u64>,
    },
    Queue {
        command: queue::Command,
    },
}

#[derive(Clone, Copy, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Order {
    #[default]
    Title,
    Newest,
    Oldest,
    Artist,
    Duration,
    MostPlayed,
}

impl Order {
    fn sql(self) -> &'static str {
        match self {
            Self::Title => "title_key,id",
            Self::MostPlayed => "auralis_saved_plays(id) DESC,title_key,id",
            Self::Newest => {
                "(json_extract(body,'$.date')=0),json_extract(body,'$.date') DESC,title_key,id"
            }
            Self::Oldest => {
                "(json_extract(body,'$.date')=0),json_extract(body,'$.date'),title_key,id"
            }
            Self::Artist => "music_key(coalesce(json_extract(body,'$.artist'),'')),title_key,id",
            Self::Duration => {
                "(json_extract(body,'$.duration')<=0),json_extract(body,'$.duration'),title_key,id"
            }
        }
    }

    fn register_counts(
        self,
        db: &Connection,
        counts: std::collections::BTreeMap<String, u64>,
    ) -> Result<(), SnapshotError> {
        if !matches!(self, Self::MostPlayed) {
            return Ok(());
        }
        if counts.len() > 50_000 {
            return Err(SnapshotError::Input);
        }
        db.create_scalar_function(
            "auralis_saved_plays",
            1,
            rusqlite::functions::FunctionFlags::SQLITE_UTF8
                | rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC,
            move |row| {
                let id: String = row.get(0)?;
                Ok(counts.get(&id).copied().unwrap_or(0).min(i64::MAX as u64) as i64)
            },
        )?;
        Ok(())
    }

    fn revision(self, revision: i64) -> i64 {
        match self {
            Self::Title => revision,
            order => -(revision.saturating_mul(8).saturating_add(order as i64)),
        }
    }
}

#[derive(Deserialize, Serialize)]
struct Track {
    video: bool,
    id: String,
    title: String,
    artist: String,
    source: String,
    mime: String,
    size: u64,
    duration: i64,
    date: i64,
    preview: Option<String>,
}

fn track_folder(video: bool, id: &str) -> String {
    let kind = if video { "video" } else { "music" };
    format!("{:x}", Sha256::digest(format!("{kind}:{id}").as_bytes()))
}

pub(super) fn stamp(meta: &fs::Metadata) -> Option<i64> {
    meta.modified()
        .ok()?
        .duration_since(UNIX_EPOCH)
        .ok()?
        .as_nanos()
        .try_into()
        .ok()
}

fn record(db: &Connection, root: &Path, folder: &str) -> Result<Option<bool>, SnapshotError> {
    let path = root.join(folder);
    let metadata_path = path.join("track.json");
    let media_path = path.join("media");
    let stamp_data = || {
        if !fs::symlink_metadata(&path).ok()?.is_dir() {
            return None;
        }
        let metadata = fs::symlink_metadata(&metadata_path).ok()?;
        let media = fs::symlink_metadata(media_path).ok()?;
        if !metadata.is_file()
            || !media.is_file()
            || metadata.len() > 1024 * 1024
            || media.len() == 0
        {
            return None;
        }
        Some((stamp(&metadata)?, stamp(&media)?, media.len()))
    };
    if let Some((metadata_stamp, media_stamp, size)) = stamp_data() {
        if db.query_row(
            "SELECT EXISTS(SELECT 1 FROM offline_track WHERE folder=?1 AND metadata_stamp=?2
             AND media_stamp=?3 AND size=?4)",
            params![folder, metadata_stamp, media_stamp, size],
            |row| row.get::<_, bool>(0),
        )? {
            return Ok(None);
        }
        let input = fs::File::open(metadata_path).and_then(|file| {
            let mut bytes = Vec::new();
            file.take(1024 * 1024 + 1).read_to_end(&mut bytes)?;
            Ok(bytes)
        });
        if let Ok(input) = input
            && let Ok(track) = serde_json::from_slice::<Track>(&input)
            && track.size == size
            && track_folder(track.video, &track.id) == folder
        {
            let title_key: Vec<_> = track
                .title
                .to_lowercase()
                .encode_utf16()
                .flat_map(u16::to_be_bytes)
                .collect();
            let body = json!({
                "id":&track.id,"title":track.title,"artist":track.artist,"source":track.source,
                "mime":track.mime,"size":track.size,"duration":track.duration,"date":track.date,
                "preview":track.preview
            })
            .to_string();
            db.execute(
                "INSERT INTO offline_track VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
                 ON CONFLICT(video,id) DO UPDATE SET title_key=excluded.title_key,
                 metadata_stamp=excluded.metadata_stamp, media_stamp=excluded.media_stamp,
                 size=excluded.size,body=excluded.body",
                params![
                    track.video,
                    track.id,
                    folder,
                    title_key,
                    metadata_stamp,
                    media_stamp,
                    size,
                    body
                ],
            )?;
            return Ok(Some(track.video));
        }
    }
    Ok(db
        .query_row(
            "DELETE FROM offline_track WHERE folder=?1 RETURNING video",
            [folder],
            |r| r.get(0),
        )
        .optional()?)
}

fn revision(db: &Connection, video: bool) -> rusqlite::Result<i64> {
    db.query_row(
        "SELECT revision FROM offline_revision WHERE video=?1",
        [video],
        |r| r.get(0),
    )
}

pub(super) fn advance(db: &Connection, video: bool) -> rusqlite::Result<()> {
    db.execute(
        "UPDATE offline_revision SET revision=revision+1 WHERE video=?1",
        [video],
    )?;
    Ok(())
}

fn locate(root: &Path, video: bool, id: &str) -> Option<PathBuf> {
    let folder = root.join(track_folder(video, id));
    if !fs::symlink_metadata(&folder).ok()?.is_dir() {
        return None;
    }
    let path = folder.join("media");
    let metadata = fs::symlink_metadata(&path).ok()?;
    let record_path = folder.join("track.json");
    if !fs::symlink_metadata(&record_path).ok()?.is_file() {
        return None;
    }
    let record = crate::cache::read(&record_path, 1024 * 1024).ok()??;
    let record: Track = serde_json::from_slice(&record).ok()?;
    (metadata.is_file()
        && metadata.len() > 0
        && metadata.len() == record.size
        && record.video == video
        && record.id == id)
        .then_some(path)
}

/// Recover only records corroborated by the selected account's published index.
pub(crate) fn recover_legacy(
    source: &Path,
    target: &Path,
    index: &Path,
) -> Result<usize, SnapshotError> {
    let bad = |_| SnapshotError::Input;
    if !fs::symlink_metadata(source).map_err(bad)?.is_dir() {
        return Err(SnapshotError::Input);
    }
    let open_index = |name: &str| -> Result<Option<Connection>, SnapshotError> {
        let path = index.join(name);
        if !path.is_file() {
            return Ok(None);
        }
        Ok(Some(crate::music_repository::open(&path, false)?))
    };
    let music = open_index("music-history.sqlite3")?;
    let video = open_index("video-history.sqlite3")?;
    if music.is_none() && video.is_none() {
        return Ok(0);
    }

    let mut copied = 0;
    for entry in fs::read_dir(source).map_err(bad)? {
        let entry = entry.map_err(bad)?;
        let name = entry.file_name();
        let Some(folder) = name
            .to_str()
            .filter(|name| name.len() == 64 && name.bytes().all(|byte| byte.is_ascii_hexdigit()))
        else {
            continue;
        };
        if !entry.file_type().map_err(bad)?.is_dir() {
            continue;
        }
        let metadata = entry.path().join("track.json");
        if !fs::symlink_metadata(&metadata).is_ok_and(|info| info.is_file()) {
            continue;
        }
        let Some(bytes) = crate::cache::read(&metadata, 1024 * 1024).ok().flatten() else {
            continue;
        };
        let Ok(track) = serde_json::from_slice::<Track>(&bytes) else {
            continue;
        };
        if track_folder(track.video, &track.id) != folder {
            continue;
        }
        let Some(path) = locate(source, track.video, &track.id) else {
            continue;
        };
        let db = if track.video { &video } else { &music };
        let Some(db) = db else {
            continue;
        };
        let Some((chat, message)) = track.id.split_once(':') else {
            continue;
        };
        let (Ok(chat), Ok(message)) = (chat.parse::<i64>(), message.parse::<i64>()) else {
            continue;
        };
        if message <= 0 {
            continue;
        }
        let matched =
            crate::music_repository::published_track(db, chat, &track.id)?.is_some_and(|row| {
                row["size"].as_u64() == Some(track.size) && row["date"].as_i64() == Some(track.date)
            });
        if !matched || locate(target, track.video, &track.id).is_some() {
            continue;
        }
        publish_saved(target, &path, &track, false)?;
        copied += 2;
    }
    Ok(copied)
}

// Copy from TDLib's app-private cache into the existing downgrade-compatible
// directory layout. Readers only see the completed directory after rename.
fn installed_scope(root: &Path) -> Option<(&Path, &str)> {
    let account = root.parent()?;
    let name = account.file_name()?.to_str()?;
    let accounts = account.parent()?;
    (root.file_name()? == "offline"
        && accounts.file_name()? == "accounts"
        && name.len() == 64
        && name
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)))
    .then_some((accounts.parent()?, name))
}

fn store_telegram(
    root: &Path,
    source: &Path,
    track: &Track,
    installed_cache: bool,
) -> Result<PathBuf, SnapshotError> {
    let bad = |_| SnapshotError::Input;
    if track.id.is_empty() || track.id.len() > 512 || track.size == 0 || !source.is_absolute() {
        return Err(SnapshotError::Input);
    }
    if let Some(path) = locate(root, track.video, &track.id) {
        return Ok(path);
    }
    let cache_root = if installed_cache {
        installed_scope(root).ok_or(SnapshotError::Input)?.0
    } else {
        root.parent().ok_or(SnapshotError::Input)?
    };
    let cache = fs::canonicalize(cache_root.join("cache")).map_err(bad)?;
    let source = fs::canonicalize(source).map_err(bad)?;
    if !source.starts_with(cache) || !fs::symlink_metadata(&source).map_err(bad)?.is_file() {
        return Err(SnapshotError::Input);
    }
    let saved = publish_saved(root, &source, track, false)?;
    if installed_cache {
        let legacy = cache_root.join("offline");
        if fs::create_dir_all(&legacy).is_ok() {
            let _ = publish_saved(&legacy, &saved, track, true);
        }
    }
    Ok(saved)
}

fn publish_saved(
    root: &Path,
    source: &Path,
    track: &Track,
    link: bool,
) -> Result<PathBuf, SnapshotError> {
    let bad = |_| SnapshotError::Input;
    let target = root.join(track_folder(track.video, &track.id));
    if target.try_exists().map_err(bad)? {
        return Err(SnapshotError::Input);
    }
    let body = serde_json::to_vec(track).map_err(|_| SnapshotError::Input)?;
    if body.len() > 1024 * 1024 {
        return Err(SnapshotError::Input);
    }
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let stamp = UNIX_EPOCH
        .elapsed()
        .map_err(|_| SnapshotError::Input)?
        .as_nanos();
    let stage = root.join(format!(
        ".native-save-{}-{stamp}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    fs::create_dir(&stage).map_err(bad)?;
    let result = (|| {
        let target_media = stage.join("media");
        if !fs::symlink_metadata(source)
            .is_ok_and(|info| info.is_file() && info.len() == track.size)
        {
            return Err(SnapshotError::Input);
        }
        if !link || fs::hard_link(source, &target_media).is_err() {
            let source = fs::File::open(source).map_err(bad)?;
            let mut media = fs::File::create(target_media).map_err(bad)?;
            let copied = std::io::copy(&mut source.take(track.size.saturating_add(1)), &mut media)
                .map_err(bad)?;
            if copied != track.size {
                return Err(SnapshotError::Input);
            }
            media.sync_all().map_err(bad)?;
        }
        let mut record = fs::File::create(stage.join("track.json")).map_err(bad)?;
        record
            .write_all(&body)
            .and_then(|()| record.sync_all())
            .map_err(bad)?;
        // Windows requires the staged file to be closed before moving its directory.
        drop(record);
        fs::rename(&stage, &target).map_err(bad)?;
        Ok(target.join("media"))
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(&stage);
        if let Some(path) = locate(root, track.video, &track.id) {
            return Ok(path);
        }
    }
    result
}

const LIBRARY_SEARCH: &str = "(?3='' OR instr(music_fold(
    coalesce(t.body ->> 'title','') || ' ' || coalesce(t.body ->> 'artist','')
    || ' ' || coalesce(t.body ->> 'source','') || ' ' || coalesce(t.body ->> 'album','')
    || ' ' || coalesce(t.body ->> 'name','')
),?3)>0)";

fn search_key(search: String) -> Result<String, SnapshotError> {
    if search.len() > 4096 {
        return Err(SnapshotError::Input);
    }
    Ok(search.trim().to_lowercase())
}

fn capture(
    db: &mut Connection,
    video: bool,
    id: &str,
    expected: i64,
    search: &str,
    sort: Order,
) -> Result<serde_json::Value, SnapshotError> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let order = sort.sql();
    if sort.revision(revision(&tx, video)?) != expected {
        return Ok(json!({"stale":true}));
    }
    let selected: usize = tx
        .query_row(
            &format!(
                "SELECT position FROM (
            SELECT id, row_number() OVER (ORDER BY {order})-1 AS position
            FROM offline_track t WHERE video=?1 AND {LIBRARY_SEARCH}
         ) WHERE id=?2"
            ),
            params![video, id, search],
            |r| r.get(0),
        )
        .optional()?
        .ok_or(SnapshotError::Input)?;
    tx.execute(
        "INSERT INTO music_queue(selected,count) VALUES(?1,0)",
        [selected],
    )?;
    let queue = tx.last_insert_rowid();
    let count = tx.execute(
        &format!(
            "INSERT INTO music_queue_row(queue,position,original,id,body)
         SELECT ?1,position,position,id,body FROM (
            SELECT row_number() OVER (ORDER BY {order})-1 AS position,id,body
            FROM offline_track t WHERE video=?2 AND {LIBRARY_SEARCH}
         )"
        ),
        params![queue, video, search],
    )?;
    tx.execute(
        "UPDATE music_queue SET count=?2 WHERE queue=?1",
        params![queue, count],
    )?;
    tx.execute(
        "INSERT INTO offline_queue VALUES(?1,?2)",
        params![queue, video],
    )?;
    tx.execute_batch("CREATE TEMP TABLE expired_queue (queue INTEGER PRIMARY KEY);")?;
    tx.execute(
        "INSERT INTO expired_queue
         SELECT queue FROM offline_queue WHERE video=?1
         AND queue NOT IN (SELECT queue FROM music_queue_current)
         AND queue NOT IN (SELECT queue FROM offline_queue WHERE video=?1 ORDER BY queue DESC LIMIT 2)",
        [video],
    )?;
    for table in ["music_queue_row", "music_queue", "offline_queue"] {
        tx.execute(
            &format!("DELETE FROM {table} WHERE queue IN expired_queue"),
            [],
        )?;
    }
    tx.commit()?;
    Ok(json!({"queue":queue,"selected":selected,"count":count,"shuffled":false}))
}

pub fn request(root: &Path, payload: &[u8]) -> Result<Vec<u8>, SnapshotError> {
    let request = serde_json::from_slice(payload).map_err(|_| SnapshotError::Input)?;
    run(root, request)
}

pub(super) fn desktop_saved(
    root: &Path,
    account: Option<&str>,
    pinned: bool,
    mut command: serde_json::Value,
    music_sort: serde_json::Value,
    video_sort: serde_json::Value,
    plays: serde_json::Value,
) -> Result<serde_json::Value, super::application::service::Error> {
    use super::application::service::Error;
    if matches!(command["op"].as_str(), Some("page" | "capture")) && command.get("sort").is_none() {
        command["sort"] = if command["video"] == true {
            video_sort
        } else {
            music_sort
        };
    }
    if command["op"]
        .as_str()
        .is_some_and(|op| matches!(op, "page" | "capture"))
        && command["sort"] == "mostPlayed"
    {
        command["plays"] = plays;
    }
    let request = serde_json::from_value(command).map_err(|_| Error::InvalidInput)?;
    let first_page = matches!(
        &request,
        Request::Page {
            offset: 0,
            revision: None,
            ..
        }
    );
    match &request {
        Request::Page { .. }
        | Request::Locate { .. }
        | Request::Capture { .. }
        | Request::Queue {
            command:
                queue::Command::Window { .. }
                | queue::Command::Select { .. }
                | queue::Command::Shuffle { .. },
        } if first_page || pinned => {}
        _ => return Err(Error::InvalidInput),
    }
    let root = account.map(|account| root.join("accounts").join(account).join("offline"));
    let mut result = match root {
        Some(root) if !first_page || root.join(".offline-index.sqlite3").is_file() => {
            let bytes = run(&root, request).map_err(|_| Error::Storage)?;
            serde_json::from_slice(&bytes).map_err(|_| Error::Storage)?
        }
        _ if first_page => json!({"count":0,"rows":[],"revision":0}),
        _ => return Err(Error::NotFound),
    };
    if result.get("rows").is_some() && result.get("revision").is_some() {
        result["account"] = json!(account);
    }
    Ok(result)
}

fn run(root: &Path, request: Request) -> Result<Vec<u8>, SnapshotError> {
    if !root.is_absolute() {
        return Err(SnapshotError::Input);
    }
    let (request, device) = match request {
        Request::Device { request } => (*request, true),
        other => (other, false),
    };
    if device && matches!(request, Request::Capabilities) {
        return Ok(br#"{"folders":true,"documents":true,"document_ranges":true}"#.to_vec());
    }
    if let Request::Locate { video, id } = &request
        && !device
    {
        return serde_json::to_vec(&json!({"path":locate(root, *video, id)}))
            .map_err(|_| SnapshotError::Input);
    }
    let path = root.join(if device {
        ".device-index.sqlite3"
    } else {
        ".offline-index.sqlite3"
    });
    let write = match &request {
        Request::Queue { command } => command.writes(),
        _ => matches!(
            request,
            Request::Refresh
                | Request::ReconcileFiles { .. }
                | Request::Update { .. }
                | Request::StoreTelegramFile { .. }
                | Request::RecoverInstalledDownloads
                | Request::RemoveSaved { .. }
                | Request::Capture { .. }
                | Request::SetFolder { .. }
                | Request::BeginDocuments { .. }
                | Request::AddDocuments { .. }
                | Request::AddDocumentMetadata { .. }
                | Request::FinishDocuments { .. }
        ),
    };
    if write {
        fs::create_dir_all(root).map_err(|_| SnapshotError::Input)?;
    }
    let mut db = open(&path, write)?;
    let result = match request {
        Request::SetFolder { path } if device => {
            crate::device_index::refresh(&mut db, Some(&path))?
        }
        Request::BeginDocuments { folder } if device => {
            crate::device_index::begin_documents(&mut db, &folder)?
        }
        Request::AddDocuments { generation, rows } if device => {
            crate::device_index::add_documents(&mut db, generation, rows)?
        }
        Request::AddDocumentMetadata { generation, files } if device => {
            crate::device_index::add_document_metadata(&mut db, generation, files)?
        }
        Request::FinishDocuments { generation } if device => {
            crate::device_index::finish_documents(&mut db, generation)?
        }
        Request::Folder if device => crate::device_index::folder(&db)?,
        Request::Refresh if device => crate::device_index::refresh(&mut db, None)?,
        Request::ReconcileFiles { folder, paths } if device => {
            crate::device_index::reconcile_files(&mut db, &folder, &paths)?
        }
        Request::Refresh => {
            let entries = fs::read_dir(root).map_err(|_| SnapshotError::Input)?;
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            tx.execute_batch(SCHEMA)?;
            tx.execute_batch(queue::SCHEMA)?;
            tx.execute_batch(
                "CREATE TEMP TABLE offline_seen(folder TEXT PRIMARY KEY) WITHOUT ROWID",
            )?;
            let mut changed = [false; 2];
            for entry in entries {
                let entry = entry.map_err(|_| SnapshotError::Input)?;
                let name = entry.file_name();
                let Some(name) = name.to_str() else {
                    continue;
                };
                if name.starts_with(".partial-") {
                    if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
                        let _ = fs::remove_dir_all(entry.path());
                    }
                } else if name.len() == 64 && name.bytes().all(|byte| byte.is_ascii_hexdigit()) {
                    if let Some(video) = record(&tx, root, name)? {
                        changed[usize::from(video)] = true;
                    }
                    tx.prepare_cached("INSERT INTO offline_seen VALUES(?1)")?
                        .execute([name])?;
                }
            }
            for (video, changed) in [false, true].into_iter().zip(changed) {
                let removed = tx.execute(
                    "DELETE FROM offline_track WHERE video=?1
                     AND folder NOT IN (SELECT folder FROM offline_seen)",
                    [video],
                )?;
                if changed || removed != 0 {
                    advance(&tx, video)?;
                }
            }
            tx.commit()?;
            json!({"queues":true})
        }
        Request::RemoveSaved { video, id } if !device => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            tx.execute_batch(SCHEMA)?;
            let folder = track_folder(video, &id);
            if let Some(file) = locate(root, video, &id) {
                let serial = UNIX_EPOCH
                    .elapsed()
                    .map_err(|_| SnapshotError::Input)?
                    .as_nanos();
                let removed =
                    root.join(format!(".partial-removal-{}-{serial}", std::process::id()));
                fs::rename(file.parent().ok_or(SnapshotError::Input)?, &removed)
                    .map_err(|_| SnapshotError::Input)?;
                // Older clients already clean abandoned .partial directories.
                let _ = fs::remove_dir_all(removed);
            }
            if record(&tx, root, &folder)?.is_some() {
                advance(&tx, video)?;
            }
            tx.commit()?;
            json!({})
        }
        Request::RecoverInstalledDownloads if !device => {
            let (base, account) = installed_scope(root).ok_or(SnapshotError::Input)?;
            let legacy = base.join("offline");
            let index = base.join("library-index").join(account);
            let copied = if legacy.is_dir() {
                recover_legacy(&legacy, root, &index)?
            } else {
                0
            };
            json!({"copied_files":copied})
        }
        Request::StoreTelegramFile {
            source_path,
            track,
            installed_cache,
        } if !device => {
            let path = store_telegram(root, &source_path, &track, installed_cache)?;
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            tx.execute_batch(SCHEMA)?;
            tx.execute_batch(queue::SCHEMA)?;
            if let Some(video) = record(&tx, root, &track_folder(track.video, &track.id))? {
                advance(&tx, video)?;
            }
            tx.commit()?;
            json!({"path":path})
        }
        Request::Update { video, id } if !device => {
            let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
            tx.execute_batch(SCHEMA)?;
            if let Some(video) = record(&tx, root, &track_folder(video, &id))? {
                advance(&tx, video)?;
            }
            tx.commit()?;
            json!({})
        }
        Request::Find { video, id } => {
            let path: Option<Option<String>> = db
                .query_row(
                    "SELECT json_extract(body,'$.path') FROM offline_track WHERE video=?1 AND id=?2",
                    params![video, id], |r| r.get(0),
                )
                .optional()?;
            json!({"found":path.is_some(),"path":if device { path.flatten() } else { None }})
        }
        Request::Page {
            video,
            offset,
            limit,
            revision: expected,
            search,
            sort,
            plays,
        } if limit <= 128 && offset <= 10_000_000 => {
            let search = search_key(search)?;
            register_keys(&db)?;
            sort.register_counts(&db, plays)?;
            let tx = db.transaction()?;
            let revision = sort.revision(revision(&tx, video)?);
            let order = sort.sql();
            if expected.is_some_and(|expected| expected != revision) {
                return Ok(b"{\"stale\":true}".to_vec());
            }
            let count = tx.query_row(
                &format!(
                    "SELECT count(*) FROM offline_track t WHERE video=?1 AND {LIBRARY_SEARCH}"
                ),
                params![video, rusqlite::types::Null, search],
                |r| r.get::<_, usize>(0),
            )?;
            let mut stmt = tx.prepare(&format!(
                "SELECT body FROM offline_track t WHERE video=?1 AND {LIBRARY_SEARCH}
                 ORDER BY {order} LIMIT ?2 OFFSET ?4"
            ))?;
            let rows = stmt
                .query_map(params![video, limit, search, offset], |r| {
                    r.get::<_, String>(0)
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            let rows: Vec<Box<RawValue>> = rows
                .into_iter()
                .map(RawValue::from_string)
                .collect::<Result<_, _>>()
                .map_err(|_| SnapshotError::Input)?;
            json!({"count":count,"rows":rows,"revision":revision})
        }
        Request::Capture {
            video,
            id,
            revision,
            search,
            sort,
            plays,
        } => {
            let search = search_key(search)?;
            register_keys(&db)?;
            sort.register_counts(&db, plays)?;
            capture(&mut db, video, &id, revision, &search, sort)?
        }
        Request::Queue { command } => queue::command_in(&mut db, command)?,
        _ => return Err(SnapshotError::Input),
    };
    serde_json::to_vec(&result).map_err(|_| SnapshotError::Input)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saved_pages_and_queues_share_the_selected_order() {
        let mut db = Connection::open_in_memory().unwrap();
        db.execute_batch(SCHEMA).unwrap();
        db.execute_batch(queue::SCHEMA).unwrap();
        register_keys(&db).unwrap();
        for (id, title, date) in [("-8:1", "Alpha", 1), ("-8:2", "Beta", 2)] {
            db.execute(
                "INSERT INTO offline_track VALUES(0,?1,?1,?2,0,0,3,?3)",
                params![
                    id,
                    title.as_bytes(),
                    json!({"id":id,"title":title,"date":date}).to_string()
                ],
            )
            .unwrap();
        }
        let old = revision(&db, false).unwrap();
        let order = Order::Newest;
        assert_eq!(
            capture(&mut db, false, "-8:1", old, "", order).unwrap()["stale"],
            true
        );
        let queue = capture(&mut db, false, "-8:1", order.revision(old), "", order).unwrap();
        assert_eq!(queue["selected"], 1);
        assert_eq!(queue["count"], 2);
    }

    #[test]
    fn installed_recovery_copies_only_downloads_proven_by_the_account_index() {
        let root =
            std::env::temp_dir().join(format!("auralis-installed-offline-{}", std::process::id()));
        let source = root.join("legacy");
        let target = root.join("scoped");
        let index = root.join("index");
        for path in [&source, &target, &index] {
            fs::create_dir_all(path).unwrap();
        }
        let mut stage = crate::music_repository::Stage::begin(
            &index.join("music-history.sqlite3"),
            -8,
            "Music",
            false,
        )
        .unwrap();
        stage
            .commit(
                true,
                0,
                true,
                vec![json!({"id":"-8:4","title":"Saved","size":4,"date":3})],
            )
            .unwrap();
        for id in ["-8:4", "-9:4"] {
            let folder = source.join(track_folder(false, id));
            fs::create_dir(&folder).unwrap();
            fs::write(folder.join("media"), b"song").unwrap();
            fs::write(
                folder.join("track.json"),
                json!({"id":id,"video":false,"title":"Saved",
                "artist":"","source":"Music","mime":"audio/mpeg","size":4,"duration":0,"date":3})
                .to_string(),
            )
            .unwrap();
        }
        assert_eq!(recover_legacy(&source, &target, &index).unwrap(), 2);
        assert_eq!(recover_legacy(&source, &target, &index).unwrap(), 0);
        assert!(locate(&source, false, "-9:4").is_some());
        assert!(locate(&target, false, "-8:4").is_some());
        assert!(locate(&target, false, "-9:4").is_none());
        drop(stage);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn native_telegram_download_publishes_compatible_rows_without_replacing_existing_files() {
        let root =
            std::env::temp_dir().join(format!("auralis-native-download-{}", std::process::id()));
        let cache = root.join("cache");
        let offline = root.join("offline");
        fs::create_dir_all(&cache).unwrap();
        let media = cache.join("song");
        fs::write(&media, b"music").unwrap();
        let payload = |file: &Path, size| {
            serde_json::to_vec(&json!({
                "op":"store_telegram_file", "source_path":file, "track":{
                    "video":false,"id":"-8:7","title":"Song","artist":"Artist","source":"Channel",
                    "mime":"audio/mpeg","size":size,"duration":3000,"date":1
                }
            }))
            .unwrap()
        };
        assert!(request(&offline, &payload(&media, 4)).is_err());
        assert!(locate(&offline, false, "-8:7").is_none());
        let external = root.join("outside");
        fs::write(&external, b"music").unwrap();
        assert!(request(&offline, &payload(&external, 5)).is_err());
        assert!(request(&offline, &payload(&media, 5)).is_ok());
        let path = locate(&offline, false, "-8:7").unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"music");
        fs::write(&media, b"wrong").unwrap();
        assert!(request(&offline, &payload(&media, 5)).is_ok());
        assert_eq!(fs::read(&path).unwrap(), b"music");
        assert!(request(&offline, br#"{"op":"refresh"}"#).is_ok());
        let page = request(
            &offline,
            br#"{"op":"page","video":false,"offset":0,"limit":64}"#,
        )
        .unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(&page).unwrap()["rows"][0]["id"],
            "-8:7"
        );
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn indexed_search_and_playback_capture_use_the_same_rows() {
        let root =
            std::env::temp_dir().join(format!("auralis-indexed-search-{}", std::process::id()));
        let media = root.join("media");
        let index = root.join("index");
        fs::create_dir_all(&media).unwrap();
        for name in ["Äther One.mp3", "Äther Two.mp3", "Ocean.mp3", "Äther.mp4"] {
            fs::write(media.join(name), b"media").unwrap();
        }
        let run = |query: Value| {
            request(
                &index,
                json!({"op":"device","request":query})
                    .to_string()
                    .as_bytes(),
            )
        };
        let decode = |query| -> Value { serde_json::from_slice(&run(query).unwrap()).unwrap() };
        decode(json!({"op":"set_folder","path":media}));
        let page = decode(json!({
            "op":"page","video":false,"offset":1,"limit":1,"search":" ÄTHER "
        }));
        assert_eq!(page["count"], 2);
        let id = &page["rows"][0]["id"];
        let ticket = decode(json!({
            "op":"capture","video":false,"id":id,"revision":page["revision"],"search":"äTHER"
        }));
        assert_eq!(ticket["count"], 2);
        assert_eq!(ticket["selected"], 1);
        let ordered = decode(json!({"op":"queue","command":{
            "operation":"queue_window","queue":ticket["queue"],"offset":0,"limit":64
        }}));
        assert_eq!(ordered["rows"][0]["title"], "Äther One");
        assert_eq!(ordered["rows"][1]["id"], *id);
        assert!(
            run(json!({
                "op":"capture","video":false,"id":id,"revision":page["revision"],"search":"Ocean"
            }))
            .is_err()
        );
        assert_eq!(
            decode(json!({"op":"page","video":false,"offset":0,"limit":4}))["count"],
            3
        );
        fs::remove_dir_all(root).unwrap();
    }

    use serde_json::Value;

    #[test]
    fn updates_saved_media_and_reconciles_removed_or_incomplete_files() {
        let root =
            std::env::temp_dir().join(format!("auralis-downloaded-index-{}", std::process::id()));
        let folder = root.join(track_folder(true, "-7:1"));
        fs::create_dir_all(&folder).unwrap();
        fs::write(folder.join("media"), b"video").unwrap();
        fs::write(folder.join("track.json"), br#"{"video":true,"id":"-7:1","title":"Video","artist":"","source":"Channel","mime":"video/mp4","size":5,"duration":0,"date":1}"#).unwrap();
        let run =
            |req: &[u8]| serde_json::from_slice::<Value>(&request(&root, req).unwrap()).unwrap();
        run(br#"{"op":"refresh"}"#);
        let page = run(br#"{"op":"page","video":true,"offset":0,"limit":1}"#);
        assert_eq!(page["count"], 1);
        assert_eq!(page["rows"][0]["id"], "-7:1");
        assert_eq!(
            run(br#"{"op":"page","video":false,"offset":0,"limit":1}"#)["count"],
            0
        );
        fs::write(folder.join("media"), b"partial").unwrap();
        run(br#"{"op":"update","video":true,"id":"-7:1"}"#);
        assert_eq!(
            run(br#"{"op":"find","video":true,"id":"-7:1"}"#)["found"],
            false
        );
        fs::write(folder.join("media"), b"video").unwrap();
        run(br#"{"op":"refresh"}"#);
        assert_eq!(
            run(br#"{"op":"find","video":true,"id":"-7:1"}"#)["found"],
            true
        );
        fs::remove_dir_all(folder).unwrap();
        run(br#"{"op":"refresh"}"#);
        assert_eq!(
            run(br#"{"op":"page","video":true,"offset":0,"limit":1}"#)["count"],
            0
        );
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn browse_revision_rejects_stale_selections_without_touching_the_active_queue() {
        let root =
            std::env::temp_dir().join(format!("auralis-offline-queue-{}", std::process::id()));
        let add = |video, id, title| {
            let folder = root.join(track_folder(video, id));
            fs::create_dir_all(&folder).unwrap();
            fs::write(folder.join("media"), b"abc").unwrap();
            fs::write(
                folder.join("track.json"),
                json!({
                    "video":video,"id":id,"title":title,"artist":"","source":"Channel",
                    "mime":"application/octet-stream","size":3,"duration":3210,"date":1,
                })
                .to_string(),
            )
            .unwrap();
            folder
        };
        let first = add(false, "-1:1", "A track");
        add(false, "-1:2", "B track");
        add(false, "-1:3", "C track");
        add(true, "-2:1", "Video");
        let run = |value: Value| {
            serde_json::from_slice::<Value>(&request(&root, value.to_string().as_bytes()).unwrap())
                .unwrap()
        };
        assert_eq!(run(json!({"op":"refresh"}))["queues"], true);
        let page = |video| run(json!({"op":"page","video":video,"offset":0,"limit":2}));
        let header = page(false);
        let videos = page(true);
        let revision = &header["revision"];
        assert_eq!(header["count"], 3);
        assert_eq!(header["rows"][0]["id"], "-1:1");
        let capture = || run(json!({"op":"capture","video":false,"id":"-1:2","revision":revision}));
        let queue = capture();
        let id = &queue["queue"];
        assert_eq!(queue["count"], 3);
        assert_eq!(queue["selected"], 1);
        let command = |command| run(json!({"op":"queue","command":command}));
        command(json!({"operation":"queue_activate","queue":id}));
        run(json!({"op":"refresh"}));
        assert_eq!(page(false)["revision"], *revision);

        fs::remove_dir_all(first).unwrap();
        run(json!({"op":"update","video":false,"id":"-1:1"}));
        assert_eq!(page(true)["revision"], videos["revision"]);
        assert_eq!(page(false)["count"], 2);
        assert_eq!(
            run(json!({
                "op":"page","video":false,"offset":0,"limit":2,"revision":revision
            })),
            json!({"stale":true})
        );
        assert_eq!(capture(), json!({"stale":true}));

        let get_rows =
            || command(json!({"operation":"queue_window","queue":id,"offset":0,"limit":3}));
        assert_eq!(get_rows()["rows"][0]["id"], "-1:1");
        assert_eq!(get_rows()["rows"][1]["duration"], 3210);
        let moved = command(json!({"operation":"queue_move","queue":id,"from":1,"to":2}));
        assert_eq!(moved["selected"], 2);
        let removed = command(json!({"operation":"queue_remove","queue":id,"position":0}));
        assert_eq!(removed["selected"], 1);
        assert_eq!(removed["count"], 2);
        assert_eq!(get_rows()["rows"][1]["id"], "-1:2");
        fs::remove_dir_all(root).unwrap();
    }
}
