//! Catalogue decisions for the release forms resolved from pinned Video history.
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeSet, HashMap, HashSet},
    path::Path,
};

const UNCATEGORIZED: &str = "uncategorized";

#[derive(Default)]
pub(super) struct Draft {
    members: Vec<Member>,
    seeds: HashMap<String, (String, u8, Option<u32>)>,
    known_series: HashSet<String>,
    sample_episode: HashMap<String, u32>,
    edition_candidates: HashSet<String>,
    runs: HashMap<String, HashSet<u32>>,
}

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(super) struct Policy {
    pub single_series: bool,
    pub remote_titles: bool,
    pub preserve_assignments: bool,
    pub sources: String,
    pub edits: HashMap<String, Value>,
    pub pins: HashMap<String, u32>,
    pub matches: std::collections::BTreeMap<String, Value>,
    pub aliases: HashMap<String, Vec<String>>,
    pub seasons: HashMap<String, i64>,
    pub cours: HashMap<String, u32>,
    pub season_bases: HashMap<String, Vec<String>>,
    pub provider_names: HashMap<String, Vec<String>>,
    pub relations: std::collections::BTreeMap<String, ProviderRelation>,
}

#[derive(Deserialize)]
pub(super) struct ProviderRelation(
    bool,
    bool,
    Vec<String>,
    Vec<String>,
    Option<HashMap<String, String>>,
    Vec<Value>,
);

struct Collection {
    id: String,
    members: Vec<Member>,
    aliases: BTreeSet<String>,
}

struct ProviderRoute<'a> {
    destination: String,
    title: &'a Value,
    anchor: &'a Value,
    family: bool,
    cour: Option<u32>,
    season: Option<u32>,
}

struct Member {
    id: String,
    search: String,
    name: String,
    key: String,
    kind: u8,
    season: Option<u32>,
    episode: Option<u32>,
    part: Option<u32>,
    year: Option<u32>,
    edition: Option<&'static str>,
    numbered_film: Option<String>,
    named_parent: Option<String>,
    candidate: Option<(String, u32)>,
    strong: bool,
    plain_label: bool,
    family_applied: bool,
    date: i64,
    thumbnail: bool,
}

