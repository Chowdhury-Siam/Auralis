//! Single Series browse and queue tickets over one effective Video publication.
use super::{BrowseSort, Publication, Result, invalid, open, read_tracks};
use rusqlite::{Connection, Error, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{borrow::Cow, collections::BTreeMap, path::Path};

const MAX_ROWS: usize = 250_000;
const MAX_CACHED_ROWS: usize = 350_000;

// Derived data only. The publication and the portable edit formats stay unchanged.
const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS video_series_tickets(
    sequence INTEGER PRIMARY KEY AUTOINCREMENT, ticket INTEGER NOT NULL UNIQUE,
    chat INTEGER NOT NULL, revision INTEGER NOT NULL,
    config BLOB NOT NULL, count INTEGER NOT NULL, header TEXT NOT NULL,
    UNIQUE(chat,revision,config)
);
CREATE TABLE IF NOT EXISTS video_series_rows(
    ticket INTEGER NOT NULL, id TEXT NOT NULL, edition INTEGER NOT NULL, title TEXT NOT NULL,
    cover INTEGER, title_rank INTEGER NOT NULL, raw_rank INTEGER NOT NULL, artist_rank INTEGER NOT NULL,
    date INTEGER NOT NULL, duration INTEGER NOT NULL, size INTEGER NOT NULL,
    PRIMARY KEY(ticket,title_rank), UNIQUE(ticket,id)
) WITHOUT ROWID;
";
#[derive(Deserialize)]
struct Request {
    chat: i64,
    revision: i64,
    #[serde(flatten)]
    action: Action,
}

#[derive(Deserialize)]
#[serde(tag = "operation", rename_all = "snake_case")]
enum Action {
    #[serde(rename = "video_series_prepare")]
    Prepare {
        names: Vec<String>,
        providers: Vec<Provider>,
        base: Option<usize>,
        #[serde(default)]
        pins: BTreeMap<String, u32>,
    },
    #[serde(rename = "video_series_page")]
    Page {
        ticket: u64,
        edition: Option<usize>,
        sort: BrowseSort,
        #[serde(default)]
        durations: Durations,
        offset: usize,
        limit: usize,
    },
    #[serde(rename = "video_series_lookup")]
    Lookup { ticket: u64, media: String },
    #[serde(rename = "video_series_capture")]
    Capture {
        ticket: u64,
        edition: Option<usize>,
        sort: BrowseSort,
        #[serde(default)]
        durations: Durations,
        media: String,
    },
}

type Durations = BTreeMap<String, (i64, i64)>;
#[derive(Deserialize, Serialize)]
struct Provider {
    id: String,
    names: Vec<String>,
    season: Option<u32>,
    cour: Option<u32>,
    episodes: Option<u32>,
    display: String,
    title: String,
    format: Option<String>,
    cover: Option<String>,
}

#[derive(Serialize)]
struct Edition {
    key: String,
    label: String,
    season: Option<u32>,
    cour: Option<u32>,
    provider: Option<usize>,
    is_movie: bool,
    is_special: bool,
    first: String,
    count: usize,
}

struct Pending {
    id: String,
    raw_title: Vec<u16>,
    artist: Vec<u16>,
    displayed: Vec<u16>,
    title: String,
    edition: String,
    season: Option<u32>,
    episode: Option<u32>,
    cour: Option<u32>,
    provider: Option<usize>,
    edition_label: String,
    is_movie: bool,
    is_special: bool,
    named_candidate: bool,
    date: i64,
    duration: i64,
    size: i64,
}

const SORTS: [(BrowseSort, &str); 5] = [
    (BrowseSort::Newest, "(date=0),date DESC,raw_rank"),
    (BrowseSort::Oldest, "(date=0),date,raw_rank"),
    (BrowseSort::Artist, "artist_rank"),
    (BrowseSort::Duration, "(duration=0),duration,raw_rank"),
    (BrowseSort::Title, "title_rank"),
];

fn order(sort: BrowseSort) -> &'static str {
    match sort {
        BrowseSort::Newest => SORTS[0].1,
        BrowseSort::Oldest => SORTS[1].1,
        BrowseSort::Artist => SORTS[2].1,
        BrowseSort::Duration => SORTS[3].1,
        BrowseSort::Title => SORTS[4].1,
    }
}

