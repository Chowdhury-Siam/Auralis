//! A saved catalogue binds to the effective Video publication by fingerprint.
//! Short reads of that revision also include any committed Telegram overlay.
use super::{Publication, Result, live, open, raw};
use rusqlite::{OptionalExtension, params};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
};

#[path = "video_catalogue_build.rs"]
mod catalogue;

#[path = "video_series.rs"]
pub(super) mod series;

#[derive(Deserialize)]
#[serde(tag = "operation", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    #[serde(rename = "video_binding")]
    Binding { chat: i64 },
    #[serde(rename = "video_tracks")]
    Tracks {
        chat: i64,
        revision: i64,
        ids: Vec<String>,
    },
    #[serde(rename = "video_build_catalogue")]
    BuildCatalogue {
        chat: i64,
        rules: String,
        force_mixed: bool,
        policy: Option<Box<catalogue::Policy>>,
        #[serde(default)]
        standalone: bool,
        expected_publication: Option<i64>,
        #[serde(default)]
        provider_projection: bool,
    },
    #[serde(rename = "video_mixed_refresh_plan")]
    MixedRefreshPlan {
        chat: i64,
        revision: i64,
        #[serde(default)]
        scheduled: bool,
    },
    #[serde(rename = "video_mixed_refresh_commit")]
    MixedRefreshCommit {
        chat: i64,
        revision: i64,
        offset: usize,
        results: BTreeMap<String, Value>,
        #[serde(default)]
        edits: Option<BTreeMap<String, Value>>,
        #[serde(default)]
        pins: BTreeMap<String, u32>,
    },
    #[serde(rename = "video_mixed_window")]
    MixedWindow {
        chat: i64,
        revision: i64,
        offset: usize,
        limit: usize,
        text: String,
        sort: String,
        group: Option<String>,
        projection: Option<String>,
    },
    #[serde(rename = "video_mixed_capture")]
    MixedCapture {
        chat: i64,
        revision: i64,
        media: String,
        projection: Option<String>,
    },
    #[serde(rename = "video_capture_browse")]
    CaptureBrowse {
        chat: i64,
        revision: i64,
        media: String,
        position: Option<usize>,
        sort: BrowseSort,
        #[serde(default)]
        durations: Value,
    },
    #[serde(rename = "video_capture_order")]
    CaptureOrder {
        chat: i64,
        revision: i64,
        media: String,
        ids: Vec<String>,
    },
}

#[derive(Clone, Copy, Deserialize, serde::Serialize)]
#[serde(rename_all = "snake_case")]
enum BrowseSort {
    Newest,
    Oldest,
    Artist,
    Duration,
    Title,
}

/// The native title view is enabled only for publications with plain labels.
pub(super) fn plain_title_key(title: &str) -> Vec<u8> {
    if let Some((name, season, episode)) = plain_display_episode(title) {
        let mut key = name.to_ascii_lowercase().into_bytes();
        key.extend_from_slice(b" - s");
        key.extend_from_slice(&season.to_be_bytes());
        key.extend_from_slice(&episode.to_be_bytes());
        key
    } else {
        title.to_ascii_lowercase().into_bytes()
    }
}

pub(super) fn plain_display_episode(title: &str) -> Option<(&str, u32, u32)> {
    let (name, code) = title.rsplit_once(' ')?;
    if !crate::identification::is_plain_video_name(name) {
        return None;
    }
    let code = code.to_ascii_lowercase();
    let (season, episode) = code.strip_prefix('s')?.split_once('e')?;
    if !(1..=3).contains(&season.len())
        || !(1..=4).contains(&episode.len())
        || !season
            .bytes()
            .chain(episode.bytes())
            .all(|byte| byte.is_ascii_digit())
    {
        return None;
    }
    let (season, episode) = (season.parse().ok()?, episode.parse().ok()?);
    (season > 0 && episode > 0).then_some((name, season, episode))
}

fn installed_fingerprint_matches(
    path: &Path,
    db: &rusqlite::Connection,
    publication: &Publication,
    fingerprint: &str,
) -> Result<bool> {
    use std::{collections::VecDeque, path::PathBuf, sync::Mutex, time::SystemTime};
    type Key = (
        PathBuf,
        i64,
        i64,
        String,
        Option<SystemTime>,
        Option<SystemTime>,
    );
    static CHECKS: Mutex<VecDeque<(Key, bool)>> = Mutex::new(VecDeque::new());
    let meta = std::fs::metadata(path).map_err(|_| rusqlite::Error::InvalidQuery)?;
    let key = (
        path.to_owned(),
        publication.chat,
        publication.revision,
        fingerprint.into(),
        meta.created().ok(),
        meta.modified().ok(),
    );
    if let Ok(cache) = CHECKS.lock()
        && let Some((_, matched)) = cache.iter().find(|(previous, _)| previous == &key)
    {
        return Ok(*matched);
    }
    let matched = binding(db, publication, |_| true)?
        .is_some_and(|value| value["fingerprint"].as_str() == Some(fingerprint));
    if let Ok(mut cache) = CHECKS.lock() {
        if cache.len() == 32 {
            cache.pop_front();
        }
        cache.push_back((key, matched));
    }
    Ok(matched)
}

