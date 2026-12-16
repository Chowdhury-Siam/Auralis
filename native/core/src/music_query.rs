//! Account-local Music Library queries over published channel revisions.
use super::{Publication, Result, open, raw};
use rusqlite::{Connection, functions::FunctionFlags, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json, value::RawValue};
use std::{
    collections::{HashMap, HashSet},
    path::Path,
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    channels: Vec<i64>,
    revision: Option<Vec<i64>>,
    offset: usize,
    limit: usize,
    view: View,
    sort: Sort,
    search: String,
    artist: Option<String>,
    album: Option<String>,
    membership: Option<String>,
    #[serde(default)]
    aliases: HashMap<String, String>,
    #[serde(default)]
    plays: HashMap<String, i64>,
    #[serde(default)]
    ids: Vec<String>,
    #[serde(default)]
    mix_seed: i64,
    #[serde(default)]
    video_title: bool,
    #[serde(default)]
    video_durations: HashMap<String, (i64, i64)>,
}

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
enum View {
    Songs,
    Artists,
    Albums,
    Mix,
    Favorites,
    Ordered,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Sort {
    Title,
    Artist,
    Newest,
    Oldest,
    Duration,
    MostPlayed,
}

#[derive(Serialize)]
pub(crate) struct QueryPage {
    revision: Vec<i64>,
    count: i64,
    offset: usize,
    rows: Vec<Box<RawValue>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    familiar: Option<bool>,
}

fn visible_rows(overlay: bool, membership: bool, stored: bool, overrides: bool) -> String {
    let wanted = if stored {
        "SELECT ordinal member_order, id FROM music_collection_item WHERE name=?6"
    } else {
        "SELECT CAST(key AS INTEGER) member_order, value id FROM json_each(?6)"
    };
    let effective = if overrides {
        "SELECT v.channel_order,v.ordinal,v.member_order,v.id,
         CASE WHEN m.patch IS NULL THEN v.body ELSE json_patch(v.body,m.patch) END body
         FROM visible v LEFT JOIN music_override m ON m.id=v.id"
    } else {
        "SELECT * FROM visible"
    };
    let (member_order, source, membership_match) = if membership {
        (
            "w.member_order",
            "wanted w CROSS JOIN chosen c",
            "AND media.id=w.id",
        )
    } else {
        ("0", "chosen c", "")
    };
    let base = format!(
        "SELECT c.channel_order, media.ordinal, {member_order} member_order, media.id, media.body
         FROM {source} JOIN music_track media
         ON media.chat=c.chat AND media.revision=c.published {membership_match}
         WHERE media.ordinal>0"
    );
    let visible = if overlay {
        format!(
            "{base}
             AND (NOT c.live OR NOT EXISTS (
               SELECT 1 FROM music_live l WHERE l.chat=c.chat AND l.id=media.id
             ))
             UNION ALL
             SELECT c.channel_order, coalesce(t.ordinal, 250000+media.seq), {member_order}, media.id, media.body
             FROM {source} JOIN music_live media ON media.chat=c.chat AND c.live {membership_match}
             LEFT JOIN music_track t ON t.chat=c.chat AND t.revision=c.published AND t.id=media.id
             WHERE media.body IS NOT NULL"
        )
    } else {
        base
    };
    format!(
        "WITH chosen AS MATERIALIZED (
           SELECT CAST(key AS INTEGER) channel_order,
             value ->> 0 AS chat, value ->> 1 AS published, value ->> 2 AS live FROM json_each(?1)
         ), wanted AS MATERIALIZED (
           {wanted}
         ), visible AS NOT MATERIALIZED ({visible}), effective AS NOT MATERIALIZED ({effective}),
         fields AS NOT MATERIALIZED (
           SELECT channel_order, ordinal, member_order, id, body,
             coalesce(body ->> 'title', '') title,
             coalesce(body ->> 'artist', '') artist,
             coalesce(body ->> 'source', '') source,
             coalesce(body ->> 'album', '') album,
             nullif(body ->> 'date', 0) date,
             nullif(body ->> 'duration_seconds', 0) duration
           FROM effective
         )"
    )
}

pub(crate) fn request(path: &Path, input: &[u8]) -> Result<Option<Value>> {
    let value: Value = serde_json::from_slice(input).map_err(|_| rusqlite::Error::InvalidQuery)?;
    if let Some(op) = value.get("operation").and_then(Value::as_str) {
        if op == "published_channels" {
            let offset = value["offset"]
                .as_u64()
                .filter(|v| *v <= 250_000)
                .ok_or(rusqlite::Error::InvalidQuery)?;
            let limit = value["limit"]
                .as_u64()
                .filter(|v| (1..=128).contains(v))
                .ok_or(rusqlite::Error::InvalidQuery)?;
            let db = open(path, false)?;
            let mut rows = db.prepare_cached(
                "SELECT chat,published,published_title,published_count FROM music_channel
                 WHERE published>0 ORDER BY chat LIMIT ?1 OFFSET ?2",
            )?;
            let channels = rows
                .query_map(params![limit, offset], |row| {
                    Ok(
                        json!({"id":row.get::<_, i64>(0)?,"revision":row.get::<_, i64>(1)?,
                    "title":row.get::<_, String>(2)?,"count":row.get::<_, i64>(3)?}),
                    )
                })?
                .collect::<Result<Vec<_>>>()?;
            return Ok(Some(json!({"channels":channels})));
        }
        if matches!(
            op,
            "video_binding"
                | "video_tracks"
                | "video_build_catalogue"
                | "video_mixed_refresh_plan"
                | "video_mixed_refresh_commit"
                | "video_mixed_window"
                | "video_mixed_capture"
                | "video_capture_order"
                | "video_capture_browse"
        ) {
            return super::video::request(path, value);
        }
        if op.starts_with("video_series_") {
            return super::video::series::request(path, value);
        }
        if op == "import_legacy" {
            return super::import_legacy(path, value).map(Some);
        }
        return if op.starts_with("collections_") || op == "metadata_override" {
            super::collections::command(path, value).map(Some)
        } else {
            super::queue::command(path, value).map(Some)
        };
    }
    run(path, value, None).map(|(_, page)| page.map(|page| json!(page)))
}

