//! Aggregate an immutable listening snapshot while the host maintains the
//! portable history, calendar buckets and persisted counters.
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Deserialize)]
pub struct Track {
    id: String,
    title: String,
    artist: String,
    artist_key: String,
    milliseconds: i64,
    plays: i64,
}

#[derive(Serialize)]
pub struct Summary {
    milliseconds: i64,
    plays: i64,
    time_order: Vec<usize>,
    play_order: Vec<usize>,
    artists_by_time: Vec<(String, i64)>,
    artists_by_plays: Vec<(String, i64)>,
}

pub fn summarize(tracks: &[Track]) -> Summary {
    let keys: Vec<_> = tracks
        .iter()
        .map(|track| {
            (
                track.title.encode_utf16().collect::<Vec<_>>(),
                track.id.encode_utf16().collect::<Vec<_>>(),
            )
        })
        .collect();
    let mut time_order: Vec<_> = (0..tracks.len()).collect();
    let mut play_order = time_order.clone();
    time_order.sort_unstable_by(|&a, &b| {
        tracks[b]
            .milliseconds
            .cmp(&tracks[a].milliseconds)
            .then_with(|| keys[a].1.cmp(&keys[b].1))
    });
    play_order.sort_unstable_by(|&a, &b| {
        tracks[b]
            .plays
            .cmp(&tracks[a].plays)
            .then_with(|| keys[a].cmp(&keys[b]))
    });
    let mut artists = HashMap::<&str, (&str, i64, i64)>::new();
    let mut milliseconds = 0i64;
    let mut plays = 0i64;
    for track in tracks {
        let value = artists
            .entry(&track.artist_key)
            .or_insert((&track.artist, 0, 0));
        value.1 = value.1.wrapping_add(track.milliseconds);
        value.2 = value.2.wrapping_add(track.plays);
        milliseconds = milliseconds.wrapping_add(track.milliseconds);
        plays = plays.wrapping_add(track.plays);
    }
    let mut artists: Vec<_> = artists
        .into_iter()
        .map(|(key, row)| (key.encode_utf16().collect::<Vec<_>>(), row))
        .collect();
    artists.sort_unstable_by(|(a, (_, time_a, _)), (b, (_, time_b, _))| {
        time_b.cmp(time_a).then(a.cmp(b))
    });
    let artists_by_time = artists
        .iter()
        .map(|(_, (name, time, _))| (name.to_string(), *time))
        .collect();
    artists.sort_unstable_by(|(a, (_, _, plays_a)), (b, (_, _, plays_b))| {
        plays_b.cmp(plays_a).then(a.cmp(b))
    });
    let artists_by_plays = artists
        .iter()
        .map(|(_, (name, _, plays))| (name.to_string(), *plays))
        .collect();
    Summary {
        milliseconds,
        plays,
        time_order,
        play_order,
        artists_by_time,
        artists_by_plays,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn first_artist_spelling_and_id_ties_are_preserved() {
        let rows: Vec<Track> = serde_json::from_str(
            r#"[
            {"id":"b","title":"z","artist":"MiX","artist_key":"mix","milliseconds":10,"plays":2},
            {"id":"a","title":"a","artist":"mix","artist_key":"mix","milliseconds":10,"plays":2}
        ]"#,
        )
        .unwrap();
        let result = summarize(&rows);
        assert_eq!(result.time_order, [1, 0]);
        assert_eq!(result.play_order, [1, 0]);
        assert_eq!(result.artists_by_time, [("MiX".into(), 20)]);
        assert_eq!(result.plays, 4);
    }
}
