use super::{Error, Result, backup, replica};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

pub(in crate::application) const LIMIT: usize = 500;

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Queue {
    pub tracks: Vec<Track>,
    pub selected: usize,
    pub shuffled: bool,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Track {
    pub id: String,
    pub title: String,
    pub artist: String,
}

fn clip(value: &str, units: usize) -> String {
    let mut width = 0;
    value
        .chars()
        .take_while(|ch| {
            width += ch.len_utf16();
            width <= units
        })
        .collect()
}

impl Queue {
    pub fn validate(&mut self) -> Result<()> {
        if self.tracks.len() > LIMIT
            || (!self.tracks.is_empty() && self.selected >= self.tracks.len())
            || self
                .tracks
                .iter()
                .any(|track| !backup::telegram_message_id(&track.id))
        {
            return Err(Error::InvalidInput);
        }
        for track in &mut self.tracks {
            track.title = clip(&track.title, 120);
            track.artist = clip(&track.artist, 72);
        }
        Ok(())
    }

    pub fn from_rows(rows: &Value, selected: usize, shuffled: bool) -> Result<Self> {
        let rows = rows.as_array().ok_or(Error::InvalidInput)?;
        let tracks = rows
            .iter()
            .map(|row| Track {
                id: row["id"].as_str().unwrap_or_default().into(),
                title: row["title"].as_str().unwrap_or_default().into(),
                artist: row["artist"].as_str().unwrap_or_default().into(),
            })
            .collect();
        let mut queue = Self {
            tracks,
            selected,
            shuffled,
        };
        queue.validate()?;
        Ok(queue)
    }

    fn manifests(&self) -> BTreeMap<String, Value> {
        let mut result = BTreeMap::new();
        let mut occurrences = BTreeMap::<&str, usize>::new();
        for (index, track) in self.tracks.iter().enumerate() {
            let occurrence = occurrences.entry(&track.id).or_default();
            let name = format!("queue:{}:{occurrence}", track.id);
            *occurrence += 1;
            result.insert(name, json!([index, track.id, track.title, track.artist]));
        }
        result.insert(
            "queue-current".into(),
            json!(self.tracks.get(self.selected).map(|track| &track.id)),
        );
        result.insert("queue-shuffle".into(), json!(self.shuffled));
        result
    }

    pub fn stage(
        &self,
        db: &rusqlite::Connection,
        account: &str,
        device: &str,
        prior: Option<Self>,
    ) -> Result<()> {
        let desired = self.manifests();
        let previous = prior.map(|queue| queue.manifests()).unwrap_or_default();
        for (name, value) in &desired {
            if previous.get(name) == Some(value) {
                continue;
            }
            let payload = super::encode(&json!([name, value]))?;
            replica::stage_content(
                db,
                account,
                device,
                "appPreference",
                name,
                Some(payload.as_bytes()),
            )?;
        }
        for name in previous.keys().filter(|name| !desired.contains_key(*name)) {
            replica::stage_content(db, account, device, "appPreference", name, None)?;
        }
        Ok(())
    }
}

pub(super) fn project(records: Vec<(String, Value)>) -> Result<Value> {
    if records.len() > 5000 {
        return Err(Error::Limit);
    }
    let mut rows = BTreeMap::new();
    let mut current = None;
    let mut explicit_current = false;
    let mut shuffled = false;
    let mut settings = BTreeMap::new();
    for (key, value) in records {
        let Some(tuple) = value.as_array().filter(|row| row.len() == 2) else {
            continue;
        };
        let Some(name) = tuple[0].as_str().filter(|name| name.len() <= 150) else {
            continue;
        };
        if key != format!("appPreference:{:x}", Sha256::digest(name.as_bytes())) {
            continue;
        }
        let body = &tuple[1];
        match name {
            "queue-current" => {
                current = body
                    .as_str()
                    .filter(|id| backup::telegram_message_id(id))
                    .map(str::to_owned);
                explicit_current = body.is_null() || current.is_some();
            }
            "queue-shuffle" => shuffled = body.as_bool().unwrap_or(false),
            "video:gpuNext" | "video:matchRefreshRate" if body.is_boolean() => {
                settings.insert(name.to_owned(), body.clone());
            }
            "video:hdrProfile"
                if body.as_str().is_some_and(|profile| {
                    matches!(profile, "off" | "pq" | "hlg" | "gamut" | "linear")
                }) =>
            {
                settings.insert(name.to_owned(), body.clone());
            }
            _ if name.starts_with("hidden:music:") || name.starts_with("hidden:video:") => {
                if name
                    .rsplit_once(':')
                    .is_some_and(|(_, id)| id.parse::<i64>().is_ok())
                    && body == true
                {
                    settings.insert(name.to_owned(), body.clone());
                }
            }
            _ => {
                let Some((id, occurrence)) = name
                    .strip_prefix("queue:")
                    .and_then(|tail| tail.rsplit_once(':'))
                else {
                    continue;
                };
                if !backup::telegram_message_id(id)
                    || occurrence.len() > 3
                    || occurrence.parse::<usize>().is_err()
                {
                    continue;
                }
                let Some(row) = body
                    .as_array()
                    .filter(|row| row.len() == 4 && row[1].as_str() == Some(id))
                else {
                    continue;
                };
                let Some(rank) = row[0].as_u64().filter(|rank| *rank < LIMIT as u64) else {
                    continue;
                };
                let (Some(title), Some(artist)) = (row[2].as_str(), row[3].as_str()) else {
                    continue;
                };
                rows.insert(
                    (rank, name.to_owned()),
                    Track {
                        id: id.into(),
                        title: clip(title, 120),
                        artist: clip(artist, 72),
                    },
                );
            }
        }
    }
    let tracks: Vec<_> = rows.into_values().take(LIMIT).collect();
    let selected = current
        .as_ref()
        .and_then(|id| tracks.iter().position(|track| &track.id == id));
    let queue = if (explicit_current && current.is_none()) || tracks.is_empty() {
        None
    } else {
        Some(Queue {
            tracks,
            selected: selected.unwrap_or(0),
            shuffled,
        })
    };
    Ok(json!({"queue":queue,"explicit_current":explicit_current,"settings":settings}))
}
