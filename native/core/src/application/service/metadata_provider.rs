//! Safe, provider-specific request plans and catalogue record reconciliation.
use super::{Error, Result, provider_policy::escape};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Record {
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub year: Option<u32>,
    pub overview: Option<String>,
    pub tmdb_id: Option<u64>,
    pub tmdb_type: Option<String>,
    pub poster: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub season: Option<u32>,
}

fn bounded(text: &str, max: usize) -> bool {
    !text.trim().is_empty()
        && text.encode_utf16().count() <= max
        && !text
            .chars()
            .any(|ch| ch.is_control() && !matches!(ch, '\n' | '\r' | '\t'))
}

fn poster_path(path: &str) -> bool {
    let Some(path) = path.strip_prefix('/') else {
        return false;
    };
    let Some((stem, ext)) = path.rsplit_once('.') else {
        return false;
    };
    (1..=150).contains(&stem.len())
        && stem
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
        && matches!(ext, "jpg" | "jpeg" | "png")
}

impl Record {
    pub fn validate(&self) -> Result<()> {
        if !bounded(&self.title, 512)
            || self
                .artist
                .as_ref()
                .is_some_and(|value| !bounded(value, 512))
            || self
                .album
                .as_ref()
                .is_some_and(|value| !bounded(value, 512))
            || self
                .overview
                .as_ref()
                .is_some_and(|value| !bounded(value, 4096))
            || self.year.is_some_and(|year| !(1800..=2200).contains(&year))
            || self
                .tmdb_id
                .is_some_and(|id| !(1..=i32::MAX as u64).contains(&id))
            || self
                .tmdb_type
                .as_deref()
                .is_some_and(|kind| !matches!(kind, "movie" | "tv"))
            || self
                .poster
                .as_deref()
                .is_some_and(|path| !poster_path(path))
            || self.tmdb_id.is_some() != self.tmdb_type.is_some()
            || self
                .season
                .is_some_and(|season| season > 999 || self.tmdb_type.as_deref() != Some("tv"))
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }

    pub fn poster_url(&self) -> Option<String> {
        self.poster
            .as_ref()
            .map(|path| format!("https://image.tmdb.org/t/p/w342{path}"))
    }

    pub fn view(&self) -> Value {
        json!({"record":self,"poster_url":self.poster_url()})
    }
}

pub(super) fn valid_token(token: &str) -> bool {
    (1..=4096).contains(&token.len())
        && token
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"-_.".contains(&byte))
}

fn title_details(source: &str) -> (&str, Option<u32>, Option<u32>) {
    let mut title = source.trim();
    if let Some((stem, ext)) = title.rsplit_once('.')
        && ["mkv", "mp4", "avi", "mov", "webm", "m4v"]
            .iter()
            .any(|kind| ext.eq_ignore_ascii_case(kind))
    {
        title = stem.trim_end();
    }
    let mut season = None;
    if let Some((base, suffix)) = title.rsplit_once(" - ") {
        let code = suffix.as_bytes();
        if let Some(split) = code.iter().position(|byte| matches!(byte, b'e' | b'E'))
            && (2..=4).contains(&split)
            && (1..=4).contains(&(code.len() - split - 1))
            && matches!(code.first().copied(), Some(b's' | b'S'))
            && code[1..split].iter().all(u8::is_ascii_digit)
            && code[split + 1..].iter().all(u8::is_ascii_digit)
            && !base.trim().is_empty()
        {
            season = suffix[1..split].parse().ok();
            title = base.trim_end();
        }
    }
    let mut year = None;
    if let Some((base, suffix)) = title
        .strip_suffix(')')
        .and_then(|name| name.rsplit_once(" ("))
        && suffix.len() == 4
        && suffix.bytes().all(|byte| byte.is_ascii_digit())
        && let Ok(value) = suffix.parse::<u32>()
        && (1800..=2200).contains(&value)
        && !base.trim().is_empty()
    {
        year = Some(value);
        title = base.trim_end();
    }
    (title, year, season)
}

pub(super) fn season_request(record: &Record) -> Result<Value> {
    record.validate()?;
    let url = record
        .season
        .zip(record.tmdb_id)
        .map(|(season, id)| format!("https://api.themoviedb.org/3/tv/{id}/season/{season}"));
    Ok(json!({"url":url}))
}