pub(in crate::music_repository) fn request(path: &Path, input: Value) -> Result<Option<Value>> {
    let Request {
        chat,
        revision,
        action,
    } = serde_json::from_value(input).map_err(invalid)?;
    if let Action::Prepare {
        names,
        providers,
        base,
        pins,
    } = action
    {
        if names.len() > 256
            || providers.len() > 256
            || base.is_some_and(|slot| slot >= providers.len())
            || providers.iter().any(|p| p.names.len() > 256)
            || pins.len() > 4096
            || pins.values().any(|season| !(1..=999).contains(season))
        {
            return Ok(None);
        }
        let names: Vec<_> = names
            .iter()
            .map(|name| super::catalogue::normalized_name(name))
            .collect();
        return prepare(path, chat, revision, &names, &providers, base, &pins);
    }
    let (ticket, capture) = match &action {
        Action::Lookup { ticket, .. } | Action::Page { ticket, .. } => (*ticket, false),
        Action::Capture { ticket, .. } => (*ticket, true),
        Action::Prepare { .. } => unreachable!(),
    };
    let Ok(ticket) = i64::try_from(ticket) else {
        return Ok(None);
    };
    let mut db = open(path, capture)?;
    let mode = if capture {
        TransactionBehavior::Immediate
    } else {
        TransactionBehavior::Deferred
    };
    let tx = db.transaction_with_behavior(mode)?;
    let Some(publication) = Publication::open(&tx, chat)?.filter(|p| p.revision == revision) else {
        return Ok(None);
    };
    if !has_projection(&tx)? {
        return Ok(None);
    }
    let Some((ticket, count, header)) = tx.query_row(
        "SELECT sequence,count,header FROM video_series_tickets WHERE ticket=?1 AND chat=?2 AND revision=?3",
        params![ticket, chat, revision],
        |row| Ok((row.get::<_, i64>(0)?, row.get::<_, usize>(1)?, row.get::<_, String>(2)?)),
    ).optional()? else {
        return Ok(None);
    };
    let header: Value = serde_json::from_str(&header).map_err(invalid)?;
    match action {
        Action::Lookup { media, .. } => Ok(tx
            .query_row(
                "SELECT id,edition,title,cover FROM video_series_rows WHERE ticket=?1 AND id=?2",
                params![ticket, media],
                |row| Ok(json!({"entry": presentation(row, &header)?})),
            )
            .optional()?),
        Action::Page {
            edition,
            sort,
            durations,
            offset,
            limit,
            ..
        } => {
            if limit > 64 || offset > MAX_ROWS || durations.len() > 4096 {
                return Ok(None);
            }
            let count = filter_count(edition, count, &header)?;
            let ranks = if offset >= count || limit == 0 {
                Vec::new()
            } else if matches!(sort, BrowseSort::Duration) && !durations.is_empty() {
                duration_page(&tx, ticket, edition, &durations, offset, limit)?
            } else if let Some(rank) = dense_rank(edition, sort) {
                let mut stmt = tx.prepare(&format!(
                    "SELECT title_rank FROM video_series_rows
                     WHERE ticket=?1 AND {rank}>?2 ORDER BY {rank} LIMIT ?3",
                ))?;
                stmt.query_map(params![ticket, offset, limit], |row| row.get(0))?
                    .collect::<Result<Vec<_>>>()?
            } else {
                let (filter, order, durations) = selection(edition, sort, &durations);
                let mut stmt = tx.prepare(&format!(
                    "SELECT title_rank FROM video_series_rows WHERE ticket=?1 {filter}
                     ORDER BY {order} LIMIT ?4 OFFSET ?5"
                ))?;
                stmt.query_map(params![ticket, edition, durations, limit, offset], |row| {
                    row.get(0)
                })?
                .collect::<Result<Vec<_>>>()?
            };
            let mut detail = tx.prepare_cached(
                "SELECT id,edition,title,cover FROM video_series_rows
                 WHERE ticket=?1 AND title_rank=?2",
            )?;
            let presentation = ranks
                .iter()
                .map(|rank| {
                    detail.query_row(params![ticket, rank], |row| presentation(row, &header))
                })
                .collect::<Result<Vec<_>>>()?;
            let rows = read_tracks(
                &tx,
                &publication,
                presentation.iter().filter_map(|row| row[0].as_str()),
            )?;
            if rows.len() != presentation.len() {
                return Ok(None);
            }
            Ok(Some(
                json!({"count":count,"rows":rows,"presentation":presentation}),
            ))
        }
        Action::Capture {
            edition,
            sort,
            durations,
            media,
            ..
        } => {
            if durations.len() > 4096 {
                return Ok(None);
            }
            let count = filter_count(edition, count, &header)?;
            if matches!(sort, BrowseSort::Duration) && !durations.is_empty() {
                duration_function(&tx)?;
            }
            if tx
                .query_row(
                    "SELECT 1 FROM video_series_rows
                 WHERE ticket=?1 AND id=?2 AND (?3 IS NULL OR edition=?3)",
                    params![ticket, media, edition],
                    |_| Ok(()),
                )
                .optional()?
                .is_none()
            {
                return Ok(None);
            }
            let (filter, order, durations) = selection(edition, sort, &durations);
            let ranked = if let Some(rank) = dense_rank(edition, sort) {
                format!(
                    "SELECT id,{rank}-1 position
                         FROM video_series_rows WHERE ticket=?1 {filter} ORDER BY {rank}"
                )
            } else {
                format!(
                    "SELECT id,row_number() OVER(ORDER BY {order})-1 position
                         FROM video_series_rows WHERE ticket=?1 {filter}"
                )
            };
            let value = super::super::queue::capture_ranked_video(
                &tx,
                &publication,
                &ranked,
                params![ticket, edition, durations],
                &media,
                count,
            )?;
            tx.commit()?;
            Ok(Some(value))
        }
        Action::Prepare { .. } => unreachable!(),
    }
}

fn has_projection(db: &Connection) -> Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name='video_series_tickets')",
        [],
        |row| row.get(0),
    )
}

fn filter_count(edition: Option<usize>, count: usize, header: &Value) -> Result<usize> {
    match edition {
        None => Ok(count),
        Some(slot) => header["editions"][slot]["count"]
            .as_u64()
            .map(|count| count as usize)
            .ok_or(Error::InvalidQuery),
    }
}

fn dense_rank(edition: Option<usize>, sort: BrowseSort) -> Option<&'static str> {
    if edition.is_some() {
        return None;
    }
    match sort {
        BrowseSort::Title => Some("title_rank"),
        BrowseSort::Artist => Some("artist_rank"),
        _ => None,
    }
}

fn selection(
    edition: Option<usize>,
    sort: BrowseSort,
    durations: &Durations,
) -> (&'static str, &'static str, String) {
    // Keep the ticket-only and ticket+edition scans independently indexable.
    let filter = if edition.is_some() {
        "AND edition=?2"
    } else {
        "AND ?2 IS NULL"
    };
    if matches!(sort, BrowseSort::Duration) && !durations.is_empty() {
        return (
            filter,
            "series_duration(?3,id,size,duration)=0,series_duration(?3,id,size,duration),raw_rank",
            json!(durations).to_string(),
        );
    }
    // ?3 is reserved for runtime duration adjustments.
    (
        if edition.is_some() {
            "AND edition=?2 AND ?3=''"
        } else {
            "AND ?2 IS NULL AND ?3=''"
        },
        order(sort),
        String::new(),
    )
}

