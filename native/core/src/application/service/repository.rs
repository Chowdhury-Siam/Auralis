use super::{
    Error, QUEUE_CHECKPOINT_EDITS, Queue, QueueEdit, Repeat, Result, decode, encode, valid_key,
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    time::Duration,
};

#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Preferences {
    pub(super) volume: f64,
    pub(super) repeat: Repeat,
    automatic_lyrics: bool,
    automatic_translation: bool,
    preload_video: bool,
    reduced_motion: bool,
    automatic_updates: bool,
    pub(super) auto_mix: bool,
    lyrics_first: LyricsProvider,
    lyrics_fallback: Option<LyricsProvider>,
    translation_first: TranslationProvider,
    translation_fallback: Option<TranslationProvider>,
    translation_direction: String,
    default_interface: Interface,
    navigation_style: NavigationStyle,
    navigation_radius: f64,
    pub(super) library_sort: LibrarySort,
    pub(super) video_library_sort: LibrarySort,
    library_scroll_direction: ScrollDirection,
    video_channel_id: Option<i64>,
    pub(super) video_speed: f64,
    pub(super) video_seek_seconds: u8,
    pub(super) video_auto_skip: bool,
    pub(super) video_autoplay: bool,
    pub(super) video_auto_advance: bool,
    pub(super) video_pitch_correction: bool,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum LyricsProvider {
    Lrclib,
    LyricsOvh,
    JapaneseCatalogs,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum TranslationProvider {
    Google,
    MyMemory,
    DeepL,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "snake_case")]
enum Interface {
    Music,
    Video,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum NavigationStyle {
    Classic,
    Expressive,
    FullWidth,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum LibrarySort {
    Newest,
    Oldest,
    Title,
    Artist,
    Duration,
    MostPlayed,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "snake_case")]
enum ScrollDirection {
    Vertical,
    Horizontal,
}

impl Default for Preferences {
    fn default() -> Self {
        Self {
            volume: 70.0,
            repeat: Repeat::Off,
            automatic_lyrics: true,
            automatic_translation: true,
            preload_video: true,
            reduced_motion: false,
            automatic_updates: true,
            auto_mix: false,
            lyrics_first: LyricsProvider::Lrclib,
            lyrics_fallback: Some(LyricsProvider::LyricsOvh),
            translation_first: TranslationProvider::Google,
            translation_fallback: Some(TranslationProvider::MyMemory),
            translation_direction: "japaneseEnglish".into(),
            default_interface: Interface::Music,
            navigation_style: NavigationStyle::FullWidth,
            navigation_radius: 28.0,
            library_sort: LibrarySort::Title,
            video_library_sort: LibrarySort::Title,
            library_scroll_direction: ScrollDirection::Vertical,
            video_channel_id: None,
            video_speed: 1.0,
            video_autoplay: true,
            video_auto_advance: true,
            video_pitch_correction: true,
            video_seek_seconds: 10,
            video_auto_skip: false,
        }
    }
}

impl Preferences {
    pub(super) fn set_start_in_video(&mut self, enabled: bool) {
        self.default_interface = if enabled {
            Interface::Video
        } else {
            Interface::Music
        };
    }

    pub(super) fn lyric_sources(&self) -> Value {
        use super::provider_policy::{LyricsSource, lyric_sources};
        let source = |provider| match provider {
            LyricsProvider::Lrclib => LyricsSource::Lrclib,
            LyricsProvider::LyricsOvh => LyricsSource::LyricsOvh,
            LyricsProvider::JapaneseCatalogs => LyricsSource::JapaneseCatalogs,
        };
        lyric_sources(
            Some(source(self.lyrics_first)),
            self.lyrics_fallback.map(source),
        )
    }

    pub(super) fn translation(&self) -> (&str, Vec<super::provider_policy::Translator>) {
        use super::provider_policy::Translator;
        let mut providers = Vec::new();
        for configured in [Some(self.translation_first), self.translation_fallback]
            .into_iter()
            .flatten()
        {
            let provider = match configured {
                TranslationProvider::DeepL => continue,
                TranslationProvider::Google => Translator::Google,
                TranslationProvider::MyMemory => Translator::MyMemory,
            };
            if !providers.contains(&provider) {
                providers.push(provider);
            }
        }
        (
            translation_direction(&self.translation_direction),
            providers,
        )
    }