pub(super) fn season_response(mut record: Record, response: &Value) -> Result<Value> {
    record.validate()?;
    if record.season.is_none() || response["season_number"].as_u64() != record.season.map(u64::from)
    {
        return Err(Error::InvalidInput);
    }
    if let Some(path) = response["poster_path"]
        .as_str()
        .filter(|path| poster_path(path))
    {
        record.poster = Some(path.to_owned());
    }
    if let Some(overview) = response["overview"]
        .as_str()
        .filter(|value| bounded(value, 4096))
    {
        record.overview = Some(overview.to_owned());
    }
    Ok(record.view())
}

fn normalized(text: &str) -> String {
    text.to_lowercase()
        .split(|ch: char| !ch.is_alphanumeric())
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

pub(super) fn lookup(title: &str) -> Result<Value> {
    if !bounded(title, 256) {
        return Err(Error::InvalidInput);
    }
    let name = title_details(title).0;
    Ok(json!({
        "url":format!("https://api.themoviedb.org/3/search/multi?query={}&include_adult=false", escape(name)),
        "anime":{"url":"https://graphql.anilist.co/","method":"POST","token":null,"body":{
            "query":"query ($name: String!) { Page(perPage: 12) { media(search: $name, type: ANIME, isAdult: false) { format seasonYear startDate { year } title { english romaji native } synonyms } } }",
            "variables":{"name":name}
        }}
    }))
}

/// Match an indexed channel to a unique AniList series and traverse its anime relations.
pub(super) fn channel_series(title: &str, response: Option<Value>) -> Result<Value> {
    if !bounded(title, 256) {
        return Err(Error::InvalidInput);
    }
    let (name, year, _) = title_details(title);
    let fields = "id format episodes seasonYear startDate { year } title { english romaji native } synonyms coverImage { large }";
    let relation =
        format!("relations {{ edges {{ relationType node {{ {fields} type isAdult }} }} }}");
    let Some(response) = response else {
        return Ok(
            json!({"method":"POST","url":"https://graphql.anilist.co/","token":null,"body":{
                "query":format!("query ($name: String!) {{ Page(perPage: 12) {{ media(search: $name,type: ANIME,isAdult: false) {{ {fields} {relation} }} }} }}"),
                "variables":{"name":name}
            }}),
        );
    };
    let ordinary = |row: &Value| matches!(row["format"].as_str(), Some("TV" | "TV_SHORT"));
    let aliases = |row: &Value| -> Vec<String> {
        ["english", "romaji", "native"]
            .into_iter()
            .filter_map(|key| row["title"][key].as_str())
            .chain(
                row["synonyms"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .take(32)
                    .filter_map(Value::as_str),
            )
            .filter(|name| bounded(name, 256))
            .map(str::to_owned)
            .collect()
    };
    let target = normalized(name);
    let mut matching = response["data"]["Page"]["media"]
        .as_array()
        .into_iter()
        .flatten()
        .take(12)
        .filter(|row| {
            ordinary(row)
                && year.is_none_or(|year| {
                    row["seasonYear"]
                        .as_u64()
                        .or_else(|| row["startDate"]["year"].as_u64())
                        == Some(u64::from(year))
                })
                && aliases(row).iter().any(|alias| normalized(alias) == target)
        });
    let empty = || json!({"names":[name],"providers":[],"base":null,"next":null});
    let Some(base) = matching.next() else {
        return Ok(empty());
    };
    if matching.next().is_some() {
        return Ok(empty());
    }

    use std::collections::{BTreeMap, BTreeSet, VecDeque};
    let Some(base_id) = base["id"].as_u64().filter(|id| *id > 0) else {
        return Ok(empty());
    };
    let mut expanded = BTreeMap::from([(base_id, base)]);
    for row in response["auralisRelated"]
        .as_array()
        .into_iter()
        .flatten()
        .take(256)
    {
        if let Some(id) = row["id"].as_u64().filter(|id| *id > 0)
            && row["isAdult"].as_bool() == Some(false)
        {
            expanded.entry(id).or_insert(row);
        }
    }
    let mut records = vec![base];
    let mut slots = BTreeMap::from([(base_id, 0)]);
    let mut pending = VecDeque::from([0]);
    let mut missing = BTreeSet::new();
    let mut sequence = BTreeSet::new();
    let mut relation_edges = BTreeSet::new();
    while let Some(slot) = pending.pop_front() {
        let source = records[slot];
        for edge in source["relations"]["edges"]
            .as_array()
            .into_iter()
            .flatten()
            .take(128)
        {
            let relation = edge["relationType"].as_str().unwrap_or_default();
            let row = &edge["node"];
            if row["isAdult"].as_bool() != Some(false)
                || row["type"].as_str().is_some_and(|kind| kind != "ANIME")
                || !matches!(
                    relation,
                    "PREQUEL" | "SEQUEL" | "SIDE_STORY" | "PARENT" | "SPIN_OFF" | "SUMMARY"
                )
            {
                continue;
            }
            let Some(id) = row["id"]
                .as_u64()
                .filter(|id| *id > 0 && *id <= i32::MAX as u64)
            else {
                continue;
            };
            let index = if let Some(index) = slots.get(&id).copied() {
                index
            } else {
                if records.len() >= 256 {
                    continue;
                }
                let index = records.len();
                records.push(expanded.get(&id).copied().unwrap_or(row));
                slots.insert(id, index);
                if expanded.contains_key(&id) {
                    pending.push_back(index);
                } else {
                    missing.insert(id);
                }
                index
            };
            if let Some(source_id) = source["id"].as_u64() {
                relation_edges.insert((source_id, id, relation));
            }
            if ordinary(source) && ordinary(row) {
                if relation == "SEQUEL" {
                    sequence.insert((slot, index));
                }
                if relation == "PREQUEL" {
                    sequence.insert((index, slot));
                }
            }
        }
    }
    let season_of = |row: &Value| {
        aliases(row).iter().find_map(|alias| {
            let words = normalized(alias);
            let words: Vec<_> = words.split_whitespace().collect();
            words
                .windows(2)
                .find_map(|pair| {
                    if pair[0] == "season" {
                        pair[1].parse::<u32>().ok()
                    } else if pair[1] == "season" {
                        ["st", "nd", "rd", "th"]
                            .iter()
                            .find_map(|suffix| pair[0].strip_suffix(*suffix))
                            .unwrap_or(pair[0])
                            .parse::<u32>()
                            .ok()
                    } else {
                        None
                    }
                })
                .filter(|season| (1..=999).contains(season))
        })
    };
    let roots: BTreeSet<_> = sequence.iter().map(|&(_, target)| target).collect();
    let seeds = records
        .iter()
        .enumerate()
        .filter_map(|(index, row)| {
            if !ordinary(row) {
                return None;
            }
            let explicit = season_of(row);
            let known_root = expanded.contains_key(&row["id"].as_u64()?) && !roots.contains(&index);
            explicit
                .or(known_root.then_some(1))
                .map(|season| (index, i64::from(season)))
        })
        .collect();
    let graph = crate::franchise::resolve(crate::franchise::Graph {
        nodes: records.len(),
        sequence: sequence.into_iter().collect(),
        parents: Vec::new(),
        seeds,
        split_cours: Vec::new(),
    })
    .ok_or(Error::InvalidInput)?;
    let mut providers = Vec::new();
    let mut seen = std::collections::BTreeSet::new();
    let mut add = |row: &Value, season: Option<u32>| -> bool {
        let Some(id) = row["id"].as_u64().filter(|id| *id > 0) else {
            return false;
        };
        let names = aliases(row);
        let Some(title) = names.first() else {
            return false;
        };
        let format = match row["format"].as_str() {
            Some("TV" | "TV_SHORT") if season.is_some() => None,
            Some("MOVIE") => Some("Movie"),
            Some("OVA" | "OAD") => Some("OVA"),
            Some("ONA") => Some("ONA"),
            Some("SPECIAL" | "TV_SPECIAL") => Some("Special"),
            _ => return false,
        };
        if !seen.insert(id) {
            return false;
        }
        let cover = row["coverImage"]["large"]
            .as_str()
            .filter(|url| url.starts_with("https://") && url.len() <= 650);
        providers.push(json!({"id":id.to_string(),"names":names.iter().map(|name| normalized(name)).collect::<Vec<_>>(),
            "season":season,"episodes":row["episodes"].as_u64().filter(|n| (1..=9999).contains(n)),
            "display":title,"title":title,"format":format,"cover":cover,
            "year":row["seasonYear"].as_i64().or_else(|| row["startDate"]["year"].as_i64())}));
        true
    };
    let mut base_slot = None;
    for (index, row) in records.into_iter().enumerate() {
        let season = graph.seasons[index].and_then(|season| u32::try_from(season).ok());
        if add(row, season) && index == 0 {
            base_slot = Some(0);
        }
    }
    let names: Vec<_> = std::iter::once(name.to_owned())
        .chain(aliases(base))
        .collect();
    let next = (!missing.is_empty() && expanded.len() < 256).then(|| json!({
        "method":"POST","url":"https://graphql.anilist.co/","token":null,"body":{
            "query":format!("query ($ids:[Int]) {{ Page(perPage:25) {{ media(id_in:$ids,type:ANIME,isAdult:false) {{ {fields} isAdult {relation} }} }} }}"),
            "variables":{"ids":missing.into_iter().take(25).collect::<Vec<_>>()}
        }
    }));
    Ok(
        json!({"names":names,"providers":providers,"base":base_slot,"next":next,"edges":relation_edges}),
    )
}

pub(super) fn mixed_evidence(tmdb: Option<Record>, anime: Option<Value>) -> Result<Value> {
    use std::collections::BTreeMap;
    if let Some(anime) = anime
        && let Some(base) = anime["base"]
            .as_u64()
            .and_then(|id| usize::try_from(id).ok())
        && let Some(providers) = anime["providers"]
            .as_array()
            .filter(|rows| base < rows.len() && rows.len() <= 256)
    {
        let mut titles = BTreeMap::new();
        let mut names = BTreeMap::new();
        let mut seasons = BTreeMap::new();
        for provider in providers {
            let Some(id) = provider["id"]
                .as_str()
                .filter(|id| id.parse::<u32>().is_ok_and(|id| id > 0))
            else {
                continue;
            };
            let Some(title) = provider["title"]
                .as_str()
                .filter(|title| bounded(title, 256))
            else {
                continue;
            };
            let format = match provider["format"].as_str() {
                None => "TV",
                Some("Movie") => "MOVIE",
                Some("OVA") => "OVA",
                Some("ONA") => "ONA",
                Some("Special") => "SPECIAL",
                _ => continue,
            };
            let cover = provider["cover"]
                .as_str()
                .filter(|url| url.starts_with("https://s4.anilist.co/") && url.len() <= 600);
            titles.insert(id.to_owned(),json!({"id":id,"title":title,"provider":"AniList","format":format,
                "year":provider["year"].as_i64(),"episodes":provider["episodes"].as_u64(),"cover":cover}));
            if let Some(aliases) = provider["names"].as_array() {
                names.insert(
                    id.to_owned(),
                    json!(
                        aliases
                            .iter()
                            .filter_map(Value::as_str)
                            .filter(|alias| bounded(alias, 256))
                            .take(16)
                            .collect::<Vec<_>>()
                    ),
                );
            }
            if let Some(season) = provider["season"]
                .as_u64()
                .filter(|season| (1..=999).contains(season))
            {
                seasons.insert(id.to_owned(), season);
            }
        }
        if let Some(id) = providers[base]["id"].as_str()
            && let Some(title) = titles.get(id)
        {
            let mut edges = BTreeMap::<String, BTreeMap<String, String>>::new();
            for edge in anime["edges"].as_array().into_iter().flatten().take(1024) {
                let (Some(from), Some(to), Some(kind)) =
                    (edge[0].as_u64(), edge[1].as_u64(), edge[2].as_str())
                else {
                    continue;
                };
                let (from, to) = (from.to_string(), to.to_string());
                if titles.contains_key(&from)
                    && titles.contains_key(&to)
                    && matches!(
                        kind,
                        "PREQUEL" | "SEQUEL" | "SIDE_STORY" | "PARENT" | "SPIN_OFF" | "SUMMARY"
                    )
                {
                    edges.entry(from).or_default().insert(to, kind.into());
                }
            }
            let mut relations = BTreeMap::new();
            for (from, edges) in edges {
                let related: Vec<_> = edges.keys().filter_map(|id| titles.get(id)).collect();
                relations.insert(
                    from,
                    json!([
                        edges.values().any(|kind| kind == "PREQUEL"),
                        false,
                        [],
                        [],
                        edges,
                        related
                    ]),
                );
            }
            return Ok(json!({"match":title,"aliases":names.get(id),"names":names,
                "seasons":seasons,"relations":relations}));
        }
    }
    if let Some(record) = tmdb {
        record.validate()?;
        if let Some(id) = record.tmdb_id {
            let cover = record.poster_url();
            let format = if record.tmdb_type.as_deref() == Some("movie") {
                "Film"
            } else {
                "TV Show"
            };
            return Ok(
                json!({"match":{"id":id.to_string(),"title":record.title,"provider":"TMDB",
                "year":record.year,"format":format,"cover":cover}}),
            );
        }
    }
    Ok(Value::Null)
}

fn anime_identity(
    response: &Value,
    title: &str,
    year: Option<u32>,
    episodic: bool,
) -> Option<(u32, &'static str, Vec<String>)> {
    let mut candidates = response["data"]["Page"]["media"]
        .as_array()?
        .iter()
        .take(12)
        .filter_map(|row| {
            let kind = match row["format"].as_str()? {
                "MOVIE" if !episodic => "movie",
                "TV" | "TV_SHORT" => "tv",
                _ => return None,
            };
            let date = row["seasonYear"]
                .as_u64()
                .or_else(|| row["startDate"]["year"].as_u64())?;
            let date = u32::try_from(date)
                .ok()
                .filter(|date| (1800..=2200).contains(date))?;
            if year.is_some_and(|year| year != date) {
                return None;
            }
            let names = ["english", "romaji", "native"]
                .into_iter()
                .filter_map(|key| row["title"][key].as_str())
                .chain(
                    row["synonyms"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .take(24)
                        .filter_map(Value::as_str),
                )
                .filter(|name| bounded(name, 256))
                .map(normalized)
                .filter(|name| !name.is_empty())
                .collect::<Vec<_>>();
            names
                .iter()
                .any(|name| name == title)
                .then_some((date, kind, names))
        });
    let first = candidates.next()?;
    candidates.next().is_none().then_some(first)
}

fn alternate_search(
    identity: Option<&(u32, &'static str, Vec<String>)>,
    title: &str,
) -> Option<String> {
    let (_, _, names) = identity?;
    let alias = names
        .iter()
        .find(|name| name.as_str() != title && name.chars().count() > 2)?;
    Some(format!(
        "https://api.themoviedb.org/3/search/multi?query={}&include_adult=false",
        escape(alias)
    ))
}

pub(super) fn select(
    title: &str,
    year: Option<u32>,
    response: Value,
    anime: Option<Value>,
    alternate: Option<Value>,
) -> Result<Value> {
    if !bounded(title, 256) || year.is_some_and(|year| !(1800..=2200).contains(&year)) {
        return Err(Error::InvalidInput);
    }
    let (title, inferred_year, season) = title_details(title);
    let title = normalized(title);
    let year = year.or(inferred_year);
    let identity = anime
        .as_ref()
        .and_then(|response| anime_identity(response, &title, year, season.is_some()));
    let query = year.map_or_else(|| title.clone(), |year| format!("{title} {year}"));
    let results = response["results"].as_array().ok_or(Error::InvalidInput)?;
    let retried = alternate.is_some();
    let extra = alternate
        .as_ref()
        .and_then(|value| value["results"].as_array())
        .into_iter()
        .flatten()
        .take(40);
    let mut seen = std::collections::BTreeSet::new();
    let mut matches = Vec::new();
    for row in results.iter().take(40).chain(extra) {
        let kind = match row["media_type"].as_str() {
            Some(kind @ ("movie" | "tv")) => kind,
            _ => continue,
        };
        if row["adult"] == true || (season.is_some() && kind != "tv") {
            continue;
        }
        let (primary, original, date) = if kind == "movie" {
            ("title", "original_title", "release_date")
        } else {
            ("name", "original_name", "first_air_date")
        };
        let Some(name) = row[primary].as_str() else {
            continue;
        };
        let Some(id) = row["id"].as_u64() else {
            continue;
        };
        if !seen.insert((kind, id)) {
            continue;
        }
        let row_year = row[date]
            .as_str()
            .and_then(|date| date.get(..4)?.parse::<u32>().ok());
        if year
            .zip(row_year)
            .is_some_and(|(requested, actual)| requested != actual)
        {
            continue;
        }
        let aliases = [Some(name), row[original].as_str()]
            .into_iter()
            .flatten()
            .map(normalized)
            .collect::<Vec<_>>();
        let corroborated = identity.as_ref().is_some_and(|(year, media, names)| {
            row_year == Some(*year)
                && kind == *media
                && aliases.iter().any(|name| names.contains(name))
        });
        let score = crate::metadata::score_names(&query, row_year, aliases).max(if corroborated {
            1.0
        } else {
            0.0
        });
        if score < 0.68 {
            continue;
        }
        let record = Record {
            title: name.to_owned(),
            artist: None,
            album: None,
            year: row_year,
            overview: row["overview"]
                .as_str()
                .filter(|text| bounded(text, 4096))
                .map(str::to_owned),
            tmdb_id: Some(id),
            tmdb_type: Some(kind.to_owned()),
            poster: row["poster_path"]
                .as_str()
                .filter(|path| poster_path(path))
                .map(str::to_owned),
            season,
        };
        if record.validate().is_ok() {
            matches.push((score, id, record, corroborated));
        }
    }
    matches.sort_by(|a, b| b.0.total_cmp(&a.0).then(a.1.cmp(&b.1)));
    let unique = |corroborated: bool| {
        let mut exact = matches.iter().filter(|(score, _, record, agrees)| {
            *score == 1.0 && (!corroborated || *agrees) && (year.is_none() || record.year == year)
        });
        exact.next().and_then(|(_, _, record, _)| {
            ((record.poster.is_some() || record.season.is_some()) && exact.next().is_none())
                .then(|| record.view())
        })
    };
    let automatic = unique(true).or_else(|| unique(false));
    let alternate_url = if !retried && automatic.is_none() {
        alternate_search(identity.as_ref(), &title)
    } else {
        None
    };
    Ok(
        json!({"automatic":automatic,"alternate_url":alternate_url,"matches":matches.iter().take(8)
        .map(|(_, _, record, _)| record.view()).collect::<Vec<_>>()}),
    )
}

#[cfg(test)]
mod channel_tests {
    use super::*;

    #[test]
    fn exact_channel_match_keeps_the_sequel_and_ova_editions() {
        let episode = |id: u64, title: &str, format: &str| json!({"id":id,"format":format,"title":{"english":title},"isAdult":false});
        let mut base = episode(1, "Archive Adventure", "TV");
        base["relations"]["edges"] = json!([
            {"relationType":"SEQUEL","node":episode(2,"Archive Adventure Season 2","TV")},
            {"relationType":"SIDE_STORY","node":episode(3,"Hidden Valley","OVA")},
            {"relationType":"CHARACTER","node":episode(4,"Unrelated Story","TV")},
        ]);
        let mut response = json!({"data":{"Page":{"media":[base]}}});
        let policy = channel_series("Archive Adventure", Some(response.clone())).unwrap();
        let providers = policy["providers"].as_array().unwrap();
        assert_eq!(providers.len(), 3);
        assert_eq!(providers[1]["season"], 2);
        assert_eq!(providers[2]["format"], "OVA");
        assert_eq!(policy["next"]["body"]["variables"]["ids"], json!([2, 3]));
        let mut sequel = episode(2, "Archive Adventure Season 2", "TV");
        sequel["relations"]["edges"] = json!([
            {"relationType":"PREQUEL","node":episode(1,"Archive Adventure","TV")},
            {"relationType":"SEQUEL","node":episode(5,"After the Storm","TV")},
        ]);
        response["auralisRelated"] = json!([sequel]);
        let deeper = channel_series("Archive Adventure", Some(response)).unwrap();
        assert!(
            deeper["providers"]
                .as_array()
                .unwrap()
                .iter()
                .any(|row| row["id"] == "5" && row["season"] == 3)
        );
    }
}
