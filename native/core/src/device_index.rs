//! Filesystem ingestion for the on-device repository. Browse and queue operations
//! share the downloaded-media schema but have a separate publication and database.
use crate::music_repository::queue;
use crate::offline_index::{SCHEMA, advance, stamp};
use crate::snapshot::SnapshotError;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::fs::{self, File, ReadDir};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Component, MAIN_SEPARATOR, Path};

const DOCUMENT_METADATA_VERSION: i64 = 9;

const ROOT_SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS device_folder(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1), path TEXT NOT NULL
);";

const DOCUMENT_SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS device_documents (
    singleton INTEGER PRIMARY KEY CHECK(singleton=1), generation INTEGER NOT NULL, folder TEXT
);
CREATE TABLE IF NOT EXISTS device_document_stage (
    video INTEGER NOT NULL, id TEXT NOT NULL, folder TEXT PRIMARY KEY,
    title_key BLOB NOT NULL, metadata_stamp INTEGER NOT NULL,
    media_stamp INTEGER NOT NULL, size INTEGER NOT NULL, body TEXT NOT NULL
) WITHOUT ROWID;";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Document {
    uri: String,
    name: String,
    modified: Option<i64>,
    size: Option<i64>,
}

fn authority(uri: &str) -> Option<&str> {
    let (host, path) = uri.strip_prefix("content://")?.split_once('/')?;
    (!host.is_empty()
        && !path.is_empty()
        && host
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
        && uri.len() <= 8192
        && !uri.chars().any(char::is_control))
    .then_some(host)
}

pub(crate) fn begin_documents(db: &mut Connection, folder: &str) -> Result<Value, SnapshotError> {
    if authority(folder).is_none()
        || folder
            .split_once("/tree/")
            .is_none_or(|(_, id)| id.is_empty())
    {
        return Err(SnapshotError::Input);
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute_batch(SCHEMA)?;
    tx.execute_batch(queue::SCHEMA)?;
    tx.execute_batch(ROOT_SCHEMA)?;
    tx.execute_batch(DOCUMENT_SCHEMA)?;
    let generation: i64 = tx.query_row(
        "INSERT INTO device_documents VALUES(1,1,?1)
         ON CONFLICT(singleton) DO UPDATE SET generation=generation+1,folder=excluded.folder
         RETURNING generation",
        [folder],
        |row| row.get(0),
    )?;
    tx.execute("DELETE FROM device_document_stage", [])?;
    tx.commit()?;
    Ok(json!({"generation":generation}))
}

fn document_folder(db: &Connection, generation: i64) -> Result<String, SnapshotError> {
    db.query_row(
        "SELECT folder FROM device_documents WHERE singleton=1 AND generation=?1 AND folder IS NOT NULL",
        [generation], |row| row.get(0),
    ).optional()?.ok_or(SnapshotError::Input)
}

pub(crate) fn add_documents(
    db: &mut Connection,
    generation: i64,
    rows: Vec<Document>,
) -> Result<Value, SnapshotError> {
    if rows.len() > 64 {
        return Err(SnapshotError::Input);
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let folder = document_folder(&tx, generation)?;
    let mut metadata = Vec::new();
    let mut stage = tx.prepare_cached(
        "INSERT OR REPLACE INTO device_document_stage VALUES(?1,?2,?3,?4,0,?5,?6,?7)",
    )?;
    let mut reuse = tx.prepare_cached(
        "INSERT OR REPLACE INTO device_document_stage
         SELECT * FROM offline_track WHERE folder=?1 AND media_stamp=?2 AND size=?3
           AND json_extract(body,'$.name')=?4 AND metadata_stamp=?5",
    )?;
    for row in rows {
        if authority(&row.uri) != authority(&folder)
            || !row
                .uri
                .strip_prefix(&folder)
                .is_some_and(|tail| tail.starts_with("/document/"))
            || row.name.len() > 2048
        {
            return Err(SnapshotError::Input);
        }
        let path = Path::new(&row.name);
        let Some((video, mime)) = media_type(path) else {
            continue;
        };
        let size = row.size.unwrap_or_default();
        if size < 0 {
            continue;
        }
        let modified = row.modified.unwrap_or_default().max(0);
        if modified > 0
            && row.size.is_some()
            && reuse.execute(params![
                row.uri,
                modified,
                size,
                row.name,
                DOCUMENT_METADATA_VERSION
            ])? != 0
        {
            continue;
        }
        let title = path
            .file_stem()
            .and_then(|stem| stem.to_str())
            .unwrap_or(&row.name);
        let id = format!("device:{:x}", Sha256::digest(row.uri.as_bytes()));
        let body = json!({
            "id":id,"title":title,"artist":"","source":"On Device","mime":mime,
            "size":size,"date":modified/1000,"duration":0,"uri":row.uri,"name":row.name,
        })
        .to_string();
        stage.execute(params![
            video,
            id,
            row.uri,
            title_key(title),
            modified,
            size,
            body
        ])?;
        if reads_tags(mime) {
            metadata.push(row.uri);
        }
    }
    drop((stage, reuse));
    tx.commit()?;
    Ok(json!({"metadata":metadata}))
}

#[derive(Deserialize)]
#[serde(untagged)]
pub(crate) enum DocumentFile {
    Descriptor(i32),
    Asset(DocumentAsset),
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct DocumentAsset {
    fd: i32,
    start: u64,
    length: Option<u64>,
}

impl DocumentFile {
    fn tags(self, mime: &str, expected: i64) -> Option<(Tags, u64)> {
        match self {
            Self::Descriptor(fd) => provider_tags(&mut document_file(fd)?, mime, expected),
            Self::Asset(asset) => {
                let mut file = document_file(asset.fd)?;
                if asset.length.is_none() && asset.start == 0 {
                    return provider_tags(&mut file, mime, expected);
                }
                let length = asset.length?;
                if length == 0 || (expected > 0 && expected as u64 != length) {
                    return None;
                }
                if asset.start == 0 && file.stream_position().is_err() {
                    return provider_tags(&mut file, mime, i64::try_from(length).ok()?);
                }
                let end = file.seek(SeekFrom::End(0)).ok()?;
                if asset.start.checked_add(length)? > end {
                    return None;
                }
                file.seek(SeekFrom::Start(asset.start)).ok()?;
                let mut slice = AssetSlice {
                    file,
                    start: asset.start,
                    length,
                    position: 0,
                };
                Some((
                    read_file_tags(&mut slice, mime, length).unwrap_or_default(),
                    length,
                ))
            }
        }
    }
}

// Some providers return a range inside a seekable file shared by several
// documents. Every read and seek is relative to the granted range.
struct AssetSlice {
    file: File,
    start: u64,
    length: u64,
    position: u64,
}

impl Read for AssetSlice {
    fn read(&mut self, output: &mut [u8]) -> std::io::Result<usize> {
        let limit = output.len().min(
            (self.length - self.position)
                .try_into()
                .unwrap_or(usize::MAX),
        );
        let count = self.file.read(&mut output[..limit])?;
        self.position += count as u64;
        Ok(count)
    }
}

impl Seek for AssetSlice {
    fn seek(&mut self, target: SeekFrom) -> std::io::Result<u64> {
        let position = match target {
            SeekFrom::Start(offset) => Some(offset),
            SeekFrom::Current(delta) => self.position.checked_add_signed(delta),
            SeekFrom::End(delta) => self.length.checked_add_signed(delta),
        }
        .filter(|offset| *offset <= self.length)
        .ok_or(std::io::ErrorKind::InvalidInput)?;
        self.file.seek(SeekFrom::Start(self.start + position))?;
        self.position = position;
        Ok(position)
    }
}

pub(crate) fn add_document_metadata(
    db: &mut Connection,
    generation: i64,
    files: std::collections::BTreeMap<String, DocumentFile>,
) -> Result<Value, SnapshotError> {
    if files.len() > 64 {
        return Err(SnapshotError::Input);
    }
    document_folder(db, generation)?;
    let mut updates = Vec::new();
    for (uri, file) in files {
        let row: Option<(String, i64)> = db
            .prepare_cached(
                "SELECT body,size FROM device_document_stage WHERE folder=?1 AND metadata_stamp=0",
            )?
            .query_row([&uri], |row| Ok((row.get(0)?, row.get(1)?)))
            .optional()?;
        let Some((body, expected_size)) = row else {
            continue;
        };
        let mut row: Value = serde_json::from_str(&body).map_err(|_| SnapshotError::Input)?;
        let mime = row["mime"].as_str().ok_or(SnapshotError::Input)?;
        if !reads_tags(mime) {
            continue;
        }
        let Some((tags, size)) = file.tags(mime, expected_size) else {
            continue;
        };
        row["size"] = json!(size);
        if let Some(title) = tags.title {
            row["title"] = json!(title);
        }
        row["artist"] = json!(tags.artist.unwrap_or_default());
        row["album"] = json!(tags.album);
        row["duration"] = json!(tags.duration_ms);
        let title = row["title"].as_str().ok_or(SnapshotError::Input)?;
        updates.push((uri, title_key(title), size, row.to_string(), body));
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    document_folder(&tx, generation)?;
    for (uri, key, size, body, previous) in updates {
        tx.prepare_cached(
            "UPDATE device_document_stage SET title_key=?2,metadata_stamp=?3,size=?4,body=?5
             WHERE folder=?1 AND metadata_stamp=0 AND body=?6",
        )?
        .execute(params![
            uri,
            key,
            DOCUMENT_METADATA_VERSION,
            size,
            body,
            previous
        ])?;
    }
    tx.commit()?;
    Ok(json!({}))
}

fn provider_tags(input: &mut File, mime: &str, expected_size: i64) -> Option<(Tags, u64)> {
    let metadata = input.metadata().ok()?;
    if let Some(size) = metadata
        .is_file()
        .then_some(metadata.len())
        .filter(|size| *size > 0)
        .or_else(|| {
            input.stream_position().ok()?;
            let size = input.seek(SeekFrom::End(0)).ok()?;
            input.rewind().ok()?;
            (size > 0).then_some(size)
        })
        && input.stream_position().is_ok()
    {
        if expected_size > 0 && expected_size as u64 != size {
            return None;
        }
        return Some((read_file_tags(input, mime, size).unwrap_or_default(), size));
    }
    let end_required = matches!(mime, "audio/aac" | "video/mpeg" | "video/mp2t");
    let expected = u64::try_from(expected_size).unwrap_or_default();
    const HEAD: usize = 256 * 1024;
    const DENSE_LIMIT: u64 = 2 * 1024 * 1024;
    const TAIL_SCAN_LIMIT: u64 = 32 * 1024 * 1024;
    let tail_useful = matches!(
        mime,
        "audio/mp4"
            | "video/mp4"
            | "video/quicktime"
            | "video/3gpp"
            | "video/ogg"
            | "audio/ogg"
            | "audio/mpeg"
            | "video/webm"
            | "video/x-matroska"
            | "video/mpeg"
            | "video/mp2t"
    );
    let (limit, head_limit) = if expected > 0 && expected <= DENSE_LIMIT {
        ((expected as usize).max(HEAD), (expected as usize).max(HEAD))
    } else if tail_useful && expected <= TAIL_SCAN_LIMIT {
        let read_limit = if expected == 0 {
            TAIL_SCAN_LIMIT
        } else {
            expected
        };
        (read_limit as usize, HEAD)
    } else {
        (HEAD, HEAD)
    };
    let (mut sample, eof) = document_sample(input, limit, head_limit)?;
    let complete = if expected == 0 {
        eof
    } else {
        expected == sample.size
    };
    let size = if complete {
        sample.size
    } else {
        sample.head.len() as u64
    };
    if !complete {
        sample.size = size;
        sample.tail.clear();
    }
    let tags = if mime == "audio/mpeg" && !complete {
        let mut tags = id3(&mut sample).unwrap_or_default();
        tags.duration_ms = mp3_duration(&mut sample, size).unwrap_or_default();
        tags
    } else if end_required && !complete {
        if mime == "audio/aac" {
            id3(&mut sample)?
        } else {
            return None;
        }
    } else {
        read_file_tags(&mut sample, mime, size)?
    };
    (tags.title.is_some() || tags.artist.is_some() || tags.album.is_some() || tags.duration_ms > 0)
        .then_some((tags, if complete { size } else { expected }))
}

/// Seekable view of the retained headers and tail of a completely read pipe.
#[derive(Default)]
struct DocumentSample {
    head: Vec<u8>,
    tail: std::collections::VecDeque<u8>,
    size: u64,
    position: u64,
}

impl Read for DocumentSample {
    fn read(&mut self, output: &mut [u8]) -> std::io::Result<usize> {
        if output.is_empty() || self.position >= self.size {
            return Ok(0);
        }
        let count = if self.position < self.head.len() as u64 {
            let available = &self.head[self.position as usize..];
            let count = output.len().min(available.len());
            output[..count].copy_from_slice(&available[..count]);
            count
        } else if let Some(offset) = self
            .position
            .checked_sub(self.size - self.tail.len() as u64)
        {
            let count = output.len().min(self.tail.len() - offset as usize);
            for (out, byte) in output[..count]
                .iter_mut()
                .zip(self.tail.iter().skip(offset as usize))
            {
                *out = *byte;
            }
            count
        } else {
            return Err(std::io::ErrorKind::UnexpectedEof.into());
        };
        self.position += count as u64;
        Ok(count)
    }
}

impl Seek for DocumentSample {
    fn seek(&mut self, from: SeekFrom) -> std::io::Result<u64> {
        let next = match from {
            SeekFrom::Start(offset) => Some(offset),
            SeekFrom::Current(offset) => self.position.checked_add_signed(offset),
            SeekFrom::End(offset) => self.size.checked_add_signed(offset),
        };
        self.position = next.ok_or(std::io::ErrorKind::InvalidInput)?;
        Ok(self.position)
    }
}

#[cfg(any(target_os = "android", target_os = "linux"))]
fn document_sample(
    input: &mut File,
    limit: usize,
    head_limit: usize,
) -> Option<(DocumentSample, bool)> {
    use std::os::fd::AsRawFd;
    use std::time::{Duration, Instant};

    #[repr(C)]
    struct PollFd {
        fd: std::ffi::c_int,
        events: std::ffi::c_short,
        revents: std::ffi::c_short,
    }

    #[cfg(target_os = "android")]
    type PollCount = std::ffi::c_uint;
    #[cfg(target_os = "linux")]
    type PollCount = std::ffi::c_ulong;

    unsafe extern "C" {
        fn poll(fds: *mut PollFd, count: PollCount, timeout: std::ffi::c_int) -> std::ffi::c_int;
    }

    const READABLE: i16 = 0x001;
    const HANGUP: i16 = 0x010;
    let deadline =
        Instant::now() + Duration::from_millis(if limit > head_limit { 175 } else { 100 });
    let mut sample = DocumentSample::default();
    let mut buffer = [0; 8192];
    let mut eof = false;
    while sample.size < limit as u64 {
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .unwrap_or_default();
        if remaining.is_zero() {
            break;
        }
        let mut fd = PollFd {
            fd: input.as_raw_fd(),
            events: READABLE,
            revents: 0,
        };
        // There are no other readers of this descriptor. Read only after poll
        // signals available data or EOF, without changing the provider's flags.
        let ready = unsafe { poll(&mut fd, 1, remaining.as_millis().max(1) as i32) };
        if ready <= 0 || fd.revents & (READABLE | HANGUP) == 0 {
            break;
        }
        let capacity = buffer.len().min(limit - sample.size as usize);
        let count = input.read(&mut buffer[..capacity]).ok()?;
        if count == 0 {
            eof = true;
            break;
        }
        let head_count = (head_limit - sample.head.len()).min(count);
        sample.head.extend_from_slice(&buffer[..head_count]);
        if head_count != count {
            const TAIL: usize = 1024 * 1024;
            let tail = &buffer[head_count..count];
            let discard = (sample.tail.len() + tail.len()).saturating_sub(TAIL);
            sample.tail.drain(..discard);
            sample.tail.extend(tail.iter().copied());
        }
        sample.size += count as u64;
    }
    (sample.size > 0).then_some((sample, eof))
}

#[cfg(not(any(target_os = "android", target_os = "linux")))]
fn document_sample(
    _input: &mut File,
    _limit: usize,
    _head: usize,
) -> Option<(DocumentSample, bool)> {
    None
}

#[cfg(any(target_os = "android", all(test, unix)))]
pub(crate) fn document_file(fd: i32) -> Option<File> {
    use std::os::fd::FromRawFd;

    unsafe extern "C" {
        fn dup(fd: std::ffi::c_int) -> std::ffi::c_int;
    }
    // The platform keeps its descriptor open while Rust uses the duplicate.
    // A provider can grant access to the descriptor without granting path access.
    let copy = unsafe { dup(fd) };
    (copy >= 0).then(|| unsafe { File::from_raw_fd(copy) })
}

#[cfg(not(any(target_os = "android", all(test, unix))))]
pub(crate) fn document_file(_fd: i32) -> Option<File> {
    None
}

pub(crate) fn finish_documents(
    db: &mut Connection,
    generation: i64,
) -> Result<Value, SnapshotError> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let folder = document_folder(&tx, generation)?;
    let mut removed = [0; 2];
    for video in [false, true] {
        removed[usize::from(video)] = tx.execute(
            "DELETE FROM offline_track AS t WHERE video=?1 AND NOT EXISTS(
                 SELECT 1 FROM device_document_stage d WHERE d.folder=t.folder AND d.video=t.video
             )",
            [video],
        )?;
    }
    for video in [false, true] {
        let changed = tx.execute(
            "INSERT INTO offline_track SELECT * FROM device_document_stage WHERE video=?1
             ON CONFLICT(folder) DO UPDATE SET title_key=excluded.title_key,
             metadata_stamp=excluded.metadata_stamp,
             media_stamp=excluded.media_stamp,size=excluded.size,body=excluded.body
             WHERE offline_track.media_stamp<>excluded.media_stamp
                OR offline_track.metadata_stamp<>excluded.metadata_stamp
                OR offline_track.body<>excluded.body",
            [video],
        )?;
        if removed[usize::from(video)] != 0 || changed != 0 {
            advance(&tx, video)?;
        }
    }
    set_folder(&tx, &folder)?;
    tx.execute("DELETE FROM device_document_stage", [])?;
    tx.execute("UPDATE device_documents SET folder=NULL", [])?;
    tx.commit()?;
    Ok(json!({"folder":folder}))
}

fn set_folder(db: &Connection, folder: &str) -> rusqlite::Result<()> {
    db.execute(
        "INSERT INTO device_folder VALUES(1,?1)
         ON CONFLICT(singleton) DO UPDATE SET path=excluded.path",
        [folder],
    )?;
    Ok(())
}

fn read_folder(db: &Connection) -> rusqlite::Result<Option<String>> {
    db.query_row(
        "SELECT path FROM device_folder WHERE singleton=1",
        [],
        |row| row.get(0),
    )
    .optional()
}

pub(crate) fn folder(db: &Connection) -> Result<Value, SnapshotError> {
    Ok(json!({"folder":read_folder(db)?}))
}

pub(crate) fn refresh(db: &mut Connection, selected: Option<&str>) -> Result<Value, SnapshotError> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute_batch(SCHEMA)?;
    tx.execute_batch(queue::SCHEMA)?;
    tx.execute_batch(ROOT_SCHEMA)?;
    tx.execute_batch(DOCUMENT_SCHEMA)?;
    tx.execute("UPDATE device_documents SET folder=NULL", [])?;
    tx.execute("DELETE FROM device_document_stage", [])?;
    let previous = read_folder(&tx)?;
    let folder = match selected {
        Some(path) => {
            let path = Path::new(path);
            if !path.is_absolute() {
                return Err(SnapshotError::Input);
            }
            let full = path.canonicalize().map_err(|_| SnapshotError::Input)?;
            Some(full.to_str().ok_or(SnapshotError::Input)?.to_owned())
        }
        None => previous.clone(),
    };
    let Some(folder) = folder else {
        tx.commit()?;
        return Ok(json!({"folder":null}));
    };
    let entries = fs::read_dir(&folder).map_err(|_| SnapshotError::Input)?;
    let mut stack: Vec<ReadDir> = vec![entries];
    let mut changed = [false; 2];
    tx.execute_batch("CREATE TEMP TABLE device_seen(path TEXT PRIMARY KEY) WITHOUT ROWID")?;
    while let Some(directory) = stack.last_mut() {
        let Some(entry) = directory.next() else {
            stack.pop();
            continue;
        };
        let entry = entry.map_err(|_| SnapshotError::Input)?;
        let kind = entry.file_type().map_err(|_| SnapshotError::Input)?;
        if kind.is_dir() {
            stack.push(fs::read_dir(entry.path()).map_err(|_| SnapshotError::Input)?);
        } else if kind.is_file() {
            let path = entry.path();
            if let Some(video) = record(&tx, &path, true)? {
                changed[usize::from(video)] = true;
            }
        }
    }
    for (video, changed) in [false, true].into_iter().zip(changed) {
        let removed = tx.execute(
            "DELETE FROM offline_track WHERE video=?1
             AND folder NOT IN (SELECT path FROM device_seen)",
            [video],
        )?;
        if changed || removed != 0 {
            advance(&tx, video)?;
        }
    }
    if previous.as_deref() != Some(folder.as_str()) {
        set_folder(&tx, &folder)?;
    }
    tx.execute_batch("DROP TABLE device_seen")?;
    tx.commit()?;
    Ok(json!({"folder":folder}))
}

/// Apply a bounded set of exact filesystem events under the currently selected
/// folder. An ambiguous or stale event rolls back so the caller can rescan.
pub(crate) fn reconcile_files(
    db: &mut Connection,
    folder: &str,
    paths: &[String],
) -> Result<Value, SnapshotError> {
    let root = Path::new(folder);
    if !root.is_absolute() || paths.is_empty() || paths.len() > 128 {
        return Err(SnapshotError::Input);
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if read_folder(&tx)?.as_deref() != Some(folder) {
        return Err(SnapshotError::Input);
    }
    let mut changed = [false; 2];
    for path in paths {
        let relative = Path::new(path)
            .strip_prefix(root)
            .map_err(|_| SnapshotError::Input)?;
        if relative.as_os_str().is_empty()
            || !relative
                .components()
                .all(|part| matches!(part, Component::Normal(_)))
        {
            return Err(SnapshotError::Input);
        }

        let mut path = root.to_owned();
        path.extend(relative.components());
        let name = path.to_str().ok_or(SnapshotError::Input)?;
        let parent = path.parent().ok_or(SnapshotError::Input)?;
        if parent.canonicalize().map_err(|_| SnapshotError::Input)? != parent {
            return Err(SnapshotError::Input);
        }
        match fs::symlink_metadata(&path) {
            Ok(metadata) if metadata.is_file() && metadata.len() > 0 => {
                if let Some(video) = record(&tx, &path, false)? {
                    changed[usize::from(video)] = true;
                }
                continue;
            }
            Ok(metadata) if metadata.is_dir() => return Err(SnapshotError::Input),
            Ok(_) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                // A removed directory may have indexed children. The unique
                // path index supports a bounded check for that prefix.
                let start = format!("{name}{MAIN_SEPARATOR}");
                let next = char::from_u32(MAIN_SEPARATOR as u32 + 1).ok_or(SnapshotError::Input)?;
                let end = format!("{name}{next}");
                let children: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM offline_track WHERE folder>=?1 AND folder<?2)",
                    params![start, end],
                    |row| row.get(0),
                )?;
                if children {
                    return Err(SnapshotError::Input);
                }
            }
            Err(_) => return Err(SnapshotError::Input),
        }
        if let Some(video) = tx
            .query_row(
                "DELETE FROM offline_track WHERE folder=?1 RETURNING video",
                [name],
                |row| row.get::<_, bool>(0),
            )
            .optional()?
        {
            changed[usize::from(video)] = true;
        }
    }
    for (video, changed) in [false, true].into_iter().zip(changed) {
        if changed {
            advance(&tx, video)?;
        }
    }
    tx.commit()?;
    Ok(json!({"folder":folder}))
}