fn duration_page(
    db: &Connection,
    ticket: i64,
    edition: Option<usize>,
    durations: &Durations,
    offset: usize,
    limit: usize,
) -> Result<Vec<i64>> {
    // At most one base row shifts past the window for each override. Read an
    // expanded indexed window and adjust its position using the rows moved
    // across its starting key. This sorts only the window and the overrides.
    let padding = durations.len();
    let start = offset.saturating_sub(padding);
    let span = offset + limit + padding - start;
    let filter = if edition.is_some() {
        "AND r.edition=?2"
    } else {
        "AND ?2 IS NULL"
    };
    let sql = format!(
        "WITH adjusted AS MATERIALIZED (
            SELECT r.title_rank,r.raw_rank,r.duration old, j.value->>1 duration
            FROM json_each(?3) j
            CROSS JOIN video_series_rows r ON r.ticket=?1 AND r.id=j.key
            WHERE (j.value->>1)>=0
              AND (r.size=0 OR (j.value->>0) IN (0,r.size)) {filter}
         ), nearby AS MATERIALIZED (
            SELECT r.title_rank,r.raw_rank,r.duration FROM video_series_rows r WHERE r.ticket=?1 {filter}
            ORDER BY (r.duration=0),r.duration,r.raw_rank LIMIT ?4 OFFSET ?5
         ), start_key AS (
            SELECT duration,raw_rank FROM nearby ORDER BY (duration=0),duration,raw_rank LIMIT 1
         ), shifts AS (
            SELECT coalesce(sum(
                ((a.duration=0),a.duration,a.raw_rank) < ((p.duration=0),p.duration,p.raw_rank)
            ),0) - coalesce(sum(
                ((a.old=0),a.old,a.raw_rank) < ((p.duration=0),p.duration,p.raw_rank)
            ),0) AS delta
            FROM adjusted a CROSS JOIN start_key p
         ), merged AS (
            SELECT title_rank,raw_rank,duration FROM nearby WHERE title_rank NOT IN (SELECT title_rank FROM adjusted)
            UNION ALL
            SELECT a.title_rank,a.raw_rank,a.duration FROM adjusted a CROSS JOIN start_key p
            WHERE ?5=0 OR ((a.duration=0),a.duration,a.raw_rank) >= ((p.duration=0),p.duration,p.raw_rank)
         )
         SELECT title_rank FROM merged ORDER BY (duration=0),duration,raw_rank LIMIT ?6
         OFFSET (?7-?5-CASE WHEN ?5=0 THEN 0 ELSE (SELECT delta FROM shifts) END)"
    );
    db.prepare(&sql)?
        .query_map(
            params![
                ticket,
                edition,
                json!(durations).to_string(),
                span,
                start,
                limit,
                offset
            ],
            |row| row.get(0),
        )?
        .collect()
}

fn duration_function(db: &Connection) -> Result<()> {
    use rusqlite::functions::FunctionFlags;
    db.create_scalar_function(
        "series_duration",
        4,
        FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| {
            let durations = ctx.get_or_create_aux(0, |value| {
                let encoded = value.as_str()?;
                serde_json::from_str::<Durations>(encoded).map_err(|_| Error::InvalidQuery)
            })?;
            let id = ctx.get_raw(1).as_str()?;
            let size = ctx.get::<i64>(2)?;
            Ok(durations
                .get(id)
                .copied()
                .filter(|&(actual, millis)| {
                    millis >= 0 && (size == 0 || actual == 0 || size == actual)
                })
                .map_or(ctx.get::<i64>(3)?, |(_, millis)| millis))
        },
    )
}

fn presentation(row: &rusqlite::Row<'_>, header: &Value) -> Result<Value> {
    let cover: Option<usize> = row.get(3)?;
    Ok(json!([
        row.get::<_, String>(0)?,
        row.get::<_, usize>(1)?,
        row.get::<_, String>(2)?,
        cover.map(|slot| &header["covers"][slot])
    ]))
}

fn cached(db: &Connection, chat: i64, revision: i64, config: &[u8]) -> Result<Option<Value>> {
    db.query_row(
        "SELECT ticket,header FROM video_series_tickets WHERE chat=?1 AND revision=?2 AND config=?3",
        params![chat, revision, config],
        |row| {
            let header: String = row.get(1)?;
            let mut value: Value = serde_json::from_str(&header).map_err(invalid)?;
            value["ticket"] = json!(row.get::<_, i64>(0)?);
            Ok(value)
        },
    )
    .optional()
}

