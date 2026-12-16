//! Flutter v2 account backup framing and portable TDLib database validation.
//! Platform crypto adapters provide PBKDF2 and AES-GCM. The core never persists
//! a password or plaintext backup payload.
use super::{Error, Result, backup};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
};

const MAX_DATABASE: usize = 32 * 1024 * 1024;
const MAX_ENVELOPE: usize = 64 * 1024 * 1024;
const MAX_FILES: usize = 2048;
const AAD: &str = "auralis-account-backup-v2";
const ITERATIONS: u32 = 600_000;

#[derive(Deserialize, Serialize)]
struct Envelope {
    format: String,
    version: u8,
    salt: String,
    #[serde(rename = "box")]
    sealed: String,
}

fn validate_box(salt: &str, sealed: &str) -> Result<()> {
    if STANDARD
        .decode(salt)
        .ok()
        .is_none_or(|bytes| bytes.len() != 16)
        || sealed.len() > MAX_ENVELOPE
        || STANDARD
            .decode(sealed)
            .ok()
            .is_none_or(|bytes| bytes.len() < 28)
    {
        return Err(Error::InvalidInput);
    }
    Ok(())
}

pub(super) fn parameters() -> Value {
    json!({"aad":AAD,"iterations":ITERATIONS,"max_bytes":MAX_ENVELOPE})
}

pub(super) fn wrap(salt: String, sealed: String) -> Result<Value> {
    validate_box(&salt, &sealed)?;
    let text = super::encode(&Envelope {
        format: "auralis-account-backup".into(),
        version: 2,
        salt,
        sealed,
    })?;
    if text.len() > MAX_ENVELOPE {
        return Err(Error::Limit);
    }
    Ok(json!({"text":text}))
}