fn mixed_projection(
    path: &Path,
    chat: i64,
    revision: i64,
    expected: Option<&str>,
) -> Result<Option<(std::path::PathBuf, String)>> {
    let parent = path.parent().ok_or(rusqlite::Error::InvalidQuery)?;
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    let Some(publication) =
        Publication::open(&tx, chat)?.filter(|publication| publication.revision == revision)
    else {
        return Ok(None);
    };
    let installed = parent.join("catalogue.sqlite3");
    if let Ok(Some((projection, fingerprint))) =
        crate::catalogue_store::installed_projection(&installed, chat)
        && expected.is_none_or(|id| id == projection)
        && installed_fingerprint_matches(path, &tx, &publication, &fingerprint)?
    {
        return Ok(Some((installed, projection)));
    }
    let provider = parent.join("catalogue-native-provider.sqlite3");
    if let Some((_, rules)) = provider_state(&tx, chat, revision)?
        && let Some(id) =
            crate::catalogue_store::stored_projection_revision(&provider, chat, &rules)
                .map_err(|_| rusqlite::Error::InvalidQuery)?
        && expected.is_none_or(|expected| expected == id)
    {
        return Ok(Some((provider, id)));
    }
    drop(tx);
    drop(db);
    Ok(mixed_seed(path, chat, revision)?
        .filter(|(_, id)| expected.is_none_or(|expected| expected == id)))
}

fn mixed_seed(path: &Path, chat: i64, revision: i64) -> Result<Option<(PathBuf, String)>> {
    let target = path
        .parent()
        .ok_or(rusqlite::Error::InvalidQuery)?
        .join("catalogue-android.sqlite3");
    let rules = format!(
        "{:x}",
        Sha256::digest(format!("auralis-android-mixed-v1:{revision}"))
    );
    let read = || {
        crate::catalogue_store::projection_revision(&target, chat, &rules)
            .map_err(|_| rusqlite::Error::InvalidQuery)
    };
    if let Some(id) = read()? {
        return Ok(Some((target, id)));
    }
    let result = request(
        path,
        json!({"operation":"video_build_catalogue","chat":chat,
        "rules":rules,"force_mixed":true,"standalone":true,"expected_publication":revision}),
    )?;
    if result
        .as_ref()
        .is_none_or(|value| value["revision"] != revision)
    {
        return Ok(None);
    }
    Ok(read()?.map(|id| (target, id)))
}