fn prepare(
    path: &Path,
    chat: i64,
    revision: i64,
    names: &[String],
    providers: &[Provider],
    base: Option<usize>,
    pins: &BTreeMap<String, u32>,
) -> Result<Option<Value>> {
    // Bump the projection key when changing classification or ordering.
    let config = Sha256::digest(json!([5, names, providers, base, pins]).to_string());
    let config: &[u8] = config.as_ref();
    {
        let mut db = open(path, false)?;
        let tx = db.transaction()?;
        if Publication::open(&tx, chat)?.is_none_or(|p| p.revision != revision) {
            return Ok(None);
        }
        if has_projection(&tx)?
            && let Some(header) = cached(&tx, chat, revision, config)?
        {
            return Ok(Some(public_header(header)));
        }
    }
    let mut db = open(path, true)?;
    db.execute_batch("PRAGMA temp_store=FILE")?;
    let tx = db.transaction()?;
    let Some(publication) = Publication::open(&tx, chat)?.filter(|p| p.revision == revision) else {
        return Ok(None);
    };
    if !(1..=MAX_ROWS as i64).contains(&publication.count) {
        return Ok(None);
    }
    if has_projection(&tx)?
        && let Some(header) = cached(&tx, chat, revision, config)?
    {
        return Ok(Some(public_header(header)));
    }

    // Classify under a read transaction, using SQLite's disk-backed temp store.
    // Live publication writes can continue while the projection is classified.
    tx.execute_batch(
        "CREATE TEMP TABLE series_stage(
        id TEXT NOT NULL, edition TEXT NOT NULL, title TEXT NOT NULL, cover INTEGER,
        title_key BLOB NOT NULL, raw_key BLOB NOT NULL, artist_key BLOB NOT NULL,
        date INTEGER NOT NULL, duration INTEGER NOT NULL, size INTEGER NOT NULL,
        season INTEGER, episode INTEGER
    );",
    )?;
    let Some(mut header) = stage(&tx, &publication, names, providers, base, pins)? else {
        return Ok(None);
    };
    tx.commit()?;

    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if Publication::open(&tx, chat)?.is_none_or(|current| current.revision != revision) {
        return Ok(None);
    }
    tx.execute_batch(SCHEMA)?;
    // v0.1.466's projection duplicates long media IDs in its secondary indexes.
    // Reclaim those derived pages, while keeping the history and playback tables.
    tx.execute_batch(
        "DROP TABLE IF EXISTS video_series_row; DROP TABLE IF EXISTS video_series_ticket;",
    )?;
    if let Some(header) = cached(&tx, chat, revision, config)? {
        return Ok(Some(public_header(header)));
    }
    let mut remaining = MAX_CACHED_ROWS - publication.count as usize;
    let mut older = tx.prepare(
        "SELECT sequence,count,chat,revision FROM video_series_tickets ORDER BY sequence DESC",
    )?;
    let previous = older
        .query_map([], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, usize>(1)?,
                row.get::<_, i64>(2)?,
                row.get::<_, i64>(3)?,
            ))
        })?
        .collect::<Result<Vec<_>>>()?;
    drop(older);
    let mut retained = 0;
    for (ticket, count, previous_chat, previous_revision) in previous {
        if count <= remaining
            && retained < 5
            && (previous_chat != chat || previous_revision == revision)
        {
            remaining -= count;
            retained += 1;
        } else {
            tx.execute("DELETE FROM video_series_rows WHERE ticket=?1", [ticket])?;
            tx.execute(
                "DELETE FROM video_series_tickets WHERE sequence=?1",
                [ticket],
            )?;
        }
    }
    let (sequence, ticket): (i64, i64) = tx.query_row(
        "INSERT INTO video_series_tickets(ticket,chat,revision,config,count,header)
         VALUES(abs(random()%9007199254740991)+1,?1,?2,?3,?4,?5) RETURNING sequence,ticket",
        params![
            chat,
            revision,
            config,
            publication.count,
            header.to_string()
        ],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    tx.execute(
        "INSERT INTO video_series_rows
         SELECT ?1,id,slot,title,cover,title_rank,raw_rank,artist_rank,date,duration,size
         FROM series_ranked ORDER BY title_rank",
        [sequence],
    )?;
    for (index, (_, order)) in SORTS.iter().enumerate() {
        if *order != "title_rank" {
            tx.execute_batch(&format!(
                "CREATE INDEX IF NOT EXISTS video_series_rows_all_{index} ON video_series_rows(ticket,{order});"
            ))?;
        }
        tx.execute_batch(&format!(
            "CREATE INDEX IF NOT EXISTS video_series_rows_edition_{index} ON video_series_rows(ticket,edition,{order});"
        ))?;
    }
    tx.commit()?;
    header["ticket"] = json!(ticket);
    Ok(Some(public_header(header)))
}

fn public_header(mut header: Value) -> Value {
    header
        .as_object_mut()
        .expect("native series header")
        .remove("covers");
    header
}