pub(super) fn normalized_name(name: &str) -> String {
    let lowercase = name.to_lowercase();
    lowercase
        .split(|ch: char| !ch.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(|word| match word {
            "ii" => "2",
            "iii" => "3",
            "iv" => "4",
            "v" => "5",
            "vi" => "6",
            "aot" => "attack on titan",
            "snk" => "shingeki no kyojin",
            "jjk" => "jujutsu kaisen",
            "kny" => "kimetsu no yaiba",
            "mha" => "my hero academia",
            "bnha" => "boku no hero academia",
            "fmab" => "fullmetal alchemist brotherhood",
            "hxh" => "hunter x hunter",
            "opm" => "one punch man",
            "csm" => "chainsaw man",
            "sao" => "sword art online",
            _ => word,
        })
        .collect::<Vec<_>>()
        .join(" ")
}

fn automatic_key(name: &str) -> String {
    format!("auto-{:x}", Sha256::digest(normalized_name(name)))
}

fn edition_name(name: &str) -> String {
    let name = normalized_name(name);
    [
        "the motion picture",
        "motion picture",
        "the movie",
        "movie",
        "film",
        "tv special episode",
        "special episode",
        "tv special",
        "special",
        "ova",
        "oad",
        "ona",
    ]
    .into_iter()
    .fold(format!(" {name} "), |name, marker| {
        name.replace(&format!(" {marker} "), " ")
    })
    .split_whitespace()
    .collect::<Vec<_>>()
    .join(" ")
}

fn group_id(id: &str) -> bool {
    id == UNCATEGORIZED
        || id.strip_prefix("auto-").is_some_and(|key| hex(key, 64))
        || id.strip_prefix("custom-").is_some_and(|key| hex(key, 32))
}

fn hex(key: &str, length: usize) -> bool {
    key.len() == length
        && key
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

impl Policy {
    fn value(&self, kind: &str, id: &str) -> Option<&Value> {
        let key = format!("video-catalogue-{kind}:{:x}", Sha256::digest(id));
        self.edits.get(&key)
    }

    fn destination(
        &self,
        chat: i64,
        mut id: String,
        cache: &mut HashMap<String, String>,
    ) -> String {
        let mut route = Vec::<String>::new();
        let mut positions = HashMap::new();
        let destination = loop {
            if let Some(target) = cache.get(&id) {
                break target.clone();
            }
            if let Some(&position) = positions.get(&id) {
                break route[position..]
                    .iter()
                    .min()
                    .expect("nonempty cycle")
                    .clone();
            }
            let Some(next) = self
                .value("merge", &format!("{chat}:{id}"))
                .and_then(Value::as_str)
                .filter(|id| group_id(id))
            else {
                break id;
            };
            positions.insert(id.clone(), route.len());
            route.push(id);
            id = next.to_owned();
        };
        for step in route {
            cache.insert(step, destination.clone());
        }
        destination
    }

    fn pinned(&self, target: &str) -> Option<&Value> {
        self.value("title", target)
            .filter(|title| self.allows(title))
    }

    fn allows(&self, title: &Value) -> bool {
        let (Some(_), Some(_), Some(provider)) = (
            title["id"].as_str(),
            title["title"].as_str(),
            title["provider"].as_str(),
        ) else {
            return false;
        };
        match self.sources.as_str() {
            "aniList" => provider == "AniList",
            "tmdb" => provider == "TMDB",
            _ => true,
        }
    }
}

fn provider_routes<'a>(
    policy: &'a Policy,
    seeds_by_key: &HashMap<String, (String, u8, Option<u32>)>,
    regular: &HashSet<String>,
    sample_episode: &HashMap<String, u32>,
    edition_candidates: &HashSet<String>,
) -> Option<HashMap<String, ProviderRoute<'a>>> {
    use crate::franchise::{Graph, resolve};
    use std::collections::BTreeMap;

    // Resolve provider aliases against the automatic identities first. A
    // portable merge must move the entire resolved collection, including files
    // contributed by another alias or a related season.
    let automatic = |key: &str| key.starts_with("auto-");
    let mut titles = BTreeMap::new();
    for relation in policy.relations.values() {
        for title in &relation.5 {
            if policy.allows(title) && supported(title) {
                titles.insert(title["id"].as_str()?, title);
            }
        }
    }
    for title in policy.matches.values() {
        if policy.allows(title) && supported(title) {
            titles.insert(title["id"].as_str()?, title);
        }
    }
    if titles.is_empty() {
        return Some(HashMap::new());
    }
    let ids: Vec<_> = titles.keys().copied().collect();
    let slots: HashMap<_, _> = ids.iter().enumerate().map(|(i, &id)| (id, i)).collect();
    let title_at = |slot: usize| titles[ids[slot]];
    let mut exact = HashMap::<String, BTreeSet<usize>>::new();
    let mut edition_names = HashMap::<String, BTreeSet<usize>>::new();
    for (&id, title) in &titles {
        if let Some(names) = policy.provider_names.get(id) {
            for name in names {
                exact
                    .entry(automatic_key(name))
                    .or_default()
                    .insert(slots[id]);
                if !tv(title) || title["format"] == "ONA" {
                    edition_names
                        .entry(edition_name(name))
                        .or_default()
                        .insert(slots[id]);
                }
            }
        } else if let Some(name) = title["title"].as_str() {
            exact
                .entry(automatic_key(name))
                .or_default()
                .insert(slots[id]);
        }
    }

    for (id, relation) in &policy.relations {
        let Some(&slot) = slots.get(id.as_str()) else {
            continue;
        };
        let Some(names) = policy.provider_names.get(id).filter(|_| tv(title_at(slot))) else {
            continue;
        };
        let alternatives: BTreeSet<_> = names
            .iter()
            .cloned()
            .chain(
                title_at(slot)["title"]
                    .as_str()
                    .and_then(|title| title.split_once(':'))
                    .filter(|(parent, _)| parent.len() >= 5)
                    .map(|(parent, _)| normalized_name(parent)),
            )
            .filter(|name| !name.is_empty())
            .collect();
        for title in &relation.5 {
            let Some(id) = title["id"]
                .as_str()
                .filter(|_| !tv(title) || title["format"] == "ONA")
            else {
                continue;
            };
            let (Some(&related), Some(related_names)) =
                (slots.get(id), policy.provider_names.get(id))
            else {
                continue;
            };
            for name in related_names {
                let prefix = names
                    .iter()
                    .filter(|base| {
                        name.strip_prefix(base.as_str())
                            .is_some_and(|suffix| suffix.starts_with(' '))
                    })
                    .max_by_key(|base| base.len());
                let Some(prefix) = prefix else { continue };
                let subtitle = edition_name(&name[prefix.len()..]);
                if !subtitle.is_empty() {
                    for alternative in &alternatives {
                        edition_names
                            .entry(format!("{alternative} {subtitle}"))
                            .or_default()
                            .insert(related);
                    }
                }
            }
        }
    }

    let mut matched = BTreeMap::new();
    let mut alias_targets = HashMap::new();
    for (source, title) in &policy.matches {
        let Some(slot) = title["id"].as_str().and_then(|id| slots.get(id)).copied() else {
            continue;
        };
        if !automatic(source) || !seeds_by_key.contains_key(source) || !supported(title) {
            continue;
        }
        matched.insert(source.clone(), slot);
        if !tv(title) || !regular.contains(source) {
            continue;
        }
        let names = policy
            .aliases
            .get(source)
            .or_else(|| policy.provider_names.get(ids[slot]));
        let Some(names) = names.filter(|names| !names.is_empty()) else {
            continue;
        };
        let preferred = automatic_key(&names[0]);
        let primary = alias_targets.entry(slot).or_insert_with(|| {
            if regular.contains(&preferred)
                && automatic(&preferred)
                && policy
                    .matches
                    .get(&preferred)
                    .is_none_or(|other| other["id"] == title["id"])
                && years_fit(seeds_by_key[&preferred].2, title)
            {
                preferred
            } else {
                source.clone()
            }
        });
        for key in names
            .iter()
            .map(|name| automatic_key(name))
            .chain([source.clone(), primary.clone()])
            .filter(|key| automatic(key))
        {
            if seeds_by_key.contains_key(&key) {
                exact.entry(key).or_default().insert(slot);
            }
        }
    }
    // Alias routing is independent of family membership. An alias shared by
    // two provider records can only be selected by an explicit provider match.
    for key in seeds_by_key.keys().filter(|key| automatic(key)) {
        let (name, kind, year) = &seeds_by_key[key];
        let candidates = exact
            .get(key)
            .or_else(|| exact.get(&automatic_key(name)))
            .or_else(|| {
                edition_candidates
                    .contains(key)
                    .then(|| edition_names.get(&edition_name(name)))
                    .flatten()
            });
        if let Some(candidates) = candidates {
            let mut candidates = candidates.iter().copied().filter(|slot| {
                let title = title_at(*slot);
                years_fit(*year, title)
                    && sample_episode
                        .get(key)
                        .map(|episode| i64::from(*episode))
                        .zip(title["episodes"].as_i64())
                        .is_none_or(|(episode, maximum)| episode <= maximum)
                    && (!regular.contains(key) || title["format"] != "MOVIE" || *kind == 2)
                    && (*kind != 2 || title["format"] == "MOVIE")
            });
            if let Some(slot) = candidates.next()
                && candidates.next().is_none()
            {
                matched.entry(key.clone()).or_insert(slot);
            }
        }
    }
    let mut sequence = BTreeSet::new();
    let mut parents = BTreeSet::new();
    let mut add_sequence = |first, second| {
        if first != second {
            sequence.insert((first, second));
        }
    };
    for (&id, &slot) in &slots {
        let Some(ProviderRelation(_, _, prequels, sequels, kinds, related)) =
            policy.relations.get(id)
        else {
            continue;
        };
        for next in prequels.iter().filter_map(|id| slots.get(id.as_str())) {
            add_sequence(*next, slot);
        }
        for next in sequels.iter().filter_map(|id| slots.get(id.as_str())) {
            add_sequence(slot, *next);
        }
        for title in related {
            let Some(other) = title["id"].as_str().and_then(|id| slots.get(id)).copied() else {
                continue;
            };
            if other == slot {
                continue;
            }
            let parent = match kinds
                .as_ref()
                .and_then(|types| types.get(ids[other]))
                .map(String::as_str)
            {
                Some("PREQUEL") => {
                    add_sequence(other, slot);
                    None
                }
                Some("SEQUEL") => {
                    add_sequence(slot, other);
                    None
                }
                Some("PARENT" | "CONTAINS") => Some((slot, other)),
                Some("SIDE_STORY" | "SPIN_OFF" | "SUMMARY" | "COMPILATION") => Some((other, slot)),
                Some("ALTERNATIVE") if priority(title_at(slot)) <= priority(title_at(other)) => {
                    Some((other, slot))
                }
                Some("ALTERNATIVE") => Some((slot, other)),
                None if kinds.is_none() && tv(title_at(slot)) && !tv(title_at(other)) => {
                    Some((other, slot))
                }
                None if kinds.is_none() && !tv(title_at(slot)) && tv(title_at(other)) => {
                    Some((slot, other))
                }
                _ => None,
            };
            parents.extend(parent);
        }
    }
    // Distinct provider IDs can identify seasons even without a relation edge.
    for (id, bases) in &policy.season_bases {
        let Some(&child) = slots.get(id.as_str()) else {
            continue;
        };
        let candidates: BTreeSet<_> = bases
            .iter()
            .filter_map(|name| exact.get(&automatic_key(name)))
            .flatten()
            .copied()
            .filter(|slot| {
                *slot != child
                    && tv(title_at(*slot))
                    && policy.seasons.get(ids[*slot]).copied().unwrap_or(1) == 1
                    && !policy.cours.contains_key(ids[*slot])
            })
            .collect();
        if candidates.len() == 1 {
            let base = *candidates.first()?;
            if title_at(base)["year"]
                .as_i64()
                .zip(title_at(child)["year"].as_i64())
                .is_none_or(|(first, second)| first <= second)
            {
                add_sequence(base, child);
            }
        }
    }
    let before: HashSet<_> = sequence.iter().map(|(_, second)| *second).collect();
    let side: HashSet<_> = parents.iter().map(|(child, _)| *child).collect();
    let mut season_seeds = Vec::new();
    for (slot, id) in ids.iter().enumerate() {
        if !tv(title_at(slot)) {
            continue;
        }
        let season = policy.seasons.get(*id).copied().or_else(|| {
            (!before.contains(&slot) && policy.relations.get(*id).is_some_and(|r| !r.0))
                .then_some(1)
        });
        season_seeds.extend(season.map(|season| (slot, season)));
    }
    let graph = resolve(Graph {
        nodes: ids.len(),
        sequence: sequence.into_iter().collect(),
        parents: parents.into_iter().collect(),
        seeds: season_seeds,
        split_cours: ids
            .iter()
            .enumerate()
            .filter_map(|(slot, id)| {
                policy
                    .cours
                    .get(*id)
                    .is_some_and(|cour| *cour > 1)
                    .then_some(slot)
            })
            .collect(),
    })?;

    let mut families = BTreeMap::<usize, Vec<(&String, usize)>>::new();
    for (key, slot) in &matched {
        families
            .entry(graph.roots[*slot])
            .or_default()
            .push((key, *slot));
    }
    let mut routes = HashMap::new();
    for family in families.values_mut() {
        family.sort_by(|(a, first), (b, second)| {
            let order = |slot| {
                (
                    !tv(title_at(slot)),
                    side.contains(&slot),
                    before.contains(&slot),
                    graph.seasons[slot].unwrap_or(1),
                    priority(title_at(slot)),
                )
            };
            order(*first)
                .cmp(&order(*second))
                .then_with(|| {
                    let preferred = |key: &String, slot| {
                        title_at(slot)["title"]
                            .as_str()
                            .is_some_and(|name| automatic_key(name) == *key)
                    };
                    preferred(b, *second).cmp(&preferred(a, *first))
                })
                .then_with(|| a.cmp(b))
        });
        let (anchor, anchor_slot) = family[0];
        let destination = alias_targets.get(&anchor_slot).unwrap_or(anchor).clone();
        let joined = family.len() > 1;
        for (key, slot) in family {
            let Some(target) = (if joined {
                Some(&destination)
            } else {
                alias_targets.get(slot)
            }) else {
                continue;
            };
            let tv = tv(title_at(*slot));
            let season = if tv {
                graph.seasons[*slot]
                    .or_else(|| (*slot == anchor_slot && !before.contains(slot)).then_some(1))
                    .and_then(|season| u32::try_from(season).ok())
            } else {
                None
            };
            routes.insert(
                (*key).clone(),
                ProviderRoute {
                    destination: target.clone(),
                    title: title_at(*slot),
                    anchor: title_at(anchor_slot),
                    season,
                    family: joined,
                    cour: policy.cours.get(ids[*slot]).copied(),
                },
            );
        }
    }
    Some(routes)
}

