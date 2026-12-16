//! Account-scoped, disposable projection of the resolved Video catalogue.
use crate::snapshot::{MAX_BYTES, SnapshotError};
use rusqlite::{Connection, OpenFlags, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, de::IgnoredAny};
use serde_json::value::RawValue;
use sha2::{Digest, Sha256};
use std::{
    borrow::Cow,
    path::{Path, PathBuf},
    time::Duration,
};

const MAX_GROUPS: usize = 250_000;
const BUDGET: i64 = 48 * 1024 * 1024;
const QUERY_SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS collection_query_revision(
      scope INTEGER PRIMARY KEY, revision TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS collection_query(
      scope INTEGER NOT NULL, id TEXT NOT NULL, name BLOB NOT NULL,
      kind INTEGER NOT NULL, search BLOB NOT NULL, newest INTEGER NOT NULL,
      oldest INTEGER, year INTEGER, rating REAL, members INTEGER NOT NULL,
      PRIMARY KEY(scope,id)
    ) WITHOUT ROWID;
";
const POSTER_SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS collection_poster_revision(
      scope INTEGER PRIMARY KEY, revision TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS collection_poster(
      scope INTEGER NOT NULL, id TEXT NOT NULL, data TEXT NOT NULL,
      PRIMARY KEY(scope,id)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS collection_member(
      scope INTEGER NOT NULL, media TEXT NOT NULL, id TEXT NOT NULL,
      ordinal INTEGER NOT NULL,
      PRIMARY KEY(scope,media)
    ) WITHOUT ROWID;
";
const SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS catalogue(
      scope INTEGER PRIMARY KEY, rules TEXT NOT NULL, fingerprint TEXT NOT NULL,
      revision TEXT NOT NULL, touched INTEGER NOT NULL, groups INTEGER NOT NULL,
      evidence BLOB NOT NULL, bytes INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS collection(
      scope INTEGER NOT NULL, id TEXT NOT NULL, ordinal INTEGER NOT NULL,
      name TEXT NOT NULL, kind INTEGER NOT NULL, data BLOB NOT NULL,
      PRIMARY KEY(scope,id)
    ) WITHOUT ROWID;
";

const SECONDARY_INDEXES: &str = "
    CREATE INDEX IF NOT EXISTS collection_query_name ON collection_query(scope,name,id);
    CREATE INDEX IF NOT EXISTS collection_query_kind_name ON collection_query(scope,kind,name,id);
    CREATE INDEX IF NOT EXISTS collection_page ON collection(scope,ordinal);
    CREATE INDEX IF NOT EXISTS collection_type ON collection(scope,kind,name,id);
";

#[derive(Deserialize)]
struct Projection<'a> {
    rules: &'a str,
    fingerprint: &'a str,
    #[serde(borrow)]
    evidence: &'a RawValue,
    #[serde(borrow)]
    groups: Vec<Group<'a>>,
}

#[derive(Deserialize)]
struct Group<'a> {
    id: &'a str,
    name: String,
    kind: u8,
    #[serde(borrow)]
    data: &'a RawValue,
    query: Option<QueryRow>,
    #[serde(borrow)]
    poster: Option<&'a RawValue>,
}

#[derive(Deserialize)]
struct QueryRow {
    name: String,
    kind: u8,
    #[serde(default)]
    search: Option<Vec<String>>,
    newest: i64,
    oldest: Option<i64>,
    year: Option<i64>,
    rating: Option<f64>,
    members: usize,
}

fn utf16_key(name: &str) -> Vec<u8> {
    name.encode_utf16().flat_map(u16::to_be_bytes).collect()
}

fn digest(text: &str) -> bool {
    text.len() == 64 && text.bytes().all(|byte| byte.is_ascii_hexdigit())
}

fn open(path: &Path, write: bool) -> Result<Connection, SnapshotError> {
    if !write && !path.is_file() {
        return Err(SnapshotError::Input);
    }
    let connection = Connection::open_with_flags(
        path,
        if write {
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE
        } else {
            OpenFlags::SQLITE_OPEN_READ_ONLY
        },
    )?;
    connection.busy_timeout(Duration::from_millis(150))?;
    if write {
        connection.execute_batch("PRAGMA auto_vacuum=INCREMENTAL;")?;
    }
    Ok(connection)
}

pub fn save(path: &Path, scope: i64, encoded: &[u8]) -> Result<(), SnapshotError> {
    save_projection(path, scope, encoded, None)
}

pub fn save_projection(
    path: &Path,
    scope: i64,
    encoded: &[u8],
    search: Option<&[u8]>,
) -> Result<(), SnapshotError> {
    write_projection(path, scope, encoded, search, false)
}

pub(crate) fn save_explicit_projection(
    path: &Path,
    scope: i64,
    encoded: &[u8],
    search: &[u8],
) -> Result<(), SnapshotError> {
    write_projection(path, scope, encoded, Some(search), true)
}

fn write_projection(
    path: &Path,
    scope: i64,
    encoded: &[u8],
    search: Option<&[u8]>,
    explicit: bool,
) -> Result<(), SnapshotError> {
    let size = encoded.len().saturating_add(search.map_or(0, <[u8]>::len));
    if size > BUDGET as usize {
        return Err(SnapshotError::Input);
    }
    let incoming: Projection<'_> =
        serde_json::from_slice(encoded).map_err(|_| SnapshotError::Input)?;
    if incoming.groups.len() > MAX_GROUPS
        || !digest(incoming.rules)
        || !digest(incoming.fingerprint)
        || incoming
            .groups
            .iter()
            .any(|g| g.id.is_empty() || g.id.len() > 128 || g.kind > 4)
    {
        return Err(SnapshotError::Input);
    }
    // A double zero separates rows. A single zero separates the already
    // normalized fragments inside each row. Keep byte slices into the input.
    let blocks = search
        .map(|bytes| {
            let mut blocks = Vec::with_capacity(incoming.groups.len());
            let mut start = 0;
            let mut end = 0;
            while end + 1 < bytes.len() {
                if bytes[end] == 0 && bytes[end + 1] == 0 {
                    blocks.push(&bytes[start..end]);
                    end += 2;
                    start = end;
                    if blocks.len() > incoming.groups.len() {
                        return Err(SnapshotError::Input);
                    }
                } else {
                    end += 1;
                }
            }
            if !incoming.groups.is_empty() || !bytes.is_empty() {
                blocks.push(&bytes[start..]);
            }
            if blocks.len() != incoming.groups.len() {
                return Err(SnapshotError::Input);
            }
            Ok(blocks)
        })
        .transpose()?;
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    // Keep first-use schema creation in the same transaction as the rows so a
    // cold save does not commit and sync each table or index individually.
    tx.execute_batch(SCHEMA)?;
    if explicit
        && explicit_projection_blocked(
            &tx,
            scope,
            incoming.rules,
            Some((incoming.fingerprint, incoming.evidence.get().as_bytes())),
        )?
    {
        // A concurrent writer may already have enriched the projection.
        return Ok(());
    }
    tx.execute_batch(QUERY_SCHEMA)?;
    tx.execute_batch(POSTER_SCHEMA)?;
    let existing = tx
        .query_row(
            "SELECT 1 FROM catalogue WHERE scope=?1",
            [scope],
            |_| Ok(()),
        )
        .optional()?
        .is_some();
    // A compatible writer may have replaced a scope without updating these
    // tables. Reclaim those rows before reading or extending its projection.
    tx.execute_batch(
        "CREATE TEMP TABLE incoming_ids(id TEXT PRIMARY KEY) WITHOUT ROWID;
         CREATE TEMP TABLE changed_members(id TEXT PRIMARY KEY) WITHOUT ROWID;
         CREATE TEMP TABLE stale_posters AS
           SELECT p.scope FROM collection_poster_revision p
           WHERE NOT EXISTS(SELECT 1 FROM catalogue c WHERE c.scope=p.scope AND c.revision=p.revision);
         DELETE FROM collection_member WHERE scope IN(SELECT scope FROM stale_posters);
         DELETE FROM collection_poster WHERE scope IN(SELECT scope FROM stale_posters);
         DELETE FROM collection_poster_revision WHERE scope IN(SELECT scope FROM stale_posters);",
    )?;
    let posters = search.is_some()
        && !incoming.groups.is_empty()
        && incoming.groups.iter().all(|g| g.poster.is_some());
    let existing_posters = posters
        && tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM collection_poster_revision WHERE scope=?1)",
            [scope],
            |row| row.get::<_, bool>(0),
        )?;
    if !posters {
        remove_posters(&tx, scope)?;
    }
    {
        let mut remember = tx.prepare("INSERT INTO incoming_ids VALUES(?1)")?;
        let mut changed = tx.prepare("INSERT INTO changed_members VALUES(?1)")?;
        let mut upsert = tx.prepare(
            "INSERT INTO collection(scope,id,ordinal,name,kind,data) VALUES(?1,?2,?3,?4,?5,?6)
             ON CONFLICT(scope,id) DO UPDATE SET ordinal=excluded.ordinal,
                name=excluded.name,kind=excluded.kind,data=excluded.data
             WHERE collection.ordinal IS NOT excluded.ordinal
                OR collection.name IS NOT excluded.name OR collection.kind IS NOT excluded.kind
                OR collection.data IS NOT excluded.data",
        )?;
        for (ordinal, g) in incoming.groups.iter().enumerate() {
            if existing {
                remember.execute([g.id])?;
            }
            let updated = upsert.execute(params![
                scope,
                g.id,
                ordinal,
                g.name,
                g.kind,
                g.data.get().as_bytes()
            ])?;
            if existing_posters && updated != 0 {
                changed.execute([g.id])?;
            }
        }
    }
    if existing_posters {
        tx.execute(
            "INSERT OR IGNORE INTO changed_members
             SELECT id FROM collection WHERE scope=?1 AND id NOT IN(SELECT id FROM incoming_ids)",
            [scope],
        )?;
    }
    if existing {
        tx.execute(
            "DELETE FROM collection WHERE scope=?1 AND id NOT IN(SELECT id FROM incoming_ids)",
            [scope],
        )?;
    }
    // A downgraded writer can replace or evict a legacy projection without
    // knowing about the auxiliary tables. Reclaim those rows on the next save.
    tx.execute_batch(
        "DELETE FROM collection_query WHERE scope IN(
           SELECT q.scope FROM collection_query_revision q
           WHERE NOT EXISTS(SELECT 1 FROM catalogue c WHERE c.scope=q.scope AND c.revision=q.revision)
         );
         DELETE FROM collection_query_revision AS q
         WHERE NOT EXISTS(SELECT 1 FROM catalogue c WHERE c.scope=q.scope AND c.revision=q.revision);",
    )?;
    let evidence = incoming.evidence.get().as_bytes();
    tx.execute(
        "INSERT INTO catalogue VALUES(?1,?2,?3,lower(hex(randomblob(16))),unixepoch(),?4,?5,?6)
         ON CONFLICT(scope) DO UPDATE SET rules=excluded.rules,fingerprint=excluded.fingerprint,
           revision=excluded.revision,touched=excluded.touched,groups=excluded.groups,
           evidence=excluded.evidence,bytes=excluded.bytes",
        params![
            scope,
            incoming.rules,
            incoming.fingerprint,
            incoming.groups.len(),
            evidence,
            size
        ],
    )?;
    update_query_rows(&tx, scope, &incoming.groups, blocks.as_deref(), existing)?;
    if posters {
        update_posters(&tx, scope, &incoming.groups, existing_posters)?;
        // Create the secondary index in bulk on a new database.
        tx.execute_batch(
            "CREATE INDEX IF NOT EXISTS collection_member_order
             ON collection_member(scope,id,ordinal);",
        )?;
    }
    let victims = {
        let mut read = tx.prepare(
            "SELECT scope,bytes FROM catalogue ORDER BY (scope=?1) DESC,touched DESC,scope",
        )?;
        let mut bytes = 0i64;
        let mut victims = Vec::new();
        for (i, item) in read
            .query_map([scope], |row| {
                Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?))
            })?
            .enumerate()
        {
            let (id, size) = item?;
            bytes = bytes.saturating_add(size);
            if i >= 32 || bytes > BUDGET {
                victims.push(id);
            }
        }
        victims
    };
    for id in victims {
        remove_posters(&tx, id)?;
        tx.execute("DELETE FROM collection_query WHERE scope=?1", [id])?;
        tx.execute("DELETE FROM collection_query_revision WHERE scope=?1", [id])?;
        tx.execute("DELETE FROM collection WHERE scope=?1", [id])?;
        tx.execute("DELETE FROM catalogue WHERE scope=?1", [id])?;
    }
    // Create these once using SQLite's bulk index builder. Existing
    // databases maintain the same indexes while their rows change.
    tx.execute_batch(SECONDARY_INDEXES)?;
    tx.commit()?;
    // Bound reclamation work per save. Large evictions reclaim over later writes.
    let _ = db.execute_batch("PRAGMA incremental_vacuum(128);");
    Ok(())
}