fn stage(
    db: &Connection,
    publication: &Publication,
    names: &[String],
    providers: &[Provider],
    base: Option<usize>,
    pins: &BTreeMap<String, u32>,
) -> Result<Option<Value>> {
    use rusqlite::functions::FunctionFlags;
    db.create_scalar_function(
        "series_title_key",
        1,
        FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| Ok(natural_key(&folded(ctx.get_raw(0).as_str()?))),
    )?;
    let mut count = 0;
    let mut after = 0;
    let mut editions = BTreeMap::<String, Edition>::new();
    let mut candidate_names = std::collections::HashSet::new();
    let mut candidates = Vec::new();
    let mut insert =
        db.prepare("INSERT INTO series_stage VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12)")?;
    while count < publication.count {
        let page = publication.read(db, after, 64)?;
        if page.tracks.is_empty() || page.after <= after {
            return Err(Error::InvalidQuery);
        }
        after = page.after;
        for raw in page.tracks {
            let record = serde_json::from_str::<SeriesTrack>(raw.get()).map_err(invalid)?;
            let Some(mut row) = classify(&record, names, providers, base) else {
                return Ok(None);
            };
            if let Some(&season) = pins.get(&row.id)
                && let Some(number) = row.episode
                && !row.is_movie
                && !row.is_special
                && row.season != Some(season)
            {
                let source = episode(&record.title)
                    .map(|(name, _, _, _)| name)
                    .unwrap_or_else(|| {
                        row.title
                            .split_once(" - S")
                            .map_or(row.title.clone(), |(name, _)| name.into())
                    });
                row.title = format!("{source} - S{season:02}E{number:02}");
                row.displayed = folded(&format!("{source} - S{season}E{number}"));
                row.edition = format!("season:{season}:null:");
                row.edition_label = format!("Season {season}");
                row.season = Some(season);
                row.cour = None;
                row.provider = None;
            }
            let edition = editions
                .entry(row.edition.clone())
                .or_insert_with(|| Edition {
                    key: row.edition.clone(),
                    label: row.edition_label.clone(),
                    season: row.season,
                    cour: row.cour,
                    provider: row.provider,
                    is_movie: row.is_movie,
                    is_special: row.is_special,
                    first: row.id.clone(),
                    count: 0,
                });
            edition.count += 1;
            if edition.provider.is_none() {
                edition.provider = row.provider;
            }
            if row.named_candidate && candidate_names.insert(row.raw_title.clone()) {
                if candidates.len() >= 128 {
                    return Ok(None);
                }
                candidates.push(row.id.clone());
            }
            insert.execute(params![
                row.id,
                row.edition,
                row.title,
                row.provider,
                natural_key(&row.displayed),
                key(&row.raw_title),
                key(&row.artist),
                row.date,
                row.duration,
                row.size,
                row.season,
                row.episode
            ])?;
            count += 1;
        }
    }
    if count != publication.count {
        return Err(Error::InvalidQuery);
    }

    let mut editions: Vec<_> = editions.into_values().collect();
    editions.sort_by(|a, b| {
        (a.key == "other", a.season.unwrap_or(1000), a.cour, &a.label).cmp(&(
            b.key == "other",
            b.season.unwrap_or(1000),
            b.cour,
            &b.label,
        ))
    });
    if editions.iter().any(|edition| edition.provider.is_some()) {
        db.execute_batch("CREATE INDEX series_stage_edition ON series_stage(edition);")?;
    }
    db.execute_batch(
        "CREATE TEMP TABLE series_edition(edition TEXT PRIMARY KEY, slot INTEGER NOT NULL) WITHOUT ROWID;",
    )?;
    for (index, edition) in editions.iter().enumerate() {
        db.execute(
            "INSERT INTO series_edition VALUES(?1,?2)",
            params![edition.key, index],
        )?;
        if let Some(slot) = edition.provider {
            // An exact match can promote the other episodes of the same edition.
            let provider = &providers[slot];
            if base.is_none_or(|base| providers[base].id != provider.id) {
                db.execute(
                    "UPDATE series_stage SET cover=?2,
                      title=printf('%s - S%02dE%02d',?3,season,episode),
                      title_key=series_title_key(printf('%s - S%dE%d',?3,season,episode))
                     WHERE edition=?1 AND season IS NOT NULL AND episode IS NOT NULL",
                    params![edition.key, slot, provider.display],
                )?;
            } else {
                db.execute(
                    "UPDATE series_stage SET cover=?2
                     WHERE edition=?1 AND season IS NOT NULL AND episode IS NOT NULL",
                    params![edition.key, slot],
                )?;
            }
        }
    }
    // Compact the comparison keys to integer ranks before the durable write.
    // The indexes no longer repeat the title and artist BLOBs on disk.
    db.execute_batch(
        "CREATE TEMP TABLE series_ranked(
            id TEXT NOT NULL, slot INTEGER NOT NULL, title TEXT NOT NULL, cover INTEGER,
            date INTEGER NOT NULL, duration INTEGER NOT NULL, size INTEGER NOT NULL,
            title_rank INTEGER PRIMARY KEY, raw_rank INTEGER NOT NULL, artist_rank INTEGER NOT NULL
         );
         INSERT INTO series_ranked
         SELECT id,slot,title,cover,date,duration,size,
                row_number() OVER (ORDER BY title_key,raw_key,id) title_rank,
                row_number() OVER (ORDER BY raw_key,id) raw_rank,
                row_number() OVER (ORDER BY artist_key,raw_key,id) artist_rank
         FROM series_stage CROSS JOIN series_edition USING(edition);
         DROP TABLE series_stage;
         DROP TABLE series_edition;",
    )?;
    let covers: Vec<_> = providers.iter().map(|p| &p.cover).collect();
    Ok(Some(
        json!({"editions":editions,"candidates":candidates,"covers":covers}),
    ))
}

#[derive(Deserialize)]
struct SeriesTrack<'a> {
    #[serde(borrow)]
    id: Cow<'a, str>,
    #[serde(borrow)]
    title: Cow<'a, str>,
    #[serde(default, borrow)]
    artist: Option<Cow<'a, str>>,
    date: Option<i64>,
    duration_seconds: Option<i64>,
    size: Option<i64>,
}

fn episode(raw_title: &str) -> Option<(String, u32, u32, Option<u32>)> {
    if let Some((name, season, episode)) = super::plain_display_episode(raw_title) {
        return Some((name.to_owned(), season, episode, None));
    }
    let file = format!("{raw_title}.mkv");
    let cleaned = crate::identification::scene_release(&file);
    let file = cleaned.as_deref().unwrap_or(&file);
    let (name, season, episode, cour) = if let Some(part) =
        crate::identification::split_episode(file)
    {
        (part.name, part.season, part.episode, Some(part.cour))
    } else if let Some((name, season, episode, _)) = crate::identification::plain_series(file) {
        (name, season, episode, None)
    } else if let Some((name, season, episode)) = crate::identification::multilingual_series(file)
        .or_else(|| crate::identification::explicit_release_episode(file))
    {
        (name, season, episode, None)
    } else {
        let (name, season, episode) = crate::identification::loose_series(file)?;
        (name, season.filter(|season| *season > 0)?, episode, None)
    };
    Some((name.to_owned(), season, episode, cour))
}