fn tv(title: &Value) -> bool {
    matches!(title["format"].as_str(), Some("TV" | "TV_SHORT" | "ONA"))
}

fn supported(title: &Value) -> bool {
    title["provider"] == "AniList"
        && (tv(title)
            || matches!(
                title["format"].as_str(),
                Some("MOVIE" | "OVA" | "OAD" | "SPECIAL" | "TV_SPECIAL")
            ))
}

fn years_fit(year: Option<u32>, title: &Value) -> bool {
    year.map(i64::from)
        .zip(title["year"].as_i64())
        .is_none_or(|(a, b)| a == b)
}

fn priority(title: &Value) -> (u8, i64, &str) {
    (
        match title["format"].as_str() {
            Some("TV" | "TV_SHORT") => 0,
            Some("ONA") => 1,
            Some("MOVIE") => 2,
            _ => 3,
        },
        title["year"].as_i64().unwrap_or(9999),
        title["id"].as_str().unwrap_or_default(),
    )
}

impl Draft {
    pub(super) fn add(&mut self, row: &Value, expanded: bool) -> bool {
        let Some(member) = Member::parse(row, expanded) else {
            return false;
        };
        if member.edition.is_none()
            && matches!(member.kind, 0 | 1)
            && (member.season.is_some() || member.episode.is_some())
        {
            self.known_series.insert(member.key.clone());
        }
        if let Some(episode) = member.episode {
            self.sample_episode
                .entry(member.key.clone())
                .or_insert(episode);
        }
        if member.edition.is_some()
            || row["duration_seconds"].as_i64().unwrap_or_default() >= 45 * 60
        {
            self.edition_candidates.insert(member.key.clone());
        }
        if let Some((name, number)) = &member.candidate {
            let key = automatic_key(name);
            let numbers = self.runs.entry(key.clone()).or_default();
            numbers.insert(*number);
            if (number.saturating_sub(2)..=*number)
                .any(|first| (first..=first + 2).all(|episode| numbers.contains(&episode)))
            {
                self.known_series.insert(key);
            }
        }
        self.seeds
            .entry(member.key.clone())
            .or_insert_with(|| (member.name.clone(), member.kind, member.year));
        self.members.push(member);
        true
    }