#[cfg(test)]
fn query(path: &Path, input: &[u8]) -> Result<Option<QueryPage>> {
    let value = serde_json::from_slice(input).map_err(|_| rusqlite::Error::InvalidQuery)?;
    run(path, value, None).map(|(_, page)| page)
}

pub(super) fn capture(path: &Path, value: &Value, selected: usize, id: &str) -> Result<Value> {
    capture_browse(path, value, Some(selected), id)
}

pub(super) fn capture_browse(
    path: &Path,
    value: &Value,
    selected: Option<usize>,
    id: &str,
) -> Result<Value> {
    run(path, value.clone(), Some((selected, id)))?
        .0
        .ok_or(rusqlite::Error::InvalidQuery)
}

const SONG_FILTER: &str = "WHERE (?2='' OR instr(music_fold(title||' '||artist||' '||source),?2)>0)
    AND (?3 IS NULL OR music_fold(music_artist(artist))=?3)
    AND (?7 IS NULL OR music_fold(music_trim(album))=?7)";

pub(crate) fn register_keys(db: &Connection) -> Result<()> {
    let flags = FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC;
    // Sort by UTF-16 code units to match Dart ordering for non-BMP names.
    db.create_scalar_function("music_key", 1, flags, |ctx| {
        Ok(ctx
            .get::<String>(0)?
            .to_lowercase()
            .encode_utf16()
            .flat_map(u16::to_be_bytes)
            .collect::<Vec<u8>>())
    })?;
    db.create_scalar_function("music_fold", 1, flags, |ctx| {
        Ok(ctx.get::<String>(0)?.to_lowercase())
    })?;
    db.create_scalar_function("music_trim", 1, flags, |ctx| {
        Ok(ctx.get::<String>(0)?.trim().to_owned())
    })?;
    Ok(())
}