fn classify(
    record: &SeriesTrack<'_>,
    matching: &[String],
    providers: &[Provider],
    base: Option<usize>,
) -> Option<Pending> {
    let raw_title = &*record.title;
    let id = record.id.to_string();
    if id.is_empty() || id.len() > 128 {
        return None;
    }
    let mut row = Pending {
        id,
        raw_title: folded(raw_title),
        artist: folded(record.artist.as_deref().unwrap_or_default()),
        displayed: Vec::new(),
        title: String::new(),
        edition: String::new(),
        season: None,
        episode: None,
        cour: None,
        provider: None,
        edition_label: String::new(),
        is_movie: false,
        is_special: false,
        named_candidate: false,
        date: record.date.unwrap_or_default(),
        duration: record
            .duration_seconds
            .unwrap_or_default()
            .max(0)
            .saturating_mul(1000),
        size: record.size.unwrap_or_default(),
    };

    let Some((name, season, episode, cour)) = episode(raw_title) else {
        let file = format!("{raw_title}.mkv");
        let scene = crate::identification::scene_release(&file);
        let release = scene.as_deref().unwrap_or(&file);
        if let Some((name, _, number)) = crate::identification::numbered_special(release) {
            let code = release.rsplit_once(' ')?.1.to_ascii_lowercase();
            let format = if code.contains("ova") || code.contains("oad") {
                "OVA"
            } else {
                "Special"
            };
            classify_special(
                &mut row,
                raw_title,
                name,
                format,
                Some(number),
                matching,
                providers,
            );
            return Some(row);
        }
        if let Some(hint) = crate::identification::marked_episode(release)
            && let Some(number) = hint.episode
        {
            if hint.season == Some(0) {
                classify_special(
                    &mut row, raw_title, hint.name, "Special", None, matching, providers,
                );
            } else {
                classify_unnumbered(
                    &mut row, hint.name, number, raw_title, matching, providers, base,
                );
            }
            return Some(row);
        }
        if let Some((name, None, number)) = crate::identification::loose_series(release) {
            classify_unnumbered(&mut row, name, number, raw_title, matching, providers, base);
            return Some(row);
        }
        classify_named(&mut row, raw_title, matching, providers, base)?;
        return Some(row);
    };
    let identity = super::catalogue::normalized_name(&name);
    let matches = providers
        .iter()
        .enumerate()
        .filter(|(_, p)| p.format.is_none() && p.season == Some(season) && p.cour == cour);
    let number_fits = |p: &Provider| p.episodes.is_none_or(|cap| episode <= cap);
    let exact = only(
        matches
            .clone()
            .filter(|(_, p)| number_fits(p) && p.names.contains(&identity)),
    );
    let known = matching.contains(&identity);
    let selected = if exact.is_some() || !known {
        exact
    } else {
        let candidates: Vec<_> = matches.collect();
        let matched = only(candidates.iter().copied().filter(|(_, p)| number_fits(p)));
        // The compatibility path displays an Other videos group when a
        // provider explicitly rules out this episode number.
        if matched.is_none()
            && !candidates.is_empty()
            && candidates.iter().all(|(_, p)| !number_fits(p))
        {
            return None;
        }
        matched
    };
    let series = if selected.is_some() || known {
        ""
    } else {
        name.as_str()
    };
    let provider = selected.map(|(slot, _)| slot);
    let presented = selected.filter(|(_, p)| base.is_none_or(|i| providers[i].id != p.id));
    let display = presented.map_or(name.as_str(), |(_, p)| p.display.as_str());
    let title = format!("{display} - S{season:02}E{episode:02}");
    let sort_title = format!("{display} - S{season}E{episode}");
    row.title = title;
    row.displayed = folded(&sort_title);
    row.edition = format!(
        "season:{season}:{}:{}",
        cour.map_or_else(|| "null".to_owned(), |part| part.to_string()),
        super::catalogue::normalized_name(series)
    );
    row.season = Some(season);
    row.episode = Some(episode);
    row.cour = cour;
    row.provider = provider;
    row.edition_label = format!("Season {season}");
    if let Some(part) = cour {
        row.edition_label.push_str(&format!(" · Part {part}"));
    }
    if !series.is_empty() {
        row.edition_label.push_str(&format!(" · {series}"));
    }
    Some(row)
}

fn classify_unnumbered(
    row: &mut Pending,
    name: &str,
    number: u32,
    raw_title: &str,
    matching: &[String],
    providers: &[Provider],
    base: Option<usize>,
) {
    let identity = super::catalogue::normalized_name(name);
    let known = matching.contains(&identity);
    let fits = |provider: &Provider| {
        provider.format.is_none() && provider.episodes.is_none_or(|count| number <= count)
    };
    let picked = only(
        providers
            .iter()
            .enumerate()
            .filter(|(_, p)| fits(p) && p.names.contains(&identity)),
    )
    .or_else(|| {
        base.filter(|&slot| known && fits(&providers[slot]))
            .map(|slot| (slot, &providers[slot]))
    });
    row.episode = Some(number);
    row.title = raw_title.to_owned();
    row.displayed = folded(raw_title);
    if let Some((slot, provider)) = picked {
        row.provider = Some(slot);
        row.season = provider.season;
        row.cour = provider.cour;
        if let Some(season) = provider.season {
            let part = provider
                .cour
                .map_or_else(|| "null".to_owned(), |part| part.to_string());
            row.edition = format!("season:{season}:{part}:");
            row.edition_label = format!("Season {season}");
            if let Some(part) = provider.cour {
                row.edition_label.push_str(&format!(" · Part {part}"));
            }
            let display = if base == Some(slot) {
                name
            } else {
                &provider.display
            };
            row.title = format!("{display} - S{season:02}E{number:02}");
            row.displayed = folded(&format!("{display} - S{season}E{number}"));
        } else {
            row.edition = format!("catalogue:AniList:{}", provider.id);
            row.edition_label = provider.title.clone();
            row.title = format!("{} - {number:02}", provider.display);
            row.displayed = folded(&row.title);
        }
    } else if known {
        row.edition = "episodes".to_owned();
        row.edition_label = "Episodes".to_owned();
    } else {
        row.edition = "other".to_owned();
        row.edition_label = "Other videos".to_owned();
    }
}