    pub(super) fn save(
        mut self,
        path: &Path,
        chat: i64,
        rules: &str,
        fingerprint: &Value,
        force_mixed: bool,
        policy: Option<&Policy>,
    ) -> bool {
        let native_policy = policy.is_some();
        let default_policy = Policy::default();
        let policy = policy.unwrap_or(&default_policy);
        for member in &self.members {
            if let Some((name, _)) = &member.candidate {
                let key = automatic_key(name);
                if self.known_series.contains(&key) {
                    self.seeds
                        .entry(key)
                        .or_insert_with(|| (name.clone(), 1, None));
                }
            }
        }
        let Some(provider) = provider_routes(
            policy,
            &self.seeds,
            &self.known_series,
            &self.sample_episode,
            &self.edition_candidates,
        ) else {
            return false;
        };
        let mut slots = HashMap::new();
        let mut collections = Vec::<Collection>::new();
        let mut routes = HashMap::new();
        for mut member in self.members {
            let original = member.key.clone();
            if let Some((name, number)) = member.candidate.take() {
                let key = automatic_key(&name);
                if self.known_series.contains(&key) {
                    member.key = key;
                    member.name = name;
                    member.episode = Some(number);
                    member.kind = 1;
                    member.strong = true;
                }
            }
            self.seeds
                .entry(member.key.clone())
                .or_insert_with(|| (member.name.clone(), member.kind, member.year));
            let assigned = policy
                .value("video", &member.id)
                .and_then(Value::as_str)
                .filter(|id| group_id(id));
            let redirected = policy
                .value("merge", &format!("{chat}:{original}"))
                .and_then(Value::as_str)
                .is_some_and(group_id);
            let automatic = assigned.is_none() && !redirected;
            let target = assigned.unwrap_or(if redirected { &original } else { &member.key });
            let target = if policy.edits.is_empty() {
                target.to_owned()
            } else {
                policy.destination(chat, target.to_owned(), &mut routes)
            };
            let provider_route = provider.get(&target);
            member.family_applied = automatic
                && target == member.key
                && provider_route.is_some_and(|route| route.family);
            let alias_applied = automatic
                && target == member.key
                && years_fit(
                    member.year,
                    provider_route.map_or(&Value::Null, |route| route.title),
                )
                && ((member.edition.is_none()
                    && (member.episode.is_some() || member.season.is_some())
                    && !matches!(member.kind, 2 | 3))
                    || member.edition == Some("Specials"));
            let id = if (member.family_applied
                || alias_applied
                || assigned.is_some() && !policy.preserve_assignments)
                && let Some(route) = provider_route
            {
                route.destination.clone()
            } else if automatic
                && target == member.key
                && let Some(parent) = member.named_parent.as_ref()
                && self.known_series.contains(parent)
            {
                member.kind = 0;
                provider
                    .get(parent)
                    .map_or_else(|| parent.clone(), |route| route.destination.clone())
            } else {
                target
            };
            let id = if policy.edits.is_empty() {
                id
            } else {
                policy.destination(chat, id, &mut routes)
            };
            let slot = *slots.entry(id.clone()).or_insert_with(|| {
                let slot = collections.len();
                collections.push(Collection {
                    id,
                    members: Vec::new(),
                    aliases: BTreeSet::new(),
                });
                slot
            });
            let collection = &mut collections[slot];
            if automatic {
                for alias in [original, member.key.clone()] {
                    if alias != collection.id
                        && alias.starts_with("auto-")
                        && policy.value("merge", &format!("{chat}:{alias}")).is_none()
                    {
                        collection.aliases.insert(alias);
                    }
                }
            }
            if let Some(season) = policy
                .pins
                .get(&member.id)
                .copied()
                .filter(|season| (1..=999).contains(season))
            {
                member.season = Some(season);
                member.edition = None;
                member.part = None;
            }
            collection.members.push(member);
        }
        let mut roots: Vec<_> = collections
            .iter()
            .filter(|group| {
                group.id != UNCATEGORIZED && group.members.iter().any(|member| member.strong)
            })
            .map(|group| {
                let (name, kind, year) = group.seed(&self.seeds);
                (name.to_lowercase(), (kind == 2).then_some(year).flatten())
            })
            .collect();
        roots.sort_by_key(|(name, _)| name.encode_utf16().count());
        let mixed = !policy.single_series
            && (force_mixed
                || roots.first().is_some_and(|(first, year)| {
                    let prefix = format!("{first} ");
                    roots.iter().any(|(name, other_year)| {
                        if name == first {
                            year.is_some() && other_year.is_some() && year != other_year
                        } else {
                            !name.starts_with(&prefix)
                        }
                    })
                }));
        if !mixed && !native_policy {
            return false;
        }
        let plain_titles = collections
            .iter()
            .flat_map(|group| &group.members)
            .all(|member| member.plain_label);
        let plain_single_season = !mixed
            && plain_titles
            && collections.len() == 1
            && collections[0].members.first().is_some_and(|first| {
                collections[0]
                    .members
                    .iter()
                    .all(|member| member.season == first.season)
            });
        let mut search = Vec::new();
        let mut titles = Vec::<&Value>::new();
        let groups: Vec<_> = collections
            .iter()
            .map(|collection| {
                if !search.is_empty() {
                    search.extend_from_slice(b"\0\0");
                }
                collection.projection(
                    &self.seeds,
                    policy,
                    chat,
                    &provider,
                    &mut titles,
                    &mut search,
                )
            })
            .collect();
        let matches: std::collections::BTreeMap<_, _> = policy
            .matches
            .iter()
            .filter(|(id, title)| self.seeds.contains_key(*id) && policy.allows(title))
            .map(|(id, title)| {
                let index = titles.len();
                titles.push(title);
                (id, index)
            })
            .collect();
        let relations: std::collections::BTreeMap<_, _> = policy
            .relations
            .iter()
            .map(
                |(id, ProviderRelation(prequel, stale, previous, next, types, related))| {
                    let related: Vec<_> = related
                        .iter()
                        .map(|record| {
                            let index = titles.len();
                            titles.push(record);
                            index
                        })
                        .collect();
                    (id, json!([prequel, stale, previous, next, types, related]))
                },
            )
            .collect();
        let payload = json!({
            "rules":rules,"fingerprint":fingerprint,"groups":groups,
            "evidence":{"mixed":mixed,"matches":matches,"relations":relations,"titles":titles,
                "nativeExplicit":true,"edits":policy.edits,"pins":policy.pins,"plainTitles":plain_titles,"plainSingleSeason":plain_single_season},
        });
        serde_json::to_vec(&payload).ok().is_some_and(|bytes| {
            crate::catalogue_store::save_explicit_projection(path, chat, &bytes, &search).is_ok()
        })
    }
}