    pub fn validate(&self) -> Result<()> {
        if !(0.0..=100.0).contains(&self.volume)
            || !(0.0..=40.0).contains(&self.navigation_radius)
            || !(0.25..=4.0).contains(&self.video_speed)
            || !(1..=60).contains(&self.video_seek_seconds)
            || !valid_direction(&self.translation_direction)
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

pub(super) fn translation_direction(direction: &str) -> &str {
    match direction {
        "japaneseEnglish" => "ja:en",
        "englishJapanese" => "en:ja",
        other => other,
    }
}

pub fn valid_direction(text: &str) -> bool {
    if matches!(text, "japaneseEnglish" | "englishJapanese") {
        return true;
    }
    let language =
        |code: &str| !code.is_empty() && code.bytes().all(|b| b.is_ascii_alphabetic() || b == b'-');
    text.len() <= 20
        && text
            .split_once(':')
            .is_some_and(|(from, to)| language(from) && language(to) && from != to)
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct MediaItem {
    id: String,
    title: String,
    artist: String,
    kind: MediaKind,
    duration_ms: u64,
    collection: Option<String>,
    telegram_file: Option<i64>,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum MediaKind {
    Music,
    Video,
}

impl MediaItem {
    fn validate(&self) -> Result<()> {
        valid_key(&self.id, 512)?;
        if self.title.len() > 4096 || self.artist.len() > 4096 || self.duration_ms > i64::MAX as u64
        {
            return Err(Error::InvalidInput);
        }
        if let Some(collection) = &self.collection {
            valid_key(collection, 512)?;
        }
        Ok(())
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LibraryDelta {
    #[serde(default)]
    remove: Vec<String>,
    #[serde(default)]
    upsert: Vec<MediaItem>,
    // Full replacement of the collection edges. An absent map preserves it.
    redirects: Option<BTreeMap<String, String>>,
}

pub struct MediaSource {
    pub path: String,
    pub legacy_stamp: i64,
}

pub struct Repository {
    pub db: Connection,
}

impl Repository {
    pub fn open(db: Connection) -> Result<Self> {
        db.busy_timeout(Duration::from_millis(750))?;
        db.execute_batch(
            "PRAGMA trusted_schema=OFF; PRAGMA locking_mode=EXCLUSIVE; PRAGMA synchronous=FULL;",
        )?;
        let tx = rusqlite::Transaction::new_unchecked(&db, TransactionBehavior::Exclusive)?;
        let schema_id: i64 = tx.pragma_query_value(None, "application_id", |row| row.get(0))?;
        let version: i64 = tx.pragma_query_value(None, "user_version", |row| row.get(0))?;
        if schema_id == 0 && version == 0 {
            let tables: i64 = tx.query_row(
                "SELECT count(*) FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%'",
                [],
                |row| row.get(0),
            )?;
            if tables != 0 {
                return Err(Error::Storage);
            }
            tx.execute_batch("PRAGMA application_id=1096110641; PRAGMA user_version=1;")?;
        } else if schema_id != 1096110641 || version != 1 {
            return Err(Error::Storage);
        }
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS app_document(
               account TEXT NOT NULL, service TEXT NOT NULL, body TEXT NOT NULL,
               PRIMARY KEY(account,service)
             ) WITHOUT ROWID;
             CREATE TABLE IF NOT EXISTS app_queue_edit(
               account TEXT NOT NULL, ordinal INTEGER NOT NULL, body TEXT NOT NULL,
               PRIMARY KEY(account,ordinal)
             ) WITHOUT ROWID;
             CREATE TRIGGER IF NOT EXISTS app_queue_legacy_update AFTER UPDATE OF body ON app_document
             WHEN NEW.service='queue'
             BEGIN DELETE FROM app_queue_edit WHERE account=NEW.account; END;
             CREATE TRIGGER IF NOT EXISTS app_queue_legacy_delete AFTER DELETE ON app_document
             WHEN OLD.service='queue'
             BEGIN DELETE FROM app_queue_edit WHERE account=OLD.account; END;
             CREATE TRIGGER IF NOT EXISTS app_queue_legacy_insert AFTER INSERT ON app_document
             WHEN NEW.service='queue'
             BEGIN DELETE FROM app_queue_edit WHERE account=NEW.account; END;
             CREATE TABLE IF NOT EXISTS app_media(
               account TEXT NOT NULL, id TEXT NOT NULL, search TEXT NOT NULL,
               collection TEXT, body TEXT NOT NULL,
               PRIMARY KEY(account,id)
             ) WITHOUT ROWID;
             CREATE INDEX IF NOT EXISTS app_media_collection ON app_media(account,collection,id);
             CREATE TABLE IF NOT EXISTS app_collection(
               account TEXT NOT NULL, origin TEXT NOT NULL, destination TEXT NOT NULL,
               PRIMARY KEY(account,origin)
             ) WITHOUT ROWID;
             CREATE INDEX IF NOT EXISTS app_collection_target ON app_collection(account,destination,origin);
             CREATE TABLE IF NOT EXISTS app_media_source(
               account TEXT NOT NULL, scope TEXT NOT NULL, path TEXT NOT NULL,
               legacy_stamp INTEGER NOT NULL, PRIMARY KEY(account,scope)
             ) WITHOUT ROWID;
             CREATE TABLE IF NOT EXISTS app_compat_replica(
               account TEXT PRIMARY KEY, device TEXT NOT NULL, revision INTEGER NOT NULL
             ) WITHOUT ROWID;
             CREATE TABLE IF NOT EXISTS app_replica(
               account TEXT PRIMARY KEY, cursor INTEGER NOT NULL, clock INTEGER NOT NULL
             ) WITHOUT ROWID;
             CREATE TABLE IF NOT EXISTS app_record(
               account TEXT NOT NULL, id TEXT NOT NULL, version INTEGER NOT NULL,
               body TEXT, pending TEXT, PRIMARY KEY(account,id)
             ) WITHOUT ROWID;
             CREATE INDEX IF NOT EXISTS app_record_pending ON app_record(account,id)
                WHERE pending IS NOT NULL;",
        )?;
        tx.execute_batch(super::activity::TABLE)?;
        tx.commit()?;
        Ok(Self { db })
    }

    pub fn load_document<T: serde::de::DeserializeOwned + Default>(
        &self,
        account: &str,
        service: &str,
    ) -> Result<T> {
        let result: Option<String> = self
            .db
            .query_row(
                "SELECT body FROM app_document WHERE account=?1 AND service=?2",
                params![account, service],
                |row| row.get(0),
            )
            .optional()?;
        result.map_or_else(|| Ok(T::default()), |value| decode(&value))
    }

    pub fn save_document<T: Serialize>(
        &self,
        account: &str,
        service: &str,
        body: &T,
    ) -> Result<()> {
        self.db.execute(
            "INSERT INTO app_document VALUES (?1,?2,?3)
             ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
            params![account, service, encode(body)?],
        )?;
        Ok(())
    }

    pub(super) fn write_preference_restore(
        &self,
        scope: &str,
        preferences: &Preferences,
        restore_point: Option<&super::backup::RestorePoint>,
    ) -> Result<()> {
        let transaction = self.db.unchecked_transaction()?;
        self.save_document(scope, "preferences", preferences)?;
        if let Some(point) = restore_point {
            self.save_document(scope, "preference_restore_point", point)?;
        } else {
            transaction.execute(
                "DELETE FROM app_document WHERE account=?1 AND service='preference_restore_point'",
                [scope],
            )?;
        }
        transaction.commit()?;
        Ok(())
    }

    pub(super) fn save_video_bookmark(
        &self,
        scope: &str,
        key: &str,
        bookmark: &super::PlaybackBookmark,
    ) -> Result<()> {
        Self::write_playback_bookmark(&self.db, scope, key, bookmark, true)
    }

    pub(super) fn write_playback_bookmark(
        db: &Connection,
        scope: &str,
        key: &str,
        bookmark: &super::PlaybackBookmark,
        video: bool,
    ) -> Result<()> {
        let body = encode(bookmark)?;
        if video {
            let position_key = format!("video_position:{}", bookmark.id);
            db.execute(
                "INSERT INTO app_document VALUES (?1,?2,?3), (?1,?4,?3)
                 ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
                params![scope, key, body, position_key],
            )?;
        } else {
            db.execute(
                "INSERT INTO app_document VALUES (?1,?2,?3)
                 ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
                params![scope, key, body],
            )?;
        }
        Ok(())
    }

    pub(super) fn save_telegram_selection(
        &self,
        account: &str,
        selection: Option<&str>,
        resume_scope: Option<&str>,
        resume: bool,
    ) -> Result<()> {
        let tx = self.db.unchecked_transaction()?;
        let mut write = tx.prepare_cached(
            "INSERT INTO app_document VALUES (?1,?2,?3)
             ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
        )?;
        write.execute(params![
            account,
            "telegram_selected_account",
            encode(&selection)?
        ])?;
        if let Some(scope) = resume_scope {
            write.execute(params![scope, "telegram_resume", encode(&resume)?])?;
        }
        drop(write);
        tx.commit()?;
        Ok(())
    }

    pub(super) fn queue_edits(&self, account: &str) -> Result<Vec<QueueEdit>> {
        let mut statement = self.db.prepare_cached(
            "SELECT ordinal,body FROM app_queue_edit WHERE account=?1 ORDER BY ordinal LIMIT ?2",
        )?;
        let mut rows = statement.query(params![account, QUEUE_CHECKPOINT_EDITS + 1])?;
        let mut edits = Vec::new();
        while let Some(row) = rows.next()? {
            let ordinal: usize = row.get(0)?;
            if ordinal != edits.len() + 1 || ordinal > QUEUE_CHECKPOINT_EDITS {
                return Err(Error::Storage);
            }
            edits.push(decode(&row.get::<_, String>(1)?)?);
        }
        Ok(edits)
    }

    pub(super) fn append_queue_edit(
        &self,
        account: &str,
        ordinal: usize,
        edit: &QueueEdit,
    ) -> Result<()> {
        self.db
            .prepare_cached("INSERT INTO app_queue_edit(account,ordinal,body) VALUES (?1,?2,?3)")?
            .execute(params![account, ordinal, encode(edit)?])?;
        Ok(())
    }

    pub(super) fn checkpoint_queue(&self, account: &str, queue: &Queue) -> Result<()> {
        // The compatibility update trigger clears the account's journal in the
        // same SQLite transaction. An older core also wins if it writes a queue.
        self.save_document(account, "queue", queue)
    }

    pub fn register_media_source(
        &self,
        account: &str,
        scope: &str,
        source: &MediaSource,
    ) -> Result<bool> {
        let changed = self.db.execute(
            "INSERT INTO app_media_source VALUES (?1,?2,?3,?4)
             ON CONFLICT(account,scope) DO UPDATE SET
               path=excluded.path, legacy_stamp=excluded.legacy_stamp
             WHERE path<>excluded.path OR legacy_stamp<>excluded.legacy_stamp",
            params![account, scope, source.path, source.legacy_stamp],
        )?;
        Ok(changed != 0)
    }

    pub fn media_source(&self, account: &str, scope: &str) -> Result<MediaSource> {
        self.db
            .query_row(
                "SELECT path,legacy_stamp FROM app_media_source WHERE account=?1 AND scope=?2",
                params![account, scope],
                |row| {
                    Ok(MediaSource {
                        path: row.get(0)?,
                        legacy_stamp: row.get(1)?,
                    })
                },
            )
            .optional()?
            .ok_or(Error::NotFound)
    }

    pub fn media_sources(&self, account: &str) -> Result<Value> {
        let mut query = self.db.prepare(
            "SELECT scope,legacy_stamp FROM app_media_source WHERE account=?1 ORDER BY scope LIMIT 1024"
        )?;
        let items = query
            .query_map([account], |row| {
                Ok(json!({"scope":row.get::<_, String>(0)?,"legacy_stamp":row.get::<_, i64>(1)?}))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(json!({"sources":items}))
    }

    pub fn apply(&self, account: &str, delta: LibraryDelta) -> Result<usize> {
        if delta.remove.len() + delta.upsert.len() > 4096 {
            return Err(Error::Limit);
        }
        let mut ids = BTreeSet::new();
        for id in &delta.remove {
            valid_key(id, 512)?;
            if !ids.insert(id) {
                return Err(Error::InvalidInput);
            }
        }
        for item in &delta.upsert {
            item.validate()?;
            if !ids.insert(&item.id) {
                return Err(Error::InvalidInput);
            }
        }
        let redirects = delta.redirects.map(resolve_redirects).transpose()?;
        let tx = rusqlite::Transaction::new_unchecked(&self.db, TransactionBehavior::Immediate)?;
        let mut changed = 0;
        {
            let mut remove =
                tx.prepare_cached("DELETE FROM app_media WHERE account=?1 AND id=?2")?;
            for id in &delta.remove {
                changed += remove.execute(params![account, id])?;
            }
            let mut upsert = tx.prepare_cached(
                "INSERT INTO app_media VALUES(?1,?2,?3,?4,?5)
                 ON CONFLICT(account,id) DO UPDATE SET search=excluded.search,
                   collection=excluded.collection, body=excluded.body
                 WHERE body IS NOT excluded.body",
            )?;
            for item in &delta.upsert {
                let search = format!(
                    "{}\n{}",
                    item.title.to_lowercase(),
                    item.artist.to_lowercase()
                );
                changed += upsert.execute(params![
                    account,
                    item.id,
                    search,
                    item.collection,
                    encode(item)?
                ])?;
            }
            if let Some(redirects) = redirects {
                tx.execute("DELETE FROM app_collection WHERE account=?1", [account])?;
                let mut insert =
                    tx.prepare_cached("INSERT INTO app_collection VALUES(?1,?2,?3)")?;
                for (origin, destination) in redirects {
                    insert.execute(params![account, origin, destination])?;
                }
            }
        }
        tx.commit()?;
        Ok(changed)
    }

    pub fn page(
        &self,
        account: &str,
        after: Option<&str>,
        text: Option<&str>,
        collection: Option<&str>,
        limit: usize,
    ) -> Result<Value> {
        if !(1..=128).contains(&limit) {
            return Err(Error::Limit);
        }
        if let Some(after) = after {
            valid_key(after, 512)?;
        }
        if let Some(collection) = collection {
            valid_key(collection, 512)?;
        }
        if text.is_some_and(|text| text.len() > 512) {
            return Err(Error::Limit);
        }
        let search = text.map(str::to_lowercase).unwrap_or_default();
        let mut query = self.db.prepare_cached(
            "SELECT m.id,m.body,COALESCE(c.destination,m.collection)
             FROM app_media m LEFT JOIN app_collection c ON c.account=m.account AND c.origin=m.collection
             WHERE m.account=?1 AND m.id>?2 AND (?3='' OR instr(m.search,?3)>0)
               AND (?4 IS NULL OR COALESCE(c.destination,m.collection)=?4)
             ORDER BY m.id LIMIT ?5",
        )?;
        let mut rows = query.query(params![
            account,
            after.unwrap_or(""),
            search,
            collection,
            limit + 1
        ])?;
        let mut items = Vec::with_capacity(limit);
        let mut last: Option<String> = None;
        while let Some(row) = rows.next()? {
            if items.len() == limit {
                return Ok(json!({"items":items,"after":last}));
            }
            last = Some(row.get(0)?);
            items.push(item_value(row.get(1)?, row.get(2)?)?);
        }
        Ok(json!({"items":items,"after":null}))
    }

    pub fn item(&self, account: &str, id: &str) -> Result<Value> {
        valid_key(id, 512)?;
        let (body, collection) = self.db.query_row(
            "SELECT m.body,COALESCE(c.destination,m.collection)
             FROM app_media m LEFT JOIN app_collection c ON c.account=m.account AND c.origin=m.collection
             WHERE m.account=?1 AND m.id=?2", params![account,id],
            |row| Ok((row.get::<_, String>(0)?, row.get(1)?)),
        ).optional()?.ok_or(Error::NotFound)?;
        item_value(body, collection)
    }
}

fn item_value(body: String, collection: Option<String>) -> Result<Value> {
    let item: MediaItem = decode(&body)?;
    Ok(json!({"item":item,"resolved_collection":collection}))
}

fn resolve_redirects(edges: BTreeMap<String, String>) -> Result<BTreeMap<String, String>> {
    if edges.len() > 4096 {
        return Err(Error::Limit);
    }
    let mut nodes: Vec<_> = edges
        .keys()
        .chain(edges.values())
        .map(String::as_str)
        .collect();
    // Collection IDs order ties like Dart's String.compareTo, including astral characters.
    nodes.sort_unstable_by(|left, right| left.encode_utf16().cmp(right.encode_utf16()));
    nodes.dedup();
    let indices: BTreeMap<_, _> = nodes
        .iter()
        .enumerate()
        .map(|(index, id)| (*id, index))
        .collect();
    let graph = nodes
        .iter()
        .map(|id| edges.get(*id).map(|target| indices[target.as_str()]))
        .collect();
    let destinations = crate::franchise::destinations(graph).ok_or(Error::InvalidInput)?;
    let mut resolved = BTreeMap::new();
    for (index, source) in nodes.iter().enumerate() {
        valid_key(source, 512)?;
        let destination = destinations[index];
        if index != destination {
            resolved.insert((*source).to_owned(), nodes[destination].to_owned());
        }
    }
    Ok(resolved)
}
