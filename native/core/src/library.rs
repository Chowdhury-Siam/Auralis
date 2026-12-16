//! Stateful ordering and search over projected music tracks or video collections.
use memchr::memmem::Finder;
use serde::Deserialize;
use std::{cmp::Ordering, collections::HashMap};

pub const MAX_BATCH_BYTES: usize = 128 * 1024 * 1024;
const MAX_SLOTS: u32 = 250_000;

#[derive(Deserialize)]
pub struct Update {
    #[serde(default)]
    remove: Vec<u32>,
    #[serde(default)]
    upsert: Vec<Projection>,
}

#[derive(Deserialize)]
struct Projection {
    slot: u32,
    id: String,
    name: String,
    #[serde(default)]
    artist: String,
    #[serde(default)]
    search: Vec<String>,
    #[serde(default)]
    members: Vec<String>,
    kind: Option<u32>,
    #[serde(default)]
    date: i64,
    oldest: Option<i64>,
    #[serde(default)]
    duration: i64,
    year: Option<i64>,
    rating: Option<f64>,
}

struct Row {
    value: Projection,
    title_order: Vec<u16>,
    artist_order: Vec<u16>,
    id_order: Vec<u16>,
    size: usize,
}

impl From<Projection> for Row {
    fn from(value: Projection) -> Self {
        let title_order: Vec<_> = value.name.encode_utf16().collect();
        let artist_order: Vec<_> = value.artist.encode_utf16().collect();
        let id_order: Vec<_> = value.id.encode_utf16().collect();
        let size = value.name.len()
            + value.artist.len()
            + value.id.len()
            + 2 * (title_order.len() + artist_order.len() + id_order.len())
            + value
                .search
                .iter()
                .map(|s| s.len() + size_of::<String>())
                .sum::<usize>()
            + value
                .members
                .iter()
                .map(|s| s.len() + size_of::<String>())
                .sum::<usize>()
            + size_of::<Self>();
        Self {
            value,
            title_order,
            artist_order,
            id_order,
            size,
        }
    }
}

#[derive(Clone, Copy, Deserialize, Eq, Hash, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Sort {
    Input,
    Newest,
    Oldest,
    Title,
    ReverseTitle,
    Artist,
    Duration,
    MostPlayed,
    Year,
    EarliestYear,
    Rating,
    Largest,
    Progress,
    Unwatched,
}

#[derive(Deserialize)]
pub struct Query<'a> {
    #[serde(borrow)]
    text: std::borrow::Cow<'a, str>,
    sort: Sort,
    kind: Option<u32>,
    #[serde(default)]
    played: HashMap<String, i64>,
    #[serde(default)]
    progress: HashMap<String, f64>,
}

#[derive(Default)]
pub struct LibraryIndex {
    rows: Vec<Option<Row>>,
    count: usize,
    order: HashMap<Sort, Vec<u32>>,
    size: usize,
}

impl LibraryIndex {
    /// An invalid update leaves the index and its cached order intact.
    pub fn apply(&mut self, update: Update) -> bool {
        let mut replacements = HashMap::<u32, Row>::new();
        for incoming in update.upsert {
            if incoming.slot >= MAX_SLOTS {
                return false;
            }
            replacements.insert(incoming.slot, incoming.into());
        }
        let mut size = self.size;
        for slot in update
            .remove
            .iter()
            .chain(replacements.keys())
            .collect::<std::collections::HashSet<_>>()
        {
            size -= self
                .rows
                .get(*slot as usize)
                .and_then(Option::as_ref)
                .map_or(0, |row| row.size);
        }
        size += replacements.values().map(|row| row.size).sum::<usize>();
        if size > MAX_BATCH_BYTES {
            return false;
        }
        if !update.remove.is_empty() || !replacements.is_empty() {
            for slot in update.remove {
                if let Some(row) = self.rows.get_mut(slot as usize) {
                    self.count -= usize::from(row.take().is_some());
                }
            }
            for (slot, row) in replacements {
                let slot = slot as usize;
                if slot >= self.rows.len() {
                    self.rows.resize_with(slot + 1, || None);
                }
                self.count += usize::from(self.rows[slot].replace(row).is_none());
            }
            self.order.clear();
            self.size = size;
        }
        true
    }

    pub fn select(&mut self, query: &Query<'_>, output: &mut [u32]) -> Option<usize> {
        if output.len() < self.count {
            return None;
        }
        let rows = &self.rows;
        let ordered;
        let slots = match query.sort {
            Sort::MostPlayed | Sort::Progress | Sort::Unwatched => {
                ordered = order(rows, query);
                &ordered
            }
            sort => self.order.entry(sort).or_insert_with(|| order(rows, query)),
        };
        let finder = Finder::new(query.text.as_bytes());
        let mut count = 0;
        for &slot in slots {
            let row = &rows[slot as usize].as_ref()?.value;
            if query.kind.is_some() && query.kind != row.kind {
                continue;
            }
            if query.text.is_empty()
                || row
                    .search
                    .iter()
                    .any(|text| finder.find(text.as_bytes()).is_some())
            {
                output[count] = slot;
                count += 1;
            }
        }
        Some(count)
    }

    pub fn len(&self) -> usize {
        self.count
    }

    pub fn is_empty(&self) -> bool {
        self.count == 0
    }
}