const PROVIDER_SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS native_catalogue_refresh (
        chat INTEGER PRIMARY KEY, publication INTEGER NOT NULL, offset INTEGER NOT NULL, rules TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS native_catalogue_provider (
        chat INTEGER NOT NULL, id TEXT NOT NULL, body TEXT NOT NULL, PRIMARY KEY(chat,id)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS native_catalogue_refresh_clock (
        chat INTEGER PRIMARY KEY, publication INTEGER NOT NULL, checked INTEGER NOT NULL
    );";

fn provider_state(
    db: &rusqlite::Connection,
    chat: i64,
    revision: i64,
) -> Result<Option<(usize, String)>> {
    let exists: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema
        WHERE type='table' AND name='native_catalogue_refresh')",
        [],
        |row| row.get(0),
    )?;
    if !exists {
        return Ok(None);
    }
    db.query_row(
        "SELECT offset,rules FROM native_catalogue_refresh WHERE chat=?1 AND publication=?2",
        params![chat, revision],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
    .optional()
}

fn provider_page(path: &Path, chat: i64, revision: i64, offset: usize) -> Result<Option<Value>> {
    let Some((target, projection)) = mixed_seed(path, chat, revision)? else {
        return Ok(None);
    };
    let Some(raw) = crate::catalogue_store::posters(
        &target,
        chat,
        &projection,
        &json!({"sort":"title","text":"","offset":offset,"limit":8}).to_string(),
    )
    .map_err(|_| rusqlite::Error::InvalidQuery)?
    else {
        return Ok(None);
    };
    let data: Value = serde_json::from_slice(&raw).map_err(invalid)?;
    let total = data[0]
        .as_u64()
        .and_then(|n| usize::try_from(n).ok())
        .ok_or(rusqlite::Error::InvalidQuery)?;
    let start = if offset >= total { 0 } else { offset };
    if start != offset {
        return provider_page(path, chat, revision, start);
    }
    let rows = data[1].as_array().ok_or(rusqlite::Error::InvalidQuery)?;
    let candidates: Vec<_> = rows
        .iter()
        .filter_map(|row| {
            let id = row[0].as_str()?.strip_prefix("auto-")?;
            if id.len() != 64 {
                return None;
            }
            let title = row[4][0]
                .as_str()
                .filter(|title| !title.is_empty() && title.encode_utf16().count() <= 256)?;
            Some(json!({"id":row[0],"title":title,"year":row[4][2]}))
        })
        .collect();
    Ok(Some(
        json!({"offset":offset,"next":offset+rows.len(),"total":total,"candidates":candidates}),
    ))
}

fn provider_commit(
    path: &Path,
    chat: i64,
    revision: i64,
    offset: usize,
    results: BTreeMap<String, Value>,
    edits: Option<BTreeMap<String, Value>>,
    pins: BTreeMap<String, u32>,
) -> Result<Option<Value>> {
    if edits.as_ref().is_some_and(|edits| {
        edits.len() > 50_000
            || edits
                .keys()
                .any(|key| !crate::catalogue_store::portable_edit_key(key))
            || serde_json::to_vec(edits).map_or(true, |bytes| bytes.len() > 8 * 1024 * 1024)
    }) || pins.len() > 4096
    {
        return Ok(None);
    }
    let Some(plan) = provider_page(path, chat, revision, offset)? else {
        return Ok(None);
    };
    if plan["offset"].as_u64() != Some(offset as u64) || results.len() > 8 {
        return Ok(None);
    }
    let candidates = plan["candidates"]
        .as_array()
        .ok_or(rusqlite::Error::InvalidQuery)?;
    if results.iter().any(|(id, record)| {
        !candidates
            .iter()
            .any(|row| row["id"].as_str() == Some(id.as_str()))
            || !record.is_object()
            || record.to_string().len() > 128 * 1024
    }) {
        return Ok(None);
    }
    let mut db = open(path, true)?;
    let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    if Publication::open(&tx, chat)?.is_none_or(|p| p.revision != revision) {
        return Ok(None);
    }
    tx.execute_batch(PROVIDER_SCHEMA)?;
    let prior = provider_state(&tx, chat, revision)?;
    let current = prior.as_ref().map_or(0, |(offset, _)| *offset);
    if current != offset
        && !(offset == 0 && current >= plan["total"].as_u64().unwrap_or_default() as usize)
    {
        return Ok(None);
    }
    if offset == 0 {
        tx.execute(
            "DELETE FROM native_catalogue_provider WHERE chat=?1",
            [chat],
        )?;
    }
    let count = results.len();
    for (id, record) in results {
        tx.execute(
            "INSERT OR REPLACE INTO native_catalogue_provider VALUES(?1,?2,?3)",
            params![chat, id, record.to_string()],
        )?;
    }
    let next = plan["next"].as_i64().ok_or(rusqlite::Error::InvalidQuery)?;
    let total = plan["total"]
        .as_i64()
        .ok_or(rusqlite::Error::InvalidQuery)?;
    let provider = path
        .parent()
        .ok_or(rusqlite::Error::InvalidQuery)?
        .join("catalogue-native-provider.sqlite3");
    if next < total {
        let rules = prior.map(|(_, rules)| rules).unwrap_or_default();
        let projection =
            crate::catalogue_store::stored_projection_revision(&provider, chat, &rules)
                .map_err(|_| rusqlite::Error::InvalidQuery)?;
        tx.execute(
            "INSERT OR REPLACE INTO native_catalogue_refresh VALUES(?1,?2,?3,?4)",
            params![chat, revision, next, rules],
        )?;
        tx.commit()?;
        return Ok(Some(
            json!({"updated":count,"next":next,"total":total,"projection":projection}),
        ));
    }
    let mut policy = {
        let mut matches = BTreeMap::new();
        let mut aliases = BTreeMap::new();
        let mut names = BTreeMap::new();
        let mut seasons = BTreeMap::new();
        let mut relations = BTreeMap::new();
        let mut query = tx.prepare(
            "SELECT id,body FROM native_catalogue_provider WHERE chat=?1 ORDER BY id LIMIT 4096",
        )?;
        let mut rows = query.query([chat])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let data: String = row.get(1)?;
            let recipe: Value = serde_json::from_str(&data).map_err(invalid)?;
            if recipe["match"].is_object() {
                matches.insert(id.clone(), recipe["match"].clone());
            }
            if recipe["aliases"].is_array() {
                aliases.insert(id, recipe["aliases"].clone());
            }
            for (key, target) in [
                ("names", &mut names),
                ("seasons", &mut seasons),
                ("relations", &mut relations),
            ] {
                if let Some(fields) = recipe[key].as_object() {
                    target.extend(fields.clone());
                }
            }
        }
        json!({"matches":matches,"aliases":aliases,"provider_names":names,"seasons":seasons,"relations":relations,"remote_titles":true})
    };
    let mut exact = false;
    let installed = path
        .parent()
        .ok_or(rusqlite::Error::InvalidQuery)?
        .join("catalogue.sqlite3");
    if let Ok(Some((installed_revision, fingerprint))) =
        crate::catalogue_store::inherited_projection(&installed, chat)
        && let Some(publication) = Publication::open(&tx, chat)?
        && installed_fingerprint_matches(path, &tx, &publication, &fingerprint)?
    {
        policy["preserve_assignments"] = json!(true);
        let inherited =
            crate::catalogue_store::inherited_edits(&installed, chat, &installed_revision)
                .map_err(|_| rusqlite::Error::InvalidQuery)?;
        exact = inherited["exact"] == true;
        policy["edits"] = inherited["edits"].clone();
        policy["pins"] = inherited["pins"].clone();
    }
    if !exact && let Some(edits) = edits {
        policy["edits"] = json!(edits);
        policy["preserve_assignments"] = json!(true);
    }
    if !pins.is_empty() {
        if !policy["pins"].is_object() {
            policy["pins"] = json!({});
        }
        if let (Some(target), Value::Object(pins)) = (policy["pins"].as_object_mut(), json!(pins)) {
            target.extend(pins);
        }
    }
    let rules = format!(
        "{:x}",
        Sha256::digest(json!([revision, &policy]).to_string())
    );
    if crate::catalogue_store::stored_projection_revision(&provider, chat, &rules)
        .map_err(|_| rusqlite::Error::InvalidQuery)?.is_none()
        && request(path,json!({"operation":"video_build_catalogue","chat":chat,"rules":rules,"policy":policy,
            "force_mixed":true,"standalone":true,"expected_publication":revision,"provider_projection":true}))?.is_none()
    { return Ok(None); }
    let projection = crate::catalogue_store::stored_projection_revision(&provider, chat, &rules)
        .map_err(|_| rusqlite::Error::InvalidQuery)?;
    tx.execute(
        "INSERT OR REPLACE INTO native_catalogue_refresh VALUES(?1,?2,?3,?4)",
        params![chat, revision, next, rules],
    )?;
    tx.execute(
        "INSERT OR REPLACE INTO native_catalogue_refresh_clock VALUES(?1,?2,unixepoch())",
        params![chat, revision],
    )?;
    tx.commit()?;
    Ok(Some(
        json!({"updated":count,"next":next,"total":total,"projection":projection}),
    ))
}

fn invalid(_: serde_json::Error) -> rusqlite::Error {
    rusqlite::Error::InvalidQuery
}

