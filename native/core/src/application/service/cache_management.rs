//! Account-scoped inventory and local eviction of derived media documents.
//! This never stages a replica deletion, removes an offline file, or edits the
//! source metadata. The same application repository remains authoritative.
use super::{Application, Error, Result, SavedLyrics, artwork, decode, encode, valid_key};
use rusqlite::{OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum CacheKind {
    Artwork,
    ProviderArtwork,
    Lyrics,
    Translation,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct CacheSelection {
    pub kind: CacheKind,
    pub id: String,
    pub direction: Option<String>,
    pub token: String,
}

#[derive(Serialize)]
struct Entry {
    #[serde(flatten)]
    selection: CacheSelection,
    bytes: usize,
    detail: &'static str,
}

fn token(body: &str) -> String {
    format!("{:x}", Sha256::digest(body.as_bytes()))
}

fn key(selection: &CacheSelection, video: bool) -> Result<String> {
    valid_key(&selection.id, 512)?;
    if selection.token.len() != 64
        || !selection.token.bytes().all(|byte| byte.is_ascii_hexdigit())
        || selection.id.ends_with(":worker")
    {
        return Err(Error::InvalidInput);
    }
    match selection.kind {
        CacheKind::Artwork if selection.direction.is_none() => {
            Ok(format!("artwork:{video}:{}", selection.id))
        }
        CacheKind::ProviderArtwork if selection.direction.is_none() => {
            Ok(format!("provider_artwork:{video}:{}", selection.id))
        }
        CacheKind::Lyrics | CacheKind::Translation if !video => {
            if (selection.kind == CacheKind::Lyrics && selection.direction.is_some())
                || (selection.kind == CacheKind::Translation
                    && !selection
                        .direction
                        .as_deref()
                        .is_some_and(super::repository::valid_direction))
            {
                return Err(Error::InvalidInput);
            }
            Ok(format!("lyrics:{}", selection.id))
        }
        _ => Err(Error::InvalidInput),
    }
}

fn entries(service: &str, body: &str, video: bool) -> Result<Vec<Entry>> {
    let mut result = Vec::new();
    let make = |kind, id: &str, direction, revision, bytes, detail| Entry {
        selection: CacheSelection {
            kind,
            id: id.to_owned(),
            direction,
            token: revision,
        },
        bytes,
        detail,
    };
    if service.ends_with(":worker") {
        return Ok(result);
    }
    if let Some(id) = service.strip_prefix(&format!("artwork:{video}:")) {
        if decode::<Option<artwork::Artwork>>(body)?.is_some() {
            result.push(make(
                CacheKind::Artwork,
                id,
                None,
                token(body),
                body.len(),
                "Saved cover (may contain a custom image)",
            ));
        }
    } else if let Some(id) = service.strip_prefix(&format!("provider_artwork:{video}:")) {
        if decode::<Option<(u64, artwork::Artwork)>>(body)?.is_some() {
            result.push(make(
                CacheKind::ProviderArtwork,
                id,
                None,
                token(body),
                body.len(),
                "Provider artwork",
            ));
        }
    } else if !video && let Some(id) = service.strip_prefix("lyrics:") {
        let Some(saved) = decode::<Option<SavedLyrics>>(body)? else {
            return Ok(result);
        };
        // The source token includes its translations: do not remove a source
        // if a translation appeared after the confirmation was displayed.
        result.push(make(
            CacheKind::Lyrics,
            id,
            None,
            token(body),
            saved.text.len(),
            "Saved source (may contain imported or edited lyrics)",
        ));
        for translation in &saved.translations {
            let encoded = encode(translation)?;
            let revision = token(&format!("{}:{encoded}", saved.revision()));
            result.push(make(
                CacheKind::Translation,
                id,
                Some(translation.direction.clone()),
                revision,
                encoded.len(),
                "Translation only",
            ));
        }
    }
    Ok(result)
}

impl Application {
    pub(super) fn cache_inventory(
        &self,
        telegram: bool,
        video: bool,
        expected_account: Option<&str>,
        after: Option<&str>,
        limit: usize,
    ) -> Result<Value> {
        if limit == 0 || limit > 128 || after.is_some_and(|value| value.len() > 600) {
            return Err(Error::Limit);
        }
        let (scope, _) = self.bookmark_scope(telegram, video, expected_account)?;
        let mut statement = self.repository.db.prepare_cached(
            "SELECT service,body FROM app_document
             WHERE account=?1 AND service>?2
               AND (service GLOB ?3 OR service GLOB ?4 OR (?5 AND service GLOB 'lyrics:*'))
             ORDER BY service LIMIT ?6",
        )?;
        let mut rows = statement.query(params![
            scope,
            after.unwrap_or(""),
            format!("artwork:{video}:*"),
            format!("provider_artwork:{video}:*"),
            !video,
            limit + 1
        ])?;
        let mut items = Vec::new();
        let mut last = None;
        for index in 0..=limit {
            let Some(row) = rows.next()? else {
                return Ok(json!({"items":items,"after":null}));
            };
            if index == limit {
                return Ok(json!({"items":items,"after":last}));
            }
            let service: String = row.get(0)?;
            let body: String = row.get(1)?;
            for entry in entries(&service, &body, video)? {
                let id = &entry.selection.id;
                let title = self
                    .media_metadata(
                        &scope,
                        &format!("metadata:{video}:{id}"),
                        telegram,
                        video,
                        id,
                    )
                    .ok()
                    .flatten()
                    .map(|record| record.title)
                    .or_else(|| {
                        self.repository
                            .item(&scope, id)
                            .ok()
                            .and_then(|item| item["item"]["title"].as_str().map(str::to_owned))
                    })
                    .unwrap_or_else(|| id.clone());
                let mut item = json!(entry);
                item["title"] = json!(title);
                items.push(item);
            }
            last = Some(service);
        }
        Err(Error::Storage)
    }

    pub(super) fn evict_cache(
        &self,
        telegram: bool,
        video: bool,
        expected_account: Option<&str>,
        selections: Vec<CacheSelection>,
    ) -> Result<Value> {
        if selections.is_empty() || selections.len() > 128 {
            return Err(Error::Limit);
        }
        let (scope, _) = self.bookmark_scope(telegram, video, expected_account)?;
        let mut groups: BTreeMap<String, Vec<CacheSelection>> = BTreeMap::new();
        for selection in selections {
            groups
                .entry(key(&selection, video)?)
                .or_default()
                .push(selection);
        }
        let tx = self.repository.db.unchecked_transaction()?;
        let mut deleted = 0;
        for (service, selected) in groups {
            let body: Option<String> = tx
                .query_row(
                    "SELECT body FROM app_document WHERE account=?1 AND service=?2",
                    params![scope, service],
                    |row| row.get(0),
                )
                .optional()?;
            let Some(body) = body else {
                continue;
            };
            let current = entries(&service, &body, video)?;
            let matched: Vec<_> = current
                .iter()
                .filter(|item| {
                    selected.iter().any(|selection| {
                        selection.kind == item.selection.kind
                            && selection.direction == item.selection.direction
                            && selection.token == item.selection.token
                    })
                })
                .collect();
            if matched.is_empty() {
                continue;
            }
            if matched
                .iter()
                .any(|item| item.selection.kind != CacheKind::Translation)
            {
                tx.execute(
                    "DELETE FROM app_document WHERE account=?1 AND service=?2",
                    params![scope, service],
                )?;
                if let Some(id) = service.strip_prefix(&format!("provider_artwork:{video}:")) {
                    tx.execute(
                        "DELETE FROM app_document WHERE account=?1 AND service=?2",
                        params![scope, format!("provider_artwork_url:{video}:{id}")],
                    )?;
                }
                // Preserve worker markers, local edit records and cloud content.
            } else {
                let mut stored: SavedLyrics = decode(&body)?;
                stored.translations.retain(|translation| {
                    !matched.iter().any(|item| {
                        item.selection.direction.as_deref() == Some(translation.direction.as_str())
                    })
                });
                tx.execute(
                    "UPDATE app_document SET body=?3 WHERE account=?1 AND service=?2",
                    params![scope, service, encode(&stored)?],
                )?;
            }
            deleted += matched.len();
        }
        tx.commit()?;
        Ok(json!({"deleted":deleted}))
    }
}

#[cfg(test)]
mod tests {
    use super::super::{Configuration, LyricTranslation};
    use super::*;

    #[test]
    fn translation_eviction_preserves_source_and_other_directions() {
        let app = Application::open(Configuration {
            storage: None,
            account: None,
        })
        .unwrap();
        let saved = SavedLyrics {
            text: "original".to_owned(),
            qrc: false,
            translations: vec![
                LyricTranslation {
                    direction: "japaneseEnglish".to_owned(),
                    lines: vec!["first".to_owned()],
                },
                LyricTranslation {
                    direction: "englishJapanese".to_owned(),
                    lines: vec!["second".to_owned()],
                },
            ],
            portable_revision: None,
        };
        app.repository
            .save_document("", "lyrics:local", &saved)
            .unwrap();
        let inventory = app.cache_inventory(false, false, None, None, 16).unwrap();
        let selected: CacheSelection = serde_json::from_value(
            inventory["items"]
                .as_array()
                .unwrap()
                .iter()
                .find(|item| item["direction"] == "japaneseEnglish")
                .map(|item| {
                    json!({
                        "id":item["id"],"kind":item["kind"],"direction":item["direction"],
                        "token":item["token"]
                    })
                })
                .unwrap(),
        )
        .unwrap();
        assert_eq!(
            app.evict_cache(false, false, None, vec![selected]).unwrap()["deleted"],
            1
        );
        let after: SavedLyrics = app
            .repository
            .load_document::<Option<SavedLyrics>>("", "lyrics:local")
            .unwrap()
            .unwrap();
        assert_eq!(after.text, "original");
        assert_eq!(after.translations.len(), 1);
        assert_eq!(after.translations[0].direction, "englishJapanese");
    }

    #[test]
    fn stale_source_selection_does_not_delete_updated_lyrics() {
        let app = Application::open(Configuration {
            storage: None,
            account: None,
        })
        .unwrap();
        let mut saved = SavedLyrics {
            text: "first".to_owned(),
            qrc: false,
            translations: Vec::new(),
            portable_revision: None,
        };
        app.repository
            .save_document("", "lyrics:local", &saved)
            .unwrap();
        let selected = CacheSelection {
            kind: CacheKind::Lyrics,
            id: "local".to_owned(),
            direction: None,
            token: token(&encode(&saved).unwrap()),
        };
        saved.text = "changed".to_owned();
        app.repository
            .save_document("", "lyrics:local", &saved)
            .unwrap();
        assert_eq!(
            app.evict_cache(false, false, None, vec![selected]).unwrap()["deleted"],
            0
        );
        let stored = app
            .repository
            .load_document::<Option<SavedLyrics>>("", "lyrics:local")
            .unwrap()
            .unwrap();
        assert_eq!(stored.text, "changed");
    }
}