fn run(
    path: &Path,
    input: Value,
    capture: Option<(Option<usize>, &str)>,
) -> Result<(Option<Value>, Option<QueryPage>)> {
    let Query {
        channels,
        revision: expected,
        offset,
        limit,
        view,
        sort,
        search,
        artist,
        album,
        membership,
        aliases,
        plays,
        ids,
        mix_seed,
        video_title,
        video_durations,
    } = serde_json::from_value(input).map_err(|_| rusqlite::Error::InvalidQuery)?;
    if channels.len() > 512
        || limit == 0
        || limit > 128
        || offset > 16_000_000
        || search.len() > 4096
        || ids.len() > 250_000
        || plays.len() > 250_000
        || video_durations.len() > 4096
        || video_durations
            .values()
            .any(|&(size, duration)| size < 0 || !(1..=31_536_000_000).contains(&duration))
        || (video_title && (view != View::Songs || !matches!(sort, Sort::Title)))
        || (!video_durations.is_empty() && (view != View::Songs || !matches!(sort, Sort::Duration)))
        || channels.contains(&0)
        || channels.iter().collect::<HashSet<_>>().len() != channels.len()
    {
        return Err(rusqlite::Error::InvalidQuery);
    }
    let mut db = open(path, capture.is_some())?;
    let adjusted_video_duration = !video_durations.is_empty();
    let indexable = capture.is_none()
        && !video_title
        && !adjusted_video_duration
        && membership.is_none()
        && ids.is_empty()
        && aliases.is_empty()
        && !matches!(sort, Sort::MostPlayed);
    let candidate = indexable
        && channels.len() == 1
        && (view == View::Songs
            || artist.is_none()
                && album.is_none()
                && (view == View::Artists || view == View::Albums && search.is_empty()));
    let search = search.to_lowercase();
    let indexed_live_search =
        view == View::Songs && artist.is_none() && album.is_none() && supports_fts(&search);
    let merge_search = indexable && channels.len() > 1 && indexed_live_search;
    let end = offset + limit;
    let merge_indexes = indexable
        && view == View::Songs
        && search.is_empty()
        && artist.is_none()
        && album.is_none()
        && end <= 4096
        && end * channels.len() <= 65_536;
    if candidate || merge_indexes || merge_search {
        let mut missing = Vec::new();
        for &chat in &channels {
            if let Some(publication) = Publication::open(&db, chat)?
                && (merge_indexes || indexed_live_search || !publication.live)
                && !super::index::current(&db, chat, publication.published)?
            {
                missing.push(chat);
            }
        }
        if !missing.is_empty() {
            // Let the index writer checkpoint and close its WAL before
            // opening a reader for the browse snapshot.
            drop(db);
            for chat in missing {
                // Read-only mounts still work through the source query.
                let _ = super::index::prepare(path, chat);
            }
            db = open(path, false)?;
        }
    }
    register_keys(&db)?;
    let flags = FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC;
    db.create_scalar_function("music_artist", 1, flags, move |ctx| {
        let value = ctx.get::<String>(0)?;
        let name = value.trim();
        let name = if name.is_empty() {
            "Unknown artist"
        } else {
            name
        };
        Ok(aliases
            .get(&name.to_lowercase())
            .map_or(name, String::as_str)
            .to_owned())
    })?;
    db.create_scalar_function("music_plays", 1, flags, move |ctx| {
        Ok(*plays.get(&ctx.get::<String>(0)?).unwrap_or(&0))
    })?;
    if video_title {
        db.create_scalar_function("video_title_key", 1, flags, |ctx| {
            let title: String = ctx.get(0)?;
            Ok(super::video::plain_title_key(&title))
        })?;
    }
    if adjusted_video_duration {
        db.create_scalar_function("video_duration", 3, flags, move |ctx| {
            let id: String = ctx.get(0)?;
            let size: Option<i64> = ctx.get(1)?;
            let published: Option<i64> = ctx.get(2)?;
            let adjusted = video_durations.get(&id).and_then(|&(known_size, millis)| {
                let size = size.unwrap_or_default();
                (known_size == 0 || size == 0 || known_size == size).then_some(millis)
            });
            Ok(adjusted.or_else(|| published.map(|seconds| seconds.saturating_mul(1000))))
        })?;
    }
    db.create_scalar_function("music_mix", 1, flags, move |ctx| {
        let id = ctx.get::<String>(0)?;
        let mut hash = mix_seed as u64 ^ 0xcbf29ce484222325;
        for byte in id.bytes() {
            hash ^= u64::from(byte);
            hash = hash.wrapping_mul(0x100000001b3);
        }
        hash ^= hash >> 33;
        hash = hash.wrapping_mul(0xff51afd7ed558ccd);
        Ok((hash ^ (hash >> 33)) as i64)
    })?;
    let tx = if capture.is_some() {
        db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?
    } else {
        db.transaction()?
    };
    let mut revision = Vec::with_capacity(channels.len());
    let mut chosen = Vec::with_capacity(channels.len());
    let mut published_count = 0;
    let mut indexed_publication = None;
    let mut indexed_channels = Vec::new();
    for chat in channels {
        if let Some(p) = Publication::open(&tx, chat)? {
            revision.push(p.revision);
            published_count += p.count;
            chosen.push(json!([chat, p.published, p.live]));
            if (candidate || merge_indexes || merge_search)
                && super::index::current(&tx, chat, p.published)?
            {
                if candidate && (!p.live || indexed_live_search) {
                    indexed_publication = Some(p);
                } else if merge_indexes || merge_search {
                    indexed_channels.push((chat, p.published, p.live));
                }
            }
        } else {
            revision.push(0);
            // Keep the order of the selected channels independent of new publications.
            chosen.push(json!([chat, -1, false]));
        }
    }
    let collection_tables = super::collections::exists(&tx)?;
    let collection_revision = if collection_tables {
        super::collections::revision(&tx)?
    } else {
        None
    };
    let overrides = collection_tables
        && tx.query_row("SELECT EXISTS(SELECT 1 FROM music_override)", [], |r| {
            r.get::<_, bool>(0)
        })?;
    if membership.is_some() || overrides {
        revision.push(collection_revision.unwrap_or(0));
    }
    if expected.is_some_and(|expected| expected != revision) {
        return Ok((None, None));
    }
    if chosen.iter().all(|row| row[1] == -1) {
        return Ok((
            None,
            Some(QueryPage {
                revision,
                count: 0,
                offset,
                rows: Vec::new(),
                familiar: None,
            }),
        ));
    }
    if !overrides && let Some(publication) = indexed_publication {
        let (count, rows) = indexed_page(
            &tx,
            publication,
            &view,
            &sort,
            &search,
            artist.as_deref(),
            album.as_deref(),
            offset,
            limit,
        )?;
        return Ok((
            None,
            Some(QueryPage {
                revision,
                count,
                offset,
                rows,
                familiar: None,
            }),
        ));
    }
    if !overrides
        && merge_search
        && indexed_channels.len() == chosen.iter().filter(|row| row[1] != -1).count()
    {
        let phrase = format!("\"{}\"", search.replace('"', "\"\""));
        let (_, order) = song_index(&sort);
        let (count, rows) = multi_channel_search(
            &tx,
            &indexed_channels,
            &phrase,
            &search,
            order,
            offset,
            limit,
        )?;
        return Ok((
            None,
            Some(QueryPage {
                revision,
                count,
                offset,
                rows,
                familiar: None,
            }),
        ));
    }
    if !overrides
        && merge_indexes
        && indexed_channels.len() == chosen.iter().filter(|row| row[1] != -1).count()
    {
        let rows = merged_song_page(&tx, &indexed_channels, &sort, offset, limit)?;
        return Ok((
            None,
            Some(QueryPage {
                revision,
                count: published_count,
                offset,
                rows,
                familiar: None,
            }),
        ));
    }
    let overlay_exists: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='music_live')",
        [],
        |row| row.get(0),
    )?;
    let prefix = visible_rows(
        overlay_exists,
        matches!(view, View::Favorites | View::Ordered),
        membership.is_some() && collection_revision.is_some(),
        overrides,
    );
    if view == View::Mix {
        if capture.is_some() {
            return Err(rusqlite::Error::InvalidQuery);
        }
        let sql = format!(
            "{prefix}, familiar AS MATERIALIZED (
               SELECT DISTINCT artist FROM fields WHERE id IN (SELECT id FROM wanted)
               AND artist<>''
             ), selected AS MATERIALIZED (
               SELECT id FROM fields WHERE artist IN (SELECT artist FROM familiar)
               ORDER BY music_mix(id),id LIMIT 8
             )
             SELECT body, EXISTS(SELECT 1 FROM familiar) FROM fields
             WHERE ?2='' AND ?3 IS NULL
             ORDER BY id IN (SELECT id FROM selected) DESC,music_mix(id),id LIMIT ?4 OFFSET ?5"
        );
        let mut stmt = tx.prepare(&sql)?;
        let mut rows = stmt.query(params![
            Value::Array(chosen).to_string(),
            "",
            Option::<String>::None,
            limit,
            offset,
            serde_json::to_string(&ids).map_err(|_| rusqlite::Error::InvalidQuery)?
        ])?;
        let mut output = Vec::new();
        let mut familiar = false;
        while let Some(row) = rows.next()? {
            output.push(raw(row.get(0)?)?);
            familiar = row.get(1)?;
        }
        return Ok((
            None,
            Some(QueryPage {
                revision,
                count: published_count,
                familiar: Some(familiar),
                offset,
                rows: output,
            }),
        ));
    }
    let (columns, order) = if matches!(view, View::Artists | View::Albums) {
        (
            "
         , names AS MATERIALIZED (
           SELECT channel_order, ordinal, id, artist, date, duration,
               CASE WHEN ?8 THEN music_trim(album) ELSE music_artist(artist) END name FROM fields
           WHERE NOT ?8 OR music_trim(album)<>''
         ), groups AS (
           SELECT music_fold(name) key,
               substr(min(printf('%016x%016x',channel_order,ordinal)||name), 33) name,
               count(*) song_count, max(date) latest, min(date) earliest,
               sum(duration) run_time, sum(music_plays(id)) plays
           FROM names GROUP BY music_fold(name)
           HAVING ?2='' OR max(instr(music_fold(music_trim(artist)),?2)>0 OR instr(music_fold(name),?2)>0)
         )
         SELECT json_object('name', name, 'key', key, 'count', song_count), count(*) OVER()
         FROM groups WHERE ?3 IS NULL AND ?7 IS NULL"
                .to_owned(),
            match sort {
                Sort::Newest => "latest DESC NULLS LAST,music_key(key)",
                Sort::Oldest => "earliest ASC NULLS LAST,music_key(key)",
                Sort::Duration => "run_time ASC NULLS LAST,music_key(key)",
                Sort::MostPlayed => "plays DESC,music_key(key)",
                Sort::Title | Sort::Artist => "music_key(key)",
            },
        )
    } else {
        (
            format!("SELECT body,count(*) OVER() FROM fields {SONG_FILTER} AND NOT ?8"),
            if view == View::Ordered {
                "member_order,id"
            } else {
                match sort {
                    Sort::Newest => "date DESC NULLS LAST,music_key(title),id",
                    Sort::Oldest => "date ASC NULLS LAST,music_key(title),id",
                    Sort::Title if video_title => "video_title_key(title),music_key(title),id",
                    Sort::Title => "music_key(title),id",
                    Sort::Artist => "music_key(artist),music_key(title),id",
                    Sort::Duration if adjusted_video_duration => {
                        "video_duration(id,body ->> 'size',duration) ASC NULLS LAST,music_key(title),id"
                    }
                    Sort::Duration => "duration ASC NULLS LAST,music_key(title),id",
                    Sort::MostPlayed => "music_plays(id) DESC,music_key(title),id",
                }
            },
        )
    };
    let unfiltered_songs =
        view == View::Songs && search.is_empty() && artist.is_none() && album.is_none();
    let columns = if unfiltered_songs {
        // The publication already stores an exact count. Avoid buffering the
        // entire result to calculate a window count for unfiltered songs.
        columns.replace("count(*) OVER()", &published_count.to_string())
    } else {
        columns.to_owned()
    };
    let chosen = Value::Array(chosen).to_string();
    let ids = if let Some(name) = membership.filter(|_| collection_revision.is_some()) {
        name
    } else {
        serde_json::to_string(&ids).map_err(|_| rusqlite::Error::InvalidQuery)?
    };
    if let Some((selected, id)) = capture {
        if matches!(view, View::Artists | View::Albums) {
            return Err(rusqlite::Error::InvalidQuery);
        }
        let value = super::queue::capture(
            &tx,
            &prefix,
            &format!("{SONG_FILTER} AND NOT ?8"),
            order,
            params![chosen, search, artist, 1_i64, 0_i64, ids, album, false],
            selected,
            id,
        )?;
        tx.commit()?;
        return Ok((Some(value), None));
    }
    let sql = format!("{prefix}{columns} ORDER BY {order} LIMIT ?4 OFFSET ?5");
    let mut statement = tx.prepare(&sql)?;
    let mut rows = statement.query(params![
        chosen,
        search,
        artist,
        limit as i64,
        offset as i64,
        ids,
        album,
        view == View::Albums,
    ])?;
    let mut count = if unfiltered_songs { published_count } else { 0 };
    let mut result = Vec::with_capacity(limit);
    while let Some(row) = rows.next()? {
        count = row.get(1)?;
        result.push(raw(row.get(0)?)?);
    }
    if !unfiltered_songs && offset != 0 && result.is_empty() {
        // A window count has no row to carry it when the offset is past the
        // filtered range. Keep counts consistent with the indexed browse path.
        let filtered = columns.replace("count(*) OVER()", "0");
        count = tx.query_row(
            &format!("{prefix} SELECT count(*) FROM ({filtered})"),
            params![
                chosen,
                search,
                artist,
                1_i64,
                0_i64,
                ids,
                album,
                view == View::Albums
            ],
            |row| row.get(0),
        )?;
    }
    Ok((
        None,
        Some(QueryPage {
            revision,
            count,
            offset,
            rows: result,
            familiar: None,
        }),
    ))
}