fn classify_special(
    row: &mut Pending,
    raw_title: &str,
    name: &str,
    format: &str,
    extra: Option<u32>,
    matching: &[String],
    providers: &[Provider],
) {
    let identity = super::catalogue::normalized_name(name);
    let known = matching.contains(&identity);
    let candidates = providers.iter().enumerate().filter(|(_, provider)| {
        provider.format.as_deref() == Some(format)
            && provider
                .episodes
                .zip(extra)
                .is_none_or(|(cap, number)| number <= cap)
    });
    let selected = only(
        candidates
            .clone()
            .filter(|(_, p)| p.names.contains(&identity)),
    )
    .or_else(|| {
        if known && extra.is_none() {
            only(candidates)
        } else {
            None
        }
    });
    row.is_special = format == "Special";
    row.title = raw_title.to_owned();
    if let Some((slot, provider)) = selected {
        row.edition = format!("catalogue:AniList:{}", provider.id);
        row.edition_label = format!("{format} · {}", provider.title);
        row.provider = Some(slot);
    } else {
        let number = extra.map_or_else(|| "null".to_owned(), |extra| extra.to_string());
        row.edition = format!("format:{format}:{number}:{identity}");
        row.edition_label =
            extra.map_or_else(|| format.to_owned(), |extra| format!("{format} {extra}"));
        if !known {
            row.edition_label.push_str(&format!(" · {name}"));
        }
        row.named_candidate = true;
    }
    row.displayed = folded(&row.title);
}

fn classify_named(
    row: &mut Pending,
    raw_title: &str,
    matching: &[String],
    providers: &[Provider],
    base: Option<usize>,
) -> Option<()> {
    use crate::identification::{
        named_edition, plain_edition_or_batch, plain_title, video_release_year,
    };
    let file = format!("{raw_title}.mkv");
    let name = super::catalogue::normalized_name(raw_title);
    let year = video_release_year(raw_title);
    let attached = plain_edition_or_batch(&file).filter(|hint| hint.edition.is_some());
    let named = named_edition(&file);
    let section = attached
        .as_ref()
        .and_then(|hint| hint.edition)
        .or_else(|| named.as_ref().map(|edition| edition.section));
    let format = match section {
        Some("Films") => Some("Movie"),
        Some("Specials") => {
            if name
                .split_whitespace()
                .any(|word| matches!(word, "ova" | "oad"))
            {
                Some("OVA")
            } else if name.split_whitespace().any(|word| word == "ona") {
                Some("ONA")
            } else {
                Some("Special")
            }
        }
        Some("Trailers") => Some("Extras"),
        Some(_) => return None,
        None => None,
    };
    let normalized = if let Some(hint) = &attached {
        super::catalogue::normalized_name(hint.name)
    } else if let Some((name, _)) = year {
        super::catalogue::normalized_name(name)
    } else {
        name.clone()
    };
    let exact = only(providers.iter().enumerate().filter(|(_, provider)| {
        provider.format.is_some()
            && format.is_none_or(|format| provider.format.as_deref() == Some(format))
            && (provider.names.contains(&name) || provider.names.contains(&normalized))
    }));
    let plain = plain_title(&file).is_some() || year.is_some();
    // Keep release names with unknown separators or numbering on the complete
    // compatibility grammar. Explicit provider aliases can resolve them.
    if exact.is_none() && !plain && attached.is_none() {
        return None;
    }
    let known = matching.contains(&normalized);
    let selected = exact.or_else(|| {
        format.filter(|_| known).and_then(|format| {
            only(
                providers
                    .iter()
                    .enumerate()
                    .filter(|(_, provider)| provider.format.as_deref() == Some(format)),
            )
        })
    });
    row.title = raw_title.to_owned();
    if let Some((slot, provider)) = selected {
        let format = provider.format.as_deref()?;
        if base != Some(slot) {
            row.title = provider.title.clone();
        }
        row.edition = format!("catalogue:AniList:{}", provider.id);
        row.edition_label = format!("{format} · {}", provider.title);
        row.provider = Some(slot);
        row.is_movie = format == "Movie";
        row.is_special = format == "Special";
    } else if let Some(format) = format {
        row.edition = format!("format:{format}:null:{normalized}");
        row.edition_label = if known {
            format.to_owned()
        } else {
            format!("{format} · {raw_title}")
        };
        row.is_movie = format == "Movie";
        row.is_special = format == "Special";
    } else {
        row.edition = "other".to_owned();
        row.edition_label = "Other videos".to_owned();
    }
    row.displayed = folded(&row.title);
    if row.provider.is_none() && format != Some("Extras") {
        row.named_candidate = format.is_some()
            || row.duration >= 40 * 60 * 1000
            || matching.iter().any(|prefix| {
                prefix.len() >= 5
                    && normalized
                        .strip_prefix(prefix)
                        .is_some_and(|suffix| suffix.starts_with(' '))
            });
    }
    Some(())
}

fn only<T>(mut values: impl Iterator<Item = T>) -> Option<T> {
    let item = values.next()?;
    values.next().is_none().then_some(item)
}

fn folded(text: &str) -> Vec<u16> {
    text.to_lowercase().encode_utf16().collect()
}

fn key(units: &[u16]) -> Vec<u8> {
    units.iter().flat_map(|unit| unit.to_be_bytes()).collect()
}