pub(crate) fn can_build_explicit_projection(
    path: &Path,
    scope: i64,
    rules: &str,
) -> Result<bool, SnapshotError> {
    if !path.exists() {
        return Ok(true);
    }
    Ok(!explicit_projection_blocked(
        &open(path, false)?,
        scope,
        rules,
        None,
    )?)
}

fn explicit_projection_blocked(
    db: &Connection,
    scope: i64,
    rules: &str,
    current: Option<(&str, &[u8])>,
) -> rusqlite::Result<bool> {
    let (fingerprint, evidence) = current.unzip();
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM catalogue
         WHERE scope=?1 AND touched BETWEEN unixepoch()-7200 AND unixepoch()
           AND (coalesce(CAST(evidence AS TEXT)->>'nativeExplicit',0)<>1
                OR (rules=?2 AND fingerprint=?3 AND evidence=?4)))",
        params![scope, rules, fingerprint, evidence],
        |row| row.get(0),
    )
}

fn remove_posters(tx: &rusqlite::Transaction<'_>, scope: i64) -> rusqlite::Result<()> {
    tx.execute("DELETE FROM collection_member WHERE scope=?1", [scope])?;
    tx.execute("DELETE FROM collection_poster WHERE scope=?1", [scope])?;
    tx.execute(
        "DELETE FROM collection_poster_revision WHERE scope=?1",
        [scope],
    )?;
    Ok(())
}

fn update_posters(
    tx: &rusqlite::Transaction<'_>,
    scope: i64,
    groups: &[Group<'_>],
    existing: bool,
) -> rusqlite::Result<()> {
    let mut poster = tx.prepare(
        "INSERT INTO collection_poster VALUES(?1,?2,?3)
         ON CONFLICT(scope,id) DO UPDATE SET data=excluded.data
         WHERE collection_poster.data IS NOT excluded.data",
    )?;
    for group in groups {
        if let Some(data) = group.poster {
            poster.execute(params![scope, group.id, data.get()])?;
        }
    }
    if existing {
        tx.execute(
            "DELETE FROM collection_poster WHERE scope=?1
             AND id NOT IN(SELECT id FROM incoming_ids)",
            [scope],
        )?;
        tx.execute(
            "DELETE FROM collection_member WHERE scope=?1
             AND id IN(SELECT id FROM changed_members)",
            [scope],
        )?;
    }
    // The compatibility projection already carries member IDs in playback
    // order. Expand only changed groups after the first indexed save.
    let changes = if existing {
        "AND c.id IN(SELECT id FROM changed_members)"
    } else if groups
        .iter()
        .filter_map(|group| group.query.as_ref())
        .fold(0usize, |sum, row| sum.saturating_add(row.members))
        >= 16_384
    {
        "ORDER BY m.value"
    } else {
        ""
    };
    tx.execute(
        &format!(
            "INSERT INTO collection_member
         SELECT c.scope,m.value,c.id,m.key
         FROM collection c, json_each(CAST(c.data AS TEXT),'$[12]') m
         WHERE c.scope=?1 {changes}"
        ),
        [scope],
    )?;
    tx.execute(
        "INSERT OR REPLACE INTO collection_poster_revision
         SELECT scope,revision FROM catalogue WHERE scope=?1",
        [scope],
    )?;
    Ok(())
}

fn posters_ready(db: &Connection, scope: i64, revision: &str) -> rusqlite::Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM catalogue c
         JOIN collection_poster_revision p USING(scope,revision)
         JOIN collection_query_revision q USING(scope,revision)
         WHERE c.scope=?1 AND c.revision=?2)",
        params![scope, revision],
        |row| row.get(0),
    )
}