fn song_index(sort: &Sort) -> (&'static str, &'static str) {
    match sort {
        Sort::Title => ("music_title", "title_key,id"),
        Sort::Artist => ("music_artist_title", "artist_key,title_key,id"),
        Sort::Newest => ("music_newest", "date DESC NULLS LAST,title_key,id"),
        Sort::Oldest => ("music_oldest", "date NULLS LAST,title_key,id"),
        Sort::Duration => ("music_duration", "duration NULLS LAST,title_key,id"),
        Sort::MostPlayed => unreachable!(),
    }
}

fn merged_song_page(
    db: &Connection,
    channels: &[(i64, i64, bool)],
    sort: &Sort,
    offset: usize,
    limit: usize,
) -> Result<Vec<Box<RawValue>>> {
    let (index, order) = song_index(sort);
    db.execute_batch(
        "CREATE TEMP TABLE music_browse_window(
           chat INTEGER, published INTEGER, ordinal INTEGER, id TEXT,
           title_key BLOB, artist_key BLOB, date INTEGER, duration INTEGER
         )",
    )?;
    let mut base = db.prepare(&format!(
        "INSERT INTO music_browse_window
         SELECT chat,?2,ordinal,id,title_key,artist_key,date,duration
         FROM music_index AS m INDEXED BY {index}
         WHERE chat=?1 AND (NOT ?4 OR NOT EXISTS(
           SELECT 1 FROM music_live l WHERE l.chat=m.chat AND l.id=m.id
         ))
         ORDER BY {order} LIMIT ?3"
    ))?;
    let mut live = db.prepare(&format!(
        "INSERT INTO music_browse_window
         SELECT chat,?2,NULL,id,
           music_key(coalesce(body ->> 'title','')) AS title_key,
           music_key(coalesce(body ->> 'artist','')) AS artist_key,
           nullif(body ->> 'date',0) AS date,
           nullif(body ->> 'duration_seconds',0) AS duration
         FROM music_live
         WHERE chat=?1 AND body IS NOT NULL
         ORDER BY {order} LIMIT ?3"
    ))?;
    for &(chat, published, overlay) in channels {
        base.execute(params![chat, published, offset + limit, overlay])?;
        if overlay {
            live.execute(params![chat, published, offset + limit])?;
        }
    }
    let qualified = order.replace(",id", ",w.id");
    let mut stmt = db.prepare(&format!(
        "WITH page AS MATERIALIZED (
           SELECT * FROM music_browse_window ORDER BY {order} LIMIT ?1 OFFSET ?2
         )
         SELECT coalesce(l.body,t.body) FROM page w
         LEFT JOIN music_live l ON w.ordinal IS NULL AND l.chat=w.chat AND l.id=w.id
         LEFT JOIN music_track t ON t.chat=w.chat AND t.revision=w.published AND t.ordinal=w.ordinal
         ORDER BY {qualified}"
    ))?;
    stmt.query_map(params![limit, offset], |row| raw(row.get(0)?))?
        .collect()
}