fn record(db: &Connection, path: &Path, mark_seen: bool) -> Result<Option<bool>, SnapshotError> {
    let Some(name) = path.to_str() else {
        return Ok(None);
    };
    let Some((video, mime)) = media_type(path) else {
        return Ok(None);
    };
    let metadata = match fs::symlink_metadata(path) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(SnapshotError::Input),
    };
    if !metadata.is_file() || metadata.len() == 0 {
        return Ok(None);
    }
    if mark_seen {
        db.prepare_cached("INSERT INTO device_seen VALUES(?1)")?
            .execute([name])?;
    }
    let modified = stamp(&metadata).unwrap_or_default();
    // Re-read entries indexed before their container metadata was available.
    let metadata_version = if matches!(
        mime,
        "audio/mp4" | "video/mp4" | "video/quicktime" | "video/3gpp"
    ) {
        8
    } else if matches!(
        mime,
        "video/x-msvideo" | "audio/x-ms-wma" | "video/x-ms-wmv"
    ) {
        2
    } else if mime == "audio/mpeg" {
        6
    } else if matches!(
        mime,
        "audio/aac" | "video/ogg" | "video/mpeg" | "video/mp2t"
    ) {
        5
    } else if matches!(mime, "video/x-flv" | "audio/ogg") {
        3
    } else if matches!(mime, "video/x-matroska" | "video/webm") {
        4
    } else if matches!(mime, "audio/flac" | "audio/wav") {
        2
    } else {
        0
    };
    if modified != 0
        && db.query_row(
            "SELECT EXISTS(SELECT 1 FROM offline_track
         WHERE folder=?1 AND media_stamp=?2 AND size=?3 AND metadata_stamp=?4)",
            params![name, modified, metadata.len(), metadata_version],
            |row| row.get::<_, bool>(0),
        )?
    {
        return Ok(None);
    }
    let fallback = path
        .file_stem()
        .and_then(|stem| stem.to_str())
        .unwrap_or(name);
    let tags = read_tags(path, mime, metadata.len()).unwrap_or_default();
    let title = tags.title.as_deref().unwrap_or(fallback);
    let id = format!("device:{:x}", Sha256::digest(name.as_bytes()));
    let body = json!({
        "id":id,"title":title,"artist":tags.artist.unwrap_or_default(),"album":tags.album,"source":"On Device","mime":mime,
        "size":metadata.len(),"date":modified / 1_000_000_000,"duration":tags.duration_ms,"path":name,
    })
    .to_string();
    db.prepare_cached(
        "INSERT INTO offline_track VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
         ON CONFLICT(folder) DO UPDATE SET title_key=excluded.title_key,
         metadata_stamp=excluded.metadata_stamp,
         media_stamp=excluded.media_stamp,size=excluded.size,body=excluded.body",
    )?
    .execute(params![
        video,
        id,
        name,
        title_key(title),
        metadata_version,
        modified,
        metadata.len(),
        body
    ])?;
    Ok(Some(video))
}

#[derive(Default)]
struct Tags {
    title: Option<String>,
    artist: Option<String>,
    album: Option<String>,
    duration_ms: i64,
}

fn read_tags(path: &Path, mime: &str, size: u64) -> Option<Tags> {
    read_file_tags(&mut File::open(path).ok()?, mime, size)
}

fn reads_tags(mime: &str) -> bool {
    matches!(
        mime,
        "audio/mpeg"
            | "audio/flac"
            | "audio/wav"
            | "audio/aiff"
            | "audio/ogg"
            | "video/ogg"
            | "video/mpeg"
            | "video/mp2t"
            | "audio/mp4"
            | "video/mp4"
            | "video/quicktime"
            | "video/3gpp"
            | "video/x-matroska"
            | "video/webm"
            | "video/x-msvideo"
            | "audio/aac"
            | "audio/x-ms-wma"
            | "video/x-ms-wmv"
            | "video/x-flv"
    )
}

fn title_key(title: &str) -> Vec<u8> {
    title
        .to_lowercase()
        .encode_utf16()
        .flat_map(u16::to_be_bytes)
        .collect()
}