// Encode Dart-compatible natural ordering as a SQLite BLOB. ASCII digits
// occupy one contiguous range, so a shared digit marker preserves their
// ordering against all non-digit UTF-16 units.
fn natural_key(mut units: &[u16]) -> Vec<u8> {
    let mut result = Vec::with_capacity(units.len() * 2);
    while let Some((&first, remaining)) = units.split_first() {
        if !(48..=57).contains(&first) {
            result.extend_from_slice(&first.to_be_bytes());
            units = remaining;
            continue;
        }
        let length = units
            .iter()
            .take_while(|&&unit| (48..=57).contains(&unit))
            .count();
        let digits = &units[..length];
        let significant = digits.iter().position(|&unit| unit != 48).unwrap_or(length);
        result.extend_from_slice(&48_u16.to_be_bytes());
        result.extend_from_slice(&((length - significant) as u32).to_be_bytes());
        result.extend(digits[significant..].iter().map(|&unit| unit as u8));
        result.extend_from_slice(&(length as u32).to_be_bytes());
        units = &units[length..];
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music_repository::{Live, Stage};

    #[test]
    fn provider_series_browses_and_captures_the_same_filtered_order() {
        let root =
            std::env::temp_dir().join(format!("auralis-provider-series-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("video.sqlite3");
        let chat = -19;
        let mut stage = Stage::begin(&path, chat, "Archive Adventure", false).unwrap();
        let titles = [
            "Archive Adventure S01E01",
            "Archive.Adventure.S02E10.1080p",
            "Archive Adventure S02E02",
            "Archive Adventure Season 2 Part 2 Episode 03",
            "Midnight Sun (2021)",
        ];
        let tracks = titles
            .into_iter()
            .enumerate()
            .map(|(i, title)| {
                json!({"id":format!("{chat}:{}",i+1),"title":title,"date":i,"duration_seconds":if i == 4 { 5400 } else { 20 },
                "filename":format!("{title}.mkv"),"source":"Archive Adventure","size":42})
            })
            .collect();
        stage.commit(true, 0, true, tracks).unwrap();
        let read = |wire: Value| {
            crate::music_repository::request(&path, wire.to_string().as_bytes()).unwrap()
        };
        let revision =
            read(json!({"operation":"video_binding","chat":chat})).unwrap()["revision"].clone();
        let initial = read(json!({
            "operation":"video_series_prepare","chat":chat,"revision":revision,
            "names":["archive adventure"],"providers":[]
        }))
        .unwrap();
        assert_eq!(initial["editions"][3]["key"], "other");
        assert_eq!(initial["candidates"], json!(["-19:5"]));
        let prepared = read(json!({"operation":"video_series_prepare","chat":chat,"revision":revision,
            "names":["archive adventure"],"base":0,"providers":[
                {"id":"1","title":"Archive Adventure","names":["archive adventure"],"display":"Archive Adventure","season":1},
                {"id":"2","title":"After the Storm","names":["after the storm"],"display":"After the Storm","season":2,"cover":"https://example.com/cover"},
                {"id":"3","title":"Second Cour","names":["second cour"],"display":"Second Cour","season":2,"cour":2},
                {"id":"4","title":"Midnight Sun","names":["midnight sun"],"display":"Midnight Sun","format":"Movie"}
        ]})).unwrap();
        assert_eq!(prepared["editions"][1]["key"], "season:2:null:");
        assert_eq!(prepared["editions"][2]["label"], "Season 2 · Part 2");
        assert_eq!(prepared["editions"][3]["is_movie"], true);
        let pinned = read(
            json!({"operation":"video_series_prepare","chat":chat,"revision":revision,
            "names":["archive adventure"],"providers":[],"pins":{(format!("{chat}:1")):4}}),
        )
        .unwrap();
        assert!(
            pinned["editions"]
                .as_array()
                .unwrap()
                .iter()
                .any(|row| row["season"] == 4)
        );

        let ticket = &prepared["ticket"];
        let persisted = Connection::open(&path)
            .unwrap()
            .query_row(
                "SELECT count(*) FROM video_series_rows WHERE ticket=(SELECT sequence FROM video_series_tickets WHERE ticket=?1)",
                [ticket.as_i64().unwrap()],
                |row| row.get::<_, i64>(0),
            )
            .unwrap();
        assert_eq!(persisted, titles.len() as i64);
        let page = |offset| {
            json!({"operation":"video_series_page","chat":chat,"revision":revision,
            "ticket":ticket,"edition":1,"sort":"title","offset":offset,"limit":1})
        };
        let first = read(page(0)).unwrap();
        let last = read(page(1)).unwrap();
        assert_eq!(first["count"], 2);
        assert_eq!(first["rows"][0]["id"], "-19:3");
        assert_eq!(
            first["presentation"][0],
            json!([
                "-19:3",
                1,
                "After the Storm - S02E02",
                "https://example.com/cover"
            ])
        );
        assert_eq!(last["rows"][0]["id"], "-19:2");
        let capture = read(
            json!({"operation":"video_series_capture","chat":chat,"revision":revision,
            "ticket":ticket,"edition":1,"sort":"title","media":"-19:2"}),
        )
        .unwrap();
        assert_eq!(capture["count"], 2);
        assert_eq!(capture["selected"], 1);
        let by_duration = read(json!({"operation":"video_series_page","chat":chat,"revision":revision,
            "ticket":ticket,"edition":1,"sort":"duration","durations":{"-19:2":[42,1200]},"offset":0,"limit":1})).unwrap();
        assert_eq!(by_duration["rows"][0]["id"], "-19:2");

        let mut live = Live::open_for(&path, true).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-19,"message_ids":[3],"is_permanent":true}"#,
        )
        .unwrap();
        assert!(read(page(0)).is_none());
        drop((stage, live));
        std::fs::remove_dir_all(root).unwrap();
    }
}