fn supports_fts(search: &str) -> bool {
    search.chars().take(3).count() == 3 && !search.contains('\0')
}

fn multi_channel_search(
    db: &Connection,
    channels: &[(i64, i64, bool)],
    phrase: &str,
    search: &str,
    order: &str,
    offset: usize,
    limit: usize,
) -> Result<(i64, Vec<Box<RawValue>>)> {
    // Use the trigram candidates for the pinned base revisions. Overlay rows
    // can match after an edit or stop matching after a replacement or deletion.
    let selected = serde_json::to_string(channels).map_err(|_| rusqlite::Error::InvalidQuery)?;
    let prefix = "WITH chosen AS MATERIALIZED (
        SELECT value ->> 0 AS chat,value ->> 1 AS published,value ->> 2 AS live
        FROM json_each(?1)
    ), matches AS (
        SELECT m.chat,c.published,m.ordinal,m.id,m.title_key,m.artist_key,m.date,m.duration,NULL body
        FROM music_search f
        CROSS JOIN chosen c
        CROSS JOIN music_index m
        WHERE music_search MATCH ?2 AND c.chat=f.chat AND m.chat=c.chat AND m.ordinal=f.ordinal AND (NOT c.live OR NOT EXISTS(
            SELECT 1 FROM music_live l WHERE l.chat=m.chat AND l.id=m.id
        ))
        UNION ALL
        SELECT l.chat,c.published,NULL,l.id,
            music_key(coalesce(l.body ->> 'title','')),
            music_key(coalesce(l.body ->> 'artist','')),
            nullif(l.body ->> 'date',0),nullif(l.body ->> 'duration_seconds',0),l.body
        FROM chosen c JOIN music_live l ON c.live AND l.chat=c.chat
        WHERE l.body IS NOT NULL AND
            instr(music_fold(coalesce(l.body ->> 'title','')||' '||
                             coalesce(l.body ->> 'artist','')||' '||
                             coalesce(l.body ->> 'source','')),?3)>0
    )";
    let count = db.query_row(
        &format!("{prefix} SELECT count(*) FROM matches"),
        params![selected, phrase, search],
        |row| row.get(0),
    )?;
    let qualified = order.replace(",id", ",w.id");
    let mut stmt = db.prepare(&format!(
        "{prefix}, window AS MATERIALIZED (
            SELECT * FROM matches ORDER BY {order} LIMIT ?4 OFFSET ?5
         )
         SELECT coalesce(w.body,t.body) FROM window w
         LEFT JOIN music_track t ON t.chat=w.chat AND t.revision=w.published AND t.ordinal=w.ordinal
         ORDER BY {qualified}"
    ))?;
    let rows = stmt
        .query_map(params![selected, phrase, search, limit, offset], |row| {
            raw(row.get(0)?)
        })?
        .collect::<Result<Vec<_>>>()?;
    Ok((count, rows))
}

fn live_search_page(
    db: &Connection,
    publication: &Publication,
    phrase: &str,
    search: &str,
    order: &str,
    offset: usize,
    limit: usize,
) -> Result<(i64, Vec<Box<RawValue>>)> {
    // The derived index describes the immutable publication. Exclude every
    // overridden ID, then search replacement bodies using the source predicate.
    let matches = "WITH matches AS (
        SELECT m.ordinal,m.id,m.title_key,m.artist_key,m.date,m.duration,NULL body
        FROM music_search f CROSS JOIN music_index m ON m.chat=?1 AND m.ordinal=f.ordinal
        WHERE f.chat=?1 AND music_search MATCH ?2 AND NOT EXISTS(
            SELECT 1 FROM music_live l WHERE l.chat=m.chat AND l.id=m.id
        )
        UNION ALL
        SELECT NULL,id,music_key(coalesce(body ->> 'title','')),
           music_key(coalesce(body ->> 'artist','')),
           nullif(body ->> 'date',0),nullif(body ->> 'duration_seconds',0),body
        FROM music_live WHERE chat=?1 AND body IS NOT NULL AND
          instr(music_fold(coalesce(body ->> 'title','')||' '||
                           coalesce(body ->> 'artist','')||' '||
                           coalesce(body ->> 'source','')),?3)>0
    )";
    let chat = publication.chat;
    let count = db.query_row(
        &format!("{matches} SELECT count(*) FROM matches"),
        params![chat, phrase, search],
        |row| row.get(0),
    )?;
    let qualified = order.replace(",id", ",w.id");
    let mut stmt = db.prepare(&format!(
        "{matches}, window AS MATERIALIZED (
            SELECT * FROM matches ORDER BY {order} LIMIT ?4 OFFSET ?5
         )
         SELECT coalesce(w.body,t.body)
         FROM window w LEFT JOIN music_track t
         ON t.chat=?1 AND t.revision=?6 AND t.ordinal=w.ordinal
         ORDER BY {qualified}"
    ))?;
    let rows = stmt
        .query_map(
            params![chat, phrase, search, limit, offset, publication.published],
            |row| raw(row.get(0)?),
        )?
        .collect::<Result<Vec<_>>>()?;
    Ok((count, rows))
}