pub(super) fn request(path: &Path, input: Value) -> Result<Option<Value>> {
    let request: Request = serde_json::from_value(input).map_err(invalid)?;
    let request = match request {
        Request::MixedRefreshPlan {
            chat,
            revision,
            scheduled,
        } => {
            let db = open(path, false)?;
            let offset = provider_state(&db, chat, revision)?.map_or(0, |(offset, _)| offset);
            if Publication::open(&db, chat)?.is_none_or(|p| p.revision != revision) {
                return Ok(None);
            }
            drop(db);
            let plan = provider_page(path, chat, revision, offset)?;
            if scheduled
                && let Some(plan) = &plan
                && plan["offset"] == 0
            {
                let db = open(path, false)?;
                let exists: bool = db.query_row(
                    "SELECT EXISTS(SELECT 1 FROM sqlite_schema
                    WHERE name='native_catalogue_refresh_clock')",
                    [],
                    |row| row.get(0),
                )?;
                if exists
                    && db.query_row(
                        "SELECT EXISTS(SELECT 1 FROM native_catalogue_refresh_clock
                    WHERE chat=?1 AND publication=?2 AND checked>unixepoch()-86400)",
                        params![chat, revision],
                        |row| row.get::<_, bool>(0),
                    )?
                {
                    return Ok(Some(json!({"due":false})));
                }
            }
            return Ok(plan.map(|mut plan| {
                plan["due"] = json!(true);
                plan
            }));
        }
        Request::MixedRefreshCommit {
            chat,
            revision,
            offset,
            results,
            edits,
            pins,
        } => {
            return provider_commit(path, chat, revision, offset, results, edits, pins);
        }
        Request::MixedWindow {
            chat,
            revision,
            offset,
            limit,
            text,
            sort,
            group,
            projection,
        } => {
            if limit == 0 || limit > 64 || text.len() > 4096 {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let Some((target, catalogue)) =
                mixed_projection(path, chat, revision, projection.as_deref())?
            else {
                return Ok(None);
            };
            if let Some(group) = group {
                let count = crate::catalogue_store::member_count(&target, chat, &catalogue, &group)
                    .map_err(|_| rusqlite::Error::InvalidQuery)?;
                let Some(count) = count else {
                    return Ok(None);
                };
                let ids = crate::catalogue_store::members(
                    &target,
                    chat,
                    &catalogue,
                    &json!({"group":group,"offset":offset,"limit":limit}).to_string(),
                )
                .map_err(|_| rusqlite::Error::InvalidQuery)?;
                let Some(ids) = ids else { return Ok(None) };
                let ids: Vec<String> = serde_json::from_slice(&ids).map_err(invalid)?;
                return Ok(self::request(
                    path,
                    json!({"operation":"video_tracks","chat":chat,
                    "revision":revision,"ids":ids}),
                )?
                .map(|mut result| {
                    result["count"] = json!(count);
                    result["projection"] = json!(catalogue);
                    result
                }));
            }
            let groups = crate::catalogue_store::posters(
                &target,
                chat,
                &catalogue,
                &json!({"text":text.to_lowercase(),"sort":sort,"offset":offset,"limit":limit})
                    .to_string(),
            )
            .map_err(|_| rusqlite::Error::InvalidQuery)?;
            return groups
                .map(|data| {
                    serde_json::from_slice::<Value>(&data)
                        .map(|value| json!({"count":value[0],"groups":value[1],"projection":catalogue}))
                        .map_err(invalid)
                })
                .transpose();
        }
        Request::MixedCapture {
            chat,
            revision,
            media,
            projection,
        } => {
            let Some((target, catalogue)) =
                mixed_projection(path, chat, revision, projection.as_deref())?
            else {
                return Ok(None);
            };
            let data = crate::catalogue_store::playback_queue(
                &target,
                chat,
                &catalogue,
                &json!({"media":media,"repository":path,"publication_revision":revision})
                    .to_string(),
            )
            .map_err(|_| rusqlite::Error::InvalidQuery)?;
            return data
                .map(|bytes| serde_json::from_slice(&bytes).map_err(invalid))
                .transpose();
        }
        Request::CaptureBrowse {
            chat,
            revision,
            media,
            position,
            sort,
            durations,
        } => {
            let video_title = matches!(sort, BrowseSort::Title);
            let query = json!({
                "channels":[chat], "revision":[revision], "view":"songs",
                "sort":sort, "search":"", "offset":0, "limit":64,
                "video_title":video_title,
                "video_durations":if durations.is_null() { json!({}) } else { durations },
            });
            return super::query::capture_browse(path, &query, position, &media).map(Some);
        }
        Request::CaptureOrder {
            chat,
            revision,
            media,
            ids,
        } => {
            if ids.len() > 250_000 || ids.iter().any(|id| id.is_empty() || id.len() > 128) {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let Some(selected) = ids.iter().position(|id| id == &media) else {
                return Ok(None);
            };
            let order: Vec<_> = ids.iter().map(String::as_str).collect();
            return super::queue::capture_ordered(path, chat, &order, selected, Some(revision));
        }
        request => request,
    };
    let chat = match &request {
        Request::Binding { chat }
        | Request::Tracks { chat, .. }
        | Request::BuildCatalogue { chat, .. } => *chat,
        Request::CaptureOrder { .. }
        | Request::CaptureBrowse { .. }
        | Request::MixedRefreshPlan { .. }
        | Request::MixedRefreshCommit { .. }
        | Request::MixedWindow { .. }
        | Request::MixedCapture { .. } => unreachable!(),
    };
    let mut db = open(path, false)?;
    let tx = db.transaction()?;
    let Some(publication) = Publication::open(&tx, chat)? else {
        return Ok(None);
    };
    let result = match request {
        Request::Binding { .. } => return binding(&tx, &publication, |_| true),
        Request::BuildCatalogue {
            rules,
            force_mixed,
            policy,
            standalone,
            expected_publication,
            provider_projection,
            ..
        } => {
            if expected_publication.is_some_and(|expected| expected != publication.revision)
                || publication.count == 0
                || (!standalone && policy.is_none() && publication.count < 16)
                || rules.len() != 64
                || !rules.bytes().all(|byte| byte.is_ascii_hexdigit())
            {
                return Ok(None);
            }
            let Some(directory) = path.parent() else {
                return Ok(None);
            };
            let target = directory.join(if provider_projection {
                "catalogue-native-provider.sqlite3"
            } else if standalone {
                "catalogue-android.sqlite3"
            } else {
                "catalogue.sqlite3"
            });
            if target == path
                || !crate::catalogue_store::can_build_explicit_projection(&target, chat, &rules)
                    .unwrap_or(false)
            {
                return Ok(None);
            }
            let mut draft = catalogue::Draft::default();
            let Some(binding) = binding(&tx, &publication, |row| {
                draft.add(row, standalone || policy.is_some())
            })?
            else {
                return Ok(None);
            };
            if !draft.save(
                &target,
                chat,
                &rules,
                &binding["fingerprint"],
                force_mixed,
                policy.as_deref(),
            ) {
                return Ok(None);
            }
            binding
        }
        Request::CaptureOrder { .. }
        | Request::CaptureBrowse { .. }
        | Request::MixedRefreshPlan { .. }
        | Request::MixedRefreshCommit { .. }
        | Request::MixedWindow { .. }
        | Request::MixedCapture { .. } => unreachable!(),
        Request::Tracks { revision, ids, .. } => {
            if revision != publication.revision {
                return Ok(None);
            }
            if ids.len() > 128 || ids.iter().any(|id| id.len() > 128) {
                return Err(rusqlite::Error::InvalidQuery);
            }
            let records = read_tracks(&tx, &publication, ids.iter().map(String::as_str))?;
            json!({"tracks":records})
        }
    };
    Ok(Some(result))
}