fn read_file_tags(input: &mut (impl Read + Seek), mime: &str, size: u64) -> Option<Tags> {
    input.rewind().ok()?;
    match mime {
        "audio/mpeg" => mp3(input, size),
        "audio/aac" => {
            let mut tags = id3(input).unwrap_or_default();
            tags.duration_ms = adts_duration(input, size).unwrap_or_default();
            Some(tags)
        }
        "audio/x-ms-wma" | "video/x-ms-wmv" => asf(input, size),
        "audio/flac" => flac(input, size),
        "audio/wav" => wav(input, size),
        "audio/aiff" => aiff(input, size),
        "audio/ogg" | "video/ogg" => ogg(input, size),
        "video/mpeg" | "video/mp2t" => {
            let duration_ms = mpeg_duration(input, size, mime == "video/mp2t")?;
            Some(Tags {
                duration_ms,
                ..Tags::default()
            })
        }
        "video/x-flv" => flv(input, size),
        "video/webm" | "video/x-matroska" => matroska(input, size),
        "video/x-msvideo" => avi(input, size),
        "audio/mp4" | "video/mp4" | "video/quicktime" | "video/3gpp" => {
            let mut mp4 = Mp4Metadata::default();
            read_mp4_boxes(input, 0, size, 0, &mut mp4);
            mp4.tags.duration_ms = mp4
                .clock
                .and_then(|(scale, duration)| {
                    let ticks = duration
                        .filter(|ticks| *ticks > 0)
                        .or(mp4.fragment_duration)?;
                    i64::try_from(ticks.checked_mul(1000)?.checked_div(u64::from(scale))?).ok()
                })
                .unwrap_or_default();
            Some(mp4.tags)
        }
        _ => None,
    }
}

fn aiff(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let header = read_bytes(input, 12)?;
    if &header[..4] != b"FORM" || !matches!(&header[8..12], b"AIFF" | b"AIFC") {
        return None;
    }
    let end = 8 + u64::from(u32::from_be_bytes(header[4..8].try_into().ok()?));
    let end = end.min(size);
    let mut offset = 12;
    let mut tags = Tags::default();
    let mut id3_tags = None;
    for _ in 0..512 {
        if offset + 8 > end || input.seek(SeekFrom::Start(offset)).is_err() {
            break;
        }
        let Some(chunk) = read_bytes(input, 8) else {
            break;
        };
        let length = u64::from(u32::from_be_bytes(chunk[4..8].try_into().ok()?));
        let next = offset + 8 + length;
        if next > end {
            break;
        }
        match &chunk[..4] {
            b"COMM" if length >= 18 => {
                let body = read_bytes(input, 18)?;
                let frames = f64::from(u32::from_be_bytes(body[2..6].try_into().ok()?));
                let exponent = i32::from(u16::from_be_bytes(body[8..10].try_into().ok()?));
                let significand = u64::from_be_bytes(body[10..18].try_into().ok()?);
                if (1..0x7fff).contains(&exponent) && significand >> 63 == 1 {
                    let rate = (significand as f64) * 2.0_f64.powi(exponent - 16383 - 63);
                    if (1.0..=768_000.0).contains(&rate) {
                        tags.duration_ms = (frames * 1_000.0 / rate).round() as i64;
                    }
                }
            }
            b"NAME" | b"AUTH" if length <= 4096 => {
                if let Some(bytes) = read_bytes(input, length as usize) {
                    let value = String::from_utf8(bytes).ok();
                    let value = value.as_deref().and_then(clean);
                    if &chunk[..4] == b"NAME" {
                        tags.title = value;
                    } else {
                        tags.artist = value;
                    }
                }
            }
            b"ID3 " if length <= 1024 * 1024 && id3_tags.is_none() => {
                id3_tags = read_bytes(input, length as usize)
                    .and_then(|bytes| id3(&mut std::io::Cursor::new(bytes)));
            }
            _ => {}
        }
        offset = next + (length % 2);
    }
    if let Some(id3) = id3_tags {
        tags.title = id3.title.or(tags.title);
        tags.artist = id3.artist.or(tags.artist);
        tags.album = id3.album;
    }
    Some(tags)
}

fn read_bytes(input: &mut (impl Read + Seek), length: usize) -> Option<Vec<u8>> {
    if length > 1024 * 1024 {
        return None;
    }
    let mut bytes = vec![0; length];
    input.read_exact(&mut bytes).ok()?;
    Some(bytes)
}

fn synchsafe(bytes: &[u8]) -> Option<usize> {
    bytes.iter().try_fold(0usize, |value, byte| {
        (*byte < 128).then_some((value << 7) | usize::from(*byte))
    })
}

fn text(bytes: &[u8]) -> Option<String> {
    let (&kind, bytes) = bytes.split_first()?;
    let decoded = match kind {
        0 => bytes.iter().copied().map(char::from).collect(),
        1 | 2 => {
            let (little, bytes) = match bytes {
                [0xff, 0xfe, rest @ ..] if kind == 1 => (true, rest),
                [0xfe, 0xff, rest @ ..] if kind == 1 => (false, rest),
                _ if kind == 2 => (false, bytes),
                _ => return None,
            };
            let words: Vec<_> = bytes
                .chunks_exact(2)
                .map(|pair| {
                    let word = [pair[0], pair[1]];
                    if little {
                        u16::from_le_bytes(word)
                    } else {
                        u16::from_be_bytes(word)
                    }
                })
                .take_while(|word| *word != 0)
                .collect();
            String::from_utf16(&words).ok()?
        }
        3 => std::str::from_utf8(bytes).ok()?.to_owned(),
        _ => return None,
    };
    clean(&decoded)
}

fn clean(value: &str) -> Option<String> {
    let value = value.split('\0').next()?.trim();
    (!value.is_empty()).then(|| value.chars().take(1024).collect())
}

fn id3(input: &mut (impl Read + Seek)) -> Option<Tags> {
    let header = read_bytes(input, 10)?;
    let version = header[3];
    if &header[..3] != b"ID3" || !matches!(version, 2..=4) || header[5] & 0xc0 != 0 {
        return None;
    }
    let data = read_bytes(input, synchsafe(&header[6..10])?)?;
    let mut data = data.as_slice();
    let mut result = Tags::default();
    let header_len = if version == 2 { 6 } else { 10 };
    while data.len() >= header_len && data[0] != 0 {
        let (header, body) = data.split_at(header_len);
        let (id, length, flags) = match version {
            2 => (
                &header[..3],
                u32::from_be_bytes([0, header[3], header[4], header[5]]) as usize,
                0,
            ),
            4 => (&header[..4], synchsafe(&header[4..8])?, header[9]),
            _ => (
                &header[..4],
                u32::from_be_bytes(header[4..8].try_into().ok()?) as usize,
                header[9],
            ),
        };
        let (frame, rest) = body.split_at_checked(length)?;
        data = rest;
        if flags != 0 {
            continue;
        }
        match id {
            b"TIT2" | b"TT2" => result.title = text(frame),
            b"TPE1" | b"TP1" => result.artist = text(frame),
            b"TALB" | b"TAL" => result.album = text(frame),
            _ => {}
        }
    }
    Some(result)
}

fn mp3(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let mut tags = id3(input).unwrap_or_default();
    if let Some(tail) = size.checked_sub(128)
        && (tags.title.is_none() || tags.artist.is_none() || tags.album.is_none())
        && input.seek(SeekFrom::Start(tail)).is_ok()
        && let Some(footer) = read_bytes(input, 128).filter(|footer| footer.starts_with(b"TAG"))
    {
        let field = |start| {
            clean(
                &footer[start..start + 30]
                    .iter()
                    .copied()
                    .map(char::from)
                    .collect::<String>(),
            )
        };
        tags.title = tags.title.or_else(|| field(3));
        tags.artist = tags.artist.or_else(|| field(33));
        tags.album = tags.album.or_else(|| field(63));
    }
    tags.duration_ms = mp3_duration(input, size)
        .or_else(|| mp3_frame_duration(input, size))
        .unwrap_or_default();
    Some(tags)
}

fn audio_start(input: &mut (impl Read + Seek)) -> Option<u64> {
    input.rewind().ok()?;
    let mut header = [0; 10];
    if input.read_exact(&mut header[..3]).is_err() || !header.starts_with(b"ID3") {
        return Some(0);
    }
    input.read_exact(&mut header[3..]).ok()?;
    let footer = u64::from(header[3] == 4 && header[5] & 0x10 != 0) * 10;
    Some(10 + synchsafe(&header[6..])? as u64 + footer)
}

fn adts_duration(input: &mut (impl Read + Seek), size: u64) -> Option<i64> {
    let start = audio_start(input)?;
    input.seek(SeekFrom::Start(start)).ok()?;
    let mut input = std::io::BufReader::new(input);
    let mut offset = start;
    let mut ticks = 0u64;
    let mut header = [0; 7];
    while offset < size {
        input.read_exact(&mut header).ok()?;
        if header[0] != 0xff || header[1] & 0xf6 != 0xf0 {
            return None;
        }
        let frequency = usize::from((header[2] >> 2) & 15);
        let rate = *[
            96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025,
            8_000, 7_350,
        ]
        .get(frequency)?;
        let length = (u64::from(header[3] & 3) << 11)
            | (u64::from(header[4]) << 3)
            | u64::from(header[5] >> 5);
        let minimum = if header[1] & 1 == 0 { 9 } else { 7 };
        if length < minimum || length > size - offset {
            return None;
        }
        // 28.224 MHz is divisible by each ADTS sample rate.
        ticks = ticks.checked_add(1024 * (1 + u64::from(header[6] & 3)) * (28_224_000 / rate))?;
        offset += length;
        input.seek_relative(length as i64 - 7).ok()?;
    }
    i64::try_from(ticks / 28_224).ok()
}

fn mp3_frame_duration(input: &mut (impl Read + Seek), size: u64) -> Option<i64> {
    // ponytail: walk small unindexed streams exactly. Larger files without a
    // frame count retain playback duration probing.
    if size > 16 * 1024 * 1024 {
        return None;
    }
    let mut end = size;
    if let Some(tail) = size.checked_sub(128) {
        input.seek(SeekFrom::Start(tail)).ok()?;
        let mut tag = [0; 3];
        input.read_exact(&mut tag).ok()?;
        if tag == *b"TAG" {
            end = tail;
        }
    }
    let mut offset = audio_start(input)?;
    input.seek(SeekFrom::Start(offset)).ok()?;
    let mut input = std::io::BufReader::new(input);
    let mut ticks = 0u64;
    let mut frames = 0u64;
    while offset < end {
        let mut header = [0; 4];
        input.read_exact(&mut header).ok()?;
        let (version, rate) = mp3_sample_rate(&header)?;
        let rate_index = (header[2] >> 4) as usize;
        let mpeg1 = [
            0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320,
        ];
        let mpeg2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
        let (samples, kbps) = if version == 3 {
            (1152, mpeg1[rate_index])
        } else {
            (576, mpeg2[rate_index])
        };
        let length = (samples / 8) * kbps * 1000 / rate + u64::from(header[2] & 2 != 0);
        if length < 4 || length > end - offset {
            return None;
        }
        ticks = ticks.checked_add(samples * (28_224_000 / rate))?;
        offset += length;
        frames += 1;
        input.seek_relative(length as i64 - 4).ok()?;
    }
    (frames >= 2).then_some((ticks / 28_224) as i64)
}

fn mp3_sample_rate(header: &[u8]) -> Option<(u8, u64)> {
    let version = (header[1] >> 3) & 3;
    let frequency = ((header[2] >> 2) & 3) as usize;
    if header[0] != 0xff
        || header[1] & 0xe6 != 0xe2
        || version == 1
        || frequency == 3
        || matches!(header[2] >> 4, 0 | 15)
    {
        return None;
    }
    let rate = [44_100, 48_000, 32_000][frequency]
        >> match version {
            3 => 0,
            2 => 1,
            _ => 2,
        };
    Some((version, rate))
}

fn mp3_duration(input: &mut (impl Read + Seek), size: u64) -> Option<i64> {
    let start = audio_start(input)?;
    input.seek(SeekFrom::Start(start)).ok()?;
    let data = read_bytes(input, size.checked_sub(start)?.min(16 * 1024) as usize)?;
    for offset in memchr::memchr_iter(0xff, &data) {
        let Some(header) = data.get(offset..offset + 4) else {
            break;
        };
        let Some((version, rate)) = mp3_sample_rate(header) else {
            continue;
        };
        let side = match (version == 3, header[3] & 0xc0 == 0xc0) {
            (true, true) | (false, false) => 17,
            (true, false) => 32,
            (false, true) => 9,
        };
        let xing_at = offset + 4 + 2 * usize::from(header[1] & 1 == 0) + side;
        let xing = data.get(xing_at..xing_at + 12).and_then(|xing| {
            if matches!(&xing[..4], b"Xing" | b"Info") && xing[7] & 1 != 0 {
                Some(u32::from_be_bytes(xing[8..12].try_into().ok()?))
            } else {
                None
            }
        });
        let vbri = data.get(offset + 36..offset + 54).and_then(|vbri| {
            if vbri.starts_with(b"VBRI") {
                Some(u32::from_be_bytes(vbri[14..18].try_into().ok()?))
            } else {
                None
            }
        });
        if let Some(frames) = xing.or(vbri).filter(|&frames| frames != 0) {
            let samples = u64::from(frames) * if version == 3 { 1152 } else { 576 };
            return i64::try_from(samples * 1000 / rate).ok();
        }
    }
    None
}

fn le_length(data: &mut &[u8]) -> Option<usize> {
    let (header, rest) = data.split_at_checked(4)?;
    *data = rest;
    Some(u32::from_le_bytes(header.try_into().ok()?) as usize)
}