#[allow(clippy::too_many_arguments)]
fn indexed_page(
    db: &Connection,
    publication: Publication,
    view: &View,
    sort: &Sort,
    search: &str,
    artist: Option<&str>,
    album: Option<&str>,
    offset: usize,
    limit: usize,
) -> Result<(i64, Vec<Box<RawValue>>)> {
    let chat = publication.chat;
    if matches!(view, View::Artists | View::Albums) {
        let order = match sort {
            Sort::Newest => "latest DESC NULLS LAST,music_key(key)",
            Sort::Oldest => "earliest ASC NULLS LAST,music_key(key)",
            Sort::Duration => "duration ASC NULLS LAST,music_key(key)",
            _ => "music_key(key)",
        };
        let kind = i64::from(*view == View::Albums);
        let filter = "chat=?1 AND kind=?2 AND (?3='' OR instr(key,?3)>0)";
        let count = db.query_row(
            &format!("SELECT count(*) FROM music_group WHERE {filter}"),
            params![chat, kind, search],
            |r| r.get(0),
        )?;
        let mut stmt = db.prepare(&format!(
            "SELECT json_object('key',key,'name',name,'count',count) FROM music_group
             WHERE {filter} ORDER BY {order} LIMIT ?4 OFFSET ?5"
        ))?;
        let rows = stmt
            .query_map(params![chat, kind, search, limit, offset], |r| {
                raw(r.get(0)?)
            })?
            .collect::<Result<Vec<_>>>()?;
        return Ok((count, rows));
    }
    let (index, order) = song_index(sort);
    let use_search_index = supports_fts(search);
    let phrase = use_search_index.then(|| format!("\"{}\"", search.replace('"', "\"\"")));
    if publication.live
        && let Some(phrase) = phrase.as_deref()
    {
        return live_search_page(db, &publication, phrase, search, order, offset, limit);
    }
    let unfiltered = search.is_empty() && artist.is_none() && album.is_none();
    let filters = "AND (?3 IS NULL OR music_fold(m.artist)=?3)
                   AND (?4 IS NULL OR music_fold(m.album)=?4)";
    let (source, restriction) = if use_search_index {
        // Drive selective searches from FTS. Iterating the sort index first
        // still visits most of the publication to satisfy a rare phrase.
        (
            "music_search f CROSS JOIN music_index m ON m.chat=?1 AND m.ordinal=f.ordinal"
                .to_owned(),
            format!("f.chat=?1 AND music_search MATCH ?8 AND ?2 IS NOT NULL {filters}"),
        )
    } else if unfiltered {
        (
            format!("music_index m INDEXED BY {index}"),
            "m.chat=?1".to_owned(),
        )
    } else {
        (
            format!("music_index m INDEXED BY {index}"),
            format!("m.chat=?1 AND (?2='' OR instr(m.search,?2)>0) {filters}"),
        )
    };
    let count = if unfiltered {
        publication.count
    } else if let Some(phrase) = phrase
        .as_deref()
        .filter(|_| artist.is_none() && album.is_none())
    {
        db.query_row(
            "SELECT count(*) FROM music_search WHERE chat=?1 AND music_search MATCH ?2",
            params![chat, phrase],
            |r| r.get(0),
        )?
    } else {
        db.query_row(
            &format!(
                "SELECT count(*) FROM {source} WHERE {restriction}
                 AND ?5=0 AND ?6=0 AND ?7=0 AND (?8 IS NULL OR ?8 IS NOT NULL)"
            ),
            params![chat, search, artist, album, 0, 0, 0, phrase],
            |r| r.get(0),
        )?
    };
    let sql = format!(
        "WITH window AS MATERIALIZED (
           SELECT m.ordinal,{order_select} FROM {source}
           WHERE {restriction} AND (?8 IS NULL OR ?8 IS NOT NULL) ORDER BY {order} LIMIT ?5 OFFSET ?6
         )
         SELECT body FROM window w CROSS JOIN music_track t
         ON t.chat=?1 AND t.revision=?7 AND t.ordinal=w.ordinal ORDER BY {outer_order}",
        order_select = match sort {
            Sort::Artist => "artist_key,title_key,id",
            Sort::Newest | Sort::Oldest => "date,title_key,id",
            Sort::Duration => "duration,title_key,id",
            _ => "title_key,id",
        },
        outer_order = order.replace(",id", ",w.id"),
    );
    let mut stmt = db.prepare(&sql)?;
    let rows = stmt
        .query_map(
            params![
                chat,
                search,
                artist,
                album,
                limit,
                offset,
                publication.published,
                phrase,
            ],
            |r| raw(r.get(0)?),
        )?
        .collect::<Result<Vec<_>>>()?;
    Ok((count, rows))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music_repository::{Live, Stage};

    #[test]
    fn published_channels_excludes_interrupted_first_scans() {
        let dir =
            std::env::temp_dir().join(format!("auralis-published-channels-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("history.sqlite3");
        let mut complete = super::super::Stage::begin(&path, -8, "Music", false).unwrap();
        complete.commit(true, 0, true, vec![]).unwrap();
        let running = super::super::Stage::begin(&path, -9, "Interrupted", false).unwrap();
        let channels = request(
            &path,
            br#"{"operation":"published_channels","offset":0,"limit":4}"#,
        )
        .unwrap()
        .unwrap();
        assert_eq!(channels["channels"].as_array().unwrap().len(), 1);
        assert_eq!(channels["channels"][0]["title"], "Music");
        drop((complete, running));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn paginates_the_selected_publication_and_invalidates_after_live_changes() {
        let root =
            std::env::temp_dir().join(format!("auralis-music-query-test-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("history.sqlite3");
        let mut stage = Stage::begin(&path, -47, "Music", false).unwrap();
        stage.commit(true, 0, true, vec![
            json!({"id":"-47:1","title":"夜","artist":"Ａｌｉａｓ","source":"Music","date":7}),
            json!({"id":"-47:2","title":"First","artist":"Performer","source":"Music","date":2}),
            json!({"id":"-47:3","title":"Last","artist":"","source":"Music","date":0}),
        ]).unwrap();
        let mut other = Stage::begin(&path, -48, "Other", false).unwrap();
        other
            .commit(
                true,
                0,
                true,
                vec![json!({"id":"-48:1","title":"Foreign","artist":"Performer","source":"Other"})],
            )
            .unwrap();
        let mut request = json!({"channels":[-47],"revision":null,
            "offset":0,"limit":1,"view":"artists","sort":"newest","search":"ａｌｉａｓ",
            "artist":null,"aliases":{"ａｌｉａｓ":"Performer"}});
        let first = query(&path, request.to_string().as_bytes())
            .unwrap()
            .unwrap();
        assert_eq!(first.count, 1);
        assert_eq!(
            serde_json::from_str::<Value>(first.rows[0].get()).unwrap(),
            json!({"key":"performer","name":"Performer","count":2})
        );

        request["view"] = json!("ordered");
        request["search"] = json!("");
        request["sort"] = json!("title");
        request["limit"] = json!(3);
        request["ids"] = json!(["-47:3", "-48:1", "-47:2", "-47:3"]);
        request["revision"] = json!(first.revision);
        let page = query(&path, request.to_string().as_bytes())
            .unwrap()
            .unwrap();
        let ids: Vec<Value> = page
            .rows
            .iter()
            .map(|row| serde_json::from_str::<Value>(row.get()).unwrap()["id"].clone())
            .collect();
        assert_eq!(ids, vec![json!("-47:3"), json!("-47:2"), json!("-47:3")]);

        request["view"] = json!("favorites");
        request["ids"] = json!(["-47:2", "-47:3", "-48:1"]);
        request["sort"] = json!("most_played");
        request["plays"] = json!({"-47:3":8});
        let page = query(&path, request.to_string().as_bytes())
            .unwrap()
            .unwrap();
        assert_eq!(page.count, 2);
        assert!(page.rows[0].get().contains("-47:3"));

        let mut live = Live::open(&path).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-47,"message_ids":[3],"is_permanent":true}"#,
        )
        .unwrap();
        assert!(
            query(&path, request.to_string().as_bytes())
                .unwrap()
                .is_none()
        );
        request["revision"] = Value::Null;
        let page = query(&path, request.to_string().as_bytes())
            .unwrap()
            .unwrap();
        assert_eq!(page.count, 1);
        assert!(page.rows[0].get().contains("-47:2"));
        drop((stage, other, live));
        std::fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn merged_indexed_song_pages_follow_source_order_with_live_mutations() {
        let root =
            std::env::temp_dir().join(format!("auralis-merged-index-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("repository.sqlite3");
        for chat in [-3, -7] {
            let mut stage = Stage::begin(&path, chat, "Channel", false).unwrap();
            let rows = (1..=12)
                .map(|n| {
                    json!({
                        "id":format!("{chat}:{n}"),"title":format!("Track {}",n%4),
                        "artist":format!("Artist {}",n%3),"date":n%3,"duration_seconds":n%2,
                    })
                })
                .collect();
            stage.commit(true, 0, true, rows).unwrap();
        }
        super::super::index::prepare(&path, -3).unwrap();
        let mut selected = json!({
            "channels":[-7],"view":"songs","sort":"title","offset":0,
            "limit":4,"search":"track",
        });
        let matches = query(&path, selected.to_string().as_bytes())
            .unwrap()
            .unwrap();
        selected["aliases"] = json!({"unused":"force source query"});
        let source = query(&path, selected.to_string().as_bytes())
            .unwrap()
            .unwrap();
        assert_eq!(json!(matches), json!(source));
        assert_eq!(matches.count, 12);
        let mut live = Live::open(&path).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-3,"message_ids":[1,8],"is_permanent":true}"#,
        )
        .unwrap();
        live.update(
            "updateNewMessage",
            br#"{"message":{"id":99,"chat_id":-3,"date":100,"content":{"@type":"messageAudio","audio":{"title":"Added","performer":"Artist","duration":60,"mime_type":"audio/mpeg","audio":{"id":31,"size":23}}}}}"#,
        ).unwrap();
        let run = |query: &Value| {
            request(&path, query.to_string().as_bytes())
                .unwrap()
                .unwrap()
        };
        for channels in [json!([-3, -77, -7]), json!([-3])] {
            for sort in ["title", "artist", "newest", "oldest", "duration"] {
                for offset in [0, 3, 16, 32] {
                    let mut query = json!({
                        "channels":channels,"view":"songs","sort":sort,"offset":offset,
                        "limit":4,"search":"",
                    });
                    let indexed = run(&query);
                    query["aliases"] = json!({"unused":"force source query"});
                    assert_eq!(indexed, run(&query), "{sort} at {offset}");
                }
            }
        }
        for (search, count) in [("track", 10), ("added", 1), ("missing", 0)] {
            for offset in [0, 1, 20] {
                let mut query = json!({
                    "channels":[-3],"view":"songs","sort":"title","offset":offset,
                    "limit":4,"search":search,
                });
                let indexed = run(&query);
                query["aliases"] = json!({"unused":"force source query"});
                let fallback = run(&query);
                assert_eq!(indexed["rows"], fallback["rows"], "{search} at {offset}");
                assert_eq!(indexed["revision"], fallback["revision"]);
                assert_eq!(indexed["count"], count);
            }
        }
        for (search, count) in [("track", 22), ("added", 1), ("missing", 0)] {
            for sort in ["title", "artist", "newest", "oldest", "duration"] {
                let mut query = json!({
                    "channels":[-3,-77,-7], "view":"songs", "sort":sort,
                    "offset":1, "limit":4, "search":search,
                });
                let native = run(&query);
                query["aliases"] = json!({"unused":"force source query"});
                assert_eq!(native, run(&query), "{sort} {search}");
                assert_eq!(native["count"], count);
            }
        }
        drop(live);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn queue_collections_and_legacy_import_share_account_revisions() {
        let root = std::env::temp_dir().join(format!("auralis-cutover-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let path = root.join("music.sqlite3");
        let legacy = root.join("snapshots.sqlite3");
        let missing = root.join("music.json");
        let import_snapshot = json!({
            "operation":"import_legacy","database":legacy,"file":missing,"stamp":0,
            "channels":[[-7,"Music"]],
        });
        let old = json!({"version":1,"title":"[[-7,\"Music\"]]", "tracks":[
            {"id":"-7:1","title":"First","artist":"Artist","album":"Record","source":"Music",
             "date":1,"duration":3000,"mime":"audio/mpeg","size":900,"file":51},
            {"id":"-7:2","title":"Second","artist":"Artist","album":"Record","source":"Music",
             "date":2,"duration":2000,"mime":"audio/mpeg","size":900,"file":52}
        ]});
        crate::media_store::write(&legacy, "music", old.to_string().as_bytes(), 0).unwrap();
        let run = |input: Value| {
            request(&path, input.to_string().as_bytes())
                .unwrap()
                .unwrap()
        };
        assert_eq!(run(import_snapshot)["imported"], true);
        let mut songs = json!({"channels":[-7],"view":"songs","sort":"title",
            "offset":0,"limit":1,"search":"","revision":null});
        let first = run(songs.clone());
        assert_eq!(first["rows"][0]["duration_seconds"], 3);
        assert_eq!(first["count"], 2);
        songs["revision"] = first["revision"].clone();
        let capture = json!({"operation":"queue_create","query":songs,"selected":0,"id":"-7:1"});
        let queue = run(capture.clone())["queue"].as_i64().unwrap();
        assert_eq!(
            run(json!({"operation":"queue_activate","queue":queue}))["selected"],
            0
        );
        let read = json!({"operation":"queue_window","queue":queue,"offset":0,"limit":128});
        assert_eq!(run(read.clone())["rows"].as_array().unwrap().len(), 2);

        run(json!({"operation":"metadata_override","id":"-7:1","album":"Record"}));
        run(json!({"operation":"metadata_override","id":"-7:2","title":"Another","album":"Remix"}));
        run(
            json!({"operation":"collections_import","favorites":["-7:2"],
            "playlists":[["Z first",["-7:2"]],["A second",[]]],"only_missing":true}),
        );
        let store = run(json!({"operation":"collections_read"}));
        assert_eq!(
            store["playlists"],
            json!([["Z first", ["-7:2"]], ["A second", []]])
        );
        let albums = run(json!({"channels":[-7],"view":"albums","sort":"title",
            "offset":0,"limit":32,"search":""}));
        assert_eq!(albums["count"], 2);
        assert_eq!(albums["rows"][1]["name"], "Remix");
        let favorite = run(
            json!({"channels":[-7],"view":"favorites","sort":"title","membership":"",
            "offset":0,"limit":32,"search":""}),
        );
        assert_eq!(favorite["rows"][0]["title"], "Another");
        assert_eq!(run(read.clone())["rows"][1]["title"], "Second");
        assert!(request(&path, capture.to_string().as_bytes()).is_err());

        run(json!({"operation":"collections_rename","name":"Z first","next":"Z renamed"}));
        run(json!({"operation":"collections_add","name":"Z renamed","id":"-7:1"}));
        run(json!({"operation":"collections_remove","name":"Z renamed","id":"-7:2"}));
        assert_eq!(
            run(json!({"operation":"collections_read"}))["playlists"][0],
            json!(["Z renamed", ["-7:1"]])
        );

        let mut live = Live::open(&path).unwrap();
        live.update(
            "updateDeleteMessages",
            br#"{"chat_id":-7,"message_ids":[1],"is_permanent":true}"#,
        )
        .unwrap();
        assert_eq!(run(read.clone())["rows"][0]["id"], "-7:1");
        let moved = run(json!({"operation":"queue_move","queue":queue,"from":0,"to":1}));
        assert_eq!(moved["selected"], 1);
        assert_eq!(run(read.clone())["rows"][0]["id"], "-7:2");
        run(
            json!({"operation":"queue_insert","queue":queue,"position":1,
            "track":{"id":"-7:3","title":"Manual"}}),
        );
        assert_eq!(run(read)["rows"][1]["id"], "-7:3");
        let reopened = run(json!({"operation":"queue_current"}));
        assert_eq!(
            (reopened["count"].as_i64(), reopened["selected"].as_i64()),
            (Some(3), Some(2))
        );
        let other = root.join("other.sqlite3");
        let other_db = open(&other, true).unwrap();
        assert_eq!(
            request(&other, br#"{"operation":"queue_current"}"#).unwrap(),
            Some(json!({}))
        );
        assert_eq!(
            request(&other, br#"{"operation":"collections_read"}"#).unwrap(),
            Some(json!({}))
        );
        drop((live, other_db));
        std::fs::remove_dir_all(root).unwrap();
    }
}