/// Apply a portable rename or title pin to a pinned projection. Membership, title
/// evidence and episode order come from the existing saved catalogue.
pub(crate) fn edit_collection_metadata(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    use serde_json::{Value, json};

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Edit<'a> {
        group: &'a str,
        old_rules: &'a str,
        rules: &'a str,
        fingerprint: &'a str,
        name: Option<&'a str>,
        title: Option<Value>,
        #[serde(default)]
        reset: bool,
        reset_pin: Option<&'a str>,
    }

    let request: Edit<'_> = serde_json::from_str(input).map_err(|_| SnapshotError::Input)?;
    let rename = request
        .name
        .map(crate::identification::strip_video_list_number);
    if [rename.is_some(), request.title.is_some(), request.reset]
        .into_iter()
        .filter(|operation| *operation)
        .count()
        != 1
        || request
            .name
            .is_some_and(|name| name.len() > 1024 || name.chars().any(char::is_control))
        || rename.is_some_and(str::is_empty)
    {
        return Ok(None);
    }
    if !digest(request.old_rules)
        || !digest(request.rules)
        || !digest(request.fingerprint)
        || request.old_rules == request.rules
        || request.group.is_empty()
        || request.group.len() > 128
        || request.group == "uncategorized"
        || !path.is_file()
    {
        return Ok(None);
    }
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if !posters_ready(&tx, scope, revision)? {
        return Ok(None);
    }
    let is_current = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM catalogue WHERE scope=?1 AND revision=?2 AND rules=?3 AND fingerprint=?4)",
        params![scope, revision, request.old_rules, request.fingerprint],
        |row| row.get::<_, bool>(0),
    )?;
    if !is_current {
        return Ok(None);
    }
    let Some((data, poster, search)) = tx
        .query_row(
            "SELECT c.data,p.data,q.search FROM collection c
         JOIN collection_poster p USING(scope,id)
         JOIN collection_query q USING(scope,id)
         WHERE c.scope=?1 AND c.id=?2",
            params![scope, request.group],
            |row| {
                Ok((
                    row.get::<_, Vec<u8>>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, Vec<u8>>(2)?,
                ))
            },
        )
        .optional()?
    else {
        return Ok(None);
    };
    let mut group: Vec<Value> = serde_json::from_slice(&data).map_err(|_| SnapshotError::Input)?;
    let mut preview: Vec<Value> =
        serde_json::from_str(&poster).map_err(|_| SnapshotError::Input)?;
    if group.len() < 13 || preview.len() < 8 {
        return Ok(None);
    }
    let previous = group[1]
        .as_str()
        .ok_or(SnapshotError::Input)?
        .to_lowercase();
    let old_search_len = search.len() as i64;
    let (name, search, mut evidence, year, rating, order_kind) = if let Some(name) = rename {
        // Preserve existing aliases and member search fragments byte for byte.
        let Some(suffix) = search.strip_prefix(previous.as_bytes()) else {
            return Ok(None);
        };
        if suffix.first() != Some(&b' ') {
            return Ok(None);
        }
        group[1] = json!(name);
        group[5] = json!(request.name);
        preview[0] = json!(name);
        preview[4] = json!(request.name);
        let folded = name.to_lowercase();
        (
            folded.clone(),
            [folded.as_bytes(), suffix].concat(),
            None,
            None,
            None,
            None,
        )
    } else if request.reset {
        if group[6] != request.reset_pin.unwrap_or(request.group) {
            return Ok(None);
        }
        let Some(member_start) = search.iter().position(|byte| *byte == 0) else {
            return Ok(None);
        };
        let evidence: Vec<u8> = tx.query_row(
            "SELECT evidence FROM catalogue WHERE scope=?1",
            [scope],
            |row| row.get(0),
        )?;
        let evidence: Value =
            serde_json::from_slice(&evidence).map_err(|_| SnapshotError::Input)?;
        if evidence["nativeExplicit"] == true {
            // The native rebuild recomputes the current family, including inherited pins.
            return Ok(None);
        }
        let recognized = group[10].as_u64().and_then(|index| {
            evidence["titles"]
                .as_array()?
                .get(usize::try_from(index).ok()?)
        });
        let source = group[7].as_str().ok_or(SnapshotError::Input)?;
        let source_kind = group[8].as_u64().ok_or(SnapshotError::Input)?;
        let source_year = group[9].as_i64();
        let manual = group[5].as_str();
        let name = crate::identification::strip_video_list_number(manual.unwrap_or(source));
        if name.is_empty() {
            return Ok(None);
        }
        let title = recognized
            .and_then(|record| record["title"].as_str())
            .unwrap_or_default();
        let year = recognized.and_then(|record| record["year"].as_i64());
        let rating = recognized.and_then(|record| record["rating"].as_f64());
        let query_kind = recognized.map_or(source_kind, |record| title_kind(record, source_kind));
        let caption = format!(
            "{name} {source}{} {title} {}",
            source_year.map_or_else(String::new, |year| format!(" {year}")),
            year.map_or_else(String::new, |year| year.to_string()),
        )
        .to_lowercase();
        let sort_name = crate::identification::strip_video_list_number(
            manual
                .or_else(|| recognized.and_then(|record| record["title"].as_str()))
                .unwrap_or(name),
        )
        .to_lowercase();
        group[1] = json!(name);
        group[2] = json!(source_kind);
        group[3] = json!(source_year);
        group[4] = Value::Null;
        group[6] = Value::Null;
        preview[..4].clone_from_slice(&group[1..5]);
        (
            sort_name,
            [caption.as_bytes(), &search[member_start..]].concat(),
            None,
            year.or(source_year),
            rating,
            Some(query_kind),
        )
    } else {
        let title = request.title.as_ref().ok_or(SnapshotError::Input)?;
        let provider = title["provider"].as_str().ok_or(SnapshotError::Input)?;
        let title_name = title["title"].as_str().ok_or(SnapshotError::Input)?;
        if !matches!(provider, "AniList" | "TMDB")
            || title["id"].as_str().is_none_or(str::is_empty)
            || title_name.is_empty()
            || title_name.len() > 1024
            || title_name.chars().any(char::is_control)
            || title.to_string().len() > 8192
        {
            return Ok(None);
        }
        let Some(member_start) = search.iter().position(|byte| *byte == 0) else {
            return Ok(None);
        };
        let previous_evidence: Vec<u8> = tx.query_row(
            "SELECT evidence FROM catalogue WHERE scope=?1",
            [scope],
            |row| row.get(0),
        )?;
        let mut evidence: Value =
            serde_json::from_slice(&previous_evidence).map_err(|_| SnapshotError::Input)?;
        let titles = evidence["titles"]
            .as_array_mut()
            .ok_or(SnapshotError::Input)?;
        let title_index = titles
            .iter()
            .position(|saved| saved == title)
            .unwrap_or_else(|| {
                let index = titles.len();
                titles.push(title.clone());
                index
            });
        let source_year = group[9].as_i64();
        let year = title["year"].as_i64().or(source_year);
        let kind = title_kind(title, group[8].as_u64().ok_or(SnapshotError::Input)?);
        let name =
            crate::identification::strip_video_list_number(group[5].as_str().unwrap_or(title_name))
                .to_owned();
        if name.is_empty() {
            return Ok(None);
        }
        let source = group[7].as_str().ok_or(SnapshotError::Input)?;
        let source_year = source_year.map_or_else(String::new, |year| format!(" {year}"));
        let title_year = title["year"]
            .as_i64()
            .map_or_else(String::new, |year| year.to_string());
        let caption =
            format!("{name} {source}{source_year} {title_name} {title_year}").to_lowercase();
        group[1] = json!(name);
        group[2] = json!(kind);
        group[3] = json!(year);
        group[4] = json!(title_index);
        group[6] = json!(request.group);
        preview[0] = json!(name);
        preview[1] = json!(kind);
        preview[2] = json!(year);
        preview[3] = json!(title_index);
        let updated_evidence = serde_json::to_vec(&evidence).map_err(|_| SnapshotError::Input)?;
        let bytes = updated_evidence.len() as i64 - previous_evidence.len() as i64;
        (
            name.to_lowercase(),
            [caption.as_bytes(), &search[member_start..]].concat(),
            Some((updated_evidence, bytes)),
            year,
            title["rating"].as_f64(),
            Some(kind),
        )
    };
    // Keep the original manual rule alongside an in-place Flutter edit.
    let original_evidence: Vec<u8> = tx.query_row(
        "SELECT evidence FROM catalogue WHERE scope=?1",
        [scope],
        |row| row.get(0),
    )?;
    let mut provenance: Value = serde_json::from_slice(
        evidence
            .as_ref()
            .map_or(original_evidence.as_slice(), |(bytes, _)| bytes.as_slice()),
    )
    .map_err(|_| SnapshotError::Input)?;
    if let Some(edits) = provenance["edits"].as_object_mut() {
        let (kind, target) = if rename.is_some() {
            ("name", request.group)
        } else {
            ("title", request.reset_pin.unwrap_or(request.group))
        };
        let key = format!(
            "video-catalogue-{kind}:{:x}",
            Sha256::digest(format!("{scope}:{target}"))
        );
        if let Some(value) = request.name.map(|name| json!(name)).or(request.title) {
            edits.insert(key, value);
        } else {
            edits.remove(&key);
        }
        let bytes = serde_json::to_vec(&provenance).map_err(|_| SnapshotError::Input)?;
        let change = bytes.len() as i64 - original_evidence.len() as i64;
        evidence = Some((bytes, change));
    }
    let updated_group = serde_json::to_vec(&group).map_err(|_| SnapshotError::Input)?;
    let updated_poster = serde_json::to_string(&preview).map_err(|_| SnapshotError::Input)?;
    let increment = updated_group.len() as i64 - data.len() as i64 + updated_poster.len() as i64
        - poster.len() as i64
        + search.len() as i64
        - old_search_len
        + evidence.as_ref().map_or(0, |(_, change)| *change);
    let updated: Option<String> = tx
        .query_row(
            "UPDATE catalogue SET rules=?2,revision=lower(hex(randomblob(16))),touched=unixepoch(),
             bytes=max(0,bytes+?3) WHERE scope=?1 AND bytes+?3<=?4 RETURNING revision",
            params![scope, request.rules, increment, BUDGET],
            |row| row.get(0),
        )
        .optional()?;
    let Some(updated) = updated else {
        return Ok(None);
    };
    tx.execute(
        "UPDATE collection SET name=?3,data=?4,kind=coalesce(?5,kind) WHERE scope=?1 AND id=?2",
        params![
            scope,
            request.group,
            group[1].as_str(),
            updated_group,
            order_kind.and_then(|_| group[2].as_u64())
        ],
    )?;
    tx.execute(
        "UPDATE collection_poster SET data=?3 WHERE scope=?1 AND id=?2",
        params![scope, request.group, updated_poster],
    )?;
    tx.execute(
        "UPDATE collection_query SET name=?3,search=?4,kind=coalesce(?5,kind),
          year=CASE WHEN ?5 IS NULL THEN year ELSE ?6 END,
          rating=CASE WHEN ?5 IS NULL THEN rating ELSE ?7 END
         WHERE scope=?1 AND id=?2",
        params![
            scope,
            request.group,
            utf16_key(&name),
            search,
            order_kind,
            year,
            rating
        ],
    )?;
    if let Some((evidence, _)) = evidence {
        tx.execute(
            "UPDATE catalogue SET evidence=?2 WHERE scope=?1",
            params![scope, evidence],
        )?;
    }
    tx.execute(
        "UPDATE collection_poster_revision SET revision=?2 WHERE scope=?1",
        params![scope, updated],
    )?;
    tx.execute(
        "UPDATE collection_query_revision SET revision=?2 WHERE scope=?1",
        params![scope, updated],
    )?;
    tx.commit()?;
    Ok(Some(json!({"revision":updated}).to_string().into_bytes()))
}

pub(crate) fn title_kind(title: &serde_json::Value, fallback: u64) -> u64 {
    if title["provider"] == "AniList" {
        0
    } else if title["genres"].as_array().is_some_and(|genres| {
        genres.iter().any(|genre| {
            genre
                .as_str()
                .is_some_and(|value| value.eq_ignore_ascii_case("documentary"))
        })
    }) {
        3
    } else {
        match title["format"].as_str() {
            Some("TV series") => 1,
            Some("Film") => 2,
            _ => fallback,
        }
    }
}

/// Return a page of resolved media IDs or its owning collection, using the
/// same revision as the poster window. Existing playback policy stays in the host.
pub fn members(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    #[derive(Deserialize)]
    struct Request {
        media: Option<String>,
        media_ids: Option<Vec<String>>,
        group: Option<String>,
        #[serde(default)]
        offset: usize,
        #[serde(default)]
        limit: usize,
    }
    let request: Request = serde_json::from_str(input).map_err(|_| SnapshotError::Input)?;
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    if !posters_ready(&tx, scope, revision)? {
        return Ok(None);
    }
    if let Some(ids) = request.media_ids {
        if request.media.is_some()
            || request.group.is_some()
            || ids.len() > 128
            || ids.iter().any(|id| id.is_empty() || id.len() > 128)
        {
            return Ok(None);
        }
        let mut lookup =
            tx.prepare("SELECT id FROM collection_member WHERE scope=?1 AND media=?2")?;
        let mut groups = std::collections::BTreeMap::new();
        for id in ids {
            if let Some(group) = lookup
                .query_row(params![scope, id], |row| row.get::<_, String>(0))
                .optional()?
            {
                groups.insert(id, group);
            }
        }
        return serde_json::to_vec(&groups)
            .map(Some)
            .map_err(|_| SnapshotError::Input);
    }
    let value = match (request.media, request.group) {
        (Some(media), None) if media.len() <= 128 => {
            let group = tx
                .query_row(
                    "SELECT id FROM collection_member WHERE scope=?1 AND media=?2",
                    params![scope, media],
                    |row| row.get::<_, String>(0),
                )
                .optional()?;
            serde_json::to_vec(&group)
        }
        (None, Some(group))
            if group.len() <= 128 && request.limit <= 128 && request.offset <= MAX_GROUPS =>
        {
            let mut stmt = tx.prepare(
                "SELECT media FROM collection_member
                 WHERE scope=?1 AND id=?2 AND ordinal>=?3
                 ORDER BY ordinal LIMIT ?4",
            )?;
            let ids = stmt
                .query_map(
                    params![scope, group, request.offset, request.limit],
                    |row| row.get::<_, String>(0),
                )?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            serde_json::to_vec(&ids)
        }
        _ => return Ok(None),
    };
    value.map(Some).map_err(|_| SnapshotError::Input)
}