fn vorbis_comments(mut data: &[u8], tags: &mut Tags) -> Option<()> {
    let vendor_length = le_length(&mut data)?;
    data = data.get(vendor_length..)?;
    let count = le_length(&mut data)?;
    for _ in 0..count.min(65_536) {
        let length = le_length(&mut data)?;
        let (item, rest) = data.split_at_checked(length)?;
        data = rest;
        if let Ok(value) = std::str::from_utf8(item)
            && let Some((name, value)) = value.split_once('=')
        {
            let slot = if name.eq_ignore_ascii_case("TITLE") {
                &mut tags.title
            } else if name.eq_ignore_ascii_case("ARTIST") {
                &mut tags.artist
            } else if name.eq_ignore_ascii_case("ALBUM") {
                &mut tags.album
            } else {
                continue;
            };
            if slot.is_none() {
                *slot = clean(value);
            }
        }
    }
    Some(())
}

fn flac(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let start = audio_start(input)?;
    input.seek(SeekFrom::Start(start)).ok()?;
    if read_bytes(input, 4)? != b"fLaC" {
        return None;
    }
    let mut tags = Tags::default();
    let mut offset = start + 4;
    for _ in 0..128 {
        if offset.checked_add(4)? > size {
            break;
        }
        let header = read_bytes(input, 4)?;
        let length = u32::from_be_bytes([0, header[1], header[2], header[3]]) as usize;
        offset = offset.checked_add(4 + length as u64)?;
        if offset > size {
            break;
        }
        match header[0] & 0x7f {
            0 if length == 34 => {
                let body = read_bytes(input, length)?;
                let stream = u64::from_be_bytes(body[10..18].try_into().ok()?);
                let rate = stream >> 44;
                let samples = stream & ((1 << 36) - 1);
                tags.duration_ms = samples
                    .saturating_mul(1000)
                    .checked_div(rate)
                    .and_then(|ms| i64::try_from(ms).ok())
                    .unwrap_or_default();
            }
            4 => {
                if let Some(body) = read_bytes(input, length) {
                    vorbis_comments(&body, &mut tags);
                }
                break;
            }
            _ if header[0] & 0x80 == 0 => {
                input.seek(SeekFrom::Start(offset)).ok()?;
            }
            _ => {}
        }
        if header[0] & 0x80 != 0 {
            break;
        }
    }
    if start > 0 {
        input.rewind().ok()?;
        if let Some(fallback) = id3(input) {
            tags.title = tags.title.or(fallback.title);
            tags.artist = tags.artist.or(fallback.artist);
            tags.album = tags.album.or(fallback.album);
        }
    }
    Some(tags)
}

fn ogg(input: &mut (impl Read + Seek), file_size: u64) -> Option<Tags> {
    let mut packet = Vec::new();
    let mut serial = None;
    let mut comment_prefix: Option<&[u8]> = None;
    let mut clock = None;
    let mut theora = None;
    for _ in 0..32 {
        let header = read_bytes(input, 27)?;
        if &header[..5] != b"OggS\0" {
            return None;
        }
        let lacing = read_bytes(input, header[26] as usize)?;
        let page_serial: [u8; 4] = header[14..18].try_into().ok()?;
        if *serial.get_or_insert(page_serial) != page_serial {
            let length: i64 = lacing.into_iter().map(i64::from).sum();
            input.seek(SeekFrom::Current(length)).ok()?;
            continue;
        }
        if (header[5] & 1 != 0) == packet.is_empty() {
            return None;
        }
        // A page holds at most 255 segments of 255 bytes each.
        let length = lacing.iter().copied().map(usize::from).sum();
        let page = read_bytes(input, length)?;
        let mut body = page.as_slice();
        for size in lacing {
            let (segment, rest) = body.split_at_checked(size as usize)?;
            body = rest;
            if packet.len() + segment.len() > 1024 * 1024 {
                return None;
            }
            packet.extend_from_slice(segment);
            if size == u8::MAX {
                continue;
            }
            if let Some(prefix) = comment_prefix {
                let mut tags = Tags::default();
                vorbis_comments(packet.strip_prefix(prefix)?, &mut tags)?;
                if let Some((rate, preskip)) = clock {
                    tags.duration_ms = ogg_end(input, file_size, page_serial)
                        .and_then(|granule| {
                            granule
                                .saturating_sub(preskip)
                                .checked_mul(1000)?
                                .checked_div(rate)
                        })
                        .and_then(|duration| i64::try_from(duration).ok())
                        .unwrap_or_default();
                }
                if let Some((rate, divisor, shift)) = theora {
                    tags.duration_ms = ogg_end(input, file_size, page_serial)
                        .and_then(|granule| {
                            let frames: u64 =
                                (granule >> shift) + (granule & ((1u64 << shift) - 1));
                            frames
                                .checked_mul(divisor)?
                                .checked_mul(1000)?
                                .checked_div(rate)
                        })
                        .and_then(|duration| i64::try_from(duration).ok())
                        .unwrap_or_default();
                }
                return Some(tags);
            }
            comment_prefix = if packet.starts_with(b"OpusHead") {
                clock = packet.get(10..12).map(|preskip| {
                    (
                        48_000,
                        u64::from(u16::from_le_bytes([preskip[0], preskip[1]])),
                    )
                });
                Some(b"OpusTags")
            } else if packet.starts_with(b"\x01vorbis") {
                clock = packet.get(12..16).and_then(|rate| {
                    Some((u64::from(u32::from_le_bytes(rate.try_into().ok()?)), 0))
                });
                Some(b"\x03vorbis")
            } else if packet.starts_with(b"\x80theora") {
                let numbers = packet.get(22..30)?;
                let numerator = u64::from(u32::from_be_bytes(numbers[..4].try_into().ok()?));
                let denominator = u64::from(u32::from_be_bytes(numbers[4..].try_into().ok()?));
                let shift = ((packet.get(40)? & 3) << 3) | (packet.get(41)? >> 5);
                theora = Some((numerator, denominator, shift));
                Some(b"\x81theora")
            } else {
                return None;
            };
            packet.clear();
        }
    }
    None
}

fn ogg_end(input: &mut (impl Read + Seek), size: u64, serial: [u8; 4]) -> Option<u64> {
    let offset = size.saturating_sub(128 * 1024);
    input.seek(SeekFrom::Start(offset)).ok()?;
    let tail = read_bytes(input, (size - offset) as usize)?;
    for start in memchr::memmem::rfind_iter(&tail, b"OggS\0") {
        let Some(header) = tail.get(start..start + 27) else {
            continue;
        };
        if header[5] & 4 == 0 || header[14..18] != serial {
            continue;
        }
        let body = start + 27 + usize::from(header[26]);
        let Some(lacing) = tail.get(start + 27..body) else {
            continue;
        };
        let length: usize = lacing.iter().copied().map(usize::from).sum();
        if body + length <= tail.len() {
            let granule = u64::from_le_bytes(header[6..14].try_into().ok()?);
            return (granule != u64::MAX).then_some(granule);
        }
    }
    None
}

fn wav(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let header = read_bytes(input, 12)?;
    if &header[8..] != b"WAVE" {
        return None;
    }
    let mut audio_size = None;
    let (end, mut offset) = match &header[..4] {
        b"RIFF" => (
            u64::from(u32::from_le_bytes(header[4..8].try_into().ok()?)) + 8,
            12,
        ),
        b"RF64" | b"BW64" => {
            let header = read_bytes(input, 8)?;
            let length = u64::from(u32::from_le_bytes(header[4..8].try_into().ok()?));
            if &header[..4] != b"ds64" || length < 28 || length > size.saturating_sub(20) {
                return None;
            }
            let sizes = read_bytes(input, 16)?;
            audio_size = Some(u64::from_le_bytes(sizes[8..16].try_into().ok()?));
            (
                u64::from_le_bytes(sizes[..8].try_into().ok()?).checked_add(8)?,
                20 + length + length % 2,
            )
        }
        _ => return None,
    };
    let end = size.min(end);
    let mut tags = Tags::default();
    let mut rate = 0;
    let mut data_bytes = 0;
    for _ in 0..1024 {
        if end.saturating_sub(offset) < 8 {
            break;
        }
        input.seek(SeekFrom::Start(offset)).ok()?;
        let chunk = read_bytes(input, 8)?;
        let size32 = u32::from_le_bytes(chunk[4..8].try_into().ok()?);
        let length = if size32 == u32::MAX && &chunk[..4] == b"data" {
            audio_size.unwrap_or(u64::from(size32))
        } else {
            u64::from(size32)
        };
        offset = offset.checked_add(8)?.checked_add(length)?;
        if offset > end {
            break;
        }
        match &chunk[..4] {
            b"fmt " if length >= 16 => {
                let format = read_bytes(input, 16)?;
                let kind = u16::from_le_bytes(format[..2].try_into().ok()?);
                let extended_pcm = kind == 0xfffe
                    && length >= 40
                    && read_bytes(input, 24).is_some_and(|extension| {
                        extension[8..] == [1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113]
                            || extension[8..]
                                == [3, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113]
                    });
                if matches!(kind, 1 | 3) || extended_pcm {
                    rate = u64::from(u32::from_le_bytes(format[8..12].try_into().ok()?));
                }
            }
            b"data" if data_bytes == 0 => data_bytes = length,
            b"LIST" if (4..=1024 * 1024).contains(&length) => {
                if read_bytes(input, 4)? == b"INFO" {
                    wav_info(&read_bytes(input, (length - 4) as usize)?, &mut tags);
                }
            }
            _ => {}
        }
        offset += length % 2;
    }
    tags.duration_ms = data_bytes
        .checked_mul(1000)
        .and_then(|ms| ms.checked_div(rate))
        .and_then(|ms| i64::try_from(ms).ok())
        .unwrap_or_default();
    Some(tags)
}

fn wav_info(mut data: &[u8], tags: &mut Tags) -> Option<()> {
    while let Some((header, body)) = data.split_at_checked(8) {
        let length = u32::from_le_bytes(header[4..8].try_into().ok()?) as usize;
        let value = body.get(..length)?;
        data = body.get(length.checked_add(length % 2)?..)?;
        let slot = match &header[..4] {
            b"INAM" => &mut tags.title,
            b"IART" => &mut tags.artist,
            b"IPRD" => &mut tags.album,
            _ => continue,
        };
        if slot.is_none() && value.len() <= 4096 {
            *slot = match std::str::from_utf8(value) {
                Ok(value) => clean(value),
                Err(_) => clean(&value.iter().copied().map(char::from).collect::<String>()),
            };
        }
    }
    Some(())
}

// Read only bounded metadata atoms and skip media payloads by offset. A
// shared box budget bounds work even for files with deeply nested metadata.
struct Mp4Metadata {
    tags: Tags,
    clock: Option<(u32, Option<u64>)>,
    fragment_duration: Option<u64>,
    remaining: usize,
}

impl Default for Mp4Metadata {
    fn default() -> Self {
        Self {
            tags: Tags::default(),
            clock: None,
            fragment_duration: None,
            remaining: 4096,
        }
    }
}

fn mp4_box_at(input: &mut (impl Read + Seek), start: u64, end: u64) -> Option<([u8; 4], u64, u64)> {
    if end.checked_sub(start)? < 8 {
        return None;
    }
    input.seek(SeekFrom::Start(start)).ok()?;
    let mut header = [0; 8];
    input.read_exact(&mut header).ok()?;
    let size = u32::from_be_bytes(header[..4].try_into().ok()?);
    let (length, header_size) = match size {
        0 => (end - start, 8),
        1 if end - start >= 16 => {
            let mut extended = [0; 8];
            input.read_exact(&mut extended).ok()?;
            (u64::from_be_bytes(extended), 16)
        }
        1 => return None,
        size => (u64::from(size), 8),
    };
    let boundary = start.checked_add(length)?;
    (length >= header_size && boundary <= end).then(|| {
        (
            header[4..].try_into().unwrap(),
            start + header_size,
            boundary,
        )
    })
}

fn read_mp4_boxes(
    input: &mut (impl Read + Seek),
    mut start: u64,
    end: u64,
    depth: u8,
    mp4: &mut Mp4Metadata,
) -> Option<()> {
    if depth > 6 {
        return Some(());
    }
    while end.checked_sub(start)? >= 8 && mp4.remaining > 0 {
        mp4.remaining -= 1;
        let (kind, offset, boundary) = mp4_box_at(input, start, end)?;
        match &kind {
            b"moov" | b"udta" | b"ilst" | b"mvex" => {
                read_mp4_boxes(input, offset, boundary, depth + 1, mp4);
            }
            b"meta" if boundary - offset >= 4 => {
                let mut flags = [0; 4];
                input.read_exact(&mut flags).ok()?;
                let offset = if flags == [0; 4] { offset + 4 } else { offset };
                read_mp4_keys(input, offset, boundary, mp4);
                read_mp4_boxes(input, offset, boundary, depth + 1, mp4);
            }
            b"mvhd" if depth == 1 && mp4.clock.is_none() => {
                mp4.clock = mp4_clock(input, boundary - offset);
            }
            b"mehd" if depth == 2 && mp4.fragment_duration.is_none() => {
                mp4.fragment_duration = mp4_fragment_duration(input, boundary - offset);
            }
            b"\xA9nam" | b"\xA9ART" | b"\xA9alb" | b"aART" if depth > 0 => {
                if let Some(value) = mp4_text(input, boundary - offset) {
                    match &kind {
                        b"\xA9nam" => mp4.tags.title = Some(value),
                        b"\xA9ART" => mp4.tags.artist = Some(value),
                        b"\xA9alb" => mp4.tags.album = Some(value),
                        _ => {
                            mp4.tags.artist.get_or_insert(value);
                        }
                    }
                }
            }
            _ => {}
        }
        start = boundary;
    }
    Some(())
}