fn read_tracks<'a>(
    db: &rusqlite::Connection,
    publication: &Publication,
    ids: impl Iterator<Item = &'a str>,
) -> Result<Vec<Box<serde_json::value::RawValue>>> {
    let mut records = Vec::new();
    let mut base =
        db.prepare_cached("SELECT body FROM music_track WHERE chat=?1 AND revision=?2 AND id=?3")?;
    for id in ids {
        let body = if publication.live {
            live::visible(db, publication.chat, publication.published, id)?
        } else {
            base.query_row(params![publication.chat, publication.published, id], |r| {
                r.get(0)
            })
            .optional()?
        };
        if let Some(body) = body {
            records.push(raw(body)?);
        }
    }
    Ok(records)
}

fn binding(
    db: &rusqlite::Connection,
    publication: &Publication,
    mut accept: impl FnMut(&Value) -> bool,
) -> Result<Option<Value>> {
    let mut digest = Sha256::new();
    let mut after = 0;
    let mut count = 0;
    let mut latest = None;
    let mut latest_date = i64::MIN;
    while count < publication.count {
        let page = publication.read(db, after, 32)?;
        if page.tracks.is_empty() || page.after <= after {
            return Err(rusqlite::Error::InvalidQuery);
        }
        after = page.after;
        count += page.tracks.len() as i64;
        for record in page.tracks {
            let row: Value = serde_json::from_str(record.get()).map_err(invalid)?;
            if !accept(&row) {
                return Ok(None);
            }
            let date = row["date"].as_i64().ok_or(rusqlite::Error::InvalidQuery)?;
            let duration = row["duration_seconds"]
                .as_i64()
                .ok_or(rusqlite::Error::InvalidQuery)?;
            digest.update(
                serde_json::to_vec(&json!([
                    row["id"],
                    row["title"],
                    row["source"],
                    row["filename"],
                    row["caption"],
                    date,
                    duration
                        .checked_mul(1000)
                        .ok_or(rusqlite::Error::InvalidQuery)?,
                ]))
                .map_err(invalid)?,
            );
            if latest.is_none() || date > latest_date {
                latest_date = date;
                latest = Some(record);
            }
        }
    }
    if count != publication.count {
        return Err(rusqlite::Error::InvalidQuery);
    }
    Ok(Some(json!({
        "revision":publication.revision,"count":count,
        "fingerprint":format!("{:x}",digest.finalize()),"latest":latest,"browse_protocol":2,"series_protocol":1,
    })))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music_repository::{Live, Stage};

    #[test]
    fn native_binding_matches_saved_wire_and_rejects_stale_lookup() {
        let dir =
            std::env::temp_dir().join(format!("auralis-video-binding-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("video.sqlite3");
        let track = json!({
            "id":"-8:4","title":"夜 \"A\"","source":"Video","filename":"a.mkv",
            "caption":"A\nB","date":7,"duration_seconds":2,
        });
        let mut stage = Stage::begin(&path, -8, "Video", false).unwrap();
        stage.commit(true, 0, true, vec![track.clone()]).unwrap();
        let run = |wire| request(&path, wire).unwrap();
        let binding = run(json!({"operation":"video_binding","chat":-8})).unwrap();
        let expected = "[\"-8:4\",\"夜 \\\"A\\\"\",\"Video\",\"a.mkv\",\"A\\nB\",7,2000]";
        assert_eq!(
            binding["fingerprint"],
            format!("{:x}", Sha256::digest(expected))
        );
        assert_eq!(binding["latest"], track);
        let lookup = json!({"operation":"video_tracks","chat":-8,"revision":binding["revision"],
            "ids":["-8:4","-7:4"]});
        assert_eq!(run(lookup.clone()).unwrap()["tracks"], json!([track]));
        let mut live = Live::open_for(&path, true).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-8,"message_ids":[4],"is_permanent":true}"#,
        )
        .unwrap();
        assert!(run(lookup).is_none());
        assert_eq!(
            run(json!({"operation":"video_binding","chat":-8})).unwrap()["count"],
            0
        );
        drop((stage, live));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn android_mixed_catalogue_pages_members_and_leaves_flutter_projection_untouched() {
        let dir =
            std::env::temp_dir().join(format!("auralis-android-mixed-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let history = dir.join("video-history.sqlite3");
        let mut stage = Stage::begin(&history, -8, "Video", false).unwrap();
        stage.commit(true, 0, true, (1..=20).map(|number| {
            let label = if number <= 10 { "Archive Adventure" } else { "Garden Stories" };
            let name = format!("{label} S01E{number:02}");
            json!({"id":format!("-8:{number}"),"title":name,"source":"Video","date":number,
                "filename":format!("{name}.mkv"),"duration_seconds":1200})
        }).collect()).unwrap();
        let revision = request(&history, json!({"operation":"video_binding", "chat":-8}))
            .unwrap()
            .unwrap()["revision"]
            .as_i64()
            .unwrap();
        let window = |group| {
            request(
                &history,
                json!({"operation":"video_mixed_window",
            "chat":-8,"revision":revision,"text":"","sort":"title","offset":0,"limit":2,"group":group}),
            )
        };
        let first = window(Value::Null).unwrap().unwrap();
        assert_eq!(first["count"], 2);
        let group = first["groups"][0][0].clone();
        let rows = window(group).unwrap().unwrap();
        assert_eq!(rows["tracks"].as_array().unwrap().len(), 2);
        let media = &rows["tracks"][0]["id"];
        let capture = request(
            &history,
            json!({"operation":"video_mixed_capture",
            "chat":-8,"revision":revision,"media":media}),
        )
        .unwrap()
        .unwrap();
        assert_eq!(capture["count"], 10);
        assert!(!dir.join("catalogue.sqlite3").exists());
        assert!(dir.join("catalogue-android.sqlite3").is_file());
        drop(stage);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn native_catalogue_handles_numbered_runs_manual_edits_and_single_series_queue() {
        let dir = std::env::temp_dir().join(format!("auralis-video-policy-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let history = dir.join("history.sqlite3");
        let catalogue = dir.join("catalogue.sqlite3");
        let rules = "d".repeat(64);
        let tracks = (1..=4)
            .map(|number| {
                json!({
                    "id":format!("-8:{number}"),"title":format!("Archive Adventure {number}"),
                    "source":"Video","date":number,
                    "filename":format!("Archive Adventure {number}.mkv"),"duration_seconds":1200,
                })
            })
            .collect();
        let mut stage = Stage::begin(&history, -8, "Video", false).unwrap();
        stage.commit(true, 0, true, tracks).unwrap();
        let group = format!("auto-{:x}", Sha256::digest(b"archive adventure"));
        let rename = format!(
            "video-catalogue-name:{:x}",
            Sha256::digest(format!("-8:{group}"))
        );
        let binding = request(
            &history,
            json!({
                "operation":"video_build_catalogue","chat":-8,"rules":rules,"force_mixed":false,
                "policy":{"single_series":true,"edits":{(rename):"Adventure"}},
            }),
        )
        .unwrap()
        .unwrap();
        let raw = crate::catalogue_store::header(&catalogue, -8, &rules)
            .unwrap()
            .unwrap();
        let header: Value = serde_json::from_slice(&raw).unwrap();
        assert_eq!(header["groups"], 1);
        let capture = request(
            &history,
            json!({
                "operation":"video_capture_order","chat":-8,"revision":binding["revision"],
                "media":"-8:4","ids":["-8:3","-8:4"],
            }),
        )
        .unwrap()
        .unwrap();
        assert_eq!(capture["count"], 2);
        assert_eq!(capture["selected"], 1);
        let order = request(
            &history,
            json!({
                "operation":"video_capture_browse","chat":-8,"revision":binding["revision"],
                "media":"-8:2","position":1,"sort":"oldest",
            }),
        )
        .unwrap()
        .unwrap();
        assert_eq!(order["count"], 4);
        drop(stage);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn provider_evidence_reconciles_explicit_alias_groups_at_the_same_publication() {
        let dir =
            std::env::temp_dir().join(format!("auralis-video-provider-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let history = dir.join("history.sqlite3");
        let catalogue = dir.join("catalogue.sqlite3");
        let rules = "e".repeat(64);
        let tracks = [(1, "Archive Adventure"), (2, "Hidden Valley")]
            .into_iter()
            .map(|(number, name)| {
                json!({
                    "id":format!("-8:{number}"),"title":name,"source":"Video","date":number,
                    "filename":format!("{name} S01E{number}.mkv"),"duration_seconds":1200,
                })
            })
            .collect();
        let mut stage = Stage::begin(&history, -8, "Video", false).unwrap();
        stage.commit(true, 0, true, tracks).unwrap();
        let build =
            |policy| {
                request(&history, json!({
            "operation":"video_build_catalogue","chat":-8,"rules":rules,"force_mixed":true,
            "policy":policy,
        })).unwrap().unwrap()
            };
        let header = || {
            let bytes = crate::catalogue_store::header(&catalogue, -8, &rules)
                .unwrap()
                .unwrap();
            serde_json::from_slice::<Value>(&bytes).unwrap()
        };
        let unrecognized = build(json!({}));
        assert_eq!(header()["groups"], 2);

        let group = format!("auto-{:x}", Sha256::digest(b"archive adventure"));
        let recognized = build(json!({
            "matches":{(&group):{"id":"7","title":"Archive Adventure","provider":"AniList","format":"TV"}},
            "aliases":{(&group):["archive adventure","hidden valley"]},
        }));
        assert_eq!(recognized["revision"], unrecognized["revision"]);
        let projection = header();
        assert_eq!(projection["groups"], 1);
        let revision = projection["revision"].as_str().unwrap();
        let route =
            crate::catalogue_store::members(&catalogue, -8, revision, r#"{"media":"-8:2"}"#)
                .unwrap()
                .unwrap();
        assert_eq!(serde_json::from_slice::<Value>(&route).unwrap(), group);
        let expected_order = format!("{:x}", Sha256::digest(br#""-8:1""-8:2""#));
        let queue = |hash: &str| {
            crate::catalogue_store::playback_queue(
            &catalogue, -8, revision, &json!({
                "selection":{"media":"-8:2","repository":history,"publication_revision":recognized["revision"],
                    "expected_order":hash},
            }).to_string(),
        ).unwrap()
        };
        assert!(queue(&"0".repeat(64)).is_none());
        let captured = queue(&expected_order).unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&captured).unwrap()["selected"],
            1
        );
        drop(stage);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn published_video_title_and_duration_share_the_same_capture_order() {
        let dir =
            std::env::temp_dir().join(format!("auralis-video-native-sorts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let history = dir.join("video.sqlite3");
        let mut stage = Stage::begin(&history, -4, "Video", false).unwrap();
        stage.commit(true, 0, true, vec![
            json!({"id":"-4:1","title":"Archive Adventure S01E010","date":1,"duration_seconds":30,"size":100}),
            json!({"id":"-4:2","title":"Archive Adventure S01E002","date":2,"duration_seconds":5,"size":200}),
            json!({"id":"-4:3","title":"Archive Adventure S01E001","date":3,"duration_seconds":0,"size":300}),
        ]).unwrap();
        let binding = request(&history, json!({"operation":"video_binding","chat":-4}))
            .unwrap()
            .unwrap();
        let revision = &binding["revision"];
        let browse = |sort, extra: Value| {
            let mut query = json!({
                "channels":[-4],"revision":[revision],"view":"songs","offset":0,"limit":64,
                "sort":sort,"search":"",
            });
            query
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            crate::music_repository::request(&history, query.to_string().as_bytes())
                .unwrap()
                .unwrap()
        };
        let titles = browse("title", json!({"video_title":true}));
        assert_eq!(titles["rows"][0]["id"], "-4:3");
        assert_eq!(titles["rows"][1]["id"], "-4:2");
        let durations = json!({"-4:1":[100,300],"-4:2":[250,200],"-4:3":[0,2000]});
        let duration = browse("duration", json!({"video_durations":durations}));
        assert_eq!(duration["rows"][0]["id"], "-4:1");
        assert_eq!(duration["rows"][1]["id"], "-4:3");
        let queue = request(
            &history,
            json!({
                "operation":"video_capture_browse","chat":-4,"revision":revision,
                "media":"-4:3","sort":"duration","durations":durations,
            }),
        )
        .unwrap()
        .unwrap();
        let window = crate::music_repository::request(
            &history,
            json!({
                "operation":"queue_window","queue":queue["queue"],"offset":0,"limit":3,
            })
            .to_string()
            .as_bytes(),
        )
        .unwrap()
        .unwrap();
        assert_eq!(queue["selected"], 1);
        assert_eq!(window["rows"], duration["rows"]);
        drop(stage);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn provider_sequel_numbers_particular_editions_in_the_native_queue() {
        let dir =
            std::env::temp_dir().join(format!("auralis-video-tv-sequels-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let history = dir.join("video.sqlite3");
        let catalogue = dir.join("catalogue.sqlite3");
        let rules = "f".repeat(64);
        let titles = [(1, "Archive Adventure"), (2, "Hidden Valley")];
        let mut stage = Stage::begin(&history, -4, "Video", false).unwrap();
        stage.commit(true, 0, true, titles.iter().map(|(number, name)| json!({
            "id":format!("-4:{number}"),"title":format!("{name} S01E01"),"source":"Video",
            "date":3-number,"filename":format!("{name} S01E01.mkv"),"duration_seconds":20,
        })).collect()).unwrap();
        let key = |name| format!("auto-{:x}", Sha256::digest(name));
        let first = key("archive adventure");
        let second = key("hidden valley");
        let first_title =
            json!({"id":"9","title":"Archive Adventure","provider":"AniList","format":"TV"});
        let second_title =
            json!({"id":"8","title":"Hidden Valley","provider":"AniList","format":"TV"});
        let binding = request(
            &history,
            json!({
                "operation":"video_build_catalogue","chat":-4,"rules":rules,"force_mixed":true,
                "policy":{
                    "matches":{(&first):first_title,(&second):second_title},
                    "aliases":{(&first):["archive adventure"],(&second):["hidden valley"]},
                    "relations":{
                        "9":[false,false,[],["8"],{"8":"SEQUEL"},[second_title]],
                        "8":[true,false,["9"],[],{"9":"PREQUEL"},[first_title]]
                    }
                }
            }),
        )
        .unwrap();
        assert!(binding.is_some());
        let header = crate::catalogue_store::header(&catalogue, -4, &rules)
            .unwrap()
            .unwrap();
        let header: Value = serde_json::from_slice(&header).unwrap();
        let revision = header["revision"].as_str().unwrap();
        let group = crate::catalogue_store::group(&catalogue, -4, revision, &first)
            .unwrap()
            .unwrap();
        let group: Value = serde_json::from_slice(&group).unwrap();
        assert_eq!(header["groups"], 1);
        assert_eq!(group[11][1][6], 2);
        assert_eq!(group[12], json!(["-4:1", "-4:2"]));
        drop(stage);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn cold_scene_releases_use_provider_lineage_and_preserve_manual_redirects() {
        let dir =
            std::env::temp_dir().join(format!("auralis-provider-lineage-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let history = dir.join("video.sqlite3");
        let catalogue = dir.join("catalogue.sqlite3");
        let mut stage = Stage::begin(&history, -19, "Video", false).unwrap();
        let rows = [
            ("Northern.Lights.S01E01.1080p.x264.mkv", "", 1200),
            ("Northern Lights - S01OVA01.mkv", "", 1200),
            ("Northern Lights Movie 01.mkv", "", 5400),
            (
                "Untitled.mp4",
                "Documentary: Planet Earth\nSeason 2 Episode 3",
                1200,
            ),
        ];
        stage.commit(true, 0, true, rows.into_iter().enumerate().map(|(i, (file, caption, duration))| {
            json!({"id":format!("-19:{}", i+1), "title":file, "filename":file, "caption":caption,
                "source":"Video", "date":i, "duration_seconds":duration})
        }).collect()).unwrap();
        let group = |name| format!("auto-{:x}", Sha256::digest(name));
        let parent = group("northern lights");
        let film = group("northern lights movie 01");
        let documentary = group("planet earth");
        let series = json!({"id":"1","title":"Northern Lights","provider":"AniList","format":"TV"});
        let movie = json!({"id":"2","title":"Midnight Sun","provider":"AniList","format":"MOVIE"});
        let build = |rules: &str, edits: Value| {
            request(&history, json!({
                "operation":"video_build_catalogue","chat":-19,"rules":rules,"force_mixed":true,
                "policy":{"matches":{(&parent):series}, "aliases":{(&parent):["northern lights"]},
                    "provider_names":{"1":["northern lights"],"2":["midnight sun","northern lights movie 01"]},
                    "relations":{"1":[false,false,[],[],{"2":"SIDE_STORY"},[movie]]},"edits":edits},
            })).unwrap().unwrap();
            let header = crate::catalogue_store::header(&catalogue, -19, rules)
                .unwrap()
                .unwrap();
            serde_json::from_slice::<Value>(&header).unwrap()
        };
        let header = build(&"a".repeat(64), json!({}));
        let revision = header["revision"].as_str().unwrap();
        let lookup = |revision, media| {
            let wire = crate::catalogue_store::members(
                &catalogue,
                -19,
                revision,
                &json!({"media":media}).to_string(),
            )
            .unwrap()
            .unwrap();
            serde_json::from_slice::<Value>(&wire).unwrap()
        };
        assert_eq!(lookup(revision, "-19:3"), parent);
        assert_eq!(lookup(revision, "-19:4"), documentary);
        let bytes = crate::catalogue_store::group(&catalogue, -19, revision, &documentary)
            .unwrap()
            .unwrap();
        let documentary_row: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(documentary_row[11][0][6], 2);
        assert_eq!(documentary_row[11][0][7], 3);
        let bytes = crate::catalogue_store::group(&catalogue, -19, revision, &parent)
            .unwrap()
            .unwrap();
        let group: Value = serde_json::from_slice(&bytes).unwrap();
        let film_row = group[11]
            .as_array()
            .unwrap()
            .iter()
            .find(|row| row[0] == "-19:3")
            .unwrap();
        assert_eq!(film_row[9], "Films");
        assert!(film_row[10].is_number());
        let heading = group[11]
            .as_array()
            .unwrap()
            .iter()
            .find(|row| row[0] == "-19:2")
            .unwrap();
        assert_eq!(heading[9], "Specials");
        assert_eq!(heading[7], 1);

        let custom = format!("custom-{}", "c".repeat(32));
        let redirect_key = format!(
            "video-catalogue-merge:{:x}",
            Sha256::digest(format!("-19:{film}"))
        );
        let updated = build(&"b".repeat(64), json!({(redirect_key):custom}));
        assert_eq!(
            lookup(updated["revision"].as_str().unwrap(), "-19:3"),
            custom
        );
        assert!(
            crate::catalogue_store::members(&catalogue, -19, revision, r#"{"media":"-19:3"}"#)
                .unwrap()
                .is_none()
        );
        drop(stage);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn cold_catalogue_rejects_ambiguous_history_without_replacing_projection() {
        let dir = std::env::temp_dir().join(format!("auralis-video-draft-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let history = dir.join("history.sqlite3");
        let catalogue = dir.join("catalogue.sqlite3");
        let rules = "a".repeat(64);
        let tracks: Vec<_> = (1..=16)
            .map(|number| {
                let name = if number > 8 {
                    "Hidden Valley"
                } else {
                    "Archive Adventure"
                };
                json!({
                    "id":format!("-8:{number}"),"title":name,"source":"Video","date":number,
                    "filename":format!("{name} S01E{number}.mkv"),"duration_seconds":2,
                })
            })
            .collect();
        let publish = |rows| {
            let mut stage = Stage::begin(&history, -8, "Video", false).unwrap();
            stage.commit(true, 0, true, rows).unwrap();
        };
        let build =
            || {
                request(&history, json!({
            "operation":"video_build_catalogue","chat":-8,"rules":rules,"force_mixed":false,
        })).unwrap()
            };
        publish(tracks.clone());
        let binding = build().unwrap();
        assert_eq!(binding["count"], 16);
        let header = || {
            crate::catalogue_store::header(&catalogue, -8, &rules)
                .unwrap()
                .unwrap()
        };
        let projection = header();
        assert_eq!(
            serde_json::from_slice::<Value>(&projection).unwrap()["groups"],
            2
        );
        let mut mixed_history = tracks;
        mixed_history[0]["caption"] = json!("Movie: Separate Title");
        publish(mixed_history);
        assert!(build().is_none());
        assert_eq!(header(), projection);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