// The compatibility member tuple. The native readers only decode fields that
// affect playback and provider matching.
#[derive(Deserialize)]
struct StoredMember<'a>(
    #[serde(borrow)] Cow<'a, str>,
    IgnoredAny,
    IgnoredAny,
    IgnoredAny,
    IgnoredAny,
    IgnoredAny,
    Option<i64>,
    Option<i64>,
    IgnoredAny,
    #[serde(borrow)] Option<Cow<'a, str>>,
    Option<usize>,
);

/// Resolve playback order from the catalogue projection. Older projections
/// without edition keys retain the compatibility path for ambiguous editions.
pub fn playback_queue(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    #[derive(Deserialize)]
    struct Capture {
        media: String,
        repository: PathBuf,
        publication_revision: Option<i64>,
    }

    #[derive(Deserialize)]
    struct Selection {
        #[serde(flatten)]
        capture: Capture,
        expected_order: String,
    }

    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Request<'a> {
        Id(#[serde(borrow)] Cow<'a, str>),
        Capture(Capture),
        Exact { selection: Selection },
    }

    let request: Request<'_> = serde_json::from_str(input).map_err(|_| SnapshotError::Input)?;
    let (media, repository, expected_order) = match request {
        Request::Id(media) => (media, None, None),
        Request::Capture(capture) => (
            Cow::Owned(capture.media),
            Some((capture.repository, capture.publication_revision)),
            None,
        ),
        Request::Exact {
            selection:
                Selection {
                    capture,
                    expected_order,
                },
        } => (
            Cow::Owned(capture.media),
            Some((capture.repository, capture.publication_revision)),
            Some(expected_order),
        ),
    };
    let media = media.as_ref();
    let respond = |selected, queue: &[&str]| {
        if let Some(expected_order) = expected_order.as_deref() {
            let mut hash = Sha256::new();
            for id in queue {
                hash.update(serde_json::to_vec(id).map_err(|_| SnapshotError::Input)?);
            }
            if format!("{:x}", hash.finalize()) != expected_order {
                return Ok(None);
            }
        }
        if let Some((repository, expected)) = repository.as_ref() {
            let Some(info) = crate::music_repository::queue::capture_ordered(
                repository, scope, queue, selected, *expected,
            )?
            else {
                return Ok(None);
            };
            serde_json::to_vec(&info)
        } else {
            serde_json::to_vec(&(selected, queue))
        }
        .map(Some)
        .map_err(|_| SnapshotError::Input)
    };
    if media.is_empty() || media.len() > 128 {
        return Ok(None);
    }
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    if !posters_ready(&tx, scope, revision)? {
        return Ok(None);
    }
    let row: Option<(String, Vec<u8>)> = tx
        .query_row(
            "SELECT m.id,g.data FROM collection_member m JOIN collection g USING(scope,id)
             WHERE m.scope=?1 AND m.media=?2",
            params![scope, media],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?;
    let Some((id, row)) = row else {
        return Ok(None);
    };
    if id == "uncategorized" {
        return respond(0, &[media]);
    }
    let columns: Vec<&RawValue> = serde_json::from_slice(&row).map_err(|_| SnapshotError::Input)?;
    let members = columns.get(11).ok_or(SnapshotError::Input)?;
    let order = columns.get(12).ok_or(SnapshotError::Input)?;

    let members: Vec<StoredMember<'_>> =
        serde_json::from_str(members.get()).map_err(|_| SnapshotError::Input)?;
    let order: Vec<Cow<'_, str>> =
        serde_json::from_str(order.get()).map_err(|_| SnapshotError::Input)?;
    if order.len() != members.len() || order.len() > MAX_GROUPS {
        return Ok(None);
    }
    let Some(selected) = members.iter().find(|member| member.0 == media) else {
        return Ok(None);
    };
    #[derive(Deserialize)]
    struct Scope<'a>(
        #[serde(borrow)] Cow<'a, str>,
        #[serde(borrow)] Cow<'a, str>,
        #[serde(borrow)] Option<Cow<'a, str>>,
        #[serde(borrow)] Option<Cow<'a, str>>,
    );

    let scopes: Option<Vec<Scope<'_>>> = columns
        .get(13)
        .map(|row| serde_json::from_str(row.get()))
        .transpose()
        .map_err(|_| SnapshotError::Input)?;
    let scopes: std::collections::HashMap<_, _> = scopes
        .iter()
        .flatten()
        .map(|scope| (scope.0.as_ref(), scope))
        .collect();
    let edition = selected.9.as_deref();
    let selected_scope = edition.and_then(|_| scopes.get(media));
    if selected_scope.is_none()
        && (edition == Some("Films") || (edition.is_some() && selected.10.is_some()))
    {
        return Ok(None);
    }
    let mut members: std::collections::HashMap<_, _> = members
        .iter()
        .map(|member| {
            let matches = if let Some(selected) = selected_scope {
                scopes.get(member.0.as_ref()).is_some_and(|candidate| {
                    if selected.1 != candidate.1 {
                        return false;
                    }
                    if let Some(family) = selected.2.as_deref() {
                        candidate.2.as_deref() == Some(family)
                    } else {
                        selected
                            .3
                            .as_deref()
                            .is_none_or(|film| candidate.3.as_deref() == Some(film))
                    }
                })
            } else {
                member.9.as_deref() == edition
            };
            (member.0.as_ref(), matches)
        })
        .collect();
    if members.len() != order.len() {
        return Ok(None);
    }
    let mut queue = Vec::new();
    let mut selected = None;
    for id in &order {
        if members.remove(id.as_ref()).ok_or(SnapshotError::Input)? {
            if id == media {
                selected = Some(queue.len());
            }
            queue.push(id.as_ref());
        }
    }
    let Some(selected) = selected else {
        return Ok(None);
    };
    respond(selected, &queue)
}

/// Compact local evidence for the existing provider matcher. The compatibility
/// row remains the source of truth, including when opening a Phase 8 cache.
pub fn match_evidence(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    let id: String = serde_json::from_str(input).map_err(|_| SnapshotError::Input)?;
    if id.is_empty() || id.len() > 128 {
        return Ok(None);
    }
    let Some(row) = group(path, scope, revision, &id)? else {
        return Ok(None);
    };
    let fields: Vec<&RawValue> = serde_json::from_slice(&row).map_err(|_| SnapshotError::Input)?;
    let [_, _, _, _, _, _, _, name, kind, year, _, members, ..] = fields.as_slice() else {
        return Ok(None);
    };
    let members: Vec<StoredMember<'_>> =
        serde_json::from_str(members.get()).map_err(|_| SnapshotError::Input)?;
    let singleton = match members.as_slice() {
        [member] => Some(member.0.as_ref()),
        _ => None,
    };
    let mut has_episodes = false;
    let mut explicitly_film = true;
    let mut has_regular = false;
    let mut max_episode = None;
    for member in &members {
        has_episodes |= member.6.is_some() || member.7.is_some();
        explicitly_film &= member.9.as_deref() == Some("Films");
        has_regular |= member.9.is_none();
        max_episode = max_episode.max(Some(member.7.unwrap_or(1)));
    }
    serde_json::to_vec(&(
        id,
        name,
        kind,
        year,
        members.len(),
        singleton,
        u8::from(has_episodes),
        u8::from(explicitly_film),
        u8::from(has_regular),
        max_episode,
    ))
    .map(Some)
    .map_err(|_| SnapshotError::Input)
}

/// One read-only connection with private, disposable playback aggregates.
pub struct CatalogueReader {
    db: Connection,
    scope: i64,
    revision: String,
    seeded: bool,
}

impl CatalogueReader {
    pub fn open(path: &Path, scope: i64, revision: &str) -> Result<Option<Self>, SnapshotError> {
        let db = open(path, false)?;
        if !posters_ready(&db, scope, revision)? {
            return Ok(None);
        }
        db.execute_batch(
            "CREATE TEMP TABLE activity_media(
                media TEXT PRIMARY KEY,id TEXT NOT NULL,
                watched INT NOT NULL CHECK(watched IN (0,1)),
                played REAL NOT NULL CHECK(played BETWEEN 0 AND 1)
             ) WITHOUT ROWID;
             CREATE TEMP TABLE activity(id TEXT PRIMARY KEY,watched INT,played REAL) WITHOUT ROWID;
             CREATE TEMP TABLE activity_delta(
                media TEXT PRIMARY KEY,id TEXT NOT NULL,watched INT,played REAL
             ) WITHOUT ROWID;
             CREATE TEMP TABLE activity_groups(id TEXT PRIMARY KEY) WITHOUT ROWID;",
        )?;
        Ok(Some(Self {
            db,
            scope,
            revision: revision.to_owned(),
            seeded: false,
        }))
    }

    pub fn page(&mut self, input: &str) -> Result<Option<Vec<u8>>, SnapshotError> {
        let request: Selection = serde_json::from_str(input).map_err(|_| SnapshotError::Input)?;
        let Some(order) = request.poster_order() else {
            return Ok(None);
        };
        let scope = self.scope;
        let tx = self.db.transaction()?;
        if !posters_ready(&tx, scope, &self.revision)? {
            return Ok(None);
        }
        if let Some(delta) = request.activity {
            if self.seeded {
                apply_activity(&tx, scope, delta.get())?;
            } else {
                tx.execute(
                    "INSERT INTO activity_media
                     SELECT m.media,m.id,json_extract(j.value,'$[1]'),json_extract(j.value,'$[0]')
                     FROM json_each(?2) j CROSS JOIN collection_member m
                     ON m.scope=?1 AND m.media=j.key WHERE j.type='array'",
                    params![scope, delta.get()],
                )?;
                tx.execute_batch("CREATE INDEX activity_media_group ON activity_media(id)")?;
                tx.execute(
                    "INSERT INTO activity SELECT id,SUM(watched),SUM(played)
                     FROM activity_media GROUP BY id",
                    [],
                )?;
            }
        }
        let page = poster_page(&tx, scope, &request, order, true)?;
        tx.commit()?;
        self.seeded |= request.activity.is_some();
        Ok(Some(page))
    }
}

