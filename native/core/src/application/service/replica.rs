use super::{Error, Result, backup, decode, encode, repository::Preferences, valid_key};
use base64::{
    Engine,
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};

const SAFE_INTEGER: i64 = 9_007_199_254_740_991;
const BATCH_LIMIT: usize = 25;

#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Field {
    pub(super) path: Vec<String>,
    pub(super) value: Value,
}

impl Field {
    fn validate(&self, deleted: bool) -> Result<String> {
        if !(2..=4).contains(&self.path.len())
            || self
                .path
                .iter()
                .any(|part| part.is_empty() || part.encode_utf16().count() > 220)
            || encode(&self.value)?.encode_utf16().count() > 35_000
        {
            return Err(Error::InvalidInput);
        }
        let key = &self.path[1];
        match self.path[0].as_str() {
            "favorite"
                if self.path.len() == 2 && portable_id(key) && self.value == Value::Bool(true) =>
            {
                return Ok(format!("favorites:{key}"));
            }
            "listenTrack" | "listenDay" | "watch" | "watchDay" if !deleted => {
                counter(&self.value, "milliseconds")?;
                counter(&self.value, "plays")?;
            }
            "credential" if opaque(key, 43, 43) && (deleted || encrypted(&self.value)) => {}
            "credentialProof" if !deleted && key == "key" && proof(&self.value) => {}
            "credentialChoice"
                if !deleted
                    && key == "selected"
                    && (self.value.is_null() || proof(&self.value)) => {}
            "preference" if !deleted && preference(key, &self.value) => {}
            "videoSetting"
                if backup::VIDEO_FIELDS.iter().any(|(wire, _)| *wire == key)
                    && !(self.path.len() == 2
                        && !deleted
                        && video_preference(key, &self.value)) =>
            {
                return Err(Error::InvalidInput);
            }
            "playlist" | "playlistItem" | "recent" | "channel" | "videoRecent" | "videoWatched"
            | "videoSetting" | "videoRecord" | "visualizer" => {}
            "portable" if matches!(key.as_str(), "musicPositions" | "localVideo") => {
                let [_, _, id] = self.path.as_slice() else {
                    return Err(Error::InvalidInput);
                };
                let position = self.value.as_u64().is_some_and(|ms| ms <= 31_536_000_000);
                let valid = if key == "musicPositions" {
                    portable_id(id) && (deleted || position)
                } else {
                    match id.split_once(':') {
                        Some((digest, "position")) => {
                            backup::fingerprint(digest) && (deleted || position)
                        }
                        Some((digest, "watched")) => {
                            backup::fingerprint(digest) && (deleted || self.value.is_boolean())
                        }
                        _ => false,
                    }
                };
                if !valid {
                    return Err(Error::InvalidInput);
                }
            }
            "portable" if !deleted || key != "contentPart" => {}
            _ => return Err(Error::InvalidInput),
        }
        let hash = URL_SAFE_NO_PAD.encode(Sha256::digest(encode(&self.path)?));
        Ok(format!("merge:{hash}"))
    }

    fn is_counter(&self) -> bool {
        matches!(
            self.path[0].as_str(),
            "listenTrack" | "listenDay" | "watch" | "watchDay"
        )
    }
}

pub(super) fn portable_id(value: &str) -> bool {
    if let Some(hash) = value.strip_prefix("media:") {
        return hash.len() == 64
            && hash
                .bytes()
                .all(|v| v.is_ascii_digit() || (b'a'..=b'f').contains(&v));
    }
    value.split_once(':').is_some_and(|(channel, message)| {
        digits(channel.strip_prefix('-').unwrap_or(channel)) && digits(message)
    })
}

fn digits(value: &str) -> bool {
    (1..=19).contains(&value.len()) && value.bytes().all(|v| v.is_ascii_digit())
}

fn opaque(value: &str, min: usize, max: usize) -> bool {
    (min..=max).contains(&value.len())
        && value
            .bytes()
            .all(|v| v.is_ascii_alphanumeric() || v == b'_' || v == b'-')
}

fn proof(value: &Value) -> bool {
    value.as_str().is_some_and(|text| opaque(text, 43, 43))
}

fn encrypted(value: &Value) -> bool {
    value.as_str().is_some_and(|text| {
        text.len() <= 1000
            && text.len() - text.trim_end_matches('=').len() <= 2
            && URL_SAFE_NO_PAD
                .decode(text.trim_end_matches('='))
                .is_ok_and(|data| data.len() > 28)
    })
}

fn video_preference(key: &str, value: &Value) -> bool {
    match key {
        "librarySort" => value != "mostPlayed" && preference(key, value),
        "defaultVideoSpeed" => value
            .as_f64()
            .is_some_and(|value| (0.25..=4.0).contains(&value)),
        "seekSeconds" => value
            .as_u64()
            .is_some_and(|value| (1..=60).contains(&value)),
        "autoplay" | "autoAdvance" | "audioPitchCorrection" | "autoSkip" => value.is_boolean(),
        _ => false,
    }
}

fn preference(key: &str, value: &Value) -> bool {
    let one_of = |values: &[&str]| value.as_str().is_some_and(|text| values.contains(&text));
    match key {
        "automaticUpdates" | "automaticLyrics" | "automaticTranslation" | "autoMix" => {
            value.is_boolean()
        }
        "volume" => value.as_f64().is_some_and(|n| (0.0..=100.0).contains(&n)),
        "navigationRadius" => value.as_f64().is_some_and(|n| (0.0..=40.0).contains(&n)),
        "videoChannelId" => value.is_null() || value.is_i64(),
        "lyricsFallback" if value.is_null() => true,
        "lyricsFirst" | "lyricsFallback" => one_of(&["lrclib", "lyricsOvh", "japaneseCatalogs"]),
        "translationFallback" if value.is_null() => true,
        "translationFirst" | "translationFallback" => one_of(&["google", "myMemory", "deepL"]),
        "translationDirection" => value
            .as_str()
            .is_some_and(super::repository::valid_direction),
        "defaultInterface" => one_of(&["music", "video"]),
        "navigationStyle" => one_of(&["classic", "expressive", "fullWidth"]),
        "librarySort" => one_of(&[
            "newest",
            "oldest",
            "title",
            "artist",
            "duration",
            "mostPlayed",
        ]),
        "repeatMode" => one_of(&["off", "all", "one"]),
        _ => false,
    }
}

#[derive(Clone, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Edit {
    field: Field,
    time: i64,
    deleted: bool,
    seed: bool,
    op_id: String,
}