pub(super) fn unwrap(text: &str) -> Result<Value> {
    if text.len() > MAX_ENVELOPE {
        return Err(Error::Limit);
    }
    let envelope: Envelope = super::decode(text)?;
    if envelope.format != "auralis-account-backup" || envelope.version != 2 {
        return Err(Error::InvalidInput);
    }
    validate_box(&envelope.salt, &envelope.sealed)?;
    Ok(json!({"salt":envelope.salt,"box":envelope.sealed}))
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Credentials {
    api_id: u32,
    api_hash: String,
    database_key: String,
}

#[derive(Deserialize, Serialize)]
struct Telegram {
    credentials: Credentials,
    files: BTreeMap<String, String>,
}

#[derive(Deserialize, Serialize)]
struct Payload {
    backup: String,
    telegram: Option<Telegram>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    native: Option<Artifacts>,
}

fn path_key(path: &str) -> Result<String> {
    if path.encode_utf16().count() > 512 || path.split('/').count() > 8 {
        return Err(Error::InvalidInput);
    }
    for part in path.split('/') {
        if part.is_empty()
            || matches!(part, "." | "..")
            || part.ends_with(['.', ' '])
            || part
                .chars()
                .any(|character| character.is_control() || "\\:<>\"|?*".contains(character))
        {
            return Err(Error::InvalidInput);
        }
        let basename = part
            .split('.')
            .next()
            .unwrap_or("")
            .trim_end()
            .to_ascii_lowercase();
        if matches!(
            basename.as_str(),
            "con" | "prn" | "aux" | "nul" | "conin$" | "conout$"
        ) || ["com", "lpt"].iter().any(|prefix| {
            basename.strip_prefix(prefix).is_some_and(|suffix| {
                matches!(
                    suffix,
                    "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            })
        }) {
            return Err(Error::InvalidInput);
        }
    }
    Ok(path.to_lowercase())
}

impl Credentials {
    fn validate(&self) -> Result<()> {
        if self.api_id == 0
            || self.api_hash.len() != 32
            || !self.api_hash.bytes().all(|byte| byte.is_ascii_hexdigit())
            || STANDARD
                .decode(&self.database_key)
                .ok()
                .is_none_or(|key| key.len() != 32)
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

impl Telegram {
    fn validate(&self) -> Result<()> {
        self.credentials.validate()?;
        if self.files.len() > MAX_FILES || self.files.get("td.binlog").is_none_or(String::is_empty)
        {
            return Err(Error::InvalidInput);
        }
        let mut seen = BTreeSet::new();
        let mut total = 0;
        for (path, text) in &self.files {
            let key = path_key(path)?;
            if !seen.insert(key) {
                return Err(Error::InvalidInput);
            }
            total += STANDARD
                .decode(text)
                .map_err(|_| Error::InvalidInput)?
                .len();
            if total > MAX_DATABASE {
                return Err(Error::Limit);
            }
        }
        for key in &seen {
            if key
                .match_indices('/')
                .any(|(index, _)| seen.contains(&key[..index]))
            {
                return Err(Error::InvalidInput);
            }
        }
        Ok(())
    }

    fn capture(root: &Path, credentials: Value) -> Result<Self> {
        if !root.is_absolute()
            || !fs::symlink_metadata(root).is_ok_and(|metadata| metadata.is_dir())
        {
            return Err(Error::InvalidInput);
        }
        let credentials = serde_json::from_value(json!({
            "apiId":credentials["apiId"],"apiHash":credentials["apiHash"],
            "databaseKey":credentials["databaseKey"]
        }))
        .map_err(|_| Error::InvalidInput)?;
        let mut files = BTreeMap::new();
        let mut total = 0;
        collect(root, "", &mut files, &mut total)?;
        let telegram = Self { credentials, files };
        telegram.validate()?;
        Ok(telegram)
    }

    // The destination must be a fresh private database directory. Every file
    // uses create_new, and failure removes only the tree created by this call.
    fn install(&self, destination: &Path) -> Result<()> {
        if !destination.is_absolute()
            || destination.file_name().and_then(|name| name.to_str()) != Some("database")
        {
            return Err(Error::InvalidInput);
        }
        let parent = destination.parent().ok_or(Error::InvalidInput)?;
        fs::create_dir_all(parent).map_err(|_| Error::Storage)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            fs::DirBuilder::new()
                .mode(0o700)
                .create(destination)
                .map_err(|_| Error::Storage)?;
        }
        #[cfg(not(unix))]
        fs::create_dir(destination).map_err(|_| Error::Storage)?;
        let result = (|| {
            for (name, text) in &self.files {
                let path = name
                    .split('/')
                    .fold(destination.to_path_buf(), |prefix, component| {
                        prefix.join(component)
                    });
                fs::create_dir_all(path.parent().ok_or(Error::InvalidInput)?)
                    .map_err(|_| Error::Storage)?;
                let bytes = STANDARD.decode(text).map_err(|_| Error::InvalidInput)?;
                let mut options = fs::OpenOptions::new();
                options.write(true).create_new(true);
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    options.mode(0o600);
                }
                let mut file = options.open(path).map_err(|_| Error::Storage)?;
                file.write_all(&bytes)
                    .and_then(|()| file.sync_all())
                    .map_err(|_| Error::Storage)?;
            }
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_dir_all(destination);
        }
        result
    }
}

fn collect(
    root: &Path,
    name: &str,
    files: &mut BTreeMap<String, String>,
    total: &mut usize,
) -> Result<()> {
    for entry in fs::read_dir(root).map_err(|_| Error::Storage)? {
        let entry = entry.map_err(|_| Error::Storage)?;
        let base = entry.file_name();
        let base = base.to_str().ok_or(Error::InvalidInput)?;
        let path = if name.is_empty() {
            base.to_owned()
        } else {
            format!("{name}/{base}")
        };
        path_key(&path)?;
        let kind = entry.file_type().map_err(|_| Error::Storage)?;
        if kind.is_dir() {
            collect(&entry.path(), &path, files, total)?;
        } else if kind.is_file() {
            if files.len() >= MAX_FILES {
                return Err(Error::Limit);
            }
            let mut bytes = Vec::new();
            fs::File::open(entry.path())
                .map_err(|_| Error::Storage)?
                .take((MAX_DATABASE - *total + 1) as u64)
                .read_to_end(&mut bytes)
                .map_err(|_| Error::Storage)?;
            *total += bytes.len();
            if *total > MAX_DATABASE {
                return Err(Error::Limit);
            }
            files.insert(path, STANDARD.encode(bytes));
        } else {
            return Err(Error::InvalidInput);
        }
    }
    Ok(())
}

pub(super) fn capture(
    backup: String,
    database: Option<PathBuf>,
    credentials: Option<Value>,
    windows_vault: Option<PathBuf>,
    native: Option<Artifacts>,
) -> Result<Value> {
    backup::verify(&backup)?;
    let telegram = match (database, credentials, windows_vault) {
        (None, None, None) => None,
        (Some(path), Some(credentials), None) => Some(Telegram::capture(&path, credentials)?),
        (Some(path), None, Some(vault)) => {
            let credentials =
                crate::telegram_auth::vault::read_private_document(&vault).ok_or(Error::Storage)?;
            Some(Telegram::capture(&path, credentials)?)
        }
        _ => return Err(Error::InvalidInput),
    };
    Ok(json!({"payload":super::encode(&Payload { backup, telegram, native })?}))
}

pub(super) fn handover(
    source: &Path,
    target: &Path,
    credentials: Option<String>,
    source_vault: Option<&Path>,
    target_vault: Option<&Path>,
) -> Result<Value> {
    if !source.is_absolute() || !target.is_absolute() {
        return Err(Error::InvalidInput);
    }
    let source = source.canonicalize().map_err(|_| Error::NotFound)?;
    let target = target.canonicalize().map_err(|_| Error::Storage)?;
    if source.starts_with(&target) || target.starts_with(&source) {
        return Err(Error::InvalidInput);
    }
    let credentials = match (credentials, source_vault, target_vault) {
        (Some(value), None, None) => {
            if target
                .join("credentials.aesgcm")
                .try_exists()
                .map_err(|_| Error::Storage)?
            {
                return Err(Error::InvalidTransition);
            }
            value
        }
        (None, Some(vault), Some(destination)) => {
            let source_parent = vault
                .parent()
                .ok_or(Error::InvalidInput)?
                .canonicalize()
                .map_err(|_| Error::Storage)?;
            let target_parent = destination
                .parent()
                .ok_or(Error::InvalidInput)?
                .canonicalize()
                .map_err(|_| Error::Storage)?;
            if source_parent != source
                || target_parent != target
                || destination.try_exists().map_err(|_| Error::Storage)?
            {
                return Err(Error::InvalidTransition);
            }
            super::encode(
                &crate::telegram_auth::vault::read_private_document(vault)
                    .ok_or(Error::NotFound)?,
            )?
        }
        _ => return Err(Error::InvalidInput),
    };
    let (account, _) =
        crate::telegram_auth::vault::identity(credentials.as_bytes()).ok_or(Error::InvalidInput)?;
    let base = source.join("telegram");
    let account_root = base.join("accounts").join(&account);
    let scoped_database = account_root.join("database");
    let database = if scoped_database.try_exists().map_err(|_| Error::Storage)? {
        scoped_database
    } else {
        // Flutter versions using a single TDLib database still protect its key
        // with the installation's vault. Only consider the flat location
        // when the account has no scoped database.
        base.join("database")
    };
    if !fs::symlink_metadata(database.join("td.binlog"))
        .is_ok_and(|entry| entry.is_file() && entry.len() > 0)
    {
        return Err(Error::NotFound);
    }
    let index = base.join("library-index").join(&account);
    let scoped_offline = account_root.join("offline");
    let target_base = target.join("telegram");
    let database_target = target_base.join("accounts").join(&account).join("database");
    let index_target = target_base.join("library-index").join(&account);
    let offline_target = target_base.join("accounts").join(&account).join("offline");
    let settings = source.join("settings.json");
    if !settings.is_file() {
        return Err(Error::NotFound);
    }
    let mut created = Vec::new();
    let mut copied = 0;
    let result = (|| {
        for (from, to) in [
            (database, database_target),
            (index, index_target.clone()),
            (scoped_offline, offline_target.clone()),
        ] {
            if !from.try_exists().map_err(|_| Error::Storage)? {
                continue;
            }
            if !from
                .canonicalize()
                .map_err(|_| Error::Storage)?
                .starts_with(&source)
            {
                return Err(Error::InvalidInput);
            }
            fs::create_dir_all(to.parent().ok_or(Error::InvalidInput)?)
                .map_err(|_| Error::Storage)?;
            create_private_directory(&to)?;
            created.push(to);
            copy_private_contents(&from, created.last().ok_or(Error::Storage)?, 0, &mut copied)?;
        }
        let legacy_offline = base.join("offline");
        if legacy_offline.try_exists().map_err(|_| Error::Storage)? {
            if !legacy_offline
                .canonicalize()
                .map_err(|_| Error::Storage)?
                .starts_with(&source)
            {
                return Err(Error::InvalidInput);
            }
            if !created.contains(&offline_target) {
                fs::create_dir_all(offline_target.parent().ok_or(Error::InvalidInput)?)
                    .map_err(|_| Error::Storage)?;
                create_private_directory(&offline_target)?;
                created.push(offline_target.clone());
            }
            copied += crate::offline_index::recover_legacy(
                &legacy_offline,
                &offline_target,
                &index_target,
            )
            .map_err(|_| Error::Storage)?;
        }
        if let Some(vault) = target_vault {
            let mut secret = credentials.as_bytes().to_vec();
            let stored = crate::telegram_auth::vault::write_windows(vault, &mut secret);
            secret.fill(0);
            stored.ok_or(Error::Storage)?;
            return Ok(json!({"account":account,"settings":settings,"copied_files":copied}));
        }
        Ok(
            json!({"account":account,"settings":settings,"credentials":credentials,"created":created,"copied_files":copied}),
        )
    })();
    if result.is_err() {
        for folder in created.iter().rev() {
            let _ = fs::remove_dir_all(folder);
        }
    }
    result
}

fn create_private_directory(path: &Path) -> Result<()> {
    let builder = fs::DirBuilder::new();
    #[cfg(unix)]
    let builder = {
        use std::os::unix::fs::DirBuilderExt;
        let mut builder = builder;
        builder.mode(0o700);
        builder
    };
    builder.create(path).map_err(|_| Error::Storage)
}

fn copy_private_contents(
    source: &Path,
    target: &Path,
    depth: u8,
    copied: &mut usize,
) -> Result<()> {
    if depth > 12 || !fs::symlink_metadata(source).is_ok_and(|metadata| metadata.is_dir()) {
        return Err(Error::InvalidInput);
    }
    for entry in fs::read_dir(source).map_err(|_| Error::Storage)? {
        let entry = entry.map_err(|_| Error::Storage)?;
        let name = entry.file_name();
        path_key(name.to_str().ok_or(Error::InvalidInput)?)?;
        let kind = entry.file_type().map_err(|_| Error::Storage)?;
        let path = target.join(name);
        if kind.is_dir() {
            create_private_directory(&path)?;
            copy_private_contents(&entry.path(), &path, depth + 1, copied)?;
        } else if kind.is_file() {
            let mut input = fs::File::open(entry.path()).map_err(|_| Error::Storage)?;
            let mut options = fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut output = options.open(path).map_err(|_| Error::Storage)?;
            std::io::copy(&mut input, &mut output).map_err(|_| Error::Storage)?;
            output.sync_all().map_err(|_| Error::Storage)?;
            *copied += 1;
        } else {
            return Err(Error::InvalidInput);
        }
    }
    Ok(())
}

fn validate_backup(text: &str) -> Result<()> {
    let fields = backup::verify(text)?;
    backup::preferences(&super::Preferences::default(), &fields)?;
    if fields.contains_key("videoActivity") {
        backup::video_history(text)?;
    }
    if fields.contains_key("favoriteIds") || fields.contains_key("playlists") {
        backup::import_collections(text)?;
    }
    Ok(())
}

pub(super) fn inspect(payload: &str) -> Result<Value> {
    let payload: Payload = super::decode(payload)?;
    validate_backup(&payload.backup)?;
    if let Some(artifacts) = &payload.native {
        artifacts.validate()?;
    }
    let account = payload
        .telegram
        .as_ref()
        .map(|telegram| {
            telegram.validate()?;
            let credentials = super::encode(&telegram.credentials)?;
            let (account, _) = crate::telegram_auth::vault::identity(credentials.as_bytes())
                .ok_or(Error::InvalidInput)?;
            Ok::<_, Error>(account)
        })
        .transpose()?;
    Ok(json!({"backup":payload.backup,"account":account,"native":payload.native}))
}

pub(super) fn install(
    payload: &str,
    database: &Path,
    account: &str,
    windows_vault: Option<&Path>,
) -> Result<Value> {
    let payload: Payload = super::decode(payload)?;
    validate_backup(&payload.backup)?;
    let telegram = payload.telegram.ok_or(Error::NotFound)?;
    telegram.validate()?;
    let credentials = super::encode(&telegram.credentials)?;
    let (actual, _) =
        crate::telegram_auth::vault::identity(credentials.as_bytes()).ok_or(Error::InvalidInput)?;
    if actual != account {
        return Err(Error::StaleGeneration);
    }
    if let Some(path) = windows_vault
        && (!path.is_absolute() || path.try_exists().map_err(|_| Error::Storage)?)
    {
        return Err(Error::InvalidTransition);
    }
    telegram.install(database)?;
    if let Some(path) = windows_vault {
        let mut secret = credentials.into_bytes();
        let stored = crate::telegram_auth::vault::write_windows(path, &mut secret);
        secret.fill(0);
        if stored.is_none() {
            let _ = fs::remove_dir_all(database);
            return Err(Error::Storage);
        }
        return Ok(json!({"backup":payload.backup}));
    }
    Ok(json!({"backup":payload.backup,"credentials":credentials}))
}

const MAX_ARTIFACTS: usize = 4 * 1024 * 1024;

#[derive(Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Artifacts {
    media: BTreeMap<String, Value>,
    audio: Option<super::audio::Profile>,
}

#[derive(Deserialize, Serialize)]
#[serde(untagged)]
enum ArtifactReceipt {
    Insert(String, String, String),
    Merge(String, String, String, String),
}

fn merge_retained(key: &str, existing: &mut Value, incoming: &Value) {
    if let (Some(saved), Some(imported)) = (existing.as_object_mut(), incoming.as_object()) {
        for (id, value) in imported {
            match saved.entry(id.clone()) {
                serde_json::map::Entry::Vacant(entry) => {
                    entry.insert(value.clone());
                }
                serde_json::map::Entry::Occupied(mut entry)
                    if key == "flutter_backup:listening" =>
                {
                    merge_retained("", entry.get_mut(), value);
                }
                _ => {}
            }
        }
    } else if let (Some(saved), Some(imported)) = (existing.as_array_mut(), incoming.as_array()) {
        let limit: usize = match key {
            "flutter_backup:recentIds" => 100,
            "flutter_backup:selectedChannels" => 1000,
            "flutter_backup:_hiddenMusicChannelIds"
            | "flutter_backup:_hiddenVideoChannelIds"
            | "flutter_backup:video:watchedFiles" => 50_000,
            _ => return,
        };
        let key_for = |value: &Value| {
            let value = if key == "flutter_backup:selectedChannels" {
                &value["id"]
            } else {
                value
            };
            value.to_string()
        };
        let mut seen: BTreeSet<_> = saved.iter().map(key_for).collect();
        let extra = imported
            .iter()
            .filter(|row| seen.insert(key_for(row)))
            .take(limit.saturating_sub(saved.len()));
        saved.extend(extra.cloned());
    }
}

impl Artifacts {
    pub(super) fn validate(&self) -> Result<()> {
        if super::encode(self)?.len() > MAX_ARTIFACTS || self.media.len() > 1000 {
            return Err(Error::Limit);
        }
        if let Some(audio) = &self.audio {
            audio.options()?;
        }
        for (key, value) in &self.media {
            let (kind, id) = key.split_once(':').ok_or(Error::InvalidInput)?;
            let id = if kind == "lyrics" {
                id
            } else {
                let (video, id) = id.split_once(':').ok_or(Error::InvalidInput)?;
                if !matches!(video, "true" | "false") {
                    return Err(Error::InvalidInput);
                }
                id
            };
            if !backup::telegram_message_id(id) {
                return Err(Error::InvalidInput);
            }
            match kind {
                "metadata" => {
                    let record: super::metadata_provider::Record =
                        serde_json::from_value(value.clone()).map_err(|_| Error::InvalidInput)?;
                    record.validate()?;
                }
                "artwork" => {
                    let cover: super::artwork::Artwork =
                        serde_json::from_value(value.clone()).map_err(|_| Error::InvalidInput)?;
                    let decoded = super::artwork::parse(cover.data)?;
                    if decoded.mime != cover.mime
                        || decoded.width != cover.width
                        || decoded.height != cover.height
                    {
                        return Err(Error::InvalidInput);
                    }
                }
                "lyrics" => {
                    let lyrics: super::SavedLyrics =
                        serde_json::from_value(value.clone()).map_err(|_| Error::InvalidInput)?;
                    let document = crate::lyrics::display(&lyrics.text, lyrics.qrc)
                        .ok_or(Error::InvalidInput)?;
                    let count = document["plain"]
                        .as_str()
                        .map(|text| text.lines().take(500).count())
                        .or_else(|| {
                            document["lines"]
                                .as_array()
                                .map(|lines| lines.len().min(500))
                        })
                        .ok_or(Error::InvalidInput)?;
                    if lyrics.translations.len() > 4
                        || lyrics.translations.iter().any(|translation| {
                            !super::repository::valid_direction(&translation.direction)
                                || translation.lines.len() != count
                                || translation.lines.iter().any(|line| line.len() > 8192)
                                || translation.lines.iter().map(String::len).sum::<usize>()
                                    > crate::lyrics::MAX_INPUT
                        })
                    {
                        return Err(Error::InvalidInput);
                    }
                }
                _ => return Err(Error::InvalidInput),
            }
        }
        Ok(())
    }

    pub(super) fn read(repository: &super::Repository, local: &str, scope: &str) -> Result<Self> {
        let mut stmt = repository.db.prepare_cached(
            "SELECT service,body FROM app_document WHERE account=?1 AND json_type(body)='object'
             AND (service LIKE 'lyrics:%' OR service LIKE 'artwork:%' OR service LIKE 'metadata:%')
             ORDER BY service LIMIT 1001",
        )?;
        let mut rows = stmt.query([scope])?;
        let mut media = BTreeMap::new();
        let mut size = 0;
        while let Some(row) = rows.next()? {
            let key: String = row.get(0)?;
            let body: String = row.get(1)?;
            size += body.len() + key.len();
            if size > MAX_ARTIFACTS || media.len() == 1000 {
                return Err(Error::Limit);
            }
            media.insert(key, super::decode(&body)?);
        }
        let audio = repository.load_document(local, "audio_profile")?;
        let artifacts = Self { media, audio };
        artifacts.validate()?;
        Ok(artifacts)
    }

    pub(super) fn restore(
        self,
        db: &rusqlite::Connection,
        local: &str,
        scope: Option<&str>,
        legacy: Vec<(String, &Value)>,
    ) -> Result<usize> {
        self.validate()?;
        if !self.media.is_empty() && scope.is_none() {
            return Err(Error::InvalidTransition);
        }
        let tx = db.unchecked_transaction()?;
        let mut receipts = Vec::new();
        let mut insert = |scope: &str, key: &str, body: String| -> Result<()> {
            let changed = tx.execute(
                "INSERT INTO app_document VALUES(?1,?2,?3)
                ON CONFLICT(account,service) DO NOTHING",
                rusqlite::params![scope, key, body],
            )?;
            if changed > 0 {
                receipts.push(ArtifactReceipt::Insert(
                    scope.to_owned(),
                    key.to_owned(),
                    super::worker::id(&body)?,
                ));
            }
            Ok(())
        };
        if let Some(scope) = scope {
            for (key, value) in self.media {
                insert(scope, &key, super::encode(&value)?)?;
            }
        }
        if let Some(profile) = self.audio {
            insert(local, "audio_profile", super::encode(&profile)?)?;
        }
        use rusqlite::OptionalExtension;
        for (key, value) in legacy {
            if matches!(
                key.as_str(),
                "flutter_backup:portable:telegramMusicPositions"
                    | "portable_music_queue"
                    | "flutter_catalogue_edits"
            ) && scope.is_none()
            {
                continue;
            }
            let owner = if matches!(
                key.as_str(),
                "local_video_tools"
                    | "flutter_backup:local_media_links"
                    | "flutter_backup:portable:musicPositions"
                    | "flutter_backup:portable:localVideo"
            ) {
                local
            } else {
                scope.unwrap_or(local)
            };
            let before = tx
                .query_row(
                    "SELECT body FROM app_document WHERE account=?1 AND service=?2",
                    rusqlite::params![owner, key],
                    |row| row.get::<_, String>(0),
                )
                .optional()?;
            let body = if let Some(before) = &before {
                let mut existing: Value = super::decode(before)?;
                merge_retained(&key, &mut existing, value);
                let body = super::encode(&existing)?;
                if body == *before {
                    continue;
                }
                body
            } else {
                super::encode(value)?
            };
            tx.execute(
                "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                rusqlite::params![owner, key, body],
            )?;
            let digest = super::worker::id(&body)?;
            receipts.push(match before {
                Some(before) => ArtifactReceipt::Merge(owner.to_owned(), key, digest, before),
                None => ArtifactReceipt::Insert(owner.to_owned(), key, digest),
            });
        }
        let changed = receipts.len();
        if changed > 0 {
            tx.execute(
                "INSERT INTO app_document VALUES(?1,'account_artifact_undo',?2)
                ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
                rusqlite::params![scope.unwrap_or(local), super::encode(&receipts)?],
            )?;
        }
        tx.commit()?;
        Ok(changed)
    }

    pub(super) fn undo(
        db: &rusqlite::Connection,
        local: &str,
        scope: Option<&str>,
    ) -> Result<usize> {
        use rusqlite::OptionalExtension;
        let owner = scope.unwrap_or(local);
        let tx = db.unchecked_transaction()?;
        let receipts = tx.query_row(
            "SELECT body FROM app_document WHERE account=?1 AND service='account_artifact_undo'",
            [owner], |row| row.get::<_, String>(0),
        ).optional()?;
        let Some(receipts) = receipts else {
            return Ok(0);
        };
        let receipts: Vec<ArtifactReceipt> = super::decode(&receipts)?;
        let mut removed = 0;
        for receipt in receipts {
            let (account, key, digest, before) = match receipt {
                ArtifactReceipt::Insert(account, key, digest) => (account, key, digest, None),
                ArtifactReceipt::Merge(account, key, digest, before) => {
                    (account, key, digest, Some(before))
                }
            };
            if account != local && Some(account.as_str()) != scope {
                return Err(Error::StaleGeneration);
            }
            let body = tx
                .query_row(
                    "SELECT body FROM app_document WHERE account=?1 AND service=?2",
                    rusqlite::params![account, key],
                    |row| row.get::<_, String>(0),
                )
                .optional()?;
            if body.as_ref().map(super::worker::id).transpose()?.as_deref() == Some(digest.as_str())
            {
                removed += if let Some(before) = before {
                    tx.execute(
                        "UPDATE app_document SET body=?3 WHERE account=?1 AND service=?2",
                        rusqlite::params![account, key, before],
                    )?
                } else {
                    tx.execute(
                        "DELETE FROM app_document WHERE account=?1 AND service=?2",
                        rusqlite::params![account, key],
                    )?
                };
            }
        }
        tx.execute(
            "DELETE FROM app_document WHERE account=?1 AND service='account_artifact_undo'",
            [owner],
        )?;
        tx.commit()?;
        Ok(removed)
    }
}