fn apply_activity(tx: &rusqlite::Transaction<'_>, scope: i64, delta: &str) -> rusqlite::Result<()> {
    let changed = tx.execute(
        "INSERT INTO activity_delta
         SELECT m.media,m.id,json_extract(j.value,'$[1]'),json_extract(j.value,'$[0]')
         FROM json_each(?2) j CROSS JOIN collection_member m ON m.scope=?1 AND m.media=j.key",
        params![scope, delta],
    )?;
    if changed != 0 {
        tx.execute_batch(
            "INSERT INTO activity_groups SELECT DISTINCT id FROM activity_delta;
             DELETE FROM activity_media WHERE media IN(SELECT media FROM activity_delta);
             INSERT INTO activity_media
             SELECT media,id,watched,played FROM activity_delta WHERE played IS NOT NULL;
             DELETE FROM activity WHERE id IN(SELECT id FROM activity_groups);
             INSERT INTO activity
             SELECT m.id,SUM(m.watched),SUM(m.played) FROM activity_groups g
             CROSS JOIN activity_media m ON m.id=g.id GROUP BY m.id;
             DELETE FROM activity_delta;
             DELETE FROM activity_groups;",
        )?;
    }
    Ok(())
}

/// Each result includes only its stored poster, sparse playback aggregates,
/// and counts. No collection detail blob is read by this query.
pub fn posters(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    let request: Selection = serde_json::from_str(input).map_err(|_| SnapshotError::Input)?;
    let Some(order) = request.poster_order() else {
        return Ok(None);
    };
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    if !posters_ready(&tx, scope, revision)? {
        return Ok(None);
    }
    poster_page(&tx, scope, &request, order, false).map(Some)
}

fn poster_page(
    tx: &rusqlite::Transaction<'_>,
    scope: i64,
    request: &Selection<'_>,
    order: &str,
    indexed: bool,
) -> Result<Vec<u8>, SnapshotError> {
    let filter = request.filter();
    let total = request.count(tx, scope, &filter)?;
    let progress = request.progress.map_or("{}", RawValue::get);
    let played = request.watched.map_or("[]", RawValue::get);
    let activity = if indexed {
        ""
    } else {
        "playback AS (
           SELECT m.id, 0 AS watched, CAST(j.value AS REAL) AS played
           FROM json_each(?6) j CROSS JOIN collection_member m ON m.scope=?1 AND m.media=j.key
           UNION ALL
           SELECT m.id, 1 AS watched, 0.0 AS played
           FROM json_each(?7) j CROSS JOIN collection_member m ON m.scope=?1 AND m.media=j.value
         ),
         activity AS MATERIALIZED (
           SELECT id, SUM(watched) AS watched, SUM(played) AS played
           FROM playback GROUP BY id
         ),"
    };
    // Progress sorts depend on joined activity. Static orders only need
    // activity for the selected window, and can walk the collection indexes.
    let (ranking, result) = if matches!(request.sort.as_str(), "progress" | "unwatched") {
        (
            format!(
                "SELECT q.scope,q.id,q.name,q.members,q.newest,q.oldest,q.year,q.rating,
                        COALESCE(a.watched,0) AS watched,
                        COALESCE(a.played / NULLIF(q.members,0),0.0) AS fraction
                 FROM (SELECT * {filter}) q LEFT JOIN activity a USING(id)
                 ORDER BY {order} LIMIT ?4 OFFSET ?5"
            ),
            "SELECT id,members,watched,fraction,
                    (SELECT data FROM collection_poster p WHERE p.scope=r.scope AND p.id=r.id)
             FROM ranked r",
        )
    } else {
        (
            format!(
                "SELECT scope,id,name,members,newest,oldest,year,rating
                 {filter} ORDER BY {order} LIMIT ?4 OFFSET ?5"
            ),
            "SELECT r.id,r.members,COALESCE(a.watched,0) AS watched,
                    COALESCE(a.played / NULLIF(r.members,0),0.0) AS fraction,
                    (SELECT data FROM collection_poster p WHERE p.scope=r.scope AND p.id=r.id)
             FROM ranked r LEFT JOIN activity a USING(id)",
        )
    };
    let mut stmt = tx.prepare_cached(&format!(
        "WITH {activity} ranked AS MATERIALIZED ({ranking})
         {result} WHERE ?2 IS ?2 AND ?3 IS ?3 AND ?6 IS ?6 AND ?7 IS ?7
         ORDER BY {order}"
    ))?;
    let rows = stmt
        .query_map(
            params![
                scope,
                request.kind,
                request.text,
                request.limit,
                request.offset,
                progress,
                played
            ],
            |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, usize>(1)?,
                    row.get::<_, usize>(2)?,
                    row.get::<_, f64>(3)?,
                    row.get::<_, String>(4)?,
                ))
            },
        )?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut output = Vec::with_capacity(rows.len());
    for (id, members, watched, fraction, data) in rows {
        let data: Box<RawValue> = serde_json::from_str(&data).map_err(|_| SnapshotError::Input)?;
        output.push((id, members, watched, fraction, data));
    }
    serde_json::to_vec(&(total, output)).map_err(|_| SnapshotError::Input)
}

fn update_query_rows(
    tx: &rusqlite::Transaction<'_>,
    scope: i64,
    groups: &[Group<'_>],
    blocks: Option<&[&[u8]]>,
    existing: bool,
) -> rusqlite::Result<()> {
    if groups.iter().enumerate().any(|(index, group)| {
        group.id != "uncategorized"
            && !group.query.as_ref().is_some_and(|row| {
                row.kind <= 4
                    && blocks.map_or_else(
                        || {
                            row.search
                                .as_ref()
                                .is_some_and(|lines| lines.iter().all(|text| !text.contains('\0')))
                        },
                        |blocks| !blocks[index].is_empty(),
                    )
            })
    }) {
        tx.execute("DELETE FROM collection_query WHERE scope=?1", [scope])?;
        tx.execute(
            "DELETE FROM collection_query_revision WHERE scope=?1",
            [scope],
        )?;
        return Ok(());
    }
    let mut upsert = tx.prepare(
        "INSERT INTO collection_query VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)
         ON CONFLICT(scope,id) DO UPDATE SET name=excluded.name,kind=excluded.kind,
           search=excluded.search,newest=excluded.newest,oldest=excluded.oldest,
           year=excluded.year,rating=excluded.rating,members=excluded.members
         WHERE collection_query.name IS NOT excluded.name
           OR collection_query.kind IS NOT excluded.kind
           OR collection_query.search IS NOT excluded.search
           OR collection_query.newest IS NOT excluded.newest
           OR collection_query.oldest IS NOT excluded.oldest
           OR collection_query.year IS NOT excluded.year
           OR collection_query.rating IS NOT excluded.rating
           OR collection_query.members IS NOT excluded.members",
    )?;
    for (index, group) in groups
        .iter()
        .enumerate()
        .filter(|(_, g)| g.id != "uncategorized")
    {
        if let Some(row) = &group.query {
            let search = blocks.map_or_else(
                || {
                    Cow::Owned(
                        row.search
                            .as_deref()
                            .unwrap_or_default()
                            .join("\0")
                            .into_bytes(),
                    )
                },
                |blocks| Cow::Borrowed(blocks[index]),
            );
            upsert.execute(params![
                scope,
                group.id,
                utf16_key(&row.name),
                row.kind,
                search.as_ref(),
                row.newest,
                row.oldest,
                row.year,
                row.rating,
                row.members
            ])?;
        }
    }
    if existing {
        tx.execute(
            "DELETE FROM collection_query WHERE scope=?1 AND
             (id='uncategorized' OR id NOT IN(SELECT id FROM incoming_ids))",
            [scope],
        )?;
    }
    tx.execute(
        "INSERT OR REPLACE INTO collection_query_revision
         SELECT scope,revision FROM catalogue WHERE scope=?1",
        [scope],
    )?;
    Ok(())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Selection<'a> {
    text: String,
    sort: String,
    kind: Option<u8>,
    offset: usize,
    limit: usize,
    #[serde(borrow)]
    progress: Option<&'a RawValue>,
    #[serde(borrow)]
    watched: Option<&'a RawValue>,
    #[serde(borrow)]
    activity: Option<&'a RawValue>,
}

impl Selection<'_> {
    fn poster_order(&self) -> Option<&'static str> {
        if !self.valid(64) {
            return None;
        }
        match self.sort.as_str() {
            "progress" => Some("fraction DESC,name,id"),
            "unwatched" => Some("fraction ASC,name,id"),
            sort => static_order(sort),
        }
    }

    fn valid(&self, maximum: usize) -> bool {
        self.limit <= maximum
            && self.offset <= MAX_GROUPS
            && self.kind.is_none_or(|kind| kind <= 4)
            && self.text.len() <= 16 * 1024
            && !self.text.contains('\0')
    }

    fn filter(&self) -> String {
        let mut filter = String::from("FROM collection_query WHERE scope=?1");
        if self.kind.is_some() {
            filter.push_str(" AND kind=?2");
        }
        if !self.text.is_empty() {
            filter.push_str(" AND instr(search,CAST(?3 AS BLOB))>0");
        }
        filter
    }

    fn count(&self, db: &Connection, scope: i64, filter: &str) -> rusqlite::Result<Option<usize>> {
        if self.offset > 0 {
            return Ok(None);
        }
        let mut count = db.prepare_cached(&format!(
            "SELECT count(*) {filter} AND ?2 IS ?2 AND ?3 IS ?3"
        ))?;
        count
            .query_row(params![scope, self.kind, self.text], |row| row.get(0))
            .map(Some)
    }
}