impl Edit {
    fn operation(&self, id: &str, version: i64) -> Result<Value> {
        let (kind, entity) = id.split_once(':').ok_or(Error::Storage)?;
        let payload = if kind == "favorites" {
            if self.deleted {
                Value::Null
            } else {
                json!({"mediaId":entity,"favorite":true})
            }
        } else if self.deleted {
            json!({"path":self.field.path,"editedAt":self.time})
        } else {
            json!({"path":self.field.path,"editedAt":self.time,"value":self.field.value})
        };
        Ok(
            json!({"operationId":self.op_id,"entityType":kind,"entityId":entity,
            "operation":if self.deleted {"delete"} else {"upsert"},
            "baseVersion":version,"clientUpdatedAt":self.time,"payload":payload}),
        )
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Change {
    id: String,
    sequence: i64,
    version: i64,
    actor: String,
    op_id: String,
    time: i64,
    deleted: bool,
    field: Field,
    retry_id: Option<String>,
    // Supplied only to the downgrade-compatible staging operation.
    local: Option<Edit>,
    base_version: Option<i64>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MergePage {
    device: String,
    base_cursor: i64,
    end: i64,
    has_more: bool,
    changes: Vec<Change>,
}

#[derive(Default)]
struct Cell {
    version: i64,
    field: Option<Field>,
    pending: Option<Edit>,
}

impl Cell {
    fn read(db: &Connection, account: &str, id: &str) -> Result<Self> {
        let row: Option<(i64, Option<String>, Option<String>)> = db
            .query_row(
                "SELECT version,body,pending FROM app_record WHERE account=?1 AND id=?2",
                params![account, id],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()?;
        let Some((version, field, pending)) = row else {
            return Ok(Self::default());
        };
        Ok(Self {
            version,
            field: field.as_deref().map(decode).transpose()?,
            pending: pending.as_deref().map(decode).transpose()?,
        })
    }

    fn save(&self, db: &Connection, account: &str, id: &str) -> Result<()> {
        db.execute(
            "INSERT INTO app_record VALUES(?1,?2,?3,?4,?5)
             ON CONFLICT(account,id) DO UPDATE SET version=excluded.version,
               body=excluded.body,pending=excluded.pending",
            params![
                account,
                id,
                self.version,
                self.field.as_ref().map(encode).transpose()?,
                self.pending.as_ref().map(encode).transpose()?
            ],
        )?;
        Ok(())
    }

    fn receive(&mut self, change: &Change, device: &str) -> Result<Resolution> {
        if self.version.checked_add(1) != Some(change.version) {
            return Err(Error::InvalidTransition);
        }
        self.version = change.version;
        if let Some(local) = &self.pending {
            if local.op_id != change.op_id {
                if change.field.is_counter() && !change.deleted {
                    let value = max_counter(&change.field.value, &local.field.value)?;
                    if value != change.field.value {
                        let field = Field {
                            path: change.field.path.clone(),
                            value,
                        };
                        let rebased = rebase(local, change, field.clone(), false)?;
                        self.field = Some(field);
                        self.pending = Some(rebased.clone());
                        return Ok(Resolution::Counter { pending: rebased });
                    }
                } else {
                    let flags = u32::from(local.seed)
                        | (u32::from(device == change.actor) << 1)
                        | (u32::from(change.deleted) << 2)
                        | (u32::from(local.deleted) << 3)
                        | (u32::from(
                            device
                                .encode_utf16()
                                .cmp(change.actor.encode_utf16())
                                .is_gt(),
                        ) << 4);
                    if crate::application::keep_local(local.time, change.time, flags) {
                        let rebased = rebase(local, change, local.field.clone(), local.deleted)?;
                        self.pending = Some(rebased.clone());
                        return Ok(Resolution::KeepLocal { pending: rebased });
                    }
                }
            }
        }
        self.field = (!change.deleted).then(|| change.field.clone());
        self.pending = None;
        Ok(Resolution::Apply)
    }
}

fn counter(value: &Value, key: &str) -> Result<i64> {
    value
        .get(key)
        .and_then(Value::as_i64)
        .filter(|n| (0..=SAFE_INTEGER).contains(n))
        .ok_or(Error::InvalidInput)
}

fn max_counter(remote: &Value, local: &Value) -> Result<Value> {
    let label = |item: &Value| {
        item["lastListened"]
            .as_str()
            .unwrap_or("")
            .encode_utf16()
            .collect::<Vec<_>>()
    };
    let mut chosen = if label(remote) < label(local) {
        local.clone()
    } else {
        remote.clone()
    };
    chosen["milliseconds"] =
        json!(counter(remote, "milliseconds")?.max(counter(local, "milliseconds")?));
    chosen["plays"] = json!(counter(remote, "plays")?.max(counter(local, "plays")?));
    Ok(chosen)
}

fn rebase(local: &Edit, change: &Change, field: Field, deleted: bool) -> Result<Edit> {
    let op_id = change
        .retry_id
        .as_deref()
        .filter(|id| opaque(id, 16, 100) && *id != local.op_id && *id != change.op_id)
        .ok_or(Error::InvalidInput)?;
    Ok(Edit {
        field,
        time: local.time,
        deleted,
        seed: false,
        op_id: op_id.to_owned(),
    })
}

#[derive(Serialize)]
#[serde(tag = "action", rename_all = "snake_case")]
enum Resolution {
    Apply,
    KeepLocal { pending: Edit },
    Counter { pending: Edit },
}

fn check_page(device: &str, cursor: i64, end: i64, changes: &[Change]) -> Result<()> {
    valid_key(device, 128)?;
    if changes.len() > BATCH_LIMIT || !(0..=SAFE_INTEGER).contains(&cursor) {
        return Err(Error::InvalidInput);
    }
    let mut sequence = cursor;
    for change in changes {
        valid_key(&change.actor, 128)?;
        valid_key(&change.op_id, 128)?;
        if change.sequence <= sequence
            || change.sequence > SAFE_INTEGER
            || !(1..=SAFE_INTEGER).contains(&change.version)
            || !(0..=SAFE_INTEGER).contains(&change.time)
            || (change.time == 0 && !change.id.starts_with("favorites:"))
            || change.field.validate(change.deleted)? != change.id
        {
            return Err(Error::InvalidInput);
        }
        sequence = change.sequence;
    }
    if sequence != end {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

// Calculate the legacy transition without re-encoding the whole replica. The
// compatibility host validates domain payloads and writes its existing journal.
pub fn reconcile(device: &str, cursor: i64, end: i64, changes: Vec<Change>) -> Result<Value> {
    check_page(device, cursor, end, &changes)?;
    let mut cells: BTreeMap<&str, Cell> = BTreeMap::new();
    let mut decisions = Vec::with_capacity(changes.len());
    for change in &changes {
        let version = change.base_version.ok_or(Error::InvalidInput)?;
        let cell = cells.entry(&change.id).or_insert_with(|| Cell {
            version,
            field: None,
            pending: change.local.clone(),
        });
        decisions.push(cell.receive(change, device)?);
    }
    Ok(json!({"decisions":decisions}))
}

// The existing Flutter projection and vault still commit first. These rows
// are the durable source for preview/inspection after the compatibility commit.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CompatCheckpoint {
    account: String,
    device: String,
    revision: Option<i64>,
    cursor: i64,
    clock: i64,
    rows: Vec<CompatRow>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CompatRow {
    id: String,
    version: i64,
    field: Option<Field>,
    pending: Option<Edit>,
}

fn compat_scope(account: &str) -> Result<String> {
    if !opaque(account, 43, 43) {
        return Err(Error::InvalidInput);
    }
    // Public account names cannot contain control characters.
    Ok(format!("\u{1f}sync:{account}"))
}

impl CompatRow {
    fn validate(&self, clock: i64, cursor: i64) -> Result<()> {
        let id = self.id.as_str();
        let valid_id = id
            .strip_prefix("merge:")
            .is_some_and(|part| opaque(part, 43, 43))
            || id.strip_prefix("favorites:").is_some_and(portable_id);
        if !valid_id || !(0..=cursor).contains(&self.version) {
            return Err(Error::InvalidInput);
        }
        if let Some(field) = &self.field {
            if field.validate(false)? != id {
                return Err(Error::InvalidInput);
            }
        }
        if let Some(edit) = &self.pending {
            if edit.field.validate(edit.deleted)? != id
                || edit.time <= 0
                || edit.time > clock
                || !opaque(&edit.op_id, 16, 100)
                || edit.deleted == self.field.is_some()
            {
                return Err(Error::InvalidInput);
            }
        }
        Ok(())
    }
}

pub fn checkpoint(db: &mut Connection, checkpoint: CompatCheckpoint) -> Result<Value> {
    let scope = compat_scope(&checkpoint.account)?;
    valid_key(&checkpoint.device, 128)?;
    if !(0..=SAFE_INTEGER).contains(&checkpoint.cursor)
        || !(0..=SAFE_INTEGER).contains(&checkpoint.clock)
        || checkpoint.rows.len() > 100_000
    {
        return Err(Error::InvalidInput);
    }
    let mut ids = BTreeSet::new();
    for row in &checkpoint.rows {
        row.validate(checkpoint.clock, checkpoint.cursor)?;
        if !ids.insert(&row.id) {
            return Err(Error::InvalidInput);
        }
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let existing = read_compat(&tx, &scope)?;
    let (cursor, clock) = read_stamp(&tx, &scope)?;
    if existing
        .as_ref()
        .is_some_and(|(device, _)| device != &checkpoint.device)
        || checkpoint.cursor < cursor
        || checkpoint.clock < clock
        || checkpoint.revision.is_some()
            && checkpoint.revision != existing.as_ref().map(|(_, rev)| *rev)
    {
        return Err(Error::InvalidTransition);
    }
    let revision = existing
        .map_or(0, |(_, rev)| rev)
        .checked_add(1)
        .ok_or(Error::Limit)?;
    if checkpoint.revision.is_none() {
        tx.execute("DELETE FROM app_record WHERE account=?1", [&scope])?;
    }
    for row in &checkpoint.rows {
        if row.version == 0 && row.field.is_none() && row.pending.is_none() {
            tx.execute(
                "DELETE FROM app_record WHERE account=?1 AND id=?2 AND version=0",
                params![scope, row.id],
            )?;
        } else {
            let cell = Cell {
                version: row.version,
                field: row.field.clone(),
                pending: row.pending.clone(),
            };
            cell.save(&tx, &scope, &row.id)?;
        }
    }
    write_stamp(&tx, &scope, checkpoint.cursor, checkpoint.clock)?;
    tx.execute(
        "INSERT INTO app_compat_replica VALUES (?1,?2,?3)
         ON CONFLICT(account) DO UPDATE SET revision=excluded.revision",
        params![scope, checkpoint.device, revision],
    )?;
    tx.commit()?;
    Ok(json!({"revision":revision,"cursor":checkpoint.cursor,"rows":checkpoint.rows.len()}))
}

fn read_compat(db: &Connection, scope: &str) -> Result<Option<(String, i64)>> {
    Ok(db
        .query_row(
            "SELECT device,revision FROM app_compat_replica WHERE account=?1",
            [scope],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?)
}

pub fn compat_page(
    db: &Connection,
    account: &str,
    device: &str,
    after: Option<&str>,
    limit: usize,
) -> Result<Value> {
    let scope = compat_scope(account)?;
    let tx = db.unchecked_transaction()?;
    let (_, revision) = read_compat(&tx, &scope)?
        .filter(|(current, _)| current == device)
        .ok_or(Error::InvalidTransition)?;
    let mut page = Replica::page(&tx, &scope, after, limit)?;
    page["revision"] = json!(revision);
    tx.commit()?;
    Ok(page)
}

/// Seed the independent replica from an expected compatibility checkpoint.
pub fn adopt_compat(
    db: &mut Connection,
    account: &str,
    device: &str,
    revision: i64,
) -> Result<Value> {
    let source = compat_scope(account)?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let saved = read_compat(&tx, &source)?;
    if saved
        .as_ref()
        .map(|(device, revision)| (device.as_str(), *revision))
        != Some((device, revision))
    {
        return Err(Error::InvalidTransition);
    }
    let occupied: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM app_replica WHERE account=?1)
         OR EXISTS(SELECT 1 FROM app_record WHERE account=?1)",
        [account],
        |row| row.get(0),
    )?;
    if occupied {
        return Err(Error::InvalidTransition);
    }
    let (cursor, clock) = read_stamp(&tx, &source)?;
    let rows = tx.execute(
        "INSERT INTO app_record (account,id,version,body,pending)
         SELECT ?1,id,version,body,pending FROM app_record WHERE account=?2",
        params![account, source],
    )?;
    write_stamp(&tx, account, cursor, clock)?;
    tx.commit()?;
    Ok(json!({"cursor":cursor, "clock":clock, "rows":rows}))
}

pub fn preview_compat(
    db: &Connection,
    account: &str,
    device: &str,
    cursor: i64,
    end: i64,
    changes: &[Change],
) -> Result<Value> {
    let scope = compat_scope(account)?;
    if read_stamp(db, &scope)?.0 != cursor
        || read_compat(db, &scope)?.is_none_or(|(current, _)| current != device)
    {
        return Err(Error::InvalidTransition);
    }
    check_page(device, cursor, end, changes)?;
    let mut cells = BTreeMap::new();
    let mut decisions = Vec::with_capacity(changes.len());
    for change in changes {
        let cell = match cells.entry(change.id.as_str()) {
            std::collections::btree_map::Entry::Occupied(slot) => slot.into_mut(),
            std::collections::btree_map::Entry::Vacant(slot) => {
                let cell = Cell::read(db, &scope, &change.id)?;
                // Local edits can arrive while a credential adapter awaits.
                // A caller with newer, uncheckpointed edits keeps its preview.
                if Some(cell.version) != change.base_version || cell.pending != change.local {
                    return Err(Error::InvalidTransition);
                }
                slot.insert(cell)
            }
        };
        decisions.push(cell.receive(change, device)?);
    }
    Ok(json!({"decisions":decisions}))
}

pub struct Replica;
impl Replica {
    pub fn edit(
        db: &mut Connection,
        account: &str,
        mut edit: Edit,
        preferences: &mut Preferences,
    ) -> Result<bool> {
        let id = edit.field.validate(edit.deleted)?;
        if !opaque(&edit.op_id, 16, 100) || !(0..SAFE_INTEGER).contains(&edit.time) {
            return Err(Error::InvalidInput);
        }
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (cursor, clock) = read_stamp(&tx, account)?;
        let mut cell = Cell::read(&tx, account, &id)?;
        if edit.deleted && cell.field.is_none() {
            return Ok(false);
        }
        if cell
            .pending
            .as_ref()
            .is_some_and(|pending| pending.op_id == edit.op_id)
        {
            return Err(Error::InvalidTransition);
        }
        edit.time = edit.time.max(clock + 1);
        if edit.time > SAFE_INTEGER {
            return Err(Error::Limit);
        }
        cell.field = (!edit.deleted).then(|| edit.field.clone());
        write_stamp(&tx, account, cursor, edit.time)?;
        let projected = project_preferences(&tx, account, preferences, cell.field.iter())?;
        cell.pending = Some(edit);
        cell.save(&tx, account, &id)?;
        tx.commit()?;
        if let Some(projected) = projected {
            *preferences = projected;
        }
        Ok(true)
    }

    pub fn apply(
        db: &mut Connection,
        account: &str,
        page: MergePage,
        preferences: &mut Preferences,
    ) -> Result<Value> {
        Self::apply_page(db, account, account, page, preferences, None, None)
    }

    fn apply_page(
        db: &mut Connection,
        account: &str,
        settings_scope: &str,
        page: MergePage,
        preferences: &mut Preferences,
        capture: Option<(i64, &str)>,
        video_scope: Option<&str>,
    ) -> Result<Value> {
        check_page(&page.device, page.base_cursor, page.end, &page.changes)?;
        if (page.has_more && page.changes.is_empty())
            || page
                .changes
                .iter()
                .any(|change| change.local.is_some() || change.base_version.is_some())
        {
            return Err(Error::InvalidInput);
        }
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if let Some((time, nonce)) = capture {
            Self::capture_native(&tx, account, preferences, time, nonce)?;
            if let Some(scope) = video_scope {
                Self::initialize_video_projection(&tx, account, scope)?;
                Self::capture_video(&tx, account, scope, time, nonce)?;
            }
        }
        let (cursor, clock) = read_stamp(&tx, account)?;
        if cursor != page.base_cursor {
            return Err(Error::InvalidTransition);
        }
        let mut affected = Vec::new();
        let mut resolved = Vec::new();
        for change in &page.changes {
            let mut cell = Cell::read(&tx, account, &change.id)?;
            if !matches!(
                cell.receive(change, &page.device)?,
                Resolution::KeepLocal { .. }
            ) {
                if let Some(scope) = video_scope {
                    super::activity::project_video(
                        &tx,
                        scope,
                        &change.field.path,
                        cell.field.as_ref().map(|field| &field.value),
                    )?;
                }
                affected.push(&change.id);
                if let Some(field) = &cell.field
                    && field
                        .path
                        .first()
                        .is_some_and(|kind| matches!(kind.as_str(), "preference" | "videoSetting"))
                {
                    resolved.push(field.clone());
                }
            }
            cell.save(&tx, account, &change.id)?;
        }
        let projected = project_preferences(&tx, settings_scope, preferences, &resolved)?;
        write_stamp(&tx, account, page.end, clock)?;
        tx.commit()?;
        if let Some(projected) = projected {
            *preferences = projected;
        }
        Ok(json!({"cursor":page.end,"affected":affected}))
    }

    // Keep the network replica separate from the installation's library and
    // Telegram account. Capture edits before each pull, in the same transaction
    // as projection and cursor advancement.
    pub(super) fn capture_native(
        db: &Connection,
        account: &str,
        preferences: &Preferences,
        time: i64,
        nonce: &str,
    ) -> Result<()> {
        if !(0..SAFE_INTEGER).contains(&time) || !opaque(nonce, 32, 64) {
            return Err(Error::InvalidInput);
        }
        let (cursor, mut clock) = read_stamp(db, account)?;
        let settings = serde_json::to_value(preferences).map_err(|_| Error::Storage)?;
        let fields = backup::FIELDS
            .iter()
            .map(|&(wire, native)| ("preference", wire, native))
            .chain(
                backup::VIDEO_FIELDS
                    .iter()
                    .map(|&(wire, native)| ("videoSetting", wire, native)),
            );
        for (domain, wire, native) in fields {
            let value = &settings[native];
            let valid = match domain {
                "videoSetting" => video_preference(wire, value),
                _ => preference(wire, value),
            };
            if !valid {
                continue;
            }
            let field = Field {
                path: vec![domain.into(), wire.into()],
                value: value.clone(),
            };
            let id = field.validate(false)?;
            let mut cell = Cell::read(db, account, &id)?;
            if cell.field.as_ref() == Some(&field)
                || (wire == "defaultVideoSpeed"
                    && cell.field.as_ref().is_some_and(|saved| {
                        saved.path == field.path && saved.value.as_f64() == value.as_f64()
                    }))
            {
                continue;
            }
            let seed = cell.version == 0 && cell.pending.is_none();
            clock = time.max(clock + 1);
            if clock >= SAFE_INTEGER {
                return Err(Error::Limit);
            }
            cell.pending = Some(Edit {
                field: field.clone(),
                time: clock,
                deleted: false,
                seed,
                op_id: super::worker::id(&(nonce, "edit", wire))?,
            });
            cell.field = Some(field);
            cell.save(db, account, &id)?;
        }
        write_stamp(db, account, cursor, clock)
    }

    fn initialize_video_projection(db: &Connection, account: &str, scope: &str) -> Result<()> {
        let service = format!("sync_video_projection:{account}");
        let changed = db.execute(
            "INSERT INTO app_document VALUES(?1,?2,'true') ON CONFLICT DO NOTHING",
            params![scope, service],
        )?;
        if changed == 0 {
            return Ok(());
        }
        let mut stmt = db.prepare_cached(
            "SELECT body FROM app_record WHERE account=?1 AND body IS NOT NULL AND
             json_extract(body,'$.path[0]') IN ('videoRecent','videoWatched')",
        )?;
        let mut rows = stmt.query([account])?;
        while let Some(row) = rows.next()? {
            let field: Field = decode(&row.get::<_, String>(0)?)?;
            super::activity::project_video(db, scope, &field.path, Some(&field.value))?;
        }
        Ok(())
    }

    fn capture_video(
        db: &Connection,
        account: &str,
        scope: &str,
        time: i64,
        nonce: &str,
    ) -> Result<()> {
        let (cursor, mut clock) = read_stamp(db, account)?;
        for (path, value) in super::activity::sync_video_fields(db, scope)? {
            let field = Field { path, value };
            let id = field.validate(false)?;
            let body = encode(&field.value)?;
            let changed = db.execute(
                "INSERT INTO sync_video_capture VALUES(?1,?2,?3)
                 ON CONFLICT(account,id) DO UPDATE SET body=excluded.body WHERE body<>excluded.body",
                params![account,id,body])?;
            if changed == 0 {
                continue;
            }
            let mut cell = Cell::read(db, account, &id)?;
            if cell.field.as_ref() == Some(&field)
                || cell.field.as_ref().is_some_and(|current| {
                    current.value["openedAt"]
                        .as_u64()
                        .zip(field.value["openedAt"].as_u64())
                        .is_some_and(|(remote, local)| remote > local)
                })
            {
                continue;
            }
            clock = time.max(clock + 1);
            if !(0..SAFE_INTEGER).contains(&clock) {
                return Err(Error::Limit);
            }
            cell.pending = Some(Edit {
                op_id: super::worker::id(&(nonce, "video", &id))?,
                seed: cell.version == 0 && cell.pending.is_none(),
                time: clock,
                deleted: false,
                field: field.clone(),
            });
            cell.field = Some(field);
            cell.save(db, account, &id)?;
        }
        write_stamp(db, account, cursor, clock)
    }

    pub(super) fn stage_activity(
        db: &mut Connection,
        account: &str,
        fields: Vec<(Vec<String>, Value)>,
        now_ms: i64,
        nonce: &str,
    ) -> Result<()> {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (cursor, mut clock) = read_stamp(&tx, account)?;
        for (path, value) in fields {
            let mut field = Field { path, value };
            let id = field.validate(false)?;
            let mut cell = Cell::read(&tx, account, &id)?;
            if let Some(current) = &cell.field {
                field.value = max_counter(&current.value, &field.value)?;
                if field == *current {
                    continue;
                }
            }
            clock = now_ms.max(clock + 1);
            if !(0..SAFE_INTEGER).contains(&clock) {
                return Err(Error::Limit);
            }
            cell.pending = Some(Edit {
                op_id: super::worker::id(&(nonce, "activity", &id))?,
                seed: false,
                time: clock,
                deleted: false,
                field: field.clone(),
            });
            cell.field = Some(field);
            cell.save(&tx, account, &id)?;
        }
        write_stamp(&tx, account, cursor, clock)?;
        tx.commit()?;
        Ok(())
    }

    pub(super) fn playlist_identity(db: &Connection, account: &str, name: &str) -> Result<String> {
        let mut known = BTreeMap::new();
        read_playlist_identities(db, account, &mut known)?;
        known
            .remove(&name.to_lowercase())
            .map_or_else(|| super::worker::id(&("playlist", name.to_lowercase())), Ok)
    }

    pub(super) fn stage_music(
        db: &mut Connection,
        account: &str,
        snapshot: &crate::music_repository::collections::SyncSnapshot,
        time: i64,
        nonce: &str,
    ) -> Result<()> {
        let mut identities = BTreeMap::new();
        read_playlist_identities(db, account, &mut identities)?;
        let fields = |collections: &crate::music_repository::collections::SyncCollections| -> Result<BTreeMap<Vec<String>, Value>> {
            let mut values = BTreeMap::new();
            for track in collections.favorites.iter().filter(|id| portable_id(id)) {
                values.insert(vec!["favorite".into(), track.clone()], json!(true));
            }
            for (name, tracks) in &collections.lists {
                let key = name.to_lowercase();
                let id = identities.get(&key).cloned().map_or_else(|| super::worker::id(&("playlist", key)), Ok)?;
                values.insert(vec!["playlist".into(), id.clone()], json!(name));
                for (rank, track) in tracks.iter().filter(|id| portable_id(id)).enumerate() {
                    values.insert(vec!["playlistItem".into(), id.clone(), track.clone()], json!(rank));
                }
            }
            Ok(values)
        };
        let current = fields(&snapshot.current)?;
        let base = snapshot
            .base
            .as_ref()
            .map(fields)
            .transpose()?
            .unwrap_or_default();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (cursor, mut clock) = read_stamp(&tx, account)?;
        let paths = current.keys().chain(base.keys()).collect::<BTreeSet<_>>();
        for path in paths {
            let value = current.get(path);
            if value == base.get(path) {
                continue;
            }
            let deleted = value.is_none();
            let field = Field {
                path: path.clone(),
                value: value.cloned().unwrap_or_else(|| {
                    if path[0] == "favorite" {
                        json!(true)
                    } else {
                        Value::Null
                    }
                }),
            };
            let id = field.validate(deleted)?;
            let mut cell = Cell::read(&tx, account, &id)?;
            // Native edits may have been staged before an interrupted pull.
            if cell.field.as_ref() == (!deleted).then_some(&field) {
                continue;
            }
            if snapshot.base.is_none() && cell.version > 0 {
                continue;
            }
            clock = time.max(clock + 1);
            if !(0..SAFE_INTEGER).contains(&clock) {
                return Err(Error::Limit);
            }
            cell.pending = Some(Edit {
                op_id: super::worker::id(&(nonce, "collection", &id))?,
                seed: snapshot.base.is_none() && cell.version == 0 && cell.pending.is_none(),
                time: clock,
                deleted,
                field: field.clone(),
            });
            cell.field = (!deleted).then_some(field);
            cell.save(&tx, account, &id)?;
        }
        write_stamp(&tx, account, cursor, clock)?;
        tx.commit()?;
        Ok(())
    }

    pub(super) fn music_projection(
        db: &Connection,
        account: &str,
    ) -> Result<crate::music_repository::collections::SyncCollections> {
        use crate::music_repository::collections::SyncCollections;
        let mut stmt = db.prepare_cached(
            "SELECT body FROM app_record WHERE account=?1 AND body IS NOT NULL AND
             json_extract(body,'$.path[0]') IN ('favorite','playlist','playlistItem')",
        )?;
        let mut rows = stmt.query([account])?;
        let mut names = BTreeMap::<String, String>::new();
        let mut membership = BTreeMap::<String, Vec<(u64, String)>>::new();
        let mut favorites = Vec::new();
        while let Some(row) = rows.next()? {
            let field: Field = decode(&row.get::<_, String>(0)?)?;
            match field.path.as_slice() {
                [kind, id] if kind == "favorite" && portable_id(id) => favorites.push(id.clone()),
                [kind, id] if kind == "playlist" => {
                    if let Some(name) = field.value.as_str().filter(|name| {
                        !name.trim().is_empty()
                            && name.trim() == *name
                            && name.encode_utf16().count() <= 60
                            && !name.chars().any(char::is_control)
                    }) {
                        names.insert(id.clone(), name.to_owned());
                    }
                }
                [kind, id, track] if kind == "playlistItem" && portable_id(track) => {
                    if let Some(rank) = field.value.as_u64() {
                        membership
                            .entry(id.clone())
                            .or_default()
                            .push((rank, track.clone()));
                    }
                }
                _ => {}
            }
        }
        let mut lists = BTreeMap::<String, (String, Vec<String>)>::new();
        for (id, name) in names {
            let mut tracks = membership.remove(&id).unwrap_or_default();
            tracks.sort_unstable();
            let entry = lists
                .entry(name.to_lowercase())
                .or_insert_with(|| (name, Vec::new()));
            let mut seen = entry.1.iter().cloned().collect::<BTreeSet<_>>();
            entry.1.extend(
                tracks
                    .into_iter()
                    .map(|(_, track)| track)
                    .filter(|track| seen.insert(track.clone())),
            );
        }
        favorites.sort_unstable();
        Ok(SyncCollections {
            favorites,
            lists: lists.into_values().collect(),
        })
    }

    pub(super) fn native_cursor(db: &Connection, account: &str) -> Result<i64> {
        Ok(read_stamp(db, account)?.0)
    }

    pub(super) fn apply_native(
        db: &mut Connection,
        account: &str,
        settings_scope: &str,
        page: MergePage,
        preferences: &mut Preferences,
        capture: (i64, &str),
        video_scope: Option<&str>,
    ) -> Result<Value> {
        Self::apply_page(
            db,
            account,
            settings_scope,
            page,
            preferences,
            Some(capture),
            video_scope,
        )
    }

    pub fn pending(db: &Connection, account: &str, limit: usize) -> Result<Value> {
        if !(1..=BATCH_LIMIT).contains(&limit) {
            return Err(Error::Limit);
        }
        let mut stmt = db.prepare_cached(
            "SELECT id,version,pending FROM app_record WHERE account=?1 AND pending IS NOT NULL ORDER BY id LIMIT ?2"
        )?;
        let mut rows = stmt.query(params![account, limit])?;
        let mut operations = Vec::with_capacity(limit);
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let value: String = row.get(2)?;
            let edit: Edit = decode(&value)?;
            operations.push(edit.operation(&id, row.get(1)?)?);
        }
        Ok(json!({"operations":operations}))
    }

    pub fn page(
        db: &Connection,
        account: &str,
        after: Option<&str>,
        limit: usize,
    ) -> Result<Value> {
        if !(1..=BATCH_LIMIT).contains(&limit) {
            return Err(Error::Limit);
        }
        if let Some(after) = after {
            valid_key(after, 512)?;
        }
        let mut stmt = db.prepare_cached(
            "SELECT id,version,body,pending FROM app_record WHERE account=?1 AND id>?2 ORDER BY id LIMIT ?3"
        )?;
        let mut rows = stmt.query(params![account, after.unwrap_or(""), limit + 1])?;
        let (cursor, _) = read_stamp(db, account)?;
        let mut result = Vec::new();
        let mut last: Option<String> = None;
        while let Some(row) = rows.next()? {
            if result.len() == limit {
                return Ok(json!({"cursor":cursor,"records":result,"after":last}));
            }
            let id: String = row.get(0)?;
            let version = row.get(1)?;
            let field: Option<String> = row.get(2)?;
            let pending: Option<String> = row.get(3)?;
            let field: Option<Field> = field.as_deref().map(decode).transpose()?;
            let pending: Option<Edit> = pending.as_deref().map(decode).transpose()?;
            let operation = pending
                .map(|item| item.operation(&id, version))
                .transpose()?;
            result.push(json!({"id":id,"version":version,"field":field,"pending":operation}));
            last = Some(id);
        }
        Ok(json!({"cursor":cursor,"records":result,"after":null}))
    }
}

pub(super) fn live_field(
    db: &Connection,
    account: &str,
    path: Vec<String>,
) -> Result<Option<Value>> {
    Ok(field_state(db, account, path)?.flatten())
}

/// Distinguish an explicit reset from a record the replica has never seen.
pub(super) fn field_state(
    db: &Connection,
    account: &str,
    path: Vec<String>,
) -> Result<Option<Option<Value>>> {
    let id = format!("merge:{}", super::worker::id(&path)?);
    let cell = Cell::read(db, account, &id)?;
    Ok(match cell.field.filter(|field| field.path == path) {
        Some(field) => Some(Some(field.value)),
        None if cell.version > 0 || cell.pending.is_some() => Some(None),
        None => None,
    })
}

// Flutter's wire format uses gzip. Stored DEFLATE blocks keep the shared
// writer independent of platform compression libraries.
fn gzip_stored(bytes: &[u8]) -> Vec<u8> {
    let mut out = vec![0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255];
    let mut left = bytes;
    let mut crc = !0_u32;
    loop {
        let len = left.len().min(u16::MAX as usize) as u16;
        let (block, rest) = left.split_at(usize::from(len));
        out.push(u8::from(rest.is_empty()));
        out.extend_from_slice(&len.to_le_bytes());
        out.extend_from_slice(&(!len).to_le_bytes());
        out.extend_from_slice(block);
        for &byte in block {
            crc ^= u32::from(byte);
            for _ in 0..8 {
                crc = (crc >> 1) ^ (0xedb8_8320 & 0_u32.wrapping_sub(crc & 1));
            }
        }
        left = rest;
        if left.is_empty() {
            break;
        }
    }
    out.extend_from_slice(&(!crc).to_le_bytes());
    out.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
    out
}

fn read_playlist_identities(
    db: &Connection,
    account: &str,
    identities: &mut BTreeMap<String, String>,
) -> Result<()> {
    let mut query = db.prepare_cached(
        "SELECT body FROM app_record WHERE account=?1 AND body IS NOT NULL
         AND json_extract(body,'$.path[0]')='playlist' ORDER BY version, id",
    )?;
    let fields = query.query_map([account], |row| row.get::<_, String>(0))?;
    for body in fields {
        let field: Field = decode(&body?)?;
        if let [_, id] = field.path.as_slice()
            && opaque(id, 16, 100)
            && let Some(name) = field.value.as_str()
        {
            identities
                .entry(name.to_lowercase())
                .or_insert_with(|| id.clone());
        }
    }
    Ok(())
}

fn content_key(kind: &str, id: &str) -> String {
    format!("{kind}:{:x}", Sha256::digest(id.as_bytes()))
}

fn portable_fields(kind: &str, identity: &str, bytes: &[u8]) -> Vec<Field> {
    let compressed = gzip_stored(bytes);
    let encoded = STANDARD.encode(&compressed);
    let digest = format!("{:x}", Sha256::digest(&compressed));
    let name = content_key(kind, identity);
    let mut fields: Vec<_> = encoded
        .as_bytes()
        .chunks(10_000)
        .enumerate()
        .map(|(index, part)| Field {
            path: vec![
                "portable".into(),
                "contentPart".into(),
                format!("{digest}:{index}"),
            ],
            value: json!(String::from_utf8_lossy(part)),
        })
        .collect();
    fields.push(Field {
        path: vec!["portable".into(), "content".into(), name],
        value: json!({"digest":digest,"parts":fields.len()}),
    });
    fields
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(tag = "provider", rename_all = "snake_case", deny_unknown_fields)]
pub enum CredentialUpload {
    DeepL { id: String, sealed: String },
    Tmdb { sealed: String },
}

pub(super) fn credential_parameters(db: &Connection, account: &str, user: &str) -> Result<Value> {
    let verification = live_field(db, account, vec!["credentialProof".into(), "key".into()])?;
    if verification.as_ref().is_some_and(|value| !proof(value)) {
        return Err(Error::InvalidInput);
    }
    Ok(
        json!({"owner":account,"proof":verification,"iterations":210000,
        "salt":format!("auralis/deepl/v1/{user}"), "tmdb_aad":format!("auralis/tmdb/credential/v1/{account}")}),
    )
}

#[derive(Deserialize, Serialize)]
struct WaitingCredential {
    proof: String,
    request: CredentialUpload,
}

const WAITING_CREDENTIALS: &str = "native_credentials_waiting_for_proof";

fn proof_path() -> Vec<String> {
    vec!["credentialProof".into(), "key".into()]
}

fn credential_fields(
    db: &Connection,
    account: &str,
    request: CredentialUpload,
) -> Result<Vec<Field>> {
    match request {
        CredentialUpload::DeepL { id, sealed } => {
            if !opaque(&id, 43, 43) || !encrypted(&json!(sealed)) {
                return Err(Error::InvalidInput);
            }
            let key = Field {
                path: vec!["credential".into(), id.clone()],
                value: json!(sealed),
            };
            let choice = Field {
                path: vec!["credentialChoice".into(), "selected".into()],
                value: json!(id),
            };
            if live_field(db, account, key.path.clone())?.is_some() {
                Ok(vec![choice])
            } else {
                Ok(vec![key, choice])
            }
        }
        CredentialUpload::Tmdb { sealed } => {
            let bytes = STANDARD.decode(sealed).map_err(|_| Error::InvalidInput)?;
            if !(29..=6000).contains(&bytes.len()) {
                return Err(Error::Limit);
            }
            Ok(portable_fields("tmdbCredential", "primary", &bytes))
        }
    }
}

fn confirmed_proof(db: &Connection, account: &str) -> Result<Option<Value>> {
    let path = proof_path();
    let id = format!("merge:{}", super::worker::id(&path)?);
    let cell = Cell::read(db, account, &id)?;
    Ok(cell
        .field
        .filter(|field| cell.version > 0 && cell.pending.is_none() && field.path == path)
        .map(|field| field.value))
}

pub(super) fn stage_credential(
    db: &mut Connection,
    account: &str,
    device: &str,
    verification: &str,
    request: CredentialUpload,
) -> Result<usize> {
    if !opaque(verification, 43, 43) {
        return Err(Error::InvalidInput);
    }
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let known = live_field(&tx, account, proof_path())?;
    if known
        .as_ref()
        .is_some_and(|value| value.as_str() != Some(verification))
    {
        return Err(Error::InvalidTransition);
    }
    let staged = if confirmed_proof(&tx, account)?.is_some() {
        let fields = credential_fields(&tx, account, request)?;
        stage_explicit(&tx, account, device, fields, false)?
    } else {
        // The first device must win proof initialization before any secret is
        // sent. A simultaneous device with a different passphrase loses safely.
        credential_fields(&tx, account, request.clone())?;
        let previous: Option<String> = tx
            .query_row(
                "SELECT body FROM app_document WHERE account=?1 AND service=?2",
                params![account, WAITING_CREDENTIALS],
                |row| row.get(0),
            )
            .optional()?;
        let mut waiting: Vec<WaitingCredential> = previous
            .as_deref()
            .map(super::decode)
            .transpose()?
            .unwrap_or_default();
        if waiting.len() >= 10 {
            return Err(Error::Limit);
        }
        waiting.push(WaitingCredential {
            proof: verification.to_owned(),
            request,
        });
        let body = super::encode(&waiting)?;
        if body.len() > 64 * 1024 {
            return Err(Error::Limit);
        }
        tx.execute(
            "INSERT INTO app_document VALUES(?1,?2,?3)
            ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
            params![account, WAITING_CREDENTIALS, body],
        )?;
        stage_explicit(
            &tx,
            account,
            device,
            vec![Field {
                path: proof_path(),
                value: json!(verification),
            }],
            true,
        )?
    };
    tx.commit()?;
    Ok(staged)
}

pub(super) fn release_waiting_credential(
    db: &mut Connection,
    account: &str,
    device: &str,
) -> Result<()> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let body: Option<String> = tx
        .query_row(
            "SELECT body FROM app_document WHERE account=?1 AND service=?2",
            params![account, WAITING_CREDENTIALS],
            |row| row.get(0),
        )
        .optional()?;
    let Some(body) = body else { return Ok(()) };
    let Some(proof) = confirmed_proof(&tx, account)? else {
        return Ok(());
    };
    let waiting: Vec<WaitingCredential> = super::decode(&body)?;
    let mut matches = true;
    for entry in waiting {
        if proof.as_str() == Some(entry.proof.as_str()) {
            let fields = credential_fields(&tx, account, entry.request)?;
            stage_explicit(&tx, account, device, fields, false)?;
        } else {
            matches = false;
        }
    }
    tx.execute(
        "DELETE FROM app_document WHERE account=?1 AND service=?2",
        params![account, WAITING_CREDENTIALS],
    )?;
    tx.commit()?;
    if matches {
        Ok(())
    } else {
        Err(Error::InvalidTransition)
    }
}

pub(super) fn stage_explicit(
    db: &Connection,
    account: &str,
    device: &str,
    fields: Vec<Field>,
    seed: bool,
) -> Result<usize> {
    stage_mutations(
        db,
        account,
        device,
        fields.into_iter().map(|field| (field, false)),
        seed,
    )
}

pub(super) fn stage_deleted_field(
    db: &Connection,
    account: &str,
    device: &str,
    field: Field,
) -> Result<usize> {
    stage_mutations(db, account, device, [(field, true)], false)
}

fn stage_mutations(
    db: &Connection,
    account: &str,
    device: &str,
    fields: impl IntoIterator<Item = (Field, bool)>,
    seed: bool,
) -> Result<usize> {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()
        .and_then(|stamp| i64::try_from(stamp.as_millis()).ok())
        .ok_or(Error::InvalidTransition)?;
    let (cursor, mut clock) = read_stamp(db, account)?;
    let mut staged = 0;
    for (field, deleted) in fields {
        let id = field.validate(deleted)?;
        let mut cell = Cell::read(db, account, &id)?;
        if cell.field.as_ref() == (!deleted).then_some(&field)
            && (!deleted || cell.version > 0 || cell.pending.is_some())
        {
            continue;
        }
        clock = now.max(clock.saturating_add(1));
        if clock >= SAFE_INTEGER {
            return Err(Error::Limit);
        }
        cell.pending = Some(Edit {
            op_id: super::worker::id(&(device, &id, clock))?,
            time: clock,
            field: field.clone(),
            deleted,
            seed,
        });
        cell.field = (!deleted).then_some(field);
        cell.save(db, account, &id)?;
        staged += 1;
    }
    write_stamp(db, account, cursor, clock)?;
    Ok(staged)
}

pub(super) fn stage_content(
    db: &Connection,
    account: &str,
    device: &str,
    kind: &str,
    identity: &str,
    bytes: Option<&[u8]>,
) -> Result<()> {
    if let Some(bytes) = bytes {
        stage_explicit(
            db,
            account,
            device,
            portable_fields(kind, identity, bytes),
            false,
        )?;
    } else {
        let field = Field {
            path: vec![
                "portable".into(),
                "content".into(),
                content_key(kind, identity),
            ],
            value: Value::Null,
        };
        stage_mutations(db, account, device, [(field, true)], false)?;
    }
    Ok(())
}

pub(super) fn stored_content(
    db: &Connection,
    account: &str,
    kind: &str,
    id: &str,
    limit: usize,
) -> Result<Option<Vec<u8>>> {
    let Some(encoded) = portable_content(db, account, kind, id, limit)? else {
        return Ok(None);
    };
    let bytes = STANDARD.decode(encoded).map_err(|_| Error::InvalidInput)?;
    Ok(super::gzip::decode(&bytes, limit))
}

pub(super) const LOCAL_METADATA_KIND: &str = "nativeLocalMetadata";
pub(super) const LOCAL_LYRICS_KIND: &str = "nativeLocalLyrics";
pub(super) const LOCAL_TIMELINE_KIND: &str = "nativeLocalVideoTimeline";

pub(super) fn content_removed(
    db: &Connection,
    account: &str,
    kind: &str,
    identity: &str,
) -> Result<bool> {
    let key = content_key(kind, identity);
    let path = ["portable", "content", key.as_str()];
    let id = format!("merge:{}", super::worker::id(&path)?);
    let cell = Cell::read(db, account, &id)?;
    Ok(cell.field.is_none() && (cell.version > 0 || cell.pending.is_some()))
}

pub(super) fn watched_field(telegram: bool, id: String) -> Vec<String> {
    if telegram {
        vec!["videoWatched".into(), id]
    } else {
        let digest = id.strip_prefix("media:").unwrap_or(&id);
        vec![
            "portable".into(),
            "localVideo".into(),
            format!("{digest}:watched"),
        ]
    }
}

pub(super) fn watched_value(
    db: &Connection,
    account: &str,
    path: Vec<String>,
) -> Result<Option<bool>> {
    let id = format!("merge:{}", super::worker::id(&path)?);
    let cell = Cell::read(db, account, &id)?;
    Ok(match cell.field {
        Some(field) if field.path == path => field.value.as_bool(),
        None if cell.version > 0 || cell.pending.is_some() => Some(false),
        _ => None,
    })
}

pub(super) fn stage_watched(
    db: &Connection,
    account: &str,
    device: &str,
    telegram: bool,
    id: String,
    watched: bool,
) -> Result<()> {
    let field = Field {
        path: watched_field(telegram, id),
        value: json!(watched),
    };
    stage_mutations(db, account, device, [(field, telegram && !watched)], false)?;
    Ok(())
}

pub(super) fn capture_local_media(
    db: &Connection,
    account: &str,
    device: &str,
    scope: &str,
) -> Result<()> {
    let links: Option<String> = db.query_row(
        "SELECT body FROM app_document WHERE account=?1 AND service='flutter_backup:local_media_links'",
        [scope], |row| row.get(0),
    ).optional()?;
    let links: Value = links
        .as_deref()
        .map(decode)
        .transpose()?
        .unwrap_or_default();
    let mut lookup =
        db.prepare_cached("SELECT body FROM app_document WHERE account=?1 AND service=?2")?;
    let mut identity = |id: &str, video| -> Result<Option<String>> {
        if let Some(value) = backup::linked_identity(&links, id, video) {
            return Ok(Some(value.into()));
        }
        let body: Option<String> = lookup
            .query_row(
                params![scope, format!("local_media_identity:{id}")],
                |row| row.get(0),
            )
            .optional()?;
        body.as_deref().map(decode).transpose()
    };
    let mut fields = Vec::new();
    let mut append = |path: Vec<String>, value: Value| -> Result<()> {
        let id = format!("merge:{}", super::worker::id(&path)?);
        let cell = Cell::read(db, account, &id)?;
        if cell.version == 0 && cell.pending.is_none() {
            fields.push(Field { path, value });
        }
        Ok(())
    };
    let mut query = db.prepare_cached(
        "SELECT id,1 FROM native_video_watched WHERE scope=?1 AND telegram=0
         UNION ALL SELECT substr(service,length('watched_override:')+1),json_extract(body,'$') FROM app_document
         WHERE account=?1 AND service GLOB 'watched_override:*' LIMIT 50000"
    )?;
    let mut rows = query.query([scope])?;
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        if let Some(media) = identity(&id, true)? {
            append(watched_field(false, media), json!(row.get::<_, bool>(1)?))?;
        }
    }
    let mut query = db.prepare_cached(
        "SELECT service,body FROM app_document WHERE account=?1 AND
         (service='music_bookmark' OR service GLOB 'video_position:*') LIMIT 50000",
    )?;
    let mut rows = query.query([scope])?;
    while let Some(row) = rows.next()? {
        let slot: String = row.get(0)?;
        let body: String = row.get(1)?;
        let bookmark: super::PlaybackBookmark = decode(&body)?;
        let video = slot != "music_bookmark";
        let Some(digest) = identity(&bookmark.id, video)? else {
            continue;
        };
        let (domain, id) = if video {
            ("localVideo", format!("{digest}:position"))
        } else {
            ("musicPositions", format!("media:{digest}"))
        };
        append(
            vec!["portable".into(), domain.into(), id],
            json!(bookmark.resume_position(video)),
        )?;
    }
    let tx = db.unchecked_transaction()?;
    stage_explicit(&tx, account, device, fields, true)?;
    let mut query = tx.prepare_cached(
        "SELECT service,body FROM app_document WHERE account=?1
         AND (service GLOB 'metadata:true:device:*' OR service GLOB 'metadata:false:device:*'
           OR service GLOB 'artwork:true:device:*' OR service GLOB 'artwork:false:device:*')
         AND length(service) BETWEEN 84 AND 86 LIMIT 50000",
    )?;
    let mut rows = query.query([scope])?;
    while let Some(row) = rows.next()? {
        let service: String = row.get(0)?;
        let Some((kind, local)) = service.split_once(':') else {
            continue;
        };
        let Some((video, id)) = local.split_once(':') else {
            continue;
        };
        if id
            .strip_prefix("device:")
            .is_none_or(|digest| !backup::fingerprint(digest))
        {
            continue;
        }
        let Some(digest) = identity(id, video == "true")? else {
            continue;
        };
        let (kind, id) = if kind == "metadata" {
            (LOCAL_METADATA_KIND, format!("{video}:{digest}"))
        } else {
            (
                if video == "true" {
                    "videoArtwork"
                } else {
                    "mediaArtwork"
                },
                format!("media:{digest}"),
            )
        };
        let manifest = content_key(kind, &id);
        let path = ["portable", "content", manifest.as_str()];
        let cell = Cell::read(db, account, &format!("merge:{}", super::worker::id(&path)?))?;
        if cell.version != 0 || cell.pending.is_some() {
            continue;
        }
        let body: String = row.get(1)?;
        if kind == LOCAL_METADATA_KIND {
            let Some(record) = decode::<Option<super::metadata_provider::Record>>(&body)? else {
                continue;
            };
            if record.validate().is_ok() {
                stage_explicit(
                    &tx,
                    account,
                    device,
                    portable_fields(kind, &id, body.as_bytes()),
                    true,
                )?;
            }
        } else if let Some(image) = decode::<Option<super::artwork::Artwork>>(&body)?
            && let Ok(bytes) = STANDARD.decode(image.data)
            && bytes.len() <= 512 * 1024
        {
            stage_explicit(
                &tx,
                account,
                device,
                portable_fields(kind, &id, &bytes),
                true,
            )?;
            tx.execute(
                "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                params![scope, format!("{service}:worker"), encode(&account)?],
            )?;
        }
    }
    drop(rows);
    drop(query);
    let mut query = tx.prepare_cached(
        "SELECT service,body FROM app_document WHERE account=?1 AND service GLOB 'local_lyrics_edit:device:*'
         AND length(service)=89 LIMIT 50000"
    )?;
    let mut rows = query.query([scope])?;
    while let Some(row) = rows.next()? {
        let service: String = row.get(0)?;
        let Some(id) = service.strip_prefix("local_lyrics_edit:") else {
            continue;
        };
        let Some(digest) = identity(id, false)? else {
            continue;
        };
        let key = content_key(LOCAL_LYRICS_KIND, &digest);
        let path = ["portable", "content", key.as_str()];
        let cell = Cell::read(
            &tx,
            account,
            &format!("merge:{}", super::worker::id(&path)?),
        )?;
        if cell.version != 0 || cell.pending.is_some() {
            continue;
        }
        let raw: String = row.get(1)?;
        let Some((text, qrc)) = decode::<Option<(String, bool)>>(&raw)? else {
            continue;
        };
        if text.len() <= crate::lyrics::MAX_INPUT {
            let payload = encode(&(text, qrc))?;
            stage_explicit(
                &tx,
                account,
                device,
                portable_fields(LOCAL_LYRICS_KIND, &digest, payload.as_bytes()),
                true,
            )?;
        }
    }
    drop(rows);
    drop(query);
    let timeline = |field: &str| -> Result<BTreeMap<String, Value>> {
        let raw: Option<String> = tx
            .query_row(
                "SELECT body FROM app_document WHERE account=?1 AND service=?2",
                params![scope, format!("flutter_backup:video:{field}")],
                |row| row.get(0),
            )
            .optional()?;
        raw.as_deref()
            .map(decode)
            .transpose()
            .map(Option::unwrap_or_default)
    };
    let bookmarks = timeline("bookmarks")?;
    let segments = timeline("skipSegments")?;
    for id in bookmarks
        .keys()
        .chain(segments.keys().filter(|key| !bookmarks.contains_key(*key)))
        .take(50_000)
    {
        let Some(key) = id
            .strip_prefix("file:")
            .filter(|key| backup::fingerprint(key))
        else {
            continue;
        };
        let Some(digest) = identity(&format!("device:{key}"), true)? else {
            continue;
        };
        let name = content_key(LOCAL_TIMELINE_KIND, &digest);
        let path = ["portable", "content", name.as_str()];
        let cell = Cell::read(
            &tx,
            account,
            &format!("merge:{}", super::worker::id(&path)?),
        )?;
        if cell.version != 0 || cell.pending.is_some() {
            continue;
        }
        let mut value = serde_json::Map::new();
        for (kind, rows) in [
            ("bookmarks", bookmarks.get(id)),
            ("skipSegments", segments.get(id)),
        ] {
            if let Some(rows) = rows.and_then(Value::as_array) {
                let limit = if kind == "bookmarks" { 100 } else { 30 };
                value.insert(
                    kind.into(),
                    json!(rows.iter().take(limit).collect::<Vec<_>>()),
                );
            }
        }
        let payload = encode(&value)?;
        if !value.is_empty() && payload.len() <= 256 * 1024 {
            stage_explicit(
                &tx,
                account,
                device,
                portable_fields(LOCAL_TIMELINE_KIND, &digest, payload.as_bytes()),
                true,
            )?;
        }
    }
    tx.commit()?;
    Ok(())
}

pub(super) const SEASON_PIN_KIND: &str = "videoSeasonPin";

pub(super) fn stage_season_pin(
    db: &Connection,
    owner: &str,
    device: &str,
    id: &str,
    season: u32,
    seed: bool,
) -> Result<()> {
    let payload = encode(&(id, season))?;
    stage_explicit(
        db,
        owner,
        device,
        portable_fields(SEASON_PIN_KIND, id, payload.as_bytes()),
        seed,
    )?;
    Ok(())
}

pub(super) fn capture_season_pins(
    db: &Connection,
    owner: &str,
    device: &str,
    local: &str,
) -> Result<()> {
    let selected: Option<String> = db.query_row(
        "SELECT body FROM app_document WHERE account=?1 AND service='telegram_selected_account'",
        [local], |row| row.get(0),
    ).optional()?;
    let Some(Some(account)) = selected
        .as_deref()
        .map(decode::<Option<String>>)
        .transpose()?
    else {
        return Ok(());
    };
    let scope = super::telegram_scope(local, &account);
    let mut query = db.prepare_cached(
        "SELECT substr(service,length('video_season_pin:')+1),body FROM app_document WHERE account=?1
         AND service GLOB 'video_season_pin:*' LIMIT 50000"
    )?;
    let mut rows = query.query([scope])?;
    let tx = db.unchecked_transaction()?;
    while let Some(row) = rows.next()? {
        let id: String = row.get(0)?;
        let name = content_key(SEASON_PIN_KIND, &id);
        let path = ["portable", "content", name.as_str()];
        let cell = Cell::read(&tx, owner, &format!("merge:{}", super::worker::id(&path)?))?;
        if cell.version == 0 && cell.pending.is_none() {
            let body: String = row.get(1)?;
            stage_season_pin(&tx, owner, device, &id, decode(&body)?, true)?;
        }
    }
    drop(rows);
    tx.commit()?;
    Ok(())
}

pub(super) fn season_pin_projection(
    db: &Connection,
    owner: &str,
    chat: i64,
) -> Result<BTreeMap<String, u32>> {
    let mut query = db.prepare_cached(
        "SELECT json_extract(body,'$.path[2]') FROM app_record WHERE account=?1 AND body IS NOT NULL
         AND json_extract(body,'$.path[0]')='portable' AND json_extract(body,'$.path[1]')='content'
         AND json_extract(body,'$.path[2]') GLOB 'videoSeasonPin:*' LIMIT 50000"
    )?;
    let prefix = format!("{chat}:");
    let mut rows = query.query([owner])?;
    let mut pins = BTreeMap::new();
    while let Some(row) = rows.next()? {
        let name: String = row.get(0)?;
        let Some(encoded) = portable_content_key(db, owner, &name, 512).ok().flatten() else {
            continue;
        };
        let Ok(bytes) = STANDARD.decode(encoded) else {
            continue;
        };
        let Some(clear) = super::gzip::decode(&bytes, 512) else {
            continue;
        };
        let Ok((id, season)) = serde_json::from_slice::<(String, u32)>(&clear) else {
            continue;
        };
        if id.starts_with(&prefix)
            && backup::telegram_message_id(&id)
            && season <= 999
            && content_key(SEASON_PIN_KIND, &id) == name
            && pins.len() < 4096
        {
            pins.insert(id, season);
        }
    }
    Ok(pins)
}

pub(super) fn visualizer_value(key: &str, value: &Value) -> bool {
    match key {
        "spectrum" => value.as_str().is_some_and(|value| {
            matches!(
                value,
                "line"
                    | "bars"
                    | "radial"
                    | "fine"
                    | "wide"
                    | "led"
                    | "outline"
                    | "glow"
                    | "mirror"
                    | "wave"
                    | "ridge"
                    | "halo"
                    | "inward"
            )
        }),
        "palette" => value.as_str().is_some_and(|value| {
            matches!(
                value,
                "prism"
                    | "classic"
                    | "steelblue"
                    | "aurora"
                    | "sunset"
                    | "ember"
                    | "glacier"
                    | "orchid"
                    | "mint"
                    | "neon"
                    | "sakura"
                    | "marine"
                    | "sand"
            )
        }),
        "fps" => value
            .as_u64()
            .is_some_and(|value| matches!(value, 20 | 23 | 29 | 30 | 60 | 90 | 100 | 120 | 144)),
        "songMotion" | "cycle" => value.is_boolean(),
        "preset" => value
            .as_str()
            .is_some_and(|name| name.encode_utf16().count() <= 300),
        "cycleSeconds" => matches!(value.as_u64(), Some(15 | 30 | 60)),
        "rotation" => {
            value["catalogue"]
                .as_str()
                .is_some_and(|name| name.len() <= 64)
                && value["seed"]
                    .as_u64()
                    .is_some_and(|seed| (1..(1_u64 << 32)).contains(&seed))
                && value["position"]
                    .as_u64()
                    .is_some_and(|position| position < (1_u64 << 48))
        }
        _ => false,
    }
}

pub(super) fn stage_visualizer(
    db: &Connection,
    account: &str,
    device: &str,
    key: &str,
    value: Value,
) -> Result<()> {
    stage_explicit(
        db,
        account,
        device,
        vec![Field {
            path: vec!["visualizer".into(), key.into()],
            value,
        }],
        false,
    )?;
    Ok(())
}

pub(super) fn stage_channel_preferences(
    db: &Connection,
    owner: &str,
    device: &str,
    chat: &str,
    value: Value,
) -> Result<()> {
    stage_explicit(
        db,
        owner,
        device,
        vec![Field {
            path: vec!["videoRecord".into(), "channelSettings".into(), chat.into()],
            value,
        }],
        false,
    )?;
    Ok(())
}

pub(super) fn stage_subtitle_style(
    db: &Connection,
    account: &str,
    device: &str,
    key: &str,
    value: Value,
) -> Result<()> {
    stage_explicit(
        db,
        account,
        device,
        vec![Field {
            path: vec!["videoRecord".into(), "subtitleStyle".into(), key.into()],
            value,
        }],
        false,
    )?;
    Ok(())
}

pub(super) fn stage_playback_position(
    db: &Connection,
    account: &str,
    device: &str,
    kind: &str,
    id: String,
    position: u64,
) -> Result<()> {
    let field = Field {
        path: vec!["portable".into(), kind.into(), id],
        value: json!(position),
    };
    stage_explicit(db, account, device, vec![field], false)?;
    Ok(())
}

pub(super) fn stage_lyrics(
    db: &Connection,
    account: &str,
    device: &str,
    id: &str,
    document: &Value,
) -> Result<()> {
    if !super::backup::telegram_message_id(id) {
        return Err(Error::InvalidInput);
    }
    let rows = document["lines"].as_array().ok_or(Error::InvalidInput)?;
    let mut lines = Vec::new();
    for row in rows.iter().take(2000) {
        let mut segments = Vec::new();
        let mut offset = 0;
        if let Some(parts) = row["segments"].as_array() {
            for part in parts.iter().take(512) {
                let width = part["text"]
                    .as_str()
                    .map_or(0, |text| text.encode_utf16().count());
                if width > 0 && part["start_ms"].as_u64().is_some() {
                    segments.push(json!([
                        offset,
                        offset + width,
                        part["start_ms"],
                        part["end_ms"]
                    ]));
                }
                offset += width;
            }
        }
        lines.push(json!([row["position_ms"], row["text"], segments]));
    }
    let payload = json!({"plain":document["plain"].as_str().unwrap_or_default(),"lines":lines,"imported":true});
    let bytes = super::encode(&payload)?.into_bytes();
    if bytes.len() > 2 * 1024 * 1024 {
        return Err(Error::Limit);
    }
    stage_explicit(
        db,
        account,
        device,
        portable_fields("lyrics", id, &bytes),
        false,
    )?;
    Ok(())
}

pub(super) fn preference_manifests(db: &Connection, account: &str) -> Result<Vec<Value>> {
    let mut query = db.prepare_cached(
        "SELECT json_extract(body,'$.path[2]') FROM app_record WHERE account=?1 AND body IS NOT NULL
         AND json_extract(body,'$.path[0]')='portable' AND json_extract(body,'$.path[1]')='content'
         AND json_extract(body,'$.path[2]') LIKE 'appPreference:%'
         ORDER BY version DESC,id LIMIT 5000"
    )?;
    let mut rows = query.query([account])?;
    let mut result = Vec::new();
    let mut size = 0;
    while let Some(row) = rows.next()? {
        let key: String = row.get(0)?;
        if key
            .strip_prefix("appPreference:")
            .is_none_or(|id| !backup::fingerprint(id))
        {
            continue;
        }
        if let Ok(Some(compressed)) = portable_content_key(db, account, &key, 6000) {
            size += compressed.len();
            if size > 5 * 1024 * 1024 {
                break;
            }
            result.push(json!({"key":key,"compressed":compressed}));
        }
    }
    Ok(result)
}

pub(super) fn portable_content(
    db: &Connection,
    account: &str,
    kind: &str,
    identity: &str,
    max_bytes: usize,
) -> Result<Option<String>> {
    portable_content_key(db, account, &content_key(kind, identity), max_bytes)
}

fn portable_content_key(
    db: &Connection,
    account: &str,
    name: &str,
    max_bytes: usize,
) -> Result<Option<String>> {
    let read = |kind: &str, key: String| {
        live_field(db, account, vec!["portable".into(), kind.into(), key])
    };
    let Some(header) = read("content", name.to_owned())? else {
        return Ok(None);
    };
    let Some(digest) = header["digest"].as_str().filter(|value| {
        value.len() == 64
            && value
                .bytes()
                .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
    }) else {
        return Err(Error::InvalidInput);
    };
    let max_parts = (max_bytes * 2).div_ceil(10_000).min(420) as u64;
    let count = header["parts"]
        .as_u64()
        .filter(|count| (1..=max_parts).contains(count))
        .ok_or(Error::Limit)?;
    let mut encoded = String::new();
    for index in 0..count {
        let Some(part) = read("contentPart", format!("{digest}:{index}"))? else {
            return Ok(None);
        };
        let chunk = part
            .as_str()
            .filter(|part| (1..=10_000).contains(&part.len()))
            .ok_or(Error::InvalidInput)?;
        if encoded.len() + chunk.len() > max_bytes * 2 {
            return Err(Error::Limit);
        }
        encoded.push_str(chunk);
    }
    let compressed = STANDARD.decode(&encoded).map_err(|_| Error::InvalidInput)?;
    if format!("{:x}", Sha256::digest(&compressed)) != digest {
        return Err(Error::InvalidInput);
    }
    Ok(Some(encoded))
}

pub(super) fn tmdb_credential(db: &Connection, account: &str, user: &str) -> Result<Value> {
    let compressed =
        portable_content(db, account, "tmdbCredential", "primary", 6000)?.ok_or(Error::NotFound)?;
    Ok(
        json!({"iterations":210000,"salt":format!("auralis/deepl/v1/{user}"),
        "aad":format!("auralis/tmdb/credential/v1/{account}"),"compressed":compressed}),
    )
}

// Reveal only the live selected sealed cell. Deleted or superseded choices
// cannot fall back to stale credentials from the local replica.
pub(super) fn selected_deepl(db: &Connection, account: &str, user: &str) -> Result<Value> {
    let live = |domain: &str, name: &str, validate: fn(&Value) -> bool| -> Result<Value> {
        let path = vec![domain.to_owned(), name.to_owned()];
        let field = live_field(db, account, path)?.ok_or(Error::NotFound)?;
        if !validate(&field) {
            return Err(Error::InvalidInput);
        }
        Ok(field)
    };
    let verification = live("credentialProof", "key", proof)?;
    let selected = live("credentialChoice", "selected", proof)?;
    let id = selected.as_str().ok_or(Error::InvalidInput)?;
    let encoded = live("credential", id, encrypted)?;
    Ok(
        json!({"iterations":210000,"salt":format!("auralis/deepl/v1/{user}"),
        "proof":verification,"id":selected,"aad":format!("auralis/deepl/record/{id}"),"sealed":encoded}),
    )
}

fn project_preferences<'a>(
    db: &Connection,
    account: &str,
    current: &Preferences,
    fields: impl IntoIterator<Item = &'a Field>,
) -> Result<Option<Preferences>> {
    let mut changes = fields
        .into_iter()
        .filter_map(|field| {
            let [kind, key] = field.path.as_slice() else {
                return None;
            };
            let mappings = match kind.as_str() {
                "preference" => backup::FIELDS,
                "videoSetting" => backup::VIDEO_FIELDS,
                _ => return None,
            };
            mappings
                .iter()
                .find(|(wire, _)| *wire == key)
                .map(|(_, native)| (*native, &field.value))
        })
        .peekable();
    if changes.peek().is_none() {
        return Ok(None);
    }
    let mut candidate = serde_json::to_value(current).map_err(|_| Error::Storage)?;
    for (key, value) in changes {
        candidate[key] = value.clone();
    }
    let projected: Preferences = serde_json::from_value(candidate).map_err(|_| Error::Storage)?;
    projected.validate()?;
    if &projected == current {
        return Ok(None);
    }
    db.execute(
        "INSERT INTO app_document VALUES(?1,'preferences',?2)
         ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
        params![account, encode(&projected)?],
    )?;
    Ok(Some(projected))
}

fn read_stamp(db: &Connection, account: &str) -> Result<(i64, i64)> {
    Ok(db
        .query_row(
            "SELECT cursor,clock FROM app_replica WHERE account=?1",
            [account],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .optional()?
        .unwrap_or_default())
}

fn write_stamp(db: &Connection, account: &str, cursor: i64, clock: i64) -> Result<()> {
    db.execute(
        "INSERT INTO app_replica VALUES(?1,?2,?3)
        ON CONFLICT(account) DO UPDATE SET cursor=excluded.cursor,clock=excluded.clock",
        params![account, cursor, clock],
    )?;
    Ok(())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WorkerPage {
    ok: bool,
    cursor: i64,
    has_more: bool,
    changes: Vec<WorkerChange>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct WorkerChange {
    sequence: i64,
    version: i64,
    changed_at: i64,
    entity_type: Entity,
    entity_id: String,
    operation: Operation,
    device_id: String,
    operation_id: String,
    payload: Value,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Entity {
    Favorites,
    Merge,
}

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
enum Operation {
    Upsert,
    Delete,
}

impl WorkerPage {
    pub(super) fn normalize_native(
        self,
        device: String,
        base_cursor: i64,
        nonce: &str,
    ) -> Result<(MergePage, bool)> {
        if self.changes.len() > BATCH_LIMIT {
            return Err(Error::Limit);
        }
        let retries = self
            .changes
            .iter()
            .map(|change| {
                Ok((
                    change.sequence,
                    super::worker::id(&(nonce, "rebase", change.sequence))?,
                ))
            })
            .collect::<Result<_>>()?;
        let more = self.has_more;
        Ok((self.normalize(device, base_cursor, retries)?, more))
    }

    pub fn normalize(
        self,
        device: String,
        base_cursor: i64,
        retry_ids: BTreeMap<i64, String>,
    ) -> Result<MergePage> {
        if !self.ok || self.changes.len() > BATCH_LIMIT || retry_ids.len() > self.changes.len() {
            return Err(Error::InvalidInput);
        }
        let mut retries = retry_ids;
        let mut changes = Vec::with_capacity(self.changes.len());
        for raw in self.changes {
            let deleted = raw.operation == Operation::Delete;
            let (kind, field, time) = match raw.entity_type {
                Entity::Favorites => {
                    let expected = if deleted {
                        Value::Null
                    } else {
                        json!({"mediaId":raw.entity_id,"favorite":true})
                    };
                    if expected != raw.payload {
                        return Err(Error::InvalidInput);
                    }
                    (
                        "favorites",
                        Field {
                            path: vec!["favorite".to_owned(), raw.entity_id.clone()],
                            value: Value::Bool(true),
                        },
                        raw.changed_at,
                    )
                }
                Entity::Merge => {
                    let payload = raw.payload.as_object().ok_or(Error::InvalidInput)?;
                    if payload.len() != if deleted { 2 } else { 3 }
                        || payload.contains_key("value") == deleted
                    {
                        return Err(Error::InvalidInput);
                    }
                    let path = serde_json::from_value(
                        payload.get("path").ok_or(Error::InvalidInput)?.clone(),
                    )
                    .map_err(|_| Error::InvalidInput)?;
                    let time = payload
                        .get("editedAt")
                        .and_then(Value::as_i64)
                        .ok_or(Error::InvalidInput)?;
                    let value = payload.get("value").cloned().unwrap_or_default();
                    ("merge", Field { path, value }, time)
                }
            };
            changes.push(Change {
                id: format!("{kind}:{}", raw.entity_id),
                sequence: raw.sequence,
                version: raw.version,
                actor: raw.device_id,
                op_id: raw.operation_id,
                time,
                deleted,
                field,
                retry_id: retries.remove(&raw.sequence),
                local: None,
                base_version: None,
            });
        }
        if !retries.is_empty() {
            return Err(Error::InvalidInput);
        }
        Ok(MergePage {
            device,
            base_cursor,
            end: self.cursor,
            has_more: self.has_more,
            changes,
        })
    }
}

#[cfg(test)]
mod projection_tests {
    use super::*;
    use crate::application::service::repository::Repository;

    #[test]
    fn projection_preserves_other_fields_and_rolls_back_with_invalid_pages() {
        let mut repository = Repository::open(Connection::open_in_memory().unwrap()).unwrap();
        let mut preferences = Preferences::default();
        preferences.volume = 39.0;
        let field = Field {
            path: vec!["preference".into(), "repeatMode".into()],
            value: json!("all"),
        };
        let id = field.validate(false).unwrap();
        let change = |sequence, version, value| Change {
            id: id.clone(),
            sequence,
            version,
            actor: "peer".into(),
            op_id: format!("operation-{sequence}"),
            time: sequence,
            deleted: false,
            field: Field {
                value,
                ..field.clone()
            },
            retry_id: None,
            local: None,
            base_version: None,
        };
        let page = |changes: Vec<Change>| MergePage {
            device: "device".into(),
            base_cursor: 0,
            end: changes.last().unwrap().sequence,
            has_more: false,
            changes,
        };
        let invalid = page(vec![change(1, 1, json!("all")), change(2, 3, json!("one"))]);
        assert!(Replica::apply(&mut repository.db, "owner", invalid, &mut preferences).is_err());
        assert_eq!(read_stamp(&repository.db, "owner").unwrap().0, 0);
        assert_eq!(serde_json::to_value(&preferences).unwrap()["repeat"], "off");

        let accepted = page(vec![change(1, 1, json!("all"))]);
        Replica::apply(&mut repository.db, "owner", accepted, &mut preferences).unwrap();
        assert_eq!(serde_json::to_value(&preferences).unwrap()["repeat"], "all");
        let restored: Preferences = repository.load_document("owner", "preferences").unwrap();
        assert!(restored == preferences);
        assert_eq!(restored.volume, 39.0);
        let other: Preferences = repository.load_document("other", "preferences").unwrap();
        assert_eq!(serde_json::to_value(other).unwrap()["repeat"], "off");
    }
}