impl Member {
    fn parse(row: &Value, expanded: bool) -> Option<Self> {
        use crate::identification::{
            caption_release, explicit_release_episode, loose_series, marked_episode,
            multilingual_series, named_edition, numbered_special, plain_caption_video,
            plain_edition_or_batch, plain_generic_video, plain_movie_video, plain_numbered_video,
            plain_series, plain_title, scene_release, split_episode,
        };

        let file = row["filename"].as_str().or_else(|| row["title"].as_str())?;
        let caption = row["caption"].as_str().unwrap_or("");
        let id = row["id"].as_str()?;
        if id.is_empty() || id.len() > 128 {
            return None;
        }
        let cleaned = expanded.then(|| scene_release(file)).flatten();
        let release = cleaned.as_deref().unwrap_or(file);
        let duration = row["duration_seconds"].as_i64().unwrap_or_default();
        let mut classified_edition = None;
        let mut part = None;
        let mut numbered_film = None;
        let mut named_parent = None;
        let plain = plain_series(release);
        let caption_without_override = plain.is_some()
            && crate::identification::caption(caption).is_some_and(|hint| !hint.has_named_title());
        let (name, kind, season, episode, year, candidate, strong) = if !caption.is_empty()
            && (!expanded || !caption_without_override)
        {
            if !expanded {
                return None;
            }
            if let Some((label, name)) = plain_caption_video(release, caption) {
                let kind = if label == "film" { 2 } else { 3 };
                (name, kind, None, None, None, None, true)
            } else {
                let (name, kind, season, episode) = caption_release(release, caption)?;
                let strong = kind != 4
                    || season.is_some()
                    || episode.is_some()
                    || duration >= 45 * 60
                    || crate::identification::caption(caption)
                        .is_some_and(|hint| hint.has_named_title());
                (name, kind, season, episode, None, None, strong)
            }
        } else if let Some((name, season, episode, anime)) = plain {
            (
                name.to_owned(),
                if anime { 0 } else { 1 },
                Some(season),
                Some(episode),
                None,
                None,
                true,
            )
        } else if expanded {
            if let Some(hint) = plain_edition_or_batch(release) {
                classified_edition = hint.edition;
                let kind = if hint.anime {
                    0
                } else if hint.batch == Some(true) {
                    1
                } else if hint.edition == Some("Films") {
                    2
                } else {
                    4
                };
                (
                    hint.name.to_owned(),
                    kind,
                    hint.season,
                    None,
                    None,
                    None,
                    true,
                )
            } else if let Some(split) = split_episode(release) {
                part = Some(split.cour);
                (
                    split.name.to_owned(),
                    1,
                    Some(split.season),
                    Some(split.episode),
                    None,
                    None,
                    true,
                )
            } else if let Some((name, season, episode)) = numbered_special(release) {
                classified_edition = Some("Specials");
                (name.to_owned(), 0, season, Some(episode), None, None, true)
            } else if let Some((name, season, episode)) =
                multilingual_series(release).or_else(|| explicit_release_episode(release))
            {
                (
                    name.to_owned(),
                    1,
                    Some(season),
                    Some(episode),
                    None,
                    None,
                    true,
                )
            } else if let Some(hint) = marked_episode(file).or_else(|| marked_episode(release)) {
                classified_edition = hint.edition;
                (
                    hint.name.to_owned(),
                    if hint.anime || hint.edition.is_some() {
                        0
                    } else {
                        1
                    },
                    hint.season,
                    hint.episode,
                    None,
                    None,
                    true,
                )
            } else if let Some((name, season, episode)) = loose_series(release) {
                (name.to_owned(), 1, season, Some(episode), None, None, true)
            } else if let Some((name, year)) = plain_movie_video(release) {
                (name.to_owned(), 2, None, None, Some(year), None, true)
            } else if let Some(edition) = named_edition(release) {
                let section = edition.section;
                classified_edition = Some(section);
                if let Some((parent, number)) = edition.numbered_film {
                    let parent = normalized_name(parent);
                    named_parent = Some(automatic_key(&parent));
                    numbered_film = Some(format!("numbered-film:{parent}:{number}"));
                }
                let kind = match section {
                    "Films" => 2,
                    "Specials"
                        if release.split_whitespace().any(|word| {
                            matches!(
                                word.trim_matches(['(', ')', '[', ']'])
                                    .to_ascii_lowercase()
                                    .as_str(),
                                "ova" | "oad" | "ona"
                            )
                        }) =>
                    {
                        0
                    }
                    _ => 4,
                };
                (edition.name.to_owned(), kind, None, None, None, None, true)
            } else if plain_generic_video(release) {
                (String::new(), 4, None, None, None, None, false)
            } else if let Some(name) = plain_title(release) {
                (
                    name.to_owned(),
                    4,
                    None,
                    None,
                    None,
                    None,
                    duration >= 45 * 60,
                )
            } else if let Some((name, number, stem)) = plain_numbered_video(release) {
                if duration >= 45 * 60 {
                    return None;
                }
                (
                    stem.to_owned(),
                    4,
                    None,
                    None,
                    None,
                    Some((name.to_owned(), number)),
                    false,
                )
            } else {
                return None;
            }
        } else {
            return None;
        };
        let plain_label = caption.is_empty()
            && row["title"].as_str().is_some_and(|title| {
                super::plain_display_episode(title).is_some_and(|(prefix, s, e)| {
                    prefix == name && Some(s) == season && Some(e) == episode
                })
            });
        Some(Self {
            id: id.to_owned(),
            search: format!("{} {}", file.to_lowercase(), caption.to_lowercase())
                .replace('\0', " "),
            key: if name.is_empty() {
                UNCATEGORIZED.to_owned()
            } else if let Some(year) = year {
                format!(
                    "auto-{:x}",
                    Sha256::digest(format!("{}:{year}", normalized_name(&name)))
                )
            } else {
                automatic_key(&name)
            },
            name,
            kind,
            season,
            episode,
            part,
            year,
            edition: classified_edition,
            numbered_film,
            named_parent,
            candidate,
            strong,
            plain_label,
            family_applied: false,
            date: row["date"].as_i64()?,
            thumbnail: row["cover"].as_i64().is_some()
                || row["preview"]
                    .as_str()
                    .is_some_and(|preview| !preview.is_empty() && STANDARD.decode(preview).is_ok()),
        })
    }
}