fn static_order(sort: &str) -> Option<&'static str> {
    Some(match sort {
        "title" => "name,id",
        "reverseTitle" => "name DESC,id",
        "newest" => "newest DESC,name,id",
        "oldest" => "oldest ASC NULLS LAST,name,id",
        "year" => "year DESC NULLS LAST,name,id",
        "earliestYear" => "year ASC NULLS LAST,name,id",
        "rating" => "rating DESC NULLS LAST,name,id",
        "largest" => "members DESC,name,id",
        _ => return None,
    })
}

/// Read IDs only. Search fragments remain separate so a match cannot span
/// two different member filenames. The host supplies normalized text.
pub fn select(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    select_rows(path, scope, revision, input, false)
}

pub fn window(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    select_rows(path, scope, revision, input, true)
}

fn select_rows(
    path: &Path,
    scope: i64,
    revision: &str,
    input: &str,
    window: bool,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    let request: Selection = serde_json::from_str(input).map_err(|_| SnapshotError::Input)?;
    if revision.len() != 32 || !request.valid(if window { 64 } else { MAX_GROUPS }) {
        return Ok(None);
    }
    let Some(order) = static_order(&request.sort) else {
        return Ok(None);
    };
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    let ready = tx
        .query_row(
            "SELECT 1 FROM catalogue c JOIN collection_query_revision q USING(scope,revision)
         WHERE c.scope=?1 AND c.revision=?2",
            params![scope, revision],
            |_| Ok(()),
        )
        .optional()?
        .is_some();
    if !ready {
        return Ok(None);
    }
    let filter = request.filter();
    let mut stmt = tx.prepare(&format!(
        "SELECT id {filter} ORDER BY {order} LIMIT ?4 OFFSET ?5"
    ))?;
    let ids = stmt
        .query_map(
            params![
                scope,
                request.kind,
                request.text,
                request.limit,
                request.offset
            ],
            |row| row.get::<_, String>(0),
        )?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let result = if window {
        let total = request.count(&tx, scope, &filter)?;
        serde_json::to_vec(&(total, ids))
    } else {
        serde_json::to_vec(&ids)
    };
    result.map(Some).map_err(|_| SnapshotError::Input)
}

/// Load one collection by its indexed ID, including members and editions.
pub fn group(
    path: &Path,
    scope: i64,
    revision: &str,
    id: &str,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    if revision.len() != 32 || id.is_empty() || id.len() > 128 {
        return Ok(None);
    }
    let db = open(path, false)?;
    Ok(db
        .query_row(
            "SELECT g.data FROM collection g JOIN catalogue c USING(scope)
         WHERE g.scope=?1 AND c.revision=?2 AND g.id=?3",
            params![scope, revision, id],
            |row| row.get(0),
        )
        .optional()?)
}

pub fn exists(path: &Path, scope: i64, rules: &str) -> Result<bool, SnapshotError> {
    let db = open(path, false)?;
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM catalogue
         WHERE scope=?1 AND rules=?2 AND touched BETWEEN unixepoch()-7200 AND unixepoch())",
        params![scope, rules],
        |row| row.get(0),
    )?)
}

/// Open the current projection for these exact rules. The two-hour reuse
/// window applies to automatic provider evidence, while original data lives
/// in the separate Library and metadata stores.
pub(crate) fn projection_revision(
    path: &Path,
    scope: i64,
    rules: &str,
) -> Result<Option<String>, SnapshotError> {
    if !path.is_file() {
        return Ok(None);
    }
    let db = open(path, false)?;
    Ok(db
        .query_row(
            "SELECT revision FROM catalogue WHERE scope=?1 AND rules=?2
         AND touched BETWEEN unixepoch()-7200 AND unixepoch()",
            params![scope, rules],
            |row| row.get(0),
        )
        .optional()?)
}

pub(crate) fn stored_projection_revision(
    path: &Path,
    scope: i64,
    rules: &str,
) -> Result<Option<String>, SnapshotError> {
    if !path.is_file() {
        return Ok(None);
    }
    Ok(open(path, false)?
        .query_row(
            "SELECT revision FROM catalogue WHERE scope=?1 AND rules=?2",
            params![scope, rules],
            |row| row.get(0),
        )
        .optional()?)
}

pub(crate) fn member_count(
    path: &Path,
    scope: i64,
    revision: &str,
    group: &str,
) -> Result<Option<i64>, SnapshotError> {
    let db = open(path, false)?;
    Ok(db
        .query_row(
            "SELECT q.members FROM collection_query q JOIN catalogue c USING(scope)
         WHERE q.scope=?1 AND c.revision=?2 AND q.id=?3",
            params![scope, revision, group],
            |row| row.get(0),
        )
        .optional()?)
}

pub(crate) fn installed_projection(
    path: &Path,
    scope: i64,
) -> Result<Option<(String, String)>, SnapshotError> {
    if !path.is_file() {
        return Ok(None);
    }
    let db = open(path, false)?;
    Ok(db
        .query_row(
            "SELECT revision,fingerprint FROM catalogue WHERE scope=?1
         AND coalesce(CAST(evidence AS TEXT)->>'nativeExplicit',0)=1
         AND coalesce(CAST(evidence AS TEXT)->>'mixed',0)=1",
            [scope],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?)
}

pub(crate) fn portable_edit_key(key: &str) -> bool {
    key.split_once(':').is_some_and(|(kind, id)| {
        matches!(
            kind,
            "video-catalogue-video"
                | "video-catalogue-merge"
                | "video-catalogue-name"
                | "video-catalogue-title"
        ) && id.len() == 64
            && id
                .bytes()
                .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
    })
}

pub(crate) fn inherited_projection(
    path: &Path,
    scope: i64,
) -> Result<Option<(String, String)>, SnapshotError> {
    if !path.is_file() {
        return Ok(None);
    }
    let db = open(path, false)?;
    Ok(db.query_row(
        "SELECT revision,fingerprint FROM catalogue WHERE scope=?1 AND CAST(evidence AS TEXT)->>'mixed'=1",
        [scope], |row| Ok((row.get(0)?, row.get(1)?)),
    ).optional()?)
}

/// Current Flutter projections carry the source edits. Older caches retain
/// explicit labels, pins and resolved membership for moves and merges.
pub(crate) fn inherited_edits(
    path: &Path,
    scope: i64,
    revision: &str,
) -> Result<serde_json::Value, SnapshotError> {
    use serde_json::{Map, Value};
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    let evidence: Vec<u8> = tx.query_row(
        "SELECT evidence FROM catalogue WHERE scope=?1 AND revision=?2",
        params![scope, revision],
        |row| row.get(0),
    )?;
    let evidence: Value = serde_json::from_slice(&evidence).map_err(|_| SnapshotError::Input)?;
    if let Some(edits) = evidence.get("edits").filter(|edits| edits.is_object()) {
        return Ok(
            serde_json::json!({"exact":true,"edits":edits,"pins":evidence["pins"].as_object().cloned().unwrap_or_default()}),
        );
    }
    let mut edits = Map::new();
    let mut put = |kind: &str, id: &str, value: Value| {
        edits.insert(
            format!("video-catalogue-{kind}:{:x}", Sha256::digest(id)),
            value,
        );
    };
    let mut statement =
        tx.prepare("SELECT id,data FROM collection WHERE scope=?1 ORDER BY ordinal")?;
    let mut rows = statement.query([scope])?;
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        let body: Vec<u8> = row.get(1)?;
        let group: Value = serde_json::from_slice(&body).map_err(|_| SnapshotError::Input)?;
        let source = format!("{scope}:{}", group[6].as_str().unwrap_or(&id));
        if group[5].is_string() {
            put("name", &source, group[5].clone());
        }
        if let Some(title) = group[4]
            .as_u64()
            .and_then(|index| evidence["titles"].get(index as usize))
        {
            put("title", &source, title.clone());
        }
        if let Some(members) = group[11].as_array() {
            for member in members {
                // ponytail: Older Flutter caches do not identify the reason for a
                // move, so keep the resolved destination until exact edits exist.
                if let Some(media) = member[0].as_str()
                    && (member[2].as_str().is_some_and(|original| original != id)
                        || id.starts_with("custom-")
                        || group[5].is_string()
                        || group[4].is_number())
                {
                    put("video", media, Value::String(id.clone()));
                }
            }
        }
    }
    Ok(serde_json::json!({"exact":false,"edits":edits,"pins":{}}))
}