// QuickTime mdta fields use a local, one-based key index. Read the key
// definitions separately so ilst may either precede or follow keys.
fn read_mp4_keys(
    input: &mut (impl Read + Seek),
    mut offset: u64,
    end: u64,
    mp4: &mut Mp4Metadata,
) -> Option<()> {
    let mut keys = None;
    let mut items = None;
    while offset < end && mp4.remaining > 0 {
        mp4.remaining -= 1;
        let (kind, body, next) = mp4_box_at(input, offset, end)?;
        match &kind {
            b"keys" if next - body <= 16 * 1024 => {
                keys = read_bytes(input, (next - body) as usize);
            }
            b"ilst" => items = Some((body, next)),
            _ => {}
        }
        offset = next;
    }
    let (mut offset, end) = items?;
    let keys = keys?;
    let mut entries = keys.get(8..)?;
    let count = u32::from_be_bytes(keys.get(4..8)?.try_into().ok()?).min(256);
    let mut recognized = std::collections::BTreeMap::new();
    for index in 1..=count {
        let length = u32::from_be_bytes(entries.get(..4)?.try_into().ok()?) as usize;
        let (key, rest) = entries.split_at_checked(length)?;
        entries = rest;
        match key.get(4..)? {
            b"mdtacom.apple.quicktime.title" => recognized.insert(index, 0),
            b"mdtacom.apple.quicktime.artist" | b"mdtacom.apple.quicktime.author" => {
                recognized.insert(index, 1)
            }
            b"mdtacom.apple.quicktime.album" => recognized.insert(index, 2),
            _ => None,
        };
    }
    if recognized.is_empty() {
        return Some(());
    }
    while offset < end && mp4.remaining > 0 {
        mp4.remaining -= 1;
        let (kind, body, next) = mp4_box_at(input, offset, end)?;
        if let Some(&field) = recognized.get(&u32::from_be_bytes(kind)) {
            let target = match field {
                0 => &mut mp4.tags.title,
                1 => &mut mp4.tags.artist,
                _ => &mut mp4.tags.album,
            };
            if target.is_none() {
                *target = mp4_text(input, next - body);
            }
        }
        offset = next;
    }
    Some(())
}

fn mp4_clock(input: &mut (impl Read + Seek), length: u64) -> Option<(u32, Option<u64>)> {
    let bytes = read_bytes(input, length.min(32) as usize)?;
    let (scale, duration) = match bytes.first()? {
        0 => (
            u32::from_be_bytes(bytes.get(12..16)?.try_into().ok()?),
            u32::from_be_bytes(bytes.get(16..20)?.try_into().ok()?).into(),
        ),
        1 => (
            u32::from_be_bytes(bytes.get(20..24)?.try_into().ok()?),
            u64::from_be_bytes(bytes.get(24..32)?.try_into().ok()?),
        ),
        _ => return None,
    };
    let known = duration != u64::MAX && !(bytes[0] == 0 && duration == u64::from(u32::MAX));
    (scale > 0).then_some((scale, known.then_some(duration)))
}

fn mp4_fragment_duration(input: &mut (impl Read + Seek), length: u64) -> Option<u64> {
    let bytes = read_bytes(input, length.min(12) as usize)?;
    match bytes.first()? {
        0 => {
            let ticks = u32::from_be_bytes(bytes.get(4..8)?.try_into().ok()?);
            (ticks != u32::MAX).then_some(u64::from(ticks))
        }
        1 => {
            let ticks = u64::from_be_bytes(bytes.get(4..12)?.try_into().ok()?);
            (ticks != u64::MAX).then_some(ticks)
        }
        _ => None,
    }
}

fn mp4_text(input: &mut (impl Read + Seek), length: u64) -> Option<String> {
    if !(16..=4096).contains(&length) {
        return None;
    }
    let bytes = read_bytes(input, length as usize)?;
    let size = u32::from_be_bytes(bytes[..4].try_into().ok()?) as usize;
    if size < 16 || bytes.get(4..8)? != b"data" {
        return None;
    }
    let value = bytes.get(16..size)?;
    match bytes.get(8..12)? {
        [0, 0, 0, 1] => clean(std::str::from_utf8(value).ok()?),
        [0, 0, 0, 2] if value.len() % 2 == 0 => {
            let words: Vec<_> = value
                .chunks_exact(2)
                .map(|word| u16::from_be_bytes([word[0], word[1]]))
                .collect();
            let words = words.strip_prefix(&[0xfeff]).unwrap_or(&words);
            clean(&String::from_utf16(words).ok()?)
        }
        _ => None,
    }
}

fn ebml_number(input: &mut impl Read, keep_marker: bool) -> Option<(u64, bool)> {
    let mut first = [0];
    input.read_exact(&mut first).ok()?;
    let count = first[0].leading_zeros() + 1;
    if count > if keep_marker { 4 } else { 8 } {
        return None;
    }
    let mut value = u64::from(if keep_marker {
        first[0]
    } else {
        first[0] & ((0xffu16 >> count) as u8)
    });
    for _ in 1..count {
        let mut byte = [0];
        input.read_exact(&mut byte).ok()?;
        value = (value << 8) | u64::from(byte[0]);
    }
    Some((value, !keep_marker && value == (1u64 << (7 * count)) - 1))
}

fn matroska(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let (signature, _) = ebml_number(input, true)?;
    if signature != 0x1a45dfa3 {
        return None;
    }
    let (length, unknown) = ebml_number(input, false)?;
    if unknown {
        return None;
    }
    let start = input.stream_position().ok()?.checked_add(length)?;
    let mut tags = Tags::default();
    let mut scale = 1_000_000;
    let mut duration = None;
    let mut remaining = 4096;
    walk_matroska(input, start, size, 0, &mut remaining, &mut |id, bytes| {
        match id {
            0x2ad7b1 if (1..=8).contains(&bytes.len()) => {
                scale = bytes
                    .iter()
                    .fold(0u64, |value, byte| (value << 8) | u64::from(*byte));
            }
            0x4489 => {
                duration = match bytes.len() {
                    4 => Some(f64::from(f32::from_be_bytes(bytes.try_into().ok()?))),
                    8 => Some(f64::from_be_bytes(bytes.try_into().ok()?)),
                    _ => None,
                };
            }
            0x7ba9 => {
                if let Some(title) = std::str::from_utf8(bytes).ok().and_then(clean) {
                    tags.title = Some(title);
                }
            }
            0x7373 => read_matroska_tag(bytes, &mut tags),
            _ => {}
        }
        Some(())
    });
    if let Some(ms) = duration
        .map(|duration| duration * scale as f64 / 1_000_000.0)
        .filter(|value| value.is_finite() && *value >= 0.0 && *value < i64::MAX as f64)
    {
        tags.duration_ms = ms.round() as i64;
    }
    Some(tags)
}

fn walk_matroska(
    input: &mut (impl Read + Seek),
    mut start: u64,
    end: u64,
    parent: u64,
    remaining: &mut usize,
    receive: &mut impl FnMut(u64, &[u8]) -> Option<()>,
) -> Option<()> {
    while start < end && *remaining > 0 {
        *remaining -= 1;
        input.seek(SeekFrom::Start(start)).ok()?;
        let (id, _) = ebml_number(input, true)?;
        let (length, unknown) = ebml_number(input, false)?;
        let body = input.stream_position().ok()?;
        let boundary = if unknown && id == 0x18538067 {
            end
        } else {
            body.checked_add(length)?
        };
        if body > end || (boundary > end && id != 0x18538067) {
            return None;
        }
        match (parent, id) {
            (0, 0x18538067) | (0x18538067, 0x1549a966 | 0x1254c367) => {
                walk_matroska(input, body, boundary.min(end), id, remaining, receive);
            }
            (0x1549a966, 0x2ad7b1 | 0x4489 | 0x7ba9) if length <= 4096 => {
                receive(id, &read_bytes(input, length as usize)?)?;
            }
            (0x1254c367, 0x7373) if length <= 64 * 1024 => {
                receive(id, &read_bytes(input, length as usize)?)?;
            }
            _ => {}
        }
        start = boundary;
    }
    Some(())
}

fn ebml_children(data: &[u8]) -> impl Iterator<Item = (u64, &[u8])> {
    let mut input = std::io::Cursor::new(data);
    std::iter::from_fn(move || {
        let (id, _) = ebml_number(&mut input, true)?;
        let (length, unknown) = ebml_number(&mut input, false)?;
        if unknown {
            return None;
        }
        let start = input.position() as usize;
        let end = start.checked_add(usize::try_from(length).ok()?)?;
        let child = data.get(start..end)?;
        input.set_position(end as u64);
        Some((id, child))
    })
}

fn read_matroska_tag(data: &[u8], tags: &mut Tags) {
    if ebml_children(data).any(|(id, child)| {
        id == 0x63c0
            && ebml_children(child).any(|(target, uid)| {
                matches!(target, 0x63c5 | 0x63c9 | 0x63c4 | 0x63c6)
                    && uid.iter().any(|&byte| byte != 0)
            })
    }) {
        return;
    }
    for (_, simple) in ebml_children(data).filter(|(id, _)| *id == 0x67c8) {
        let mut name = None;
        let mut value = None;
        for (id, child) in ebml_children(simple) {
            match id {
                0x45a3 => name = std::str::from_utf8(child).ok(),
                0x4487 => value = std::str::from_utf8(child).ok(),
                _ => {}
            }
        }
        let Some(value) = value.and_then(clean) else {
            continue;
        };
        match name {
            Some("TITLE") if tags.title.is_none() => tags.title = Some(value),
            Some("ARTIST") if tags.artist.is_none() => tags.artist = Some(value),
            Some("ALBUM") if tags.album.is_none() => tags.album = Some(value),
            _ => {}
        }
    }
}

fn avi(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let header = read_bytes(input, 12)?;
    if &header[..4] != b"RIFF" || &header[8..] != b"AVI " {
        return None;
    }
    let mut tags = Tags::default();
    let mut available = 4096;
    let end = (u64::from(u32::from_le_bytes(header[4..8].try_into().ok()?)) + 8).min(size);
    read_avi_chunks(input, 12, end, false, &mut available, &mut tags);
    Some(tags)
}

fn read_avi_chunks(
    input: &mut (impl Read + Seek),
    mut start: u64,
    end: u64,
    header: bool,
    budget: &mut usize,
    tags: &mut Tags,
) -> Option<()> {
    while end.checked_sub(start)? >= 8 && *budget > 0 {
        *budget -= 1;
        input.seek(SeekFrom::Start(start)).ok()?;
        let mut chunk = [0; 8];
        input.read_exact(&mut chunk).ok()?;
        let size = u64::from(u32::from_le_bytes(chunk[4..].try_into().ok()?));
        let body = start + 8;
        let boundary = body.checked_add(size)?;
        if boundary > end {
            return None;
        }
        match &chunk[..4] {
            b"LIST" if !header && size >= 4 => {
                let mut kind = [0; 4];
                input.read_exact(&mut kind).ok()?;
                if &kind == b"hdrl" {
                    read_avi_chunks(input, body + 4, boundary, true, budget, tags);
                } else if &kind == b"INFO" && size <= 64 * 1024 {
                    wav_info(&read_bytes(input, size as usize - 4)?, tags);
                }
            }
            b"avih" if header && size >= 20 => {
                let metadata = read_bytes(input, 20)?;
                let micros = u64::from(u32::from_le_bytes(metadata[..4].try_into().ok()?));
                let frames = u64::from(u32::from_le_bytes(metadata[16..20].try_into().ok()?));
                tags.duration_ms = (micros * frames / 1000) as i64;
            }
            _ => {}
        }
        start = boundary.checked_add(size & 1)?;
    }
    Some(())
}

const ASF_HEADER: [u8; 16] = [
    0x30, 0x26, 0xb2, 0x75, 0x8e, 0x66, 0xcf, 0x11, 0xa6, 0xd9, 0, 0xaa, 0, 0x62, 0xce, 0x6c,
];
const ASF_FILE: [u8; 16] = [
    0xa1, 0xdc, 0xab, 0x8c, 0x47, 0xa9, 0xcf, 0x11, 0x8e, 0xe4, 0, 0xc0, 0x0c, 0x20, 0x53, 0x65,
];
const ASF_DESCRIPTION: [u8; 16] = [
    0x33, 0x26, 0xb2, 0x75, 0x8e, 0x66, 0xcf, 0x11, 0xa6, 0xd9, 0, 0xaa, 0, 0x62, 0xce, 0x6c,
];
const ASF_EXTENDED: [u8; 16] = [
    0x40, 0xa4, 0xd0, 0xd2, 0x07, 0xe3, 0xd2, 0x11, 0x97, 0xf0, 0, 0xa0, 0xc9, 0x5e, 0xa8, 0x50,
];

fn asf(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let header = read_bytes(input, 30)?;
    if header[..16] != ASF_HEADER {
        return None;
    }
    let end = u64::from_le_bytes(header[16..24].try_into().ok()?).min(size);
    let count = u32::from_le_bytes(header[24..28].try_into().ok()?);
    let mut offset: u64 = 30;
    let mut tags = Tags::default();
    for _ in 0..count.min(4096) {
        if end.saturating_sub(offset) < 24 {
            break;
        }
        input.seek(SeekFrom::Start(offset)).ok()?;
        let object = read_bytes(input, 24)?;
        let kind: [u8; 16] = object[..16].try_into().ok()?;
        let length = u64::from_le_bytes(object[16..].try_into().ok()?);
        let next = offset.checked_add(length)?;
        if length < 24 || next > end {
            break;
        }
        let payload = length - 24;
        match kind {
            ASF_FILE if payload >= 64 => {
                let data = read_bytes(input, 64)?;
                let duration = u64::from_le_bytes(data[40..48].try_into().ok()?);
                let preroll = u64::from_le_bytes(data[56..64].try_into().ok()?);
                tags.duration_ms = ((duration / 10_000).saturating_sub(preroll)) as i64;
            }
            ASF_DESCRIPTION if (10..=65_536).contains(&payload) => {
                let data = read_bytes(input, payload as usize)?;
                let title = usize::from(u16::from_le_bytes(data[..2].try_into().ok()?));
                let artist = usize::from(u16::from_le_bytes(data[2..4].try_into().ok()?));
                if tags.title.is_none() {
                    tags.title = data.get(10..10 + title).and_then(utf16le_text);
                }
                if tags.artist.is_none() {
                    tags.artist = data
                        .get(10 + title..10 + title + artist)
                        .and_then(utf16le_text);
                }
            }
            ASF_EXTENDED if (2..=65_536).contains(&payload) => {
                asf_extended(&read_bytes(input, payload as usize)?, &mut tags);
            }
            _ => {}
        }
        offset = next;
    }
    Some(tags)
}