fn order(rows: &[Option<Row>], query: &Query<'_>) -> Vec<u32> {
    let mut slots: Vec<_> = rows
        .iter()
        .enumerate()
        .filter_map(|(slot, row)| row.as_ref().map(|_| slot as u32))
        .collect();
    let progress: Vec<_> = if matches!(query.sort, Sort::Progress | Sort::Unwatched) {
        rows.iter()
            .map(|row| {
                let Some(row) = row else { return 0.0 };
                let members = &row.value.members;
                let total = members.iter().fold(0.0, |acc, id| {
                    acc + query.progress.get(id).copied().unwrap_or(0.0)
                });
                total / members.len().max(1) as f64
            })
            .collect()
    } else {
        Vec::new()
    };
    if query.sort == Sort::Input {
        return slots;
    }
    slots.sort_unstable_by(|left, right| {
        let l = *left as usize;
        let r = *right as usize;
        let a = rows[l].as_ref().unwrap();
        let b = rows[r].as_ref().unwrap();
        let av = &a.value;
        let bv = &b.value;
        let primary = match query.sort {
            Sort::Newest if av.kind.is_some() && bv.kind.is_some() => bv.date.cmp(&av.date),
            Sort::Newest => missing_last(nonzero(av.date), nonzero(bv.date), true),
            Sort::Oldest if av.kind.is_some() && bv.kind.is_some() => {
                missing_last(av.oldest, bv.oldest, false)
            }
            Sort::Oldest => missing_last(nonzero(av.date), nonzero(bv.date), false),
            Sort::Input | Sort::Title | Sort::ReverseTitle => Ordering::Equal,
            Sort::Artist => a.artist_order.cmp(&b.artist_order),
            Sort::Duration => missing_last(nonzero(av.duration), nonzero(bv.duration), false),
            Sort::MostPlayed => query
                .played
                .get(&bv.id)
                .copied()
                .unwrap_or(0)
                .cmp(&query.played.get(&av.id).copied().unwrap_or(0)),
            Sort::Year | Sort::EarliestYear => {
                missing_last(av.year, bv.year, query.sort == Sort::Year)
            }
            Sort::Rating => match (av.rating, bv.rating) {
                (Some(l), Some(r)) => r.total_cmp(&l),
                (l, r) => l.is_none().cmp(&r.is_none()),
            },
            Sort::Largest => bv.members.len().cmp(&av.members.len()),
            Sort::Progress => progress[r].total_cmp(&progress[l]),
            Sort::Unwatched => progress[l].total_cmp(&progress[r]),
        };
        let title = if query.sort == Sort::ReverseTitle {
            b.title_order.cmp(&a.title_order)
        } else {
            a.title_order.cmp(&b.title_order)
        };
        primary
            .then(title)
            .then_with(|| a.id_order.cmp(&b.id_order))
            .then(left.cmp(right))
    });
    slots
}

fn nonzero(value: i64) -> Option<i64> {
    (value != 0).then_some(value)
}

fn missing_last(a: Option<i64>, b: Option<i64>, reverse: bool) -> Ordering {
    match (a, b) {
        (Some(left), Some(right)) => {
            if reverse {
                right.cmp(&left)
            } else {
                left.cmp(&right)
            }
        }
        _ => a.is_none().cmp(&b.is_none()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn update(index: &mut LibraryIndex, json: &str) -> bool {
        index.apply(serde_json::from_str(json).unwrap())
    }

    fn select(index: &mut LibraryIndex, json: &str) -> Vec<u32> {
        let query = serde_json::from_str(json).unwrap();
        let mut out = vec![0; index.len()];
        let count = index.select(&query, &mut out).unwrap();
        out.truncate(count);
        out
    }

    #[test]
    fn ordered_filtered_results_and_incremental_changes() {
        let mut index = LibraryIndex::default();
        assert!(update(
            &mut index,
            r#"{"upsert":[
            {"slot":0,"id":"07","name":"東京","search":["日本 芸術","osaka"],"kind":1,"members":["1","2"]},
            {"slot":1,"id":"08","name":"🎵","search":["大阪 東","京"],"kind":2,"members":["3"]},
            {"slot":2,"id":"09","name":"Ｚ","search":["日本"],"kind":1,"members":["4"]}
        ]}"#
        ));
        assert_eq!(
            select(&mut index, r#"{"sort":"title","text":""}"#),
            [0, 1, 2]
        );
        assert!(select(&mut index, r#"{"sort":"title","text":"東京"}"#).is_empty());
        assert_eq!(
            select(
                &mut index,
                r#"{"sort":"reverseTitle","text":"日本","kind":1}"#
            ),
            [2, 0]
        );
        assert_eq!(
            select(
                &mut index,
                r#"{"sort":"progress","text":"","progress":{"1":1,"2":0,"3":0.8}}"#
            ),
            [1, 0, 2]
        );
        assert!(!update(
            &mut index,
            r#"{"remove":[0],"upsert":[{"slot":250001,"id":"99","name":"Bad"}]}"#
        ));
        assert!(update(
            &mut index,
            r#"{"remove":[1],"upsert":[{"slot":2,"id":"09","name":"abc"}]}"#
        ));
        assert_eq!(select(&mut index, r#"{"sort":"title","text":""}"#), [2, 0]);
    }
}
