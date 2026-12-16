//! Aggregation for the Music Library's artist overview.
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Deserialize)]
struct Request {
    names: Vec<(String, String, String)>,
    tracks: Vec<(usize, i64, Option<i64>, i64)>,
}

#[derive(Serialize)]
struct Artist<'a> {
    key: &'a str,
    name: &'a str,
    aliases: Vec<&'a str>,
    count: usize,
    latest: Option<i64>,
    first: Option<i64>,
    duration: Option<i64>,
    plays: i64,
}

pub fn summarize(data: &[u8]) -> Option<Vec<u8>> {
    let request = serde_json::from_slice::<Request>(data).ok()?;
    if request.tracks.len() > 250_000 || request.names.len() > request.tracks.len() {
        return None;
    }
    let mut positions = HashMap::new();
    let mut artists: Vec<Artist<'_>> = Vec::new();
    let mut seen = vec![false; request.names.len()];
    for (name, date, duration, plays) in request.tracks {
        let (display, key, original) = request.names.get(name)?;
        let index = *positions.entry(key).or_insert_with(|| {
            let index = artists.len();
            artists.push(Artist {
                key,
                name: display,
                aliases: Vec::new(),
                count: 0,
                latest: None,
                first: None,
                duration: None,
                plays: 0,
            });
            index
        });
        let artist = &mut artists[index];
        artist.count += 1;
        if !seen[name] {
            artist.aliases.push(original);
            seen[name] = true;
        }
        if date != 0 {
            artist.latest = Some(artist.latest.map_or(date, |v| v.max(date)));
            artist.first = Some(artist.first.map_or(date, |v| v.min(date)));
        }
        if let Some(duration) = duration {
            artist.duration = Some(artist.duration.unwrap_or(0).checked_add(duration)?);
        }
        artist.plays = artist.plays.checked_add(plays)?;
    }
    serde_json::to_vec(&artists).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn merges_aliases_spelling_and_missing_ranks() {
        let input = br#"{"names":[["Artist","artist","artist"],["ARTIST","artist","alias"],["Unknown artist","unknown artist",""]],"tracks":[[0,4,2,0],[1,5,0,1],[0,2,3,1],[2,0,null,0]]}"#;
        let output: serde_json::Value = serde_json::from_slice(&summarize(input).unwrap()).unwrap();
        assert_eq!(
            output[0],
            serde_json::json!({
                "key":"artist","name":"Artist","aliases":["artist","alias"],"count":3,
                "latest":5,"first":2,"duration":5,"plays":2
            })
        );
        assert_eq!(output[1]["duration"], serde_json::Value::Null);
    }
}