impl Collection {
    fn seed<'a>(
        &'a self,
        seeds: &'a HashMap<String, (String, u8, Option<u32>)>,
    ) -> (&'a str, u8, Option<u32>) {
        seeds.get(&self.id).map_or_else(
            || {
                (
                    self.members[0].name.as_str(),
                    self.members[0].kind,
                    self.members[0].year,
                )
            },
            |(name, kind, year)| (name.as_str(), *kind, *year),
        )
    }

    fn projection<'a>(
        &self,
        seeds: &HashMap<String, (String, u8, Option<u32>)>,
        policy: &'a Policy,
        chat: i64,
        routes: &HashMap<String, ProviderRoute<'a>>,
        titles: &mut Vec<&'a Value>,
        search: &mut Vec<u8>,
    ) -> Value {
        let (seed, source_kind, source_year) = self.seed(seeds);
        let seed = if seed.is_empty() { "Collection" } else { seed };
        let identifiers = || std::iter::once(&self.id).chain(&self.aliases);
        let label = identifiers().find_map(|id| {
            policy
                .value("name", &format!("{chat}:{id}"))
                .and_then(Value::as_str)
                .filter(|name| !name.is_empty())
        });
        let pinned = identifiers().find_map(|id| {
            policy
                .pinned(&format!("{chat}:{id}"))
                .map(|title| (id, title))
        });
        let pinned = pinned.or_else(|| {
            if !policy.remote_titles {
                return None;
            }
            identifiers().find_map(|id| {
                policy
                    .matches
                    .get(id)
                    .filter(|title| policy.allows(title) && years_fit(source_year, title))
                    .map(|title| (id, title))
            })
        });
        let pinned_source = pinned.map(|(id, _)| id);
        let pinned = pinned.map(|(_, title)| title);
        let pinned_index = pinned.map(|record| {
            let index = titles.len();
            titles.push(record);
            index
        });
        let anchor = routes.get(&self.id).or_else(|| {
            self.members
                .iter()
                .filter(|member| member.family_applied)
                .find_map(|member| routes.get(&member.key))
        });
        let recognized_index = anchor.map(|route| {
            let index = titles.len();
            titles.push(route.anchor);
            index
        });
        let family = anchor.is_some_and(|route| route.family);
        let source = if family { 0 } else { source_kind };
        let kind = pinned.map_or(source, |title| {
            crate::catalogue_store::title_kind(title, u64::from(source_kind)) as u8
        });
        let name = if self.id == UNCATEGORIZED {
            "Uncategorized"
        } else {
            label
                .or_else(|| pinned.and_then(|value| value["title"].as_str()))
                .unwrap_or(seed)
        };
        let year = pinned
            .and_then(|value| value["year"].as_i64())
            .or(source_year.map(i64::from));
        let title = name.to_lowercase();
        search.extend_from_slice(
            format!("{title} {}  ", seed.to_lowercase())
                .replace('\0', " ")
                .as_bytes(),
        );
        let edition_for = |member: &Member| {
            routes
                .get(&member.key)
                .filter(|_| family && member.family_applied)
        };
        let section_for = |member: &Member| {
            if member
                .edition
                .is_some_and(|value| !matches!(value, "Films" | "Specials" | "ONAs"))
            {
                return member.edition;
            }
            match edition_for(member).and_then(|route| route.title["format"].as_str()) {
                Some("MOVIE") => Some("Films"),
                Some("ONA") => Some("ONAs"),
                Some("OVA" | "OAD" | "SPECIAL" | "TV_SPECIAL") => Some("Specials"),
                _ => member.edition,
            }
        };
        let season_for = |member: &Member| {
            let inferred = edition_for(member).and_then(|route| route.season);
            if edition_for(member).is_some_and(|route| route.title["id"] != route.anchor["id"])
                && member.season == Some(1)
                && inferred.is_some_and(|season| season > 1)
            {
                inferred
            } else {
                member.season.or(inferred)
            }
        };
        let mut edition_indices = HashMap::new();
        let mut oldest = i64::MAX;
        let mut newest = i64::MIN;
        let mut thumbnail = None;
        let mut episodes = 0;
        let members: Vec<_> = self
            .members
            .iter()
            .map(|member| {
                oldest = oldest.min(member.date);
                newest = newest.max(member.date);
                thumbnail = thumbnail.or_else(|| member.thumbnail.then_some(&member.id));
                episodes += usize::from(member.episode.is_some());
                search.push(0);
                search.extend_from_slice(member.search.as_bytes());
                search.push(b' ');
                search.extend_from_slice(member.name.to_lowercase().as_bytes());
                search.push(b' ');
                let edition = edition_for(member);
                let edition_index = edition.map(|route| {
                    *edition_indices
                        .entry(route.title["id"].as_str())
                        .or_insert_with(|| {
                            let index = titles.len();
                            titles.push(route.title);
                            index
                        })
                });
                json!([
                    member.id,
                    (!member.name.is_empty()).then_some(&member.name),
                    member.key,
                    if edition.is_some() { 0 } else { member.kind },
                    member.strong,
                    member
                        .year
                        .map(i64::from)
                        .or_else(|| edition.and_then(|route| route.title["year"].as_i64())),
                    season_for(member),
                    member.episode,
                    member.part.or_else(|| edition.and_then(|route| route.cour)),
                    section_for(member),
                    edition_index,
                ])
            })
            .collect();
        let mut order: Vec<_> = self.members.iter().collect();
        order.sort_unstable_by(|left, right| {
            (
                season_for(left).unwrap_or(0),
                left.part
                    .or_else(|| edition_for(left).and_then(|route| route.cour))
                    .unwrap_or(0),
                left.episode.unwrap_or(0),
                left.date,
            )
                .cmp(&(
                    season_for(right).unwrap_or(0),
                    right
                        .part
                        .or_else(|| edition_for(right).and_then(|route| route.cour))
                        .unwrap_or(0),
                    right.episode.unwrap_or(0),
                    right.date,
                ))
                .then_with(|| left.id.encode_utf16().cmp(right.id.encode_utf16()))
        });
        let order: Vec<_> = order.into_iter().map(|member| &member.id).collect();
        let scopes: Vec<_> = self
            .members
            .iter()
            .filter_map(|member| {
                section_for(member).map(|section| {
                    let family_id = edition_for(member)
                        .and_then(|route| route.title["id"].as_str())
                        .map(|id| format!("AniList:{id}"));
                    json!([member.id, section, family_id, member.numbered_film])
                })
            })
            .collect();
        json!({
            "id": self.id, "name": name, "kind": kind,
            "query": {
                "name": title, "kind": kind, "newest": newest, "oldest": oldest,
                "year": year, "rating": pinned.and_then(|value| value["rating"].as_f64()),
                "members": members.len(),
            },
            "poster": [name, kind, year, pinned_index, label, recognized_index, thumbnail, episodes],
            "data": [
                self.id, name, kind, year, pinned_index, label, pinned_source,
                seed, source_kind, source_year, recognized_index, members, order, scopes,
            ],
        })
    }
}