fn utf16le_text(bytes: &[u8]) -> Option<String> {
    let words: Vec<_> = bytes
        .chunks_exact(2)
        .map(|pair| u16::from_le_bytes([pair[0], pair[1]]))
        .take_while(|word| *word != 0)
        .collect();
    clean(&String::from_utf16(&words).ok()?)
}

fn asf_extended(mut data: &[u8], tags: &mut Tags) -> Option<()> {
    fn word(data: &mut &[u8]) -> Option<usize> {
        let (bytes, rest) = data.split_at_checked(2)?;
        *data = rest;
        Some(usize::from(u16::from_le_bytes(bytes.try_into().ok()?)))
    }

    let count = word(&mut data)?;
    for _ in 0..count {
        let size = word(&mut data)?;
        let (name, rest) = data.split_at_checked(size)?;
        data = rest;
        let kind = word(&mut data)?;
        let size = word(&mut data)?;
        let (value, rest) = data.split_at_checked(size)?;
        data = rest;
        if kind != 0 {
            continue;
        }
        if let Some(slot) = match utf16le_text(name).as_deref() {
            Some("Title") => Some(&mut tags.title),
            Some("Author") => Some(&mut tags.artist),
            Some("WM/AlbumTitle") => Some(&mut tags.album),
            _ => None,
        } {
            *slot = utf16le_text(value).or_else(|| slot.take());
        }
    }
    Some(())
}

fn flv(input: &mut (impl Read + Seek), size: u64) -> Option<Tags> {
    let header = read_bytes(input, 9)?;
    if &header[..4] != b"FLV\x01" {
        return None;
    }
    let mut offset = u64::from(u32::from_be_bytes(header[5..9].try_into().ok()?));
    if offset < 9 {
        return None;
    }
    for _ in 0..512 {
        let start = offset.checked_add(4)?;
        if start.checked_add(11)? > size {
            break;
        }
        input.seek(SeekFrom::Start(start)).ok()?;
        let header = read_bytes(input, 11)?;
        let length = u32::from_be_bytes([0, header[1], header[2], header[3]]);
        offset = start.checked_add(11)?.checked_add(u64::from(length))?;
        if offset > size {
            break;
        }
        if header[0] == 18
            && length <= 256 * 1024
            && let Some(tags) = flv_metadata(&read_bytes(input, length as usize)?)
        {
            return Some(tags);
        }
    }
    Some(Tags::default())
}

fn flv_metadata(mut data: &[u8]) -> Option<Tags> {
    data = data.strip_prefix(&[2])?;
    if amf_string(&mut data)? != "onMetaData" {
        return None;
    }
    let (&kind, rest) = data.split_first()?;
    data = match kind {
        8 => rest.get(4..)?,
        3 => rest,
        _ => return None,
    };
    let mut tags = Tags::default();
    let mut remaining = 4096;
    let mut apply = |key: &str, value: AmfValue<'_>| match (key, value) {
        ("title", AmfValue::Text(text)) => tags.title = clean(text),
        ("artist", AmfValue::Text(text)) => tags.artist = clean(text),
        ("album", AmfValue::Text(text)) => tags.album = clean(text),
        ("duration", AmfValue::Number(seconds))
            if seconds.is_finite() && (0.0..i64::MAX as f64 / 1000.0).contains(&seconds) =>
        {
            tags.duration_ms = (seconds * 1000.0).round() as i64;
        }
        _ => {}
    };
    amf_object(&mut data, 0, &mut remaining, &mut apply)?;
    Some(tags)
}

enum AmfValue<'a> {
    Text(&'a str),
    Number(f64),
    Other,
}

fn amf_take<'a>(data: &mut &'a [u8], length: usize) -> Option<&'a [u8]> {
    let (value, rest) = data.split_at_checked(length)?;
    *data = rest;
    Some(value)
}

fn amf_string<'a>(data: &mut &'a [u8]) -> Option<&'a str> {
    let size = u16::from_be_bytes(amf_take(data, 2)?.try_into().ok()?);
    std::str::from_utf8(amf_take(data, usize::from(size))?).ok()
}

fn amf_object(
    data: &mut &[u8],
    depth: u8,
    remaining: &mut usize,
    apply: &mut impl FnMut(&str, AmfValue<'_>),
) -> Option<()> {
    while !data.starts_with(&[0, 0, 9]) {
        let key = amf_string(data)?;
        let value = amf_value(data, depth, remaining)?;
        apply(key, value);
    }
    amf_take(data, 3)?;
    Some(())
}

fn amf_value<'a>(data: &mut &'a [u8], depth: u8, remaining: &mut usize) -> Option<AmfValue<'a>> {
    if *remaining == 0 || depth >= 8 {
        return None;
    }
    *remaining -= 1;
    match amf_take(data, 1)?[0] {
        0 => {
            return Some(AmfValue::Number(f64::from_be_bytes(
                amf_take(data, 8)?.try_into().ok()?,
            )));
        }
        1 => {
            amf_take(data, 1)?;
        }
        2 => return Some(AmfValue::Text(amf_string(data)?)),
        kind @ (3 | 8) => {
            // ECMA arrays include a count but still use the object terminator.
            if kind == 8 {
                amf_take(data, 4)?;
            }
            amf_object(data, depth + 1, remaining, &mut |_, _| {})?;
        }
        5 | 6 => {}
        10 => {
            let count = u32::from_be_bytes(amf_take(data, 4)?.try_into().ok()?);
            for _ in 0..count {
                amf_value(data, depth + 1, remaining)?;
            }
        }
        11 => {
            amf_take(data, 10)?;
        }
        12 => {
            let length = u32::from_be_bytes(amf_take(data, 4)?.try_into().ok()?);
            return Some(AmfValue::Text(
                std::str::from_utf8(amf_take(data, length as usize)?).ok()?,
            ));
        }
        _ => return None,
    }
    Some(AmfValue::Other)
}

fn mpeg_duration(input: &mut (impl Read + Seek), size: u64, transport: bool) -> Option<i64> {
    const WINDOW: u64 = 256 * 1024;
    let (head_size, tail_start) = (size.min(WINDOW), size.saturating_sub(WINDOW));
    let head = read_bytes(input, head_size as usize)?;
    input.seek(SeekFrom::Start(tail_start)).ok()?;
    let tail = read_bytes(input, (size - tail_start) as usize)?;
    let (first, last) = if transport {
        let layout = [188, 192].into_iter().find_map(|stride| {
            let offset = (0..stride)
                .find(|offset| (0..4).all(|n| head.get(offset + n * stride) == Some(&0x47)))?;
            Some((stride, offset))
        })?;
        let (pid, first) = transport_clocks(&head, layout.0, layout.1).next()?;
        let offset = (layout.1 + layout.0 - (tail_start % layout.0 as u64) as usize) % layout.0;
        let (_, last) = transport_clocks(&tail, layout.0, offset)
            .filter(|(candidate, _)| *candidate == pid)
            .last()?;
        (first, last)
    } else {
        if let Some((stream, first)) = program_timestamps(&head).next()
            && let Some(ticks) = program_timestamps(&tail)
                .filter(|(candidate, _)| *candidate == stream)
                .filter_map(|(_, last)| clock_span(first, last))
                .max()
        {
            return Some((ticks / 90) as i64);
        }
        (program_clocks(&head).next()?, program_clocks(&tail).last()?)
    };
    Some((clock_span(first, last)? / 90) as i64)
}

fn clock_span(first: u64, last: u64) -> Option<u64> {
    let ticks = last.wrapping_sub(first) & ((1 << 33) - 1);
    (ticks > 0 && ticks < (1 << 32)).then_some(ticks)
}

fn transport_clocks(
    data: &[u8],
    stride: usize,
    offset: usize,
) -> impl Iterator<Item = (u16, u64)> + '_ {
    data.get(offset..)
        .unwrap_or_default()
        .chunks(stride)
        .filter_map(|packet| {
            let h = packet.get(..12)?;
            if h[0] != 0x47
                || h[1] & 0x80 != 0
                || h[3] & 0x20 == 0
                || !(7..=183).contains(&h[4])
                || h[5] & 0x90 != 0x10
                || h[10] & 0x7e != 0x7e
            {
                return None;
            }
            let pid = (u16::from(h[1] & 31) << 8) | u16::from(h[2]);
            let base = (u64::from(u32::from_be_bytes(h[6..10].try_into().ok()?)) << 1)
                | u64::from(h[10] >> 7);
            Some((pid, base))
        })
}

fn program_timestamps(data: &[u8]) -> impl Iterator<Item = (u8, u64)> + '_ {
    memchr::memmem::find_iter(data, b"\0\0\x01").filter_map(|start| {
        let stream = *data.get(start + 3)?;
        if !(0xe0..=0xef).contains(&stream) {
            return None;
        }
        let header = data.get(start + 6..)?;
        let timestamp = if header.first()? & 0xc0 == 0x80 {
            if header.get(1)? & 0x80 == 0 || *header.get(2)? < 5 {
                return None;
            }
            header.get(3..8)?
        } else {
            let offset = header.iter().take(16).position(|byte| *byte != 0xff)?;
            let header = &header[offset..];
            let offset = if header.first()? & 0xc0 == 0x40 { 2 } else { 0 };
            header.get(offset..offset + 5)?
        };
        if !matches!(timestamp[0] & 0xf1, 0x21 | 0x31) {
            return None;
        }
        Some((stream, pts(timestamp)?))
    })
}

fn pts(bytes: &[u8]) -> Option<u64> {
    if bytes.get(2)? & 1 == 0 || bytes.get(4)? & 1 == 0 {
        return None;
    }
    let value = bytes
        .iter()
        .fold(0u64, |bits, byte| (bits << 8) | u64::from(*byte));
    Some(((value >> 1) & 0x7fff) | ((value >> 2) & 0x3fff8000) | ((value >> 3) & 0x1c0000000))
}

fn program_clocks(data: &[u8]) -> impl Iterator<Item = u64> + '_ {
    memchr::memmem::find_iter(data, b"\0\0\x01\xba").filter_map(|start| {
        let h = data.get(start + 4..start + 10)?;
        let bits = h
            .iter()
            .fold(0u64, |bits, byte| (bits << 8) | u64::from(*byte));
        if h[0] & 0xc4 == 0x44 && h[2] & 4 != 0 && h[4] & 4 != 0 && h[5] & 1 != 0 {
            Some(
                ((bits >> 11) & 0x7fff)
                    | ((bits >> 12) & 0x3fff8000)
                    | ((bits >> 13) & 0x1c0000000),
            )
        } else if h[0] & 0xf1 == 0x21 && h[2] & 1 != 0 && h[4] & 1 != 0 {
            let pts = bits >> 8;
            Some(((pts >> 1) & 0x7fff) | ((pts >> 2) & 0x3fff8000) | ((pts >> 3) & 0x1c0000000))
        } else {
            None
        }
    })
}