pub fn header(path: &Path, scope: i64, rules: &str) -> Result<Option<Vec<u8>>, SnapshotError> {
    let db = open(path, false)?;
    Ok(db.query_row(
        "SELECT revision,fingerprint,groups,evidence FROM catalogue
         WHERE scope=?1 AND rules=?2 AND touched BETWEEN unixepoch()-7200 AND unixepoch()",
        params![scope, rules],
        |row| {
            let revision: String = row.get(0)?;
            let fingerprint: String = row.get(1)?;
            let groups: usize = row.get(2)?;
            let evidence = row.get_ref(3)?.as_blob().map_err(|_| rusqlite::Error::InvalidQuery)?;
            let mut output = format!(r#"{{"revision":"{revision}","fingerprint":"{fingerprint}","groups":{groups},"evidence":"#).into_bytes();
            output.extend_from_slice(evidence);
            output.push(b'}');
            Ok(output)
        },
    ).optional()?)
}

/// Return collections after an ordinal in a bounded page. The revision check
/// and row reads share a SQLite snapshot, preventing a mixture of two commits.
pub fn page(
    path: &Path,
    scope: i64,
    revision: &str,
    start: usize,
) -> Result<Option<Vec<u8>>, SnapshotError> {
    if start > MAX_GROUPS || revision.len() != 32 {
        return Ok(None);
    }
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    let matches = tx
        .query_row(
            "SELECT 1 FROM catalogue WHERE scope=?1 AND revision=?2",
            params![scope, revision],
            |_| Ok(()),
        )
        .optional()?
        .is_some();
    if !matches {
        return Ok(None);
    }
    let mut select = tx.prepare(
        "SELECT data FROM collection WHERE scope=?1 AND ordinal>=?2 ORDER BY ordinal LIMIT 64",
    )?;
    let mut rows = select.query(params![scope, start])?;
    let mut output = vec![b'['];
    while let Some(row) = rows.next()? {
        let data = row
            .get_ref(0)?
            .as_blob()
            .map_err(|_| rusqlite::Error::InvalidQuery)?;
        if output.len() > 1 {
            if output.len() + data.len() > 2 * 1024 * 1024 {
                break;
            }
            output.push(b',');
        }
        if output.len() + data.len() > MAX_BYTES {
            return Err(SnapshotError::Input);
        }
        output.extend_from_slice(data);
    }
    output.push(b']');
    Ok(Some(output))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edits_a_compatibility_projection_without_reclassifying_its_members() {
        use serde_json::{Value, json};
        let root =
            std::env::temp_dir().join(format!("auralis-rename-projection-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("catalogue.sqlite3");
        let old_rules = "a".repeat(64);
        let rules = "b".repeat(64);
        let fingerprint = "c".repeat(64);
        let projection = json!({
            "rules":old_rules,"fingerprint":fingerprint,
            "evidence":{"mixed":true,"titles":[]},
            "groups":[{
                "id":"archive","name":"Old Collection","kind":1,
                "data":["archive","Old Collection",1,null,null,null,null,"Original Series",
                    1,null,null,[["-1:1","Ambiguous Caption","archive",1,true,null,1,2,null,null,null]],["-1:1"],[]],
                "poster":["Old Collection",1,null,null,null,null,null,1],
                "query":{"name":"old collection","kind":1,"newest":1,"oldest":1,
                    "year":null,"rating":null,"members":1},
            }],
        });
        save_projection(
            &path,
            -1,
            &serde_json::to_vec(&projection).unwrap(),
            Some(b"old collection original series\0ambiguous caption episode two"),
        )
        .unwrap();
        let original: Value =
            serde_json::from_slice(&header(&path, -1, &old_rules).unwrap().unwrap()).unwrap();
        let old = original["revision"].as_str().unwrap();
        let edit = json!({"group":"archive","old_rules":old_rules,"rules":rules,
            "fingerprint":fingerprint,"name":"02. New Collection"})
        .to_string();
        let reply: Value = serde_json::from_slice(
            &edit_collection_metadata(&path, -1, old, &edit)
                .unwrap()
                .unwrap(),
        )
        .unwrap();
        let revision = reply["revision"].as_str().unwrap();
        assert_ne!(revision, old);
        assert!(
            edit_collection_metadata(&path, -1, old, &edit)
                .unwrap()
                .is_none()
        );
        let query = |text| json!({"sort":"title","offset":0,"limit":1,"text":text}).to_string();
        assert_eq!(
            select(&path, -1, revision, &query("new collection"))
                .unwrap()
                .unwrap(),
            br#"["archive"]"#
        );
        assert_eq!(
            select(&path, -1, revision, &query("ambiguous caption"))
                .unwrap()
                .unwrap(),
            br#"["archive"]"#
        );
        assert_eq!(
            select(&path, -1, revision, &query("old collection"))
                .unwrap()
                .unwrap(),
            b"[]"
        );
        let current: Value =
            serde_json::from_slice(&group(&path, -1, revision, "archive").unwrap().unwrap())
                .unwrap();
        assert_eq!(current[1], "New Collection");
        assert_eq!(current[5], "02. New Collection");
        assert_eq!(current[11], projection["groups"][0]["data"][11]);
        assert_eq!(current[12], json!(["-1:1"]));
        let pin_rules = "d".repeat(64);
        let pin = json!({
            "group":"archive","old_rules":rules,"rules":pin_rules,
            "fingerprint":fingerprint,"title":{"id":"title-1","provider":"TMDB",
                "title":"Canonical Movie","year":2025,"rating":8.0,"format":"Film"}
        })
        .to_string();
        let pin_result: Value = serde_json::from_slice(
            &edit_collection_metadata(&path, -1, revision, &pin)
                .unwrap()
                .unwrap(),
        )
        .unwrap();
        let pin_revision = pin_result["revision"].as_str().unwrap();
        let pinned: Value =
            serde_json::from_slice(&group(&path, -1, pin_revision, "archive").unwrap().unwrap())
                .unwrap();
        assert_eq!(pinned[1], "New Collection");
        assert_eq!(pinned[2], 2);
        assert_eq!(pinned[3], 2025);
        assert_eq!(pinned[6], "archive");
        assert_eq!(pinned[11], projection["groups"][0]["data"][11]);
        assert_eq!(
            select(&path, -1, pin_revision, &query("canonical movie"))
                .unwrap()
                .unwrap(),
            br#"["archive"]"#
        );
        let header: Value =
            serde_json::from_slice(&self::header(&path, -1, &pin_rules).unwrap().unwrap()).unwrap();
        assert_eq!(header["evidence"]["titles"][0]["title"], "Canonical Movie");
        let reset = json!({
            "group":"archive","old_rules":pin_rules,"rules":rules,"fingerprint":fingerprint,
            "reset":true
        })
        .to_string();
        let reset: Value = serde_json::from_slice(
            &edit_collection_metadata(&path, -1, pin_revision, &reset)
                .unwrap()
                .unwrap(),
        )
        .unwrap();
        let reset_revision = reset["revision"].as_str().unwrap();
        let restored: Value = serde_json::from_slice(
            &group(&path, -1, reset_revision, "archive")
                .unwrap()
                .unwrap(),
        )
        .unwrap();
        assert_eq!(restored, current);
        assert_eq!(
            select(&path, -1, reset_revision, &query("ambiguous caption"))
                .unwrap()
                .unwrap(),
            br#"["archive"]"#
        );
        assert_eq!(
            select(&path, -1, reset_revision, &query("canonical movie"))
                .unwrap()
                .unwrap(),
            b"[]"
        );

        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn native_playback_keeps_numbered_films_and_provider_families_scoped() {
        use serde_json::json;
        let dir =
            std::env::temp_dir().join(format!("auralis-catalogue-scope-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("catalogue.sqlite3");
        let rules = "a".repeat(64);
        let media = [
            "one-cut",
            "two",
            "one",
            "special",
            "other-special",
            "plain-film",
        ];
        let members: Vec<_> = media
            .iter()
            .map(|id| {
                json!([
                    id,
                    null,
                    "a",
                    2,
                    true,
                    null,
                    null,
                    null,
                    null,
                    if id.contains("special") {
                        "Specials"
                    } else {
                        "Films"
                    },
                    null
                ])
            })
            .collect();
        let groups = json!([{
            "id":"a","name":"Films","kind":2,"poster":["Films"],
            "query":{"name":"Films","kind":2,"search":["films"],"newest":0,"members":6},
            "data":["a","Films",2,null,null,null,null,"Films",2,null,null,members,media,[
                ["one-cut","Films",null,"part-one"],
                ["two","Films",null,"part-two"],
                ["one","Films",null,"part-one"],
                ["special","Specials","provider:1",null],
                ["other-special","Specials","provider:2",null],
                ["plain-film","Films",null,null],
            ]],
        }]);
        let projection =
            json!({"rules":rules,"fingerprint":"b".repeat(64),"evidence":{},"groups":groups});
        save_projection(&path, -7, projection.to_string().as_bytes(), Some(b"films")).unwrap();
        let saved: serde_json::Value =
            serde_json::from_slice(&header(&path, -7, &rules).unwrap().unwrap()).unwrap();
        let revision = saved["revision"].as_str().unwrap();
        let play = |id| {
            let input = json!(id).to_string();
            let body = playback_queue(&path, -7, revision, &input)
                .unwrap()
                .unwrap();
            serde_json::from_slice::<serde_json::Value>(&body).unwrap()
        };
        assert_eq!(play("one"), json!([1, ["one-cut", "one"]]));
        assert_eq!(play("special"), json!([0, ["special"]]));
        assert_eq!(
            play("plain-film"),
            json!([3, ["one-cut", "two", "one", "plain-film"]])
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn posters_and_media_index_follow_incremental_reassignment_and_downgrade() {
        let dir = std::env::temp_dir().join(format!("auralis-poster-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("catalogue.sqlite3");
        let rules = "a".repeat(64);
        let make = |id: &str, name: &str, media: &[&str]| {
            serde_json::json!({
              "id": id, "name": name, "kind": 2, "poster": [name],
              "data": [id,name,2,null,null,null,null,name,2,1990,null,
                  media.iter().map(|m| serde_json::json!([
                      m,name,id,2,true,1990,1,2,null,
                      match *m { "v1" => Some("Specials"), "v3" => Some("Films"), _ => None },
                      null
                  ])).collect::<Vec<_>>(), media],
              "query": {"name":name,"kind":2,"search":[name],"newest":0,"members":media.len()}
            })
        };
        let payload = |a: &[&str], b: &[&str]| {
            serde_json::to_vec(&serde_json::json!({
                "rules": rules, "fingerprint": "f".repeat(64), "evidence": {},
                "groups": [make("a","alpha",a),make("b","bravo",b)]
            }))
            .unwrap()
        };
        let revision = || {
            let raw = header(&db, 5, &rules).unwrap().unwrap();
            serde_json::from_slice::<serde_json::Value>(&raw).unwrap()["revision"]
                .as_str()
                .unwrap()
                .to_string()
        };
        let queue = |rev: &str, request: &str| members(&db, 5, rev, request).unwrap();
        save_projection(
            &db,
            5,
            &payload(&["v2", "v1"], &["v3"]),
            Some(b"alpha\0\0bravo"),
        )
        .unwrap();
        let before = revision();
        let saved_queue = |media: &str| playback_queue(&db, 5, &before, media).unwrap();
        assert_eq!(saved_queue(r#""v2""#).unwrap(), br#"[0,["v2"]]"#);
        assert_eq!(saved_queue(r#""v1""#).unwrap(), br#"[0,["v1"]]"#);
        assert!(saved_queue(r#""v3""#).is_none());
        assert!(saved_queue(r#""missing""#).is_none());
        use crate::music_repository::{Stage, request};
        use serde_json::{Value, json};
        let history = dir.join("video.sqlite3");
        let mut stage = Stage::begin(&history, 5, "Video", false).unwrap();
        stage
            .commit(
                true,
                0,
                true,
                vec![
                    json!({"id":"v1","title":"First"}),
                    json!({"id":"v2","title":"Second"}),
                ],
            )
            .unwrap();
        let capture = json!({"media":"v2","repository":history});
        let ticket: Value =
            serde_json::from_slice(&saved_queue(&capture.to_string()).unwrap()).unwrap();
        assert_eq!(ticket["count"], 1);
        assert_eq!(ticket["selected"], 0);

        let mut refresh = Stage::begin(&history, 5, "Video", true).unwrap();
        refresh
            .commit(true, 0, true, vec![json!({"id":"v1","title":"Edited"})])
            .unwrap();
        assert!(playback_queue(&db, 5, &before, &capture.to_string()).is_err());
        let window = json!({
            "operation":"queue_window","queue":ticket["queue"],"offset":0,"limit":1,
        });
        let frozen = request(&history, window.to_string().as_bytes())
            .unwrap()
            .unwrap();
        assert_eq!(frozen["rows"][0]["title"], "Second");
        assert_eq!(
            match_evidence(&db, 5, &before, r#""a""#).unwrap().unwrap(),
            br#"["a","alpha",2,1990,2,null,1,0,1,2]"#
        );
        assert_eq!(
            match_evidence(&db, 5, &before, r#""b""#).unwrap().unwrap(),
            br#"["b","bravo",2,1990,1,"v3",1,1,0,2]"#
        );
        assert_eq!(queue(&before, r#"{"media":"v2"}"#).unwrap(), br#""a""#);
        assert_eq!(
            queue(&before, r#"{"group":"a","limit":1,"offset":1}"#).unwrap(),
            br#"["v1"]"#
        );
        let request = r#"{"text":"","sort":"progress","offset":0,"limit":32,
                           "progress":{"v1":1.0,"v2":0.5},"watched":["v1"]}"#;
        assert_eq!(
            posters(&db, 5, &before, request).unwrap().unwrap(),
            br#"[2,[["a",2,1,0.75,["alpha"]],["b",1,0,0.0,["bravo"]]]]"#
        );
        let mut reader = CatalogueReader::open(&db, 5, &before).unwrap().unwrap();
        let page = r#"{"text":"","sort":"progress","offset":0,"limit":32}"#;
        let with_activity = |activity: &str| {
            page.replace(
                "\"limit\":32",
                &format!("\"limit\":32,\"activity\":{activity}"),
            )
        };
        assert_eq!(
            reader
                .page(&with_activity(r#"{"v1":[1,1],"v2":[0.5,0]}"#))
                .unwrap(),
            posters(&db, 5, &before, request).unwrap()
        );
        let updated = reader
            .page(&with_activity(r#"{"v1":null,"v3":[1,1]}"#))
            .unwrap()
            .unwrap();
        assert_eq!(
            updated,
            br#"[2,[["b",1,1,1.0,["bravo"]],["a",2,0,0.25,["alpha"]]]]"#
        );
        let static_page = r#"{"text":"","sort":"reverseTitle","offset":0,"limit":1}"#;
        assert_eq!(
            reader.page(static_page).unwrap().unwrap(),
            br#"[2,[["b",1,1,1.0,["bravo"]]]]"#
        );
        assert_eq!(
            posters(
                &db,
                5,
                &before,
                r#"{"text":"","sort":"reverseTitle","offset":0,"limit":1,
                    "progress":{"v3":1.0},"watched":["v3"]}"#,
            )
            .unwrap(),
            reader.page(static_page).unwrap(),
        );
        assert!(reader.page(&with_activity(r#"{"v3":[2,1]}"#)).is_err());
        assert_eq!(reader.page(page).unwrap().unwrap(), updated);
        let unwatched = request.replace("progress\",\"offset", "unwatched\",\"offset");
        let view = posters(&db, 5, &before, &unwatched).unwrap().unwrap();
        let view: serde_json::Value = serde_json::from_slice(&view).unwrap();
        assert_eq!(view[1][0][0], "b");
        save_projection(
            &db,
            5,
            &payload(&["v1"], &["v3", "v2"]),
            Some(b"alpha\0\0bravo"),
        )
        .unwrap();
        assert!(queue(&before, r#"{"media":"v2"}"#).is_none());
        assert!(saved_queue(r#""v2""#).is_none());
        assert!(match_evidence(&db, 5, &before, r#""a""#).unwrap().is_none());
        assert!(reader.page(page).unwrap().is_none());
        drop(reader);
        let after = revision();
        assert_eq!(queue(&after, r#"{"media":"v2"}"#).unwrap(), br#""b""#);
        save(&db, 5, &payload(&["v1"], &["v2"])).unwrap();
        assert!(posters(&db, 5, &after, request).unwrap().is_none());
        assert!(posters(&db, 5, &revision(), request).unwrap().is_none());
        assert!(group(&db, 5, &revision(), "a").unwrap().is_some());
        drop((stage, refresh));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn lookup_orders_without_loading_members_and_rejects_old_query_revisions() {
        let folder =
            std::env::temp_dir().join(format!("auralis-collection-query-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let db = folder.join("catalogue.sqlite3");
        let rules = "a".repeat(64);
        let row = |id: &str, name, kind| {
            serde_json::json!({
                "id": id, "name": name, "kind": kind, "data": [id],
                "query": {"name": name, "kind": kind, "search": ["tag one", "tag two"],
                          "newest": 8, "oldest": 5, "members": 2}
            })
        };
        let encoded = serde_json::to_vec(&serde_json::json!({
            "rules": rules, "fingerprint": "f".repeat(64), "evidence": {},
            "groups": [row("a", "\u{e000}", 2), row("b", "😀", 2), row("c", "atlas", 1)],
        }))
        .unwrap();
        save(&db, 7, &encoded).unwrap();

        let read_revision = || {
            let header: serde_json::Value =
                serde_json::from_slice(&header(&db, 7, &rules).unwrap().unwrap()).unwrap();
            header["revision"].as_str().unwrap().to_owned()
        };
        let revision = read_revision();
        let query = |revision, text, offset| {
            select(
                &db,
                7,
                revision,
                &serde_json::json!({
                    "text": text, "sort": "title", "kind": 2, "offset": offset, "limit": 2
                })
                .to_string(),
            )
            .unwrap()
        };
        assert_eq!(query(&revision, "tag", 0).unwrap(), br#"["b","a"]"#);
        assert_eq!(query(&revision, "tag", 1).unwrap(), br#"["a"]"#);
        assert_eq!(query(&revision, "one tag", 0).unwrap(), b"[]");
        let page = |revision, offset, limit| {
            window(
                &db,
                7,
                revision,
                &serde_json::json!({"text":"tag","sort":"title","offset":offset,"limit":limit})
                    .to_string(),
            )
            .unwrap()
        };
        assert_eq!(page(&revision, 0, 2).unwrap(), br#"[3,["c","b"]]"#);
        assert_eq!(page(&revision, 2, 2).unwrap(), br#"[null,["a"]]"#);
        assert!(page(&revision, 0, 65).is_none());
        assert_eq!(group(&db, 7, &revision, "b").unwrap().unwrap(), br#"["b"]"#);
        assert!(group(&db, 8, &revision, "b").unwrap().is_none());

        // An older writer can replace the header and rows without knowing
        // that the auxiliary query table exists.
        open(&db, true)
            .unwrap()
            .execute(
                "UPDATE catalogue SET revision=lower(hex(randomblob(16))) WHERE scope=7",
                [],
            )
            .unwrap();
        let new_revision = read_revision();
        assert!(query(&revision, "tag", 0).is_none());
        assert!(query(&new_revision, "tag", 0).is_none());
        assert!(page(&new_revision, 0, 2).is_none());
        assert!(group(&db, 7, &revision, "b").unwrap().is_none());
        assert!(group(&db, 7, &new_revision, "b").unwrap().is_some());

        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn changes_invalidate_page_tickets_and_keep_other_scopes() {
        let folder =
            std::env::temp_dir().join(format!("auralis-projections-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let db = folder.join("catalogue.sqlite3");
        let rules = "a".repeat(64);
        let input = |id: &str| {
            serde_json::to_vec(&serde_json::json!({
                "rules": rules, "fingerprint": "f".repeat(64), "evidence": {},
                "groups": [{"id": id,"name": "Movie","kind": 2,"data": [id]}],
            }))
            .unwrap()
        };
        save(&db, 10, &input("previous")).unwrap();
        save(&db, 11, &input("other")).unwrap();
        assert!(header(&db, 10, &"b".repeat(64)).unwrap().is_none());
        let old: serde_json::Value =
            serde_json::from_slice(&header(&db, 10, &rules).unwrap().unwrap()).unwrap();
        let rev = old["revision"].as_str().unwrap();
        assert_eq!(
            page(&db, 10, rev, 0).unwrap().unwrap(),
            br#"[["previous"]]"#
        );
        save(&db, 10, &input("next")).unwrap();
        assert!(page(&db, 10, rev, 0).unwrap().is_none());
        let other: serde_json::Value =
            serde_json::from_slice(&header(&db, 11, &rules).unwrap().unwrap()).unwrap();
        assert_eq!(
            page(&db, 11, other["revision"].as_str().unwrap(), 0)
                .unwrap()
                .unwrap(),
            br#"[["other"]]"#
        );
        std::fs::remove_dir_all(folder).unwrap();
    }
}