fn media_type(path: &Path) -> Option<(bool, &'static str)> {
    let extension = path.extension()?.to_str()?.to_ascii_lowercase();
    let audio = match extension.as_str() {
        "mp3" => Some("audio/mpeg"),
        "flac" => Some("audio/flac"),
        "m4a" => Some("audio/mp4"),
        "aac" => Some("audio/aac"),
        "ogg" | "opus" => Some("audio/ogg"),
        "wav" => Some("audio/wav"),
        "aif" | "aiff" | "aifc" => Some("audio/aiff"),
        "wma" => Some("audio/x-ms-wma"),
        _ => None,
    };
    if let Some(mime) = audio {
        return Some((false, mime));
    }
    if crate::identification::has_video_extension(&extension) {
        Some((
            true,
            match extension.as_str() {
                "mp4" | "m4v" => "video/mp4",
                "webm" => "video/webm",
                "mov" => "video/quicktime",
                "3gp" => "video/3gpp",
                "avi" => "video/x-msvideo",
                "wmv" => "video/x-ms-wmv",
                "flv" => "video/x-flv",
                "mkv" => "video/x-matroska",
                "ogv" => "video/ogg",
                "mpg" | "mpeg" => "video/mpeg",
                "ts" | "m2ts" => "video/mp2t",
                _ => "video/unknown",
            },
        ))
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::offline_index::request;

    #[test]
    fn aiff_reads_odd_padded_chunks_and_sample_clock() {
        let mut data = b"FORM\0\0\0\0AIFF".to_vec();
        let mut chunk = |name: &[u8; 4], body: &[u8]| {
            data.extend(name);
            data.extend((body.len() as u32).to_be_bytes());
            data.extend(body);
            if body.len() % 2 != 0 {
                data.push(0);
            }
        };
        chunk(b"NAME", b"Song!");
        chunk(b"AUTH", b"Artist");
        chunk(
            b"COMM",
            &[
                0, 2, 0, 0, 172, 68, 0, 16, 0x40, 0x0e, 0xac, 0x44, 0, 0, 0, 0, 0, 0,
            ],
        );
        let length = data.len();
        data[4..8].copy_from_slice(&((length - 8) as u32).to_be_bytes());
        let result =
            read_file_tags(&mut std::io::Cursor::new(data), "audio/aiff", length as u64).unwrap();
        assert_eq!(result.duration_ms, 1000);
        assert_eq!(result.title.as_deref(), Some("Song!"));
        assert_eq!(result.artist.as_deref(), Some("Artist"));
    }

    #[test]
    fn reads_keyed_quicktime_metadata_with_bounded_fields() {
        fn atom(kind: [u8; 4], body: &[u8]) -> Vec<u8> {
            [
                ((body.len() + 8) as u32).to_be_bytes().as_slice(),
                &kind,
                body,
            ]
            .concat()
        }
        let key = atom(*b"mdta", b"com.apple.quicktime.title");
        let keys = atom(
            *b"keys",
            &[&[0, 0, 0, 0, 0, 0, 0, 1], key.as_slice()].concat(),
        );
        let value = atom(
            *b"data",
            &[&[0, 0, 0, 2, 0, 0, 0, 0][..], &[0, b'A', 0, b'B']].concat(),
        );
        let item = atom(1u32.to_be_bytes(), &value);
        let items = atom(*b"ilst", &item);
        // The indexed value may appear before the key definitions.
        let body = atom(
            *b"moov",
            &atom(
                *b"meta",
                &[&[0; 4], items.as_slice(), keys.as_slice()].concat(),
            ),
        );
        let tags = read_file_tags(
            &mut std::io::Cursor::new(&body),
            "video/quicktime",
            body.len() as u64,
        )
        .unwrap();
        assert_eq!(tags.title.as_deref(), Some("AB"));
        assert!(tags.artist.is_none() && tags.album.is_none());
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn reads_fragmented_movie_duration_from_movie_extends_header() {
        fn atom(kind: &[u8; 4], body: &[u8]) -> Vec<u8> {
            [
                ((body.len() + 8) as u32).to_be_bytes().as_slice(),
                kind,
                body,
            ]
            .concat()
        }
        let mut header = [0; 20];
        header[12..16].copy_from_slice(&1000u32.to_be_bytes());
        let mut fragment = [0; 12];
        fragment[0] = 1;
        fragment[4..12].copy_from_slice(&6250u64.to_be_bytes());
        let movie = atom(
            b"moov",
            &[
                atom(b"mvex", &atom(b"mehd", &fragment)),
                atom(b"mvhd", &header),
            ]
            .concat(),
        );
        let tags = read_file_tags(
            &mut std::io::Cursor::new(&movie),
            "video/mp4",
            movie.len() as u64,
        )
        .unwrap();
        assert_eq!(tags.duration_ms, 6250);
    }

    #[cfg(any(target_os = "android", target_os = "linux"))]
    #[test]
    fn reads_mp4_tail_metadata_from_a_nonseekable_document() {
        use std::{
            io::Write,
            os::{
                fd::{FromRawFd, IntoRawFd},
                unix::net::UnixStream,
            },
        };
        let (reader, mut writer) = UnixStream::pair().unwrap();
        let payload = 1536 * 1024u32;
        let mut movie = vec![0; 48];
        movie[..8].copy_from_slice(b"\0\0\0\x30moov");
        movie[8..16].copy_from_slice(b"\0\0\0\x28mvhd");
        movie[16] = 1;
        movie[36..40].copy_from_slice(&48_000u32.to_be_bytes());
        movie[40..48].copy_from_slice(&72_000u64.to_be_bytes());
        let expected = i64::from(payload) + movie.len() as i64;
        let producer = std::thread::spawn(move || {
            writer.write_all(&payload.to_be_bytes())?;
            writer.write_all(b"mdat")?;
            std::io::copy(
                &mut std::io::repeat(0).take(u64::from(payload) - 8),
                &mut writer,
            )?;
            writer.write_all(&movie)
        });
        let mut file = unsafe { File::from_raw_fd(reader.into_raw_fd()) };
        let (tags, size) = provider_tags(&mut file, "video/mp4", 0).unwrap();
        drop(file);
        producer.join().unwrap().unwrap();
        assert_eq!(size, expected as u64);
        assert_eq!(tags.duration_ms, 1500);
    }

    #[test]
    fn reads_mp3_duration_without_a_xing_or_vbri_header() {
        let mut mp3 = Vec::new();
        for frame in 0..77 {
            let (header, length) = if frame % 2 == 0 {
                (0x90, 417)
            } else {
                (0xa0, 522)
            };
            mp3.extend([0xff, 0xfb, header, 0]);
            mp3.resize(mp3.len() + length - 4, 0);
        }
        mp3.extend(b"TAG");
        mp3.resize(mp3.len() + 125, 0);
        let length = mp3.len() as u64;
        let tags = read_file_tags(&mut std::io::Cursor::new(&mp3), "audio/mpeg", length).unwrap();
        assert_eq!(tags.duration_ms, 2011);
    }

    #[test]
    fn aac_and_mpeg_durations_use_complete_container_clock_data() {
        let adts = [0xff, 0xf1, 0x4c, 0x80, 0, 0xff, 0xfc];
        let data = adts.repeat(50);
        let tags = read_file_tags(
            &mut std::io::Cursor::new(&data),
            "audio/aac",
            data.len() as u64,
        )
        .unwrap();
        assert_eq!(tags.duration_ms, 1066);
        assert!(
            adts_duration(
                &mut std::io::Cursor::new(&data[..data.len() - 1]),
                (data.len() - 1) as u64
            )
            .is_none()
        );

        for stride in [188, 192] {
            let ts: Vec<_> = (0..5)
                .flat_map(|index| {
                    let offset = stride - 188;
                    let mut packet = vec![0xff; stride];
                    let base = if index == 0 {
                        (1u64 << 33) - 90_000
                    } else {
                        index * 90_000
                    };
                    packet[offset..offset + 12].copy_from_slice(&[
                        0x47,
                        0,
                        0x10,
                        0x20,
                        7,
                        0x10,
                        (base >> 25) as u8,
                        (base >> 17) as u8,
                        (base >> 9) as u8,
                        (base >> 1) as u8,
                        if base & 1 == 1 { 0xfe } else { 0x7e },
                        0,
                    ]);
                    packet
                })
                .collect();
            assert_eq!(
                mpeg_duration(&mut std::io::Cursor::new(&ts), ts.len() as u64, true),
                Some(5000)
            );
        }
    }

    #[test]
    fn indexes_nested_media_and_pins_queue_through_folder_changes() {
        let root =
            std::env::temp_dir().join(format!("auralis-device-index-{}", std::process::id()));
        let repository = root.join("repository");
        let folder = root.join("folder");
        let nested = folder.join("subfolder");
        fs::create_dir_all(&nested).unwrap();
        let audio = nested.join("01.mp3");
        let tag = b"ID3\x03\x00\x00\x00\x00\x00\x10TIT2\x00\x00\x00\x06\x00\x00\x00Title";
        fs::write(&audio, tag).unwrap();
        fs::write(nested.join("02.mkv"), b"video").unwrap();
        fs::write(nested.join("ignore.txt"), b"text").unwrap();
        let run = |command: Value| {
            let input = json!({"op":"device","request":command});
            serde_json::from_slice::<Value>(
                &request(&repository, input.to_string().as_bytes()).unwrap(),
            )
            .unwrap()
        };
        let page = |video| run(json!({"op":"page","video":video,"offset":0,"limit":1}));
        run(json!({"op":"set_folder","path":folder}));
        let first = page(false);
        let videos = page(true);
        assert_eq!(first["count"], 1);
        assert_eq!(first["rows"][0]["title"], "Title");
        assert_eq!(videos["count"], 1);
        assert_eq!(
            run(json!({"op":"folder"}))["folder"],
            json!(folder.canonicalize().unwrap())
        );
        run(json!({"op":"refresh"}));
        assert_eq!(page(false), first);

        let snapshot = run(json!({
            "op":"capture","video":false,"id":first["rows"][0]["id"],"revision":first["revision"],
        }));
        fs::remove_file(audio).unwrap();
        run(json!({"op":"refresh"}));
        assert_eq!(page(false)["count"], 0);
        assert_eq!(page(true), videos);
        let window = run(json!({
            "op":"queue",
            "command":{"operation":"queue_window","queue":snapshot["queue"],"offset":0,"limit":1},
        }));
        assert_eq!(window["rows"][0]["title"], "Title");
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn indexes_mp4_text_and_duration_after_media_payload_and_refreshes_previous_rows() {
        use std::io::Write;

        fn atom(kind: &[u8; 4], data: &[u8]) -> Vec<u8> {
            let mut out = ((data.len() + 8) as u32).to_be_bytes().to_vec();
            out.extend(kind);
            out.extend(data);
            out
        }

        fn text_item(kind: &[u8; 4], text: &[u8]) -> Vec<u8> {
            let mut data = b"\0\0\0\x01\0\0\0\0".to_vec();
            data.extend(text);
            atom(kind, &atom(b"data", &data))
        }

        let root = std::env::temp_dir().join(format!("auralis-device-mp4-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let path = root.join("01.m4a");
        let mut file = File::create(&path).unwrap();
        let media_end = 16 * 1024 * 1024u32;
        file.write_all(&media_end.to_be_bytes()).unwrap();
        file.write_all(b"mdat").unwrap();
        file.seek(SeekFrom::Start(u64::from(media_end))).unwrap();
        let mut header = [0; 32];
        header[0] = 1;
        header[20..24].copy_from_slice(&48_000u32.to_be_bytes());
        header[24..32].copy_from_slice(&72_000u64.to_be_bytes());
        let mut movie = atom(b"mvhd", &header);
        let items = [
            text_item(b"\xA9nam", b"On Device Title"),
            text_item(b"\xA9ART", b"Main Artist"),
            text_item(b"aART", b"Album Artist"),
            text_item(b"\xA9alb", b"Test Album"),
        ]
        .concat();
        let mut metadata = vec![0; 4];
        metadata.extend(atom(b"ilst", &items));
        movie.extend(atom(b"udta", &atom(b"meta", &metadata)));
        file.write_all(&atom(b"moov", &movie)).unwrap();
        drop(file);

        let mut db = Connection::open_in_memory().unwrap();
        refresh(&mut db, root.to_str()).unwrap();
        db.execute(
            "UPDATE offline_track SET metadata_stamp=0,body=json_set(body,'$.title','Old name')",
            [],
        )
        .unwrap();
        refresh(&mut db, None).unwrap();
        let row: String = db
            .query_row("SELECT body FROM offline_track", [], |r| r.get(0))
            .unwrap();
        let row: Value = serde_json::from_str(&row).unwrap();
        assert_eq!(row["title"], "On Device Title");
        assert_eq!(row["artist"], "Main Artist");
        assert_eq!(row["album"], "Test Album");
        assert_eq!(row["duration"], 1500);

        let revision = |db: &Connection| {
            db.query_row(
                "SELECT revision FROM offline_revision WHERE video=0",
                [],
                |r| r.get::<_, i64>(0),
            )
            .unwrap()
        };
        let indexed = revision(&db);
        refresh(&mut db, None).unwrap();
        assert_eq!(revision(&db), indexed);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn reconciles_file_events_atomically_under_the_selected_folder() {
        let root =
            std::env::temp_dir().join(format!("auralis-device-events-{}", std::process::id()));
        let media = root.join("media");
        let nested = media.join("nested");
        fs::create_dir_all(&nested).unwrap();
        let first = nested.join("first.mp3");
        let unreported = media.join("unreported.mkv");
        fs::write(&first, b"first").unwrap();
        fs::write(&unreported, b"unreported").unwrap();
        let mut db = Connection::open_in_memory().unwrap();
        refresh(&mut db, media.to_str()).unwrap();
        let media = media.canonicalize().unwrap();
        let first = media.join("nested/first.mp3");
        let second = media.join("nested/second.mp3");
        fs::rename(&first, &second).unwrap();
        fs::remove_file(unreported).unwrap();

        let path = |value: &Path| value.to_str().unwrap().to_owned();
        let titles = |db: &Connection| -> Vec<String> {
            let mut query = db
                .prepare("SELECT body ->> 'title' FROM offline_track ORDER BY video,id")
                .unwrap();
            query
                .query_map([], |row| row.get(0))
                .unwrap()
                .collect::<Result<_, _>>()
                .unwrap()
        };
        let folder = media.to_str().unwrap();
        let invalid = media.join("../outside.mp3");
        assert!(reconcile_files(&mut db, folder, &[path(&first), path(&invalid)]).is_err());
        assert_eq!(titles(&db), ["first", "unreported"]);
        reconcile_files(&mut db, folder, &[path(&first), path(&second)]).unwrap();
        assert_eq!(titles(&db), ["second", "unreported"]);

        fs::remove_dir_all(media.join("nested")).unwrap();
        assert!(reconcile_files(&mut db, folder, &[path(&media.join("nested"))]).is_err());
        assert_eq!(titles(&db), ["second", "unreported"]);
        refresh(&mut db, None).unwrap();
        assert!(titles(&db).is_empty());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn indexes_audio_tags_and_flac_and_wave_duration() {
        fn chunk(kind: &[u8; 4], body: &[u8]) -> Vec<u8> {
            let mut result = kind.to_vec();
            result.extend((body.len() as u32).to_le_bytes());
            result.extend(body);
            if body.len() % 2 != 0 {
                result.push(0);
            }
            result
        }

        let root =
            std::env::temp_dir().join(format!("auralis-device-audio-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();

        let mut info = b"INFO".to_vec();
        info.extend(chunk(b"INAM", b"Wave title\0"));
        info.extend(chunk(b"IART", b"Wave artist\0"));
        info.extend(chunk(b"IPRD", b"Wave album\0"));
        let mut format = vec![0; 16];
        format[..2].copy_from_slice(&1u16.to_le_bytes());
        format[8..12].copy_from_slice(&4u32.to_le_bytes());
        let mut wave = b"WAVE".to_vec();
        wave.extend(chunk(b"fmt ", &format));
        wave.extend(chunk(b"data", b"123456"));
        wave.extend(chunk(b"LIST", &info));
        fs::write(root.join("fallback.wav"), chunk(b"RIFF", &wave)).unwrap();

        let comments = |title: &str| {
            let entries = [
                format!("TITLE={title}"),
                "ARTIST=Artist".into(),
                "ALBUM=Album".into(),
            ];
            let mut result = 0u32.to_le_bytes().to_vec();
            result.extend((entries.len() as u32).to_le_bytes());
            for entry in entries {
                result.extend((entry.len() as u32).to_le_bytes());
                result.extend(entry.as_bytes());
            }
            result
        };
        let mut stream = [0; 34];
        let packed = (48_000u64 << 44) | 120_000;
        stream[10..18].copy_from_slice(&packed.to_be_bytes());
        let mut flac = b"fLaC\0\0\0\x22".to_vec();
        flac.extend(stream);
        let tags = comments("FLAC title");
        flac.extend([0x84, 0, 0, tags.len() as u8]);
        flac.extend(tags);
        fs::write(root.join("fallback.flac"), flac).unwrap();

        let mut ogg = Vec::new();
        let mut page = |flags, segments: &[u8], body: &[u8]| {
            let mut header = [0; 27];
            header[..4].copy_from_slice(b"OggS");
            header[5] = flags;
            header[26] = segments.len() as u8;
            ogg.extend(header);
            ogg.extend(segments);
            ogg.extend(body);
        };
        let title = format!("Opus {}", "A".repeat(260));
        let mut tags = b"OpusTags".to_vec();
        tags.extend(comments(&title));
        page(
            2,
            &[8, 255],
            &[b"OpusHead".as_slice(), &tags[..255]].concat(),
        );
        page(1, &[(tags.len() - 255) as u8], &tags[255..]);
        fs::write(root.join("fallback.opus"), ogg).unwrap();

        let mut db = Connection::open_in_memory().unwrap();
        refresh(&mut db, root.to_str()).unwrap();
        let read = |mime| {
            let body: String = db
                .query_row(
                    "SELECT body FROM offline_track WHERE body ->> 'mime'=?1",
                    [mime],
                    |row| row.get(0),
                )
                .unwrap();
            serde_json::from_str::<Value>(&body).unwrap()
        };
        let wave = read("audio/wav");
        assert_eq!(wave["title"], "Wave title");
        assert_eq!(wave["artist"], "Wave artist");
        assert_eq!(wave["album"], "Wave album");
        assert_eq!(wave["duration"], 1500);
        let flac = read("audio/flac");
        assert_eq!(flac["title"], "FLAC title");
        assert_eq!(flac["duration"], 2500);
        let opus = read("audio/ogg");
        assert_eq!(opus["title"], title);
        assert_eq!(opus["artist"], "Artist");
        assert_eq!(opus["album"], "Album");
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn mp3_reads_vbr_frame_count_from_the_xing_header() {
        let mut bytes = [0; 512];
        bytes[..4].copy_from_slice(&[0xff, 0xfb, 0x90, 0]);
        bytes[36..48].copy_from_slice(b"Xing\0\0\0\x01\0\0\0\x64");
        let mut input = std::io::Cursor::new(bytes);
        assert_eq!(
            read_file_tags(&mut input, "audio/mpeg", 512)
                .unwrap()
                .duration_ms,
            2612
        );
    }

    #[test]
    fn flv_reads_nested_metadata_and_ogg_reads_the_final_granule() {
        let mut metadata = b"\x02\x00\x0aonMetaData\x08\0\0\0\x03".to_vec();
        metadata.extend(b"\x00\x05title\x02\x00\x05Video");
        metadata.extend(b"\x00\x08duration\x00");
        metadata.extend(2.75f64.to_be_bytes());
        metadata.extend(b"\x00\x04data\x03\x00\x01x\x05\0\0\x09\0\0\x09");
        let mut flv = b"FLV\x01\x01\0\0\0\x09\0\0\0\0".to_vec();
        flv.extend([18, 0, 0, metadata.len() as u8, 0, 0, 0, 0, 0, 0, 0]);
        flv.extend(metadata);
        let mut input = std::io::Cursor::new(&flv);
        let tags = read_file_tags(&mut input, "video/x-flv", flv.len() as u64).unwrap();
        assert_eq!(tags.title.as_deref(), Some("Video"));
        assert_eq!(tags.duration_ms, 2750);

        let mut ogg = Vec::new();
        let mut page = |flags, granule: u64, data: &[u8]| {
            let mut header = [0; 27];
            header[..4].copy_from_slice(b"OggS");
            header[5] = flags;
            header[6..14].copy_from_slice(&granule.to_le_bytes());
            header[26] = 1;
            ogg.extend(header);
            ogg.push(data.len() as u8);
            ogg.extend(data);
        };
        page(2, 0, b"OpusHead\x01\x01\x38\x01\0\0\0\0\0\0\0");
        page(0, 0, b"OpusTags\0\0\0\0\0\0\0\0");
        page(4, 96_312, b"audio");
        let mut input = std::io::Cursor::new(&ogg);
        let tags = read_file_tags(&mut input, "audio/ogg", ogg.len() as u64).unwrap();
        assert_eq!(tags.duration_ms, 2000);
    }

    #[test]
    fn asf_supports_title_artist_album_and_preroll() {
        fn object(id: [u8; 16], body: &[u8]) -> Vec<u8> {
            [
                id.as_slice(),
                &((24 + body.len()) as u64).to_le_bytes(),
                body,
            ]
            .concat()
        }
        fn text(value: &str) -> Vec<u8> {
            value
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes)
                .collect()
        }
        let title = text("Track title");
        let artist = text("Artist");
        let album = text("Album");
        let field = text("WM/AlbumTitle");
        let mut properties = [0; 80];
        properties[40..48].copy_from_slice(&65_000_000u64.to_le_bytes());
        properties[56..64].copy_from_slice(&3_000u64.to_le_bytes());
        let description = [
            &(title.len() as u16).to_le_bytes()[..],
            &(artist.len() as u16).to_le_bytes()[..],
            &[0; 6],
            &title,
            &artist,
        ]
        .concat();
        let extended = [
            &[1, 0][..],
            &(field.len() as u16).to_le_bytes(),
            &field,
            &[0, 0],
            &(album.len() as u16).to_le_bytes(),
            &album,
        ]
        .concat();
        let body = [
            &[3, 0, 0, 0, 1, 2][..],
            &object(ASF_FILE, &properties),
            &object(ASF_DESCRIPTION, &description),
            &object(ASF_EXTENDED, &extended),
        ]
        .concat();
        let bytes = object(ASF_HEADER, &body);
        let mut input = std::io::Cursor::new(&bytes);
        let tags = read_file_tags(&mut input, "audio/x-ms-wma", bytes.len() as u64).unwrap();
        assert_eq!(tags.title.as_deref(), Some("Track title"));
        assert_eq!(tags.artist.as_deref(), Some("Artist"));
        assert_eq!(tags.album.as_deref(), Some("Album"));
        assert_eq!(tags.duration_ms, 3500);
    }

    #[test]
    fn matroska_metadata_is_bounded_and_handles_partial_streams() {
        fn element(id: &[u8], value: &[u8]) -> Vec<u8> {
            [id, &[0x80 | u8::try_from(value.len()).unwrap()], value].concat()
        }
        let info = [
            element(&[0x7b, 0xa9], b"Provider title"),
            element(&[0x2a, 0xd7, 0xb1], &[0x0f, 0x42, 0x40]),
            element(&[0x44, 0x89], &2500f64.to_be_bytes()),
        ]
        .concat();
        let bytes = [
            element(&[0x1a, 0x45, 0xdf, 0xa3], &[]),
            vec![0x18, 0x53, 0x80, 0x67, 0xff],
            element(&[0x15, 0x49, 0xa9, 0x66], &info),
        ]
        .concat();
        let mut input = std::io::Cursor::new(&bytes);
        let tags = read_file_tags(&mut input, "video/x-matroska", bytes.len() as u64).unwrap();
        assert_eq!(tags.title.as_deref(), Some("Provider title"));
        assert_eq!(tags.duration_ms, 2500);
        #[cfg(target_os = "linux")]
        {
            use std::os::fd::{FromRawFd, IntoRawFd};
            use std::{io::Write, os::unix::net::UnixStream};
            let (pipe, mut writer) = UnixStream::pair().unwrap();
            writer.write_all(&bytes).unwrap();
            drop(writer);
            // Transfer the fixture's descriptor into the same native document reader.
            let mut file = unsafe { File::from_raw_fd(pipe.into_raw_fd()) };
            let (tags, size) = provider_tags(&mut file, "video/webm", 16_000).unwrap();
            assert_eq!(tags.duration_ms, 2500);
            assert_eq!(size, 16_000);
        }
    }

    #[test]
    fn document_feed_publishes_atomically_and_rejects_stale_or_unrelated_rows() {
        let mut db = Connection::open_in_memory().unwrap();
        let uri = "content://provider/tree/root";
        let row = |suffix: &str, name: &str| Document {
            uri: format!("content://provider/tree/{suffix}"),
            name: name.to_owned(),
            modified: Some(12345),
            size: Some(14),
        };
        let first = begin_documents(&mut db, uri).unwrap()["generation"]
            .as_i64()
            .unwrap();
        add_documents(&mut db, first, vec![row("root/document/one", "Video.mkv")]).unwrap();
        assert_eq!(folder(&db).unwrap()["folder"], Value::Null);
        let second = begin_documents(&mut db, uri).unwrap()["generation"]
            .as_i64()
            .unwrap();
        assert!(finish_documents(&mut db, first).is_err());
        assert!(
            add_documents(&mut db, second, vec![row("other/document/a", "Wrong.mp3")]).is_err()
        );
        add_documents(&mut db, second, vec![row("root/document/one", "Track.mp3")]).unwrap();
        finish_documents(&mut db, second).unwrap();
        assert_eq!(folder(&db).unwrap()["folder"], uri);
        let revision = |db: &Connection| {
            db.query_row(
                "SELECT revision FROM offline_revision WHERE video=0",
                [],
                |r| r.get::<_, i64>(0),
            )
            .unwrap()
        };
        let original = revision(&db);
        let third = begin_documents(&mut db, uri).unwrap()["generation"]
            .as_i64()
            .unwrap();
        add_documents(&mut db, third, vec![row("root/document/one", "Track.mp3")]).unwrap();
        finish_documents(&mut db, third).unwrap();
        assert_eq!(revision(&db), original);
        let fourth = begin_documents(&mut db, uri).unwrap()["generation"]
            .as_i64()
            .unwrap();
        add_documents(&mut db, fourth, vec![row("root/document/one", "Track.mkv")]).unwrap();
        finish_documents(&mut db, fourth).unwrap();
        assert!(
            db.query_row("SELECT video FROM offline_track", [], |r| r
                .get::<_, bool>(0))
                .unwrap()
        );
        assert!(revision(&db) > original);
    }

    #[cfg(unix)]
    #[test]
    fn reads_a_rf64_document_from_its_declared_range() {
        use std::os::fd::AsRawFd;
        let root = std::env::temp_dir().join(format!("auralis-rf64-range-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let mut wave = b"RF64\xff\xff\xff\xffWAVEds64\x1c\x00\x00\x00".to_vec();
        let payload = vec![0; 8_000];
        wave.extend_from_slice(&(72u64 + payload.len() as u64).to_le_bytes());
        wave.extend_from_slice(&(payload.len() as u64).to_le_bytes());
        wave.extend_from_slice(&8000u64.to_le_bytes());
        wave.extend_from_slice(&0u32.to_le_bytes());
        wave.extend_from_slice(
            b"fmt \x10\x00\x00\x00\x01\x00\x01\x00\x40\x1f\x00\x00\x40\x1f\x00\x00\x01\x00\x08\x00",
        );
        wave.extend_from_slice(b"data\xff\xff\xff\xff");
        wave.extend_from_slice(&payload);
        let mut carrier = b"metadata belongs to another document".to_vec();
        let start = carrier.len() as u64;
        let length = wave.len() as u64;
        carrier.extend(wave);
        carrier.extend_from_slice(b"not part of the waveform");
        let path = root.join("bundle");
        fs::write(&path, &carrier).unwrap();
        let file = File::open(&path).unwrap();
        let asset = |length| {
            DocumentFile::Asset(DocumentAsset {
                fd: file.as_raw_fd(),
                start,
                length: Some(length),
            })
        };
        let (tags, size) = asset(length).tags("audio/wav", length as i64).unwrap();
        assert_eq!(tags.duration_ms, 1000);
        assert_eq!(size, length);
        assert!(asset(length).tags("audio/wav", length as i64 + 1).is_none());
        assert!(asset(carrier.len() as u64).tags("audio/wav", 0).is_none());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn documents_read_embedded_tags_from_changed_provider_files_only() {
        use std::os::fd::AsRawFd;

        let root =
            std::env::temp_dir().join(format!("auralis-document-tags-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let path = root.join("test.mp3");
        let bytes = b"ID3\x03\x00\x00\x00\x00\x00\x10TIT2\x00\x00\x00\x06\x00\x00\x00Title";
        fs::write(&path, bytes).unwrap();
        let file = File::open(&path).unwrap();
        let uri = "content://provider/tree/root";
        let document = format!("{uri}/document/one");
        let run = |command: Value| {
            let input = json!({"op":"device","request":command});
            request(&root, input.to_string().as_bytes())
                .map(|result| serde_json::from_slice::<Value>(&result).unwrap())
        };
        let begin = || {
            run(json!({"op":"begin_documents","folder":uri})).unwrap()["generation"]
                .as_i64()
                .unwrap()
        };
        let added = |generation, modified, name| {
            run(json!({
                "op":"add_documents","generation":generation,
                "rows":[{"uri":document,"name":name,"modified":modified,"size":bytes.len()}],
            }))
            .unwrap()
        };
        let tags = |generation| {
            run(json!({
                "op":"add_document_metadata","generation":generation,"files":{&document:file.as_raw_fd()},
            }))
        };
        let finish =
            |generation| run(json!({"op":"finish_documents","generation":generation})).unwrap();
        let page = || run(json!({"op":"page","video":false,"offset":0,"limit":1})).unwrap();

        let first = begin();
        assert_eq!(
            added(first, 12345, "Display.mp3")["metadata"],
            json!([document])
        );
        tags(first).unwrap();
        finish(first);
        let initial = page();
        assert_eq!(initial["rows"][0]["title"], "Title");
        assert_eq!(initial["rows"][0]["uri"], document);
        let unchanged = begin();
        assert!(tags(first).is_err());
        assert_eq!(
            added(unchanged, 12345, "Display.mp3")["metadata"],
            json!([])
        );
        finish(unchanged);
        assert_eq!(page(), initial);

        let modified = begin();
        assert_eq!(
            added(modified, 12346, "Display.mp3")["metadata"],
            json!([document])
        );
        tags(modified).unwrap();
        finish(modified);
        assert_eq!(page()["rows"][0]["title"], "Title");
        let renamed = begin();
        assert_eq!(
            added(renamed, 12346, "Renamed.mp3")["metadata"],
            json!([document])
        );
        finish(renamed);
        assert_eq!(page()["rows"][0]["title"], "Renamed");
        drop(file);
        fs::remove_dir_all(root).unwrap();
    }
}
