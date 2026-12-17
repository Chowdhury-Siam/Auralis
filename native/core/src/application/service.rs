//! Serialized application state. C handles and platform effects are kept outside
//! the repository transactions. Account generations bind asynchronous results.
mod account_backup;
mod activity;
mod artwork;
mod audio;
pub(super) mod backup;
mod cache_management;
mod gzip;
mod jobs;
mod metadata_provider;
pub(super) mod portable_queue;
mod provider_policy;
mod replica;
mod repository;
pub(super) mod room;
mod room_channels;
mod sync_activity;
pub(super) mod transfer;
mod update;
pub(super) mod video_render;
pub(super) mod video_tools;
mod worker;

use jobs::{Jobs, Outcome, Request};
use replica::{Change, CompatCheckpoint, Edit, MergePage, Replica, WorkerPage};
use repository::{LibraryDelta, Preferences, Repository};
use room::{Room, RoomSnapshot};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, VecDeque},
    path::Path,
};

pub const INPUT_LIMIT: usize = 16 * 1024 * 1024;
const EVENT_LIMIT: usize = 512;
const QUEUE_LIMIT: usize = 250_000;
const QUEUE_CHECKPOINT_EDITS: usize = 256;

fn collection_backup_error(error: rusqlite::Error) -> Error {
    match error {
        rusqlite::Error::InvalidQuery => Error::InvalidInput,
        other => other.into(),
    }
}

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Error {
    InvalidInput,
    Storage,
    Busy,
    StaleGeneration,
    Closed,
    NotFound,
    Limit,
    InvalidTransition,
}

impl From<rusqlite::Error> for Error {
    fn from(error: rusqlite::Error) -> Self {
        if matches!(
            error.sqlite_error_code(),
            Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked)
        ) {
            return Self::Busy;
        }
        Self::Storage
    }
}

pub(super) fn channel_series_provider(title: &str, response: Value) -> Result<Value> {
    metadata_provider::channel_series(title, Some(response))
}

type Result<T> = std::result::Result<T, Error>;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Configuration {
    pub storage: Option<String>,
    pub account: Option<String>,
}

#[derive(Clone, Copy, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Repeat {
    #[default]
    Off,
    All,
    One,
}

#[derive(Default, Deserialize, Serialize, PartialEq)]
struct Queue {
    ids: Vec<String>,
    selected: Option<usize>,
}

#[derive(Deserialize, Serialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum QueueEdit {
    Replace {
        ids: Vec<String>,
        selected: Option<usize>,
    },
    Insert {
        id: String,
        next: bool,
    },
    Ensure {
        id: String,
    },
    Move {
        from: usize,
        to: usize,
    },
    Select {
        index: usize,
    },
    Clear,
}

impl Queue {
    fn validate(&self) -> Result<()> {
        Self::validate_items(&self.ids, self.selected)
    }

    fn validate_items(ids: &[String], selected: Option<usize>) -> Result<()> {
        if ids.len() > QUEUE_LIMIT {
            return Err(Error::Limit);
        }
        if selected.is_some_and(|i| i >= ids.len()) {
            return Err(Error::InvalidInput);
        }
        ids.iter().try_for_each(|id| valid_key(id, 512))
    }

    fn validate_edit(&self, edit: &QueueEdit) -> Result<()> {
        match edit {
            QueueEdit::Replace { ids, selected } => Self::validate_items(ids, *selected),
            QueueEdit::Insert { id, .. } => {
                valid_key(id, 512)?;
                if self.ids.len() == QUEUE_LIMIT {
                    return Err(Error::Limit);
                }
                Ok(())
            }
            QueueEdit::Ensure { id } => {
                valid_key(id, 512)?;
                if self.ids.len() == QUEUE_LIMIT && !self.ids.contains(id) {
                    return Err(Error::Limit);
                }
                Ok(())
            }
            QueueEdit::Move { from, to } if *from >= self.ids.len() || *to >= self.ids.len() => {
                Err(Error::InvalidInput)
            }
            QueueEdit::Select { index } if *index >= self.ids.len() => Err(Error::InvalidInput),
            _ => Ok(()),
        }
    }

    fn apply(&mut self, edit: QueueEdit) -> Option<usize> {
        let mut inserted = None;
        match edit {
            QueueEdit::Replace { ids, selected } => *self = Self { ids, selected },
            QueueEdit::Insert { id, next } => {
                let index = if next {
                    self.selected.map_or(0, |i| i + 1)
                } else {
                    self.ids.len()
                };
                self.ids.insert(index, id);
                inserted = Some(index);
            }
            QueueEdit::Ensure { id } => {
                let index = match self.ids.iter().position(|candidate| *candidate == id) {
                    Some(index) => index,
                    None => {
                        let index = self.ids.len();
                        self.ids.push(id);
                        inserted = Some(index);
                        index
                    }
                };
                self.selected = Some(index);
            }
            QueueEdit::Move { from, to } => {
                if from != to {
                    if from < to {
                        self.ids[from..=to].rotate_left(1);
                    } else {
                        self.ids[to..=from].rotate_right(1);
                    }
                    self.selected = self.selected.map(|selected| match selected {
                        i if i == from => to,
                        i if from < i && to >= i => i - 1,
                        i if from > i && to <= i => i + 1,
                        i => i,
                    });
                }
            }
            QueueEdit::Select { index } => self.selected = Some(index),
            QueueEdit::Clear => *self = Self::default(),
        }
        inserted
    }

    fn next(&self, repeat: Repeat, automatic: bool) -> Option<usize> {
        let repeat = if repeat == Repeat::One && !automatic {
            Repeat::All
        } else {
            repeat
        };
        queue_destination(self.ids.len(), self.selected, 1, repeat, automatic)
    }
}

pub(super) fn queue_destination(
    count: usize,
    selected: Option<usize>,
    step: i8,
    repeat: Repeat,
    automatic: bool,
) -> Option<usize> {
    if count == 0 || !matches!(step, -1 | 1) {
        return None;
    }
    let Some(selected) = selected else {
        return (step == 1).then_some(0);
    };
    if selected >= count {
        return None;
    }
    if automatic && repeat == Repeat::One {
        return Some(selected);
    }
    selected
        .checked_add_signed(isize::from(step))
        .filter(|index| *index < count)
        .or_else(|| (repeat == Repeat::All).then_some(if step == 1 { 0 } else { count - 1 }))
}

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Playback {
    pub revision: u64,
    pub playing: bool,
    pub buffering: bool,
    pub position_ms: u64,
    pub duration_ms: u64,
}

#[derive(Deserialize, Serialize)]
struct SavedLyrics {
    text: String,
    qrc: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    translations: Vec<LyricTranslation>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    portable_revision: Option<String>,
}

#[derive(Deserialize, Serialize)]
struct LyricTranslation {
    direction: String,
    lines: Vec<String>,
}

impl SavedLyrics {
    fn revision(&self) -> String {
        let mut hash = Sha256::new();
        hash.update([u8::from(self.qrc)]);
        hash.update(self.text.as_bytes());
        format!("{:x}", hash.finalize())
    }

    fn translation(&self, direction: &str) -> Option<&[String]> {
        self.translations
            .iter()
            .find(|saved| saved.direction == direction)
            .map(|saved| saved.lines.as_slice())
    }

    fn display(&self, direction: &str) -> Option<Value> {
        let mut document = crate::lyrics::display(&self.text, self.qrc)?;
        if let Some(translation) = self.translation(direction) {
            document["translation"] = json!(translation);
        }
        Some(document)
    }
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct PlaybackBookmark {
    id: String,
    position_ms: u64,
    duration_ms: u64,
}

impl PlaybackBookmark {
    fn resume_position(&self, video: bool) -> u64 {
        let end_margin = if video { 0 } else { 5_000 };
        if self.duration_ms > 0 && self.position_ms >= self.duration_ms.saturating_sub(end_margin) {
            0
        } else {
            self.position_ms
        }
    }
}

#[derive(Clone, Copy, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Authorization {
    #[default]
    Disconnected,
    Parameters,
    Phone,
    Code,
    Email,
    EmailCode,
    Password,
    Qr,
    Registration,
    PremiumPurchase,
    Ready,
    LoggingOut,
    Closing,
    Closed,
    Other,
}

impl Authorization {
    fn from_td(value: &str) -> Self {
        match value {
            "disconnected" => Self::Disconnected,
            "authorizationStateWaitTdlibParameters" => Self::Parameters,
            "authorizationStateWaitPhoneNumber" => Self::Phone,
            "authorizationStateWaitCode" => Self::Code,
            "authorizationStateWaitEmailAddress" => Self::Email,
            "authorizationStateWaitEmailCode" => Self::EmailCode,
            "authorizationStateWaitPassword" => Self::Password,
            "authorizationStateWaitOtherDeviceConfirmation" => Self::Qr,
            "authorizationStateWaitRegistration" => Self::Registration,
            "authorizationStateWaitPremiumPurchase" => Self::PremiumPurchase,
            "authorizationStateReady" => Self::Ready,
            "authorizationStateLoggingOut" => Self::LoggingOut,
            "authorizationStateClosing" => Self::Closing,
            "authorizationStateClosed" => Self::Closed,
            _ => Self::Other,
        }
    }
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct AndroidDownload {
    track: Value,
    video: bool,
}

impl AndroidDownload {
    fn validate(&self) -> Result<()> {
        let id = self
            .track
            .get("id")
            .and_then(Value::as_str)
            .ok_or(Error::InvalidInput)?;
        if !backup::telegram_message_id(id) || encode(&self.track)?.len() > 16 * 1024 {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    SetForeground {
        active: bool,
    },
    SwitchAccount {
        account: Option<String>,
    },
    SetTelegramAccount {
        account: Option<String>,
    },
    RecoverTelegramAccount,
    BootstrapTelegramAccount {
        windows_vault: Option<std::path::PathBuf>,
        credentials: Option<String>,
    },
    PrepareTelegramSignIn {
        request: crate::telegram_auth::vault::SignIn,
    },
    StoreWindowsTelegramVault {
        path: std::path::PathBuf,
        credentials: String,
    },
    ForgetTelegramAccount,
    RetireWindowsTelegramVault {
        path: std::path::PathBuf,
        account: String,
        scope: String,
    },
    AdoptPreferences {
        legacy: Option<Preferences>,
        mirror: Option<String>,
    },
    RegisterMediaSource {
        scope: String,
        path: String,
        legacy_stamp: i64,
        #[serde(default)]
        updated: bool,
    },
    RestorePreferenceBackup {
        text: String,
    },
    UndoPreferenceRestore,
    SetAndroidDownload {
        expected_account: String,
        download: Option<AndroidDownload>,
    },
    SaveTelegramVideoProgress {
        expected_account: String,
        samples: Vec<activity::VideoProgress>,
    },
    ImportMusicCollections {
        root: std::path::PathBuf,
        expected_account: String,
        text: String,
    },
    UndoMusicCollectionsImport {
        root: std::path::PathBuf,
        expected_account: String,
    },
    ImportVideoHistory {
        text: String,
        expected_account: String,
    },
    UndoVideoHistoryImport {
        expected_account: String,
    },
    SetAudioProfile {
        profile: audio::Profile,
    },
    SetMediaMetadata {
        id: String,
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
        record: Option<metadata_provider::Record>,
        #[serde(default)]
        only_missing: bool,
    },
    ClaimAutomaticMetadata {
        id: String,
        telegram: bool,
        expected_account: Option<String>,
        now_ms: i64,
    },
    SetWindowsTmdbToken {
        path: std::path::PathBuf,
        token: Option<String>,
        expected_worker: Option<String>,
    },
    EvictMediaCache {
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
        selections: Vec<cache_management::CacheSelection>,
    },
    SetProviderArtwork {
        id: String,
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
        tmdb_id: u64,
        data: String,
        poster_url: Option<String>,
    },
    SetPlaylistArtwork {
        name: String,
        expected_account: String,
        data: Option<String>,
    },
    SetArtwork {
        id: String,
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
        data: Option<String>,
    },
    SetPreferences {
        preferences: Preferences,
    },
    SetAutoMix {
        enabled: bool,
    },
    SetVideoChannelPreference {
        id: String,
        expected_account: String,
        key: String,
        value: Value,
    },
    SetVideoSeasonPin {
        id: String,
        expected_account: String,
        season: Option<u32>,
    },
    SetVisualizerPreference {
        key: String,
        value: Value,
    },
    AdjustSubtitleStyle {
        key: String,
        value: f64,
        relative: bool,
    },
    SetVideoOrientation {
        id: String,
        expected_account: Option<String>,
        orientation: String,
    },
    SetVideoTools {
        settings: video_tools::VideoTools,
    },
    SetVideoPresentation {
        key: String,
        slot: Option<String>,
        value: Value,
    },
    SetLibraryOrder {
        video: bool,
        sort: repository::LibrarySort,
    },
    SetVideoBehavior {
        start_in_video: Option<bool>,
        speed: Option<f64>,
        autoplay: Option<bool>,
        auto_advance: Option<bool>,
        pitch_correction: Option<bool>,
        seek_seconds: Option<u8>,
        auto_skip: Option<bool>,
    },
    SetVolume {
        volume: f64,
    },
    SaveLyricTranslation {
        id: String,
        telegram: bool,
        expected_account: Option<String>,
        revision: String,
        direction: String,
        lines: Vec<String>,
    },
    InstallSyncedLyrics {
        id: String,
        expected_account: String,
        text: String,
        portable_revision: Option<String>,
    },
    SaveLyrics {
        id: String,
        telegram: bool,
        expected_account: Option<String>,
        text: Option<String>,
        #[serde(default)]
        qrc: bool,
        #[serde(default)]
        publish: bool,
    },
    SetRepeat {
        repeat: Repeat,
    },
    AdvanceQueue {
        automatic: bool,
    },
    EditQueue {
        edit: QueueEdit,
    },
    SetWatched {
        id: String,
        telegram: bool,
        expected_account: Option<String>,
        watched: bool,
    },
    SavePortableQueue {
        expected_account: String,
        queue: portable_queue::Queue,
    },
    ApplyPortableSettings {
        expected_account: String,
        expected_worker: String,
        cursor: i64,
        records: Vec<(String, Value)>,
    },
    RecordPlaybackSamples {
        batch: String,
        expected_account: Option<String>,
        samples: Vec<activity::Sample>,
    },
    RecordPlaybackActivity {
        input: activity::Input,
    },
    BindLocalMedia {
        id: String,
        digest: Option<String>,
        path: Option<std::path::PathBuf>,
        fd: Option<i32>,
        #[serde(default)]
        start: u64,
        length: Option<u64>,
    },
    SavePlaybackBookmark {
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
        bookmark: PlaybackBookmark,
    },
    PlaybackFeedback {
        playback: Playback,
    },
    LibraryApply {
        delta: LibraryDelta,
    },
    DesktopMpv {
        request: super::desktop_mpv::Request,
    },
    DesktopTelegram {
        request: super::desktop_telegram::Request,
    },
    DesktopSavedLibrary {
        root: std::path::PathBuf,
        account: Option<String>,
        request: Value,
    },
    TelegramAuthorization {
        state: String,
    },
    TelegramResume {
        enabled: bool,
    },
    StartJob {
        request: Request,
    },
    ClaimJobs {
        limit: usize,
    },
    FinishJob {
        id: u64,
        lease: u64,
        outcome: Outcome,
    },
    ProgressJob {
        id: u64,
        lease: u64,
        completed: u64,
        total: u64,
    },
    CancelJob {
        id: u64,
    },
    MigrateFlutterData {
        text: String,
        root: std::path::PathBuf,
        expected_account: Option<String>,
    },
    MigrateFlutterDataFile {
        source: std::path::PathBuf,
        root: std::path::PathBuf,
        expected_account: Option<String>,
    },
    RestoreAccountData {
        text: String,
        root: std::path::PathBuf,
        expected_account: Option<String>,
        artifacts: Option<account_backup::Artifacts>,
    },
    UndoAccountArtifacts {
        expected_account: Option<String>,
    },
    HandoverInstalledAccount {
        source: std::path::PathBuf,
        target: std::path::PathBuf,
        credentials: Option<String>,
        source_vault: Option<std::path::PathBuf>,
        target_vault: Option<std::path::PathBuf>,
    },
    InstallAccountBackup {
        payload: String,
        database: std::path::PathBuf,
        account: String,
        windows_vault: Option<std::path::PathBuf>,
    },
    WorkerStart {
        login: Option<worker::Login>,
        nonce: String,
        now_ms: i64,
        library_root: Option<std::path::PathBuf>,
    },
    WorkerReply {
        reply: worker::Reply,
    },
    WorkerAbort {
        lease: u64,
    },
    WorkerLogout,
    WorkerRestore {
        saved: Value,
    },
    WorkerStageCredential {
        expected_worker: String,
        verification: String,
        request: replica::CredentialUpload,
    },
    WorkerSaveWindows {
        path: std::path::PathBuf,
    },
    WorkerRestoreWindows {
        path: std::path::PathBuf,
    },
    SyncEdit {
        edit: Edit,
    },
    SyncApply {
        page: MergePage,
    },
    SyncPull {
        device: String,
        base_cursor: i64,
        page: WorkerPage,
        #[serde(default)]
        retry_ids: BTreeMap<i64, String>,
    },
    // Older clients still commit their legacy journal with settings and project
    // encrypted records through the vault. Send only the touched record cells.
    SyncCheckpoint {
        checkpoint: CompatCheckpoint,
    },
    SyncAdoptCheckpoint {
        device: String,
        revision: i64,
    },
    SyncPreview {
        account: String,
        device: String,
        cursor: i64,
        end: i64,
        changes: Vec<Change>,
    },
    SyncReconcile {
        device: String,
        cursor: i64,
        end: i64,
        changes: Vec<Change>,
    },
    OnlineRoomStart {
        request: room::Online,
        now_ms: i64,
    },
    RoomChannelStart {
        id: Option<String>,
    },
    RoomChannelReply {
        lease: u64,
        response: Value,
    },
    RoomChannelAbort {
        lease: u64,
    },
    DesktopRoomChannel {
        id: Option<String>,
    },
    DesktopRoomChannelPoll {
        lease: u64,
    },
    OnlineRoomReply {
        lease: u64,
        status: u16,
        body: Value,
        received_ms: i64,
        sent_ms: i64,
    },
    OnlineRoomAbort {
        lease: u64,
        clock_ms: Option<i64>,
    },
    OnlineRoomStream {
        id: String,
        token: String,
    },
    OnlineRoomRestore {
        saved: room::Recovery,
    },
    OnlineRoomRestoreWindows {
        path: std::path::PathBuf,
    },
    OnlineRoomSaveWindows {
        path: std::path::PathBuf,
    },
    RoomBegin {
        id: String,
    },
    RoomSnapshot {
        lease: Option<u64>,
        snapshot: RoomSnapshot,
        received_ms: i64,
        sent_ms: Option<i64>,
    },
    RoomDisconnected {
        lease: Option<u64>,
        terminal: bool,
    },
    RoomSample {
        lease: Option<u64>,
        server_ms: i64,
        received_ms: i64,
        sent_ms: i64,
    },
    RoomLeave {
        lease: Option<u64>,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Envelope {
    pub generation: u64,
    pub command: Command,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Query {
    State,
    ExportAccountData {
        root: std::path::PathBuf,
        expected_account: String,
        created_at: String,
        device_seed: Option<String>,
    },
    ExportSelectedBackup {
        root: std::path::PathBuf,
        expected_account: Option<String>,
        created_at: String,
        device_seed: String,
        sections: Vec<String>,
    },
    AccountBackupParameters,
    WrapAccountBackup {
        salt: String,
        sealed: String,
    },
    UnwrapAccountBackup {
        text: String,
    },
    InspectAccountBackup {
        payload: String,
    },
    CaptureAccountBackup {
        backup: String,
        database: Option<std::path::PathBuf>,
        credentials: Option<Value>,
        windows_vault: Option<std::path::PathBuf>,
        include_native: Option<bool>,
    },
    OnlineRoom {
        now_ms: i64,
    },
    OnlineRoomSource {
        id: String,
    },
    OnlineRoomBotMessage {
        id: String,
        history: Value,
    },
    OnlineRoomPlayback {
        id: String,
        position_ms: i64,
        now_ms: i64,
        ready: bool,
        ended: bool,
    },
    VideoStreamQueuePage {
        offset: usize,
        limit: usize,
    },
    VideoPresentation,
    VideoTools,
    VideoHdrPlan {
        profile: String,
    },
    VideoAmbientPlan {
        mode: String,
        width: u32,
        height: u32,
        aspect: f64,
    },
    CatalogueInheritedEdits {
        chat: i64,
        expected_account: String,
    },
    SavedPlayCounts {
        expected_account: String,
    },
    WorkerActivity,
    ImportedFlutterActivity,
    WorkerDeepL,
    WorkerCredentialParameters,
    WorkerTmdb,
    WorkerLyrics {
        id: String,
        expected_account: String,
    },
    WorkerState,
    WorkerSession,
    OnlineRoomRecovery,
    AndroidDownload {
        expected_account: String,
    },
    ExportMusicCollections {
        root: std::path::PathBuf,
        expected_account: String,
        created_at: String,
    },
    ExportVideoHistory {
        created_at: String,
        expected_account: String,
    },
    ExportPreferenceBackup {
        created_at: String,
    },
    AudioProfile,
    MediaMetadata {
        id: String,
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
    },
    MetadataLookup {
        title: String,
    },
    VideoSeasonPins {
        chat: i64,
        expected_account: String,
    },
    ChannelSeriesProvider {
        title: String,
        response: Option<Value>,
    },
    WindowsTmdbToken {
        path: std::path::PathBuf,
    },
    MixedProviderEvidence {
        tmdb: Option<metadata_provider::Record>,
        anime: Option<Value>,
    },
    MetadataMatches {
        title: String,
        year: Option<u32>,
        response: Value,
        anime: Option<Value>,
        alternate: Option<Value>,
    },
    MetadataSeason {
        record: metadata_provider::Record,
        response: Option<Value>,
    },
    MediaCacheInventory {
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
        after: Option<String>,
        limit: usize,
    },
    Artwork {
        id: String,
        telegram: bool,
        video: bool,
        expected_account: Option<String>,
    },
    PortableQueue {
        expected_account: String,
    },
    QueueManifests {
        expected_account: String,
        changes_only: Option<bool>,
    },
    ChannelPreferences {
        expected_account: String,
        video: bool,
    },
    ProjectQueueManifests {
        expected_account: String,
        expected_worker: String,
        records: Vec<(String, Value)>,
    },
    ValidateArtwork {
        data: String,
    },
    PlaylistArtwork {
        name: String,
        expected_account: String,
    },
    ValidatePlaylistArtwork {
        data: String,
    },
    VisualizerSettings,
    Preferences,
    PreferenceMirror,
    StandaloneAndroidUpdate {
        installed: String,
        release: Value,
    },
    VerifyUpdateArtifact {
        path: std::path::PathBuf,
        size: u64,
        sha256: String,
    },
    StandaloneUpdate {
        platform: update::Platform,
        installed: Option<String>,
        release: Value,
    },
    CatalogLyrics {
        title: String,
        artist: String,
        duration_ms: u64,
        response: Value,
    },
    ConfiguredLyricSources,
    LyricLookup {
        source: provider_policy::LyricsSource,
        title: String,
        artist: String,
        duration_ms: u64,
    },
    LyricResponse {
        source: provider_policy::LyricsSource,
        title: String,
        artist: String,
        duration_ms: u64,
        response: Value,
    },
    SavedLyricSource {
        id: String,
        telegram: bool,
        expected_account: Option<String>,
        direction: Option<String>,
    },
    PrepareLyricTranslation {
        id: String,
        telegram: bool,
        expected_account: Option<String>,
        #[serde(default)]
        deepl: bool,
        direction: Option<String>,
    },
    LyricTranslationResponse {
        provider: provider_policy::Translator,
        response: Value,
        count: usize,
    },
    SavedLyrics {
        id: String,
        telegram: bool,
        expected_account: Option<String>,
    },
    LyricsSourceOrder {
        first: Option<provider_policy::LyricsSource>,
        fallback: Option<provider_policy::LyricsSource>,
    },
    StreamRange {
        header: Option<String>,
        size: i64,
        #[serde(default)]
        head: bool,
    },
    PlaybackActivityHistory {
        telegram: bool,
        video: bool,
        limit: usize,
        expected_account: Option<String>,
    },
    MeasurePlaybackActivity {
        video: bool,
        previous: Option<activity::Frame>,
        frame: activity::Frame,
        count: activity::Count,
    },
    PlaybackBookmark {
        telegram: bool,
        video: bool,
        id: String,
        expected_account: Option<String>,
    },
    VideoTimeline {
        telegram: bool,
        id: String,
        expected_account: Option<String>,
    },
    StreamWindow {
        size: u64,
        offset: u64,
        available: u64,
        window_end: Option<u64>,
        #[serde(default)]
        preload: bool,
    },
    DownloadPoll {
        input: transfer::DownloadPoll,
    },
    TranslationBatches {
        provider: provider_policy::Translator,
        lengths: Vec<usize>,
    },
    MediaSources,
    TelegramSession,
    Queue {
        offset: usize,
        limit: usize,
    },
    QueueNext {
        repeat: Repeat,
        automatic: bool,
    },
    AutoMixWindow {
        duration_ms: u64,
        position_ms: u64,
    },
    AutoMixGains {
        elapsed_ms: u64,
        span_ms: u64,
    },
    QueueDestination {
        count: usize,
        selected: usize,
        step: i8,
        repeat: Repeat,
        automatic: bool,
    },
    Library {
        after: Option<String>,
        text: Option<String>,
        collection: Option<String>,
        limit: usize,
    },
    LibraryItem {
        id: String,
    },
    Job {
        id: u64,
    },
    Sync {
        after: Option<String>,
        limit: usize,
    },
    SyncCheckpointPage {
        account: String,
        device: String,
        after: Option<String>,
        limit: usize,
    },
    SyncPending {
        limit: usize,
    },
    Room {
        now_ms: i64,
    },
}

#[derive(Clone, Serialize)]
struct Event {
    sequence: u64,
    generation: u64,
    service: &'static str,
    change: Value,
}

pub struct Application {
    repository: Repository,
    generation: u64,
    account: Option<String>,
    telegram_account: Option<String>,
    desktop_mpv: Option<super::desktop_mpv::Player>,
    desktop_telegram:
        Option<std::sync::Arc<std::sync::Mutex<super::desktop_telegram::DesktopTelegram>>>,
    foreground: bool,
    durable: bool,
    queue: Queue,
    queue_edits: usize,
    preferences: Preferences,
    playback: Playback,
    playback_activity: Option<activity::Session>,
    authorization: Authorization,
    resume_telegram: bool,
    jobs: Jobs,
    room: Room,
    online_room: room::OnlineRoom,
    online_room_lease: u64,
    room_recovery: Option<room::Recovery>,
    room_channel: Option<room_channels::Enrollment>,
    worker: worker::Worker,
    sequence: u64,
    events: VecDeque<Event>,
    closed: bool,
}

impl Application {
    pub fn open(configuration: Configuration) -> Result<Self> {
        let durable = configuration.storage.is_some();
        let repository = match configuration.storage {
            Some(storage) => {
                let path = Path::new(&storage);
                if !path.is_absolute() || storage.len() > 4096 || storage.contains('\0') {
                    return Err(Error::InvalidInput);
                }
                #[cfg(unix)]
                {
                    use std::{fs::OpenOptions, io::ErrorKind, os::unix::fs::OpenOptionsExt};
                    if let Err(error) = OpenOptions::new()
                        .write(true)
                        .create_new(true)
                        .mode(0o600)
                        .open(path)
                    {
                        if error.kind() != ErrorKind::AlreadyExists {
                            return Err(Error::Storage);
                        }
                    }
                }
                Repository::open(Connection::open(path)?)?
            }
            None => Repository::open(Connection::open_in_memory()?)?,
        };
        let account = configuration.account;
        let (preferences, queue, queue_edits) = load_account(&repository, account.as_deref())?;
        Ok(Self {
            repository,
            generation: 1,
            account,
            telegram_account: None,
            desktop_mpv: None,
            desktop_telegram: None,
            foreground: true,
            durable,
            queue,
            queue_edits,
            preferences,
            playback: Playback::default(),
            playback_activity: None,
            authorization: Authorization::default(),
            resume_telegram: false,
            jobs: Jobs::default(),
            room: Room::default(),
            online_room: room::OnlineRoom::default(),
            online_room_lease: 0,
            room_recovery: None,
            room_channel: None,
            worker: worker::Worker::default(),
            sequence: 0,
            events: VecDeque::new(),
            closed: false,
        })
    }

    pub fn generation(&self) -> Result<u64> {
        if self.closed {
            Err(Error::Closed)
        } else {
            Ok(self.generation)
        }
    }

    pub fn close(&mut self) {
        self.close_desktop_telegram();
        self.desktop_mpv = None;
        // The journal remains durable if the final compatibility checkpoint fails.
        let _ = self.flush_queue();
        self.closed = true;
        self.jobs.clear();
        self.events.clear();
    }

    fn flush_queue(&mut self) -> Result<()> {
        if self.queue_edits != 0 {
            self.repository
                .checkpoint_queue(self.scope(), &self.queue)?;
            self.queue_edits = 0;
        }
        Ok(())
    }

    fn edit_queue(&mut self, edit: QueueEdit) -> Result<Option<usize>> {
        self.queue.validate_edit(&edit)?;
        if self.durable {
            match edit {
                QueueEdit::Select { index } if self.queue.selected == Some(index) => {
                    return Ok(None);
                }
                QueueEdit::Move { from, to } if from == to => return Ok(None),
                QueueEdit::Replace { ids, selected } => {
                    let queue = Queue { ids, selected };
                    if queue != self.queue {
                        self.repository.checkpoint_queue(self.scope(), &queue)?;
                        self.queue = queue;
                        self.queue_edits = 0;
                    }
                    return Ok(None);
                }
                QueueEdit::Clear => {
                    if !self.queue.ids.is_empty() {
                        let queue = Queue::default();
                        self.repository.checkpoint_queue(self.scope(), &queue)?;
                        self.queue = queue;
                        self.queue_edits = 0;
                    }
                    return Ok(None);
                }
                _ => {
                    if self.queue_edits == QUEUE_CHECKPOINT_EDITS {
                        self.flush_queue()?;
                    }
                    self.repository
                        .append_queue_edit(self.scope(), self.queue_edits + 1, &edit)?;
                    self.queue_edits += 1;
                }
            }
        }
        Ok(self.queue.apply(edit))
    }

    fn scope(&self) -> &str {
        self.account.as_deref().unwrap_or("")
    }

    pub fn command(&mut self, envelope: Envelope) -> Result<Value> {
        if self.closed {
            return Err(Error::Closed);
        }
        if envelope.generation != self.generation {
            return Err(Error::StaleGeneration);
        }
        let (service, change) = match envelope.command {
            Command::SetForeground { active } => {
                if self.foreground == active {
                    return Ok(self.state());
                }
                self.foreground = active;
                ("application", self.state())
            }
            Command::SwitchAccount { account } => {
                if self.account == account {
                    return Ok(self.state());
                }
                let (preferences, queue, queue_edits) =
                    load_account(&self.repository, account.as_deref())?;
                self.flush_queue()?;
                self.worker.reset(false);
                self.room_recovery = None;
                self.account = account;
                self.telegram_account = None;
                self.preferences = preferences;
                self.queue = queue;
                self.queue_edits = queue_edits;
                self.playback = Playback::default();
                self.invalidate_session();
                ("application", self.state())
            }
            Command::SetTelegramAccount { account } => {
                if let Some(id) = &account {
                    valid_key(id, 128)?;
                }
                self.bind_telegram_account(account, true)?;
                ("application", self.state())
            }
            Command::RecoverTelegramAccount => {
                self.bind_telegram_account(self.saved_telegram_account()?, false)?;
                ("application", self.state())
            }
            Command::BootstrapTelegramAccount {
                windows_vault,
                credentials,
            } => {
                use crate::telegram_auth::vault;
                let identity = match (windows_vault.as_deref(), credentials.as_deref()) {
                    (Some(path), None) => vault::windows_identity(path),
                    (None, Some(input)) => vault::identity(input.as_bytes()),
                    _ => return Err(Error::InvalidInput),
                };
                let (account, media) = identity.ok_or(Error::InvalidInput)?;
                self.commit_telegram_session(Some(&account), true)?;
                (
                    "application",
                    json!({"account": account, "media_cache": media, "generation": self.generation}),
                )
            }
            Command::RetireWindowsTelegramVault {
                path,
                account,
                scope,
            } => {
                if self
                    .telegram_account
                    .as_ref()
                    .is_some_and(|active| active != &account)
                {
                    return Err(Error::StaleGeneration);
                }
                crate::telegram_auth::vault::retire_windows(&path, &account, &scope)
                    .ok_or(Error::Storage)?;
                self.commit_telegram_session(None, false)?;
                ("application", self.state())
            }
            Command::PrepareTelegramSignIn { request } => {
                return request.prepare().ok_or(Error::InvalidInput);
            }
            Command::StoreWindowsTelegramVault { path, credentials } => {
                let mut credentials = credentials.into_bytes();
                let result = crate::telegram_auth::vault::write_windows(&path, &mut credentials);
                for byte in &mut credentials {
                    // The adapter receives a mutable copy and never publishes plaintext.
                    unsafe { std::ptr::write_volatile(byte, 0) };
                }
                result.ok_or(Error::Storage)?;
                return Ok(json!({"stored":true}));
            }
            Command::ForgetTelegramAccount => {
                self.commit_telegram_session(None, false)?;
                ("application", self.state())
            }
            Command::AdoptPreferences { legacy, mirror } => {
                let persisted = self
                    .repository
                    .load_document::<Option<Preferences>>(self.scope(), "preferences")?;
                if let Some(legacy) = legacy {
                    legacy.validate()?;
                    let same_mirror =
                        mirror.as_deref() == Some(preference_mirror(&legacy)?.as_str());
                    if (persisted.is_none() || !same_mirror) && legacy != self.preferences {
                        self.repository
                            .save_document(self.scope(), "preferences", &legacy)?;
                        self.preferences = legacy;
                        let change = json!(self.preferences);
                        self.emit("preferences", change);
                    }
                }
                return Ok(json!(self.preferences));
            }
            Command::RegisterMediaSource {
                scope,
                path,
                legacy_stamp,
                updated,
            } => {
                valid_key(&scope, 64)?;
                if path.len() > 4096 || !Path::new(&path).is_absolute() || path.contains('\0') {
                    return Err(Error::InvalidInput);
                }
                let source = repository::MediaSource { path, legacy_stamp };
                let changed =
                    self.repository
                        .register_media_source(&self.media_scope(), &scope, &source)?;
                let change = json!({"scope":scope,"legacy_stamp":legacy_stamp});
                if !changed && !updated {
                    return Ok(change);
                }
                ("library", change)
            }
            Command::RestorePreferenceBackup { text } => {
                let (preferences, imported) = backup::import(&self.preferences, &text)?;
                if preferences != self.preferences {
                    let point = backup::RestorePoint {
                        before: self.preferences.clone(),
                        after: preferences.clone(),
                    };
                    self.repository.write_preference_restore(
                        self.scope(),
                        &preferences,
                        Some(&point),
                    )?;
                    self.preferences = preferences;
                    self.emit("preferences", json!(self.preferences));
                }
                return Ok(json!({"imported":imported}));
            }
            Command::UndoPreferenceRestore => {
                let point: Option<backup::RestorePoint> = self
                    .repository
                    .load_document(self.scope(), "preference_restore_point")?;
                let Some(point) = point else {
                    return Ok(json!({"undone":0}));
                };
                let (preferences, undone) = point.undo(&self.preferences)?;
                self.repository
                    .write_preference_restore(self.scope(), &preferences, None)?;
                self.preferences = preferences;
                self.emit("preferences", json!(self.preferences));
                return Ok(json!({"undone":undone}));
            }
            Command::SetAndroidDownload {
                expected_account,
                download,
            } => {
                let (scope, _) = self.bookmark_scope(true, false, Some(&expected_account))?;
                if let Some(download) = &download {
                    download.validate()?;
                }
                self.repository
                    .save_document(&scope, "android_download", &download)?;
                return Ok(json!({}));
            }
            Command::SaveTelegramVideoProgress {
                expected_account,
                samples,
            } => {
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                return activity::save_video_progress(&self.repository.db, &scope, samples);
            }
            Command::ImportMusicCollections {
                root,
                expected_account,
                text,
            } => {
                let path = self.music_collection_repository(root, &expected_account)?;
                let collections = backup::import_collections(&text)?;
                return crate::music_repository::collections::merge_portable(&path, collections)
                    .map_err(collection_backup_error);
            }
            Command::UndoMusicCollectionsImport {
                root,
                expected_account,
            } => {
                let path = self.music_collection_repository(root, &expected_account)?;
                return crate::music_repository::collections::undo_portable(&path)
                    .map_err(collection_backup_error);
            }
            Command::ImportVideoHistory {
                text,
                expected_account,
            } => {
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                return activity::import_video(
                    &self.repository.db,
                    &scope,
                    backup::video_history(&text)?,
                );
            }
            Command::UndoVideoHistoryImport { expected_account } => {
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                return activity::undo_video_import(&self.repository.db, &scope);
            }
            Command::SetAudioProfile { profile } => {
                let plan = profile.options()?;
                self.repository
                    .save_document(self.scope(), "audio_profile", &profile)?;
                if let Some(player) = &mut self.desktop_mpv {
                    player.audio_profile(&plan)?;
                }
                ("audio", plan)
            }
            Command::ClaimAutomaticMetadata {
                id,
                telegram,
                expected_account,
                now_ms,
            } => {
                valid_key(&id, 512)?;
                if now_ms <= 0 {
                    return Err(Error::InvalidInput);
                }
                let (scope, _) =
                    self.bookmark_scope(telegram, true, expected_account.as_deref())?;
                let key = format!("metadata_attempt:{id}");
                let previous = self.repository.load_document::<i64>(&scope, &key)?;
                let claim = now_ms < previous || now_ms.saturating_sub(previous) >= 600_000;
                if claim {
                    self.repository.save_document(&scope, &key, &now_ms)?;
                }
                return Ok(json!({"claimed":claim}));
            }
            Command::SetWindowsTmdbToken {
                path,
                token,
                expected_worker,
            } => {
                if let Some(owner) = expected_worker.as_deref() {
                    if self.worker.account() != Some(owner) {
                        return Err(Error::StaleGeneration);
                    }
                    if token.is_none()
                        && crate::telegram_auth::vault::read_private_document(&path)
                            .as_ref()
                            .and_then(|record| record["owner"].as_str())
                            != Some(owner)
                    {
                        return Ok(json!({}));
                    }
                }
                if token
                    .as_deref()
                    .is_some_and(|token| !metadata_provider::valid_token(token))
                {
                    return Err(Error::InvalidInput);
                }
                let mut bytes =
                    encode(&json!({"token":token,"owner":expected_worker}))?.into_bytes();
                let result = crate::telegram_auth::vault::write_private_document(&path, &mut bytes);
                bytes.fill(0);
                result.ok_or(Error::Storage)?;
                return Ok(json!({}));
            }
            Command::SetMediaMetadata {
                id,
                telegram,
                video,
                expected_account,
                record,
                only_missing,
            } => {
                valid_key(&id, 512)?;
                if let Some(record) = &record {
                    record.validate()?;
                }
                let (scope, _) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let key = format!("metadata:{video}:{id}");
                if only_missing {
                    if !video
                        || record
                            .as_ref()
                            .is_none_or(|record| record.tmdb_id.is_none())
                    {
                        return Err(Error::InvalidInput);
                    }
                    let existing = self.media_metadata(&scope, &key, telegram, video, &id)?;
                    if existing.is_some() {
                        return Ok(json!({"changed":false}));
                    }
                }
                let tx = self.repository.db.unchecked_transaction()?;
                let encoded = encode(&record)?;
                if !telegram
                    && !only_missing
                    && let Some(digest) =
                        backup::local_identity(&self.repository, self.scope(), &id, video)?
                    && let Some((owner, device)) = self.worker.identity()
                {
                    replica::stage_content(
                        &tx,
                        owner,
                        device,
                        replica::LOCAL_METADATA_KIND,
                        &format!("{video}:{digest}"),
                        record.as_ref().map(|_| encoded.as_bytes()),
                    )?;
                }
                tx.execute(
                    "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                    rusqlite::params![scope, key, encoded],
                )?;
                tx.commit()?;
                ("metadata", json!({"id":id,"changed":true}))
            }
            Command::EvictMediaCache {
                telegram,
                video,
                expected_account,
                selections,
            } => {
                let removed =
                    self.evict_cache(telegram, video, expected_account.as_deref(), selections)?;
                ("media_cache", removed)
            }
            Command::SetProviderArtwork {
                id,
                telegram,
                video,
                expected_account,
                tmdb_id,
                data,
                poster_url,
            } => {
                valid_key(&id, 512)?;
                let (scope, _) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let record = self.media_metadata(
                    &scope,
                    &format!("metadata:{video}:{id}"),
                    telegram,
                    video,
                    &id,
                )?;
                if record.as_ref().and_then(|record| record.tmdb_id) != Some(tmdb_id)
                    || poster_url.as_deref().is_some_and(|expected| {
                        record
                            .as_ref()
                            .and_then(metadata_provider::Record::poster_url)
                            .as_deref()
                            != Some(expected)
                    })
                {
                    return Err(Error::StaleGeneration);
                }
                let value = artwork::parse(data)?;
                let address = record
                    .as_ref()
                    .and_then(metadata_provider::Record::poster_url);
                let tx = self.repository.db.unchecked_transaction()?;
                for (key, body) in [
                    (
                        format!("provider_artwork:{video}:{id}"),
                        encode(&(tmdb_id, value))?,
                    ),
                    (
                        format!("provider_artwork_url:{video}:{id}"),
                        encode(&address)?,
                    ),
                ] {
                    tx.execute(
                        "INSERT INTO app_document VALUES(?1,?2,?3)
                        ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
                        rusqlite::params![scope, key, body],
                    )?;
                }
                tx.commit()?;
                ("artwork", json!({"id":id,"changed":true}))
            }
            Command::SetArtwork {
                id,
                telegram,
                video,
                expected_account,
                data,
            } => {
                valid_key(&id, 512)?;
                let (scope, _) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let identity = self.artwork_identity(telegram, video, &id)?;
                let kind = if video {
                    "videoArtwork"
                } else {
                    "mediaArtwork"
                };
                self.set_artwork(
                    &scope,
                    &format!("artwork:{video}:{id}"),
                    kind,
                    identity,
                    data,
                )?;
                ("artwork", json!({"id":id,"changed":true}))
            }
            Command::SetPlaylistArtwork {
                name,
                expected_account,
                data,
            } => {
                valid_key(&name, 60)?;
                let (scope, _) = self.bookmark_scope(true, false, Some(&expected_account))?;
                let identity = self
                    .worker
                    .account()
                    .map(|account| Replica::playlist_identity(&self.repository.db, account, &name))
                    .transpose()?;
                self.set_artwork(
                    &scope,
                    &format!("playlist_artwork:{name}"),
                    "playlistArtwork",
                    identity,
                    data,
                )?;
                ("artwork", json!({"playlist":name,"changed":true}))
            }
            Command::SetPreferences { preferences } => {
                preferences.validate()?;
                if preferences == self.preferences {
                    return Ok(json!(self.preferences));
                }
                self.repository
                    .save_document(self.scope(), "preferences", &preferences)?;
                self.preferences = preferences;
                ("preferences", json!(self.preferences))
            }
            Command::SaveLyricTranslation {
                id,
                telegram,
                expected_account,
                revision,
                direction,
                lines,
            } => {
                let (scope, stored) =
                    self.saved_lyric_record(&id, telegram, expected_account.as_deref())?;
                let mut stored = stored.ok_or(Error::NotFound)?;
                if !repository::valid_direction(&direction) {
                    return Err(Error::InvalidInput);
                }
                if revision != stored.revision() {
                    return Err(Error::StaleGeneration);
                }
                let direction = repository::translation_direction(&direction);
                let document = stored.display(direction).ok_or(Error::InvalidInput)?;
                let count = document["plain"]
                    .as_str()
                    .map_or_else(
                        || document["lines"].as_array().map_or(0, Vec::len),
                        |text| text.lines().count(),
                    )
                    .min(500);
                if lines.len() != count
                    || !lines.iter().any(|line| !line.trim().is_empty())
                    || lines
                        .iter()
                        .any(|line| line.len() > 8192 || line.contains(['\r', '\n']))
                    || lines.iter().map(String::len).sum::<usize>() > crate::lyrics::MAX_INPUT
                {
                    return Err(Error::InvalidInput);
                }
                let mut result = LyricTranslation {
                    direction: direction.to_owned(),
                    lines,
                };
                if let Some(index) = stored
                    .translations
                    .iter()
                    .position(|saved| saved.direction == direction)
                {
                    let previous = stored.translations.remove(index);
                    for (replacement, old) in result.lines.iter_mut().zip(previous.lines) {
                        if !old.is_empty() {
                            *replacement = old;
                        }
                    }
                }
                if result.lines.iter().map(String::len).sum::<usize>() > crate::lyrics::MAX_INPUT {
                    return Err(Error::Limit);
                }
                const TRANSLATION_DIRECTIONS: usize = 4;
                if stored.translations.len() >= TRANSLATION_DIRECTIONS {
                    stored.translations.remove(0);
                }
                stored.translations.push(result);
                self.repository
                    .save_document(&scope, &format!("lyrics:{id}"), &stored)?;
                return stored.display(direction).ok_or(Error::Storage);
            }
            Command::InstallSyncedLyrics {
                id,
                expected_account,
                text,
                portable_revision,
            } => {
                let (scope, stored) =
                    self.saved_lyric_record(&id, true, Some(&expected_account))?;
                if let Some(stored) = &stored
                    && (stored.portable_revision.is_none()
                        || stored.portable_revision == portable_revision)
                {
                    return stored
                        .display(self.preferences.translation().0)
                        .ok_or(Error::Storage);
                }
                if let Some(revision) = &portable_revision {
                    let account = self.worker.account().ok_or(Error::InvalidTransition)?;
                    let current = replica::portable_content(
                        &self.repository.db,
                        account,
                        "lyrics",
                        &id,
                        2 * 1024 * 1024,
                    )?
                    .ok_or(Error::StaleGeneration)?;
                    if worker::id(&current)? != *revision {
                        return Err(Error::StaleGeneration);
                    }
                }
                if text.len() > 2 * 1024 * 1024
                    || self
                        .repository
                        .load_document::<bool>(&scope, &format!("lyrics_sync_disabled:{id}"))?
                {
                    return Ok(json!({"found":false}));
                }
                let payload: Value = decode(&text)?;
                let lyrics = crate::lyrics::portable_lrc(&payload).ok_or(Error::InvalidInput)?;
                let mut result = SavedLyrics {
                    text: lyrics,
                    qrc: false,
                    translations: Vec::new(),
                    portable_revision,
                };
                if let Some(saved) = stored.filter(|saved| saved.text == result.text && !saved.qrc)
                {
                    result.translations = saved.translations;
                }
                let stored = result;
                let display = stored
                    .display(self.preferences.translation().0)
                    .ok_or(Error::InvalidInput)?;
                self.repository
                    .save_document(&scope, &format!("lyrics:{id}"), &stored)?;
                return Ok(display);
            }
            Command::SaveLyrics {
                id,
                telegram,
                expected_account,
                text,
                qrc,
                publish,
            } => {
                valid_key(&id, 512)?;
                let (scope, _) =
                    self.bookmark_scope(telegram, false, expected_account.as_deref())?;
                let key = format!("lyrics:{id}");
                if let Some(text) = text {
                    let previous: Option<SavedLyrics> =
                        self.repository.load_document(&scope, &key)?;
                    let stored = if let Some(mut previous) =
                        previous.filter(|saved| saved.text == text && saved.qrc == qrc)
                    {
                        if publish {
                            previous.portable_revision = None;
                        }
                        previous
                    } else {
                        SavedLyrics {
                            text,
                            qrc,
                            translations: Vec::new(),
                            portable_revision: None,
                        }
                    };
                    let display = stored
                        .display(self.preferences.translation().0)
                        .ok_or(Error::InvalidInput)?;
                    if publish
                        && telegram
                        && backup::telegram_message_id(&id)
                        && let Some((account, device)) = self.worker.identity()
                    {
                        let tx = self.repository.db.unchecked_transaction()?;
                        tx.execute(
                            "INSERT INTO app_document VALUES(?1,?2,?3)
                            ON CONFLICT(account,service) DO UPDATE SET body=excluded.body",
                            rusqlite::params![scope, key, encode(&stored)?],
                        )?;
                        replica::stage_lyrics(&tx, account, device, &id, &display)?;
                        tx.commit()?;
                    } else if publish && !telegram {
                        let tx = self.repository.db.unchecked_transaction()?;
                        self.save_local_lyric_edit(
                            &tx,
                            &scope,
                            &id,
                            Some((&stored.text, stored.qrc)),
                        )?;
                        tx.execute(
                            "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                            rusqlite::params![scope, key, encode(&stored)?],
                        )?;
                        tx.commit()?;
                    } else {
                        self.repository.save_document(&scope, &key, &stored)?;
                    }
                    return Ok(display);
                }
                let tx = self.repository.db.unchecked_transaction()?;
                tx.execute(
                    "DELETE FROM app_document WHERE account=?1 AND service=?2",
                    rusqlite::params![scope, key],
                )?;
                if telegram {
                    tx.execute(
                        "INSERT OR REPLACE INTO app_document VALUES(?1,?2,'true')",
                        rusqlite::params![scope, format!("lyrics_sync_disabled:{id}")],
                    )?;
                } else {
                    self.save_local_lyric_edit(&tx, &scope, &id, None)?;
                }
                tx.commit()?;
                return Ok(json!({"found":false}));
            }
            Command::SetRepeat { repeat } => {
                let mut preferences = self.preferences.clone();
                preferences.repeat = repeat;
                if preferences == self.preferences {
                    return Ok(json!(self.preferences));
                }
                self.repository
                    .save_document(self.scope(), "preferences", &preferences)?;
                self.preferences = preferences;
                ("preferences", json!(self.preferences))
            }
            Command::SetVideoChannelPreference {
                id,
                expected_account,
                key,
                value,
            } => {
                if !backup::telegram_message_id(&id)
                    || !backup::valid_channel_preference(&key, &value)
                {
                    return Err(Error::InvalidInput);
                }
                let chat = id.split_once(':').ok_or(Error::InvalidInput)?.0;
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                let mut current = backup::channel_preferences(
                    &self.repository,
                    &scope,
                    chat,
                    self.worker.account(),
                )?;
                current.insert(key, value);
                let service = "flutter_backup:video:channelSettings";
                let mut all: serde_json::Map<String, Value> =
                    self.repository.load_document(&scope, service)?;
                all.insert(chat.into(), json!(current));
                let tx = self.repository.db.unchecked_transaction()?;
                if let Some((owner, device)) = self.worker.identity() {
                    replica::stage_channel_preferences(&tx, owner, device, chat, json!(current))?;
                }
                tx.execute(
                    "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                    rusqlite::params![scope, service, encode(&all)?],
                )?;
                tx.commit()?;
                return Ok(json!(current));
            }
            Command::SetVideoSeasonPin {
                id,
                expected_account,
                season,
            } => {
                if !backup::telegram_message_id(&id)
                    || season.is_some_and(|season| !(1..=999).contains(&season))
                {
                    return Err(Error::InvalidInput);
                }
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                let service = format!("video_season_pin:{id}");
                let chat = id
                    .split_once(':')
                    .and_then(|(chat, _)| chat.parse().ok())
                    .ok_or(Error::InvalidInput)?;
                let pins = self.video_season_pins(&scope, chat)?;
                if season.is_some() && pins.len() >= 4096 && !pins.contains_key(&id) {
                    return Err(Error::Limit);
                }
                let tx = self.repository.db.unchecked_transaction()?;
                let number = season.unwrap_or(0);
                tx.execute(
                    "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                    rusqlite::params![scope, service, encode(&number)?],
                )?;
                if let Some((owner, device)) = self.worker.identity() {
                    replica::stage_season_pin(&tx, owner, device, &id, number, false)?;
                }
                tx.commit()?;
                return Ok(json!({"season":season}));
            }
            Command::SetVisualizerPreference { key, value } => {
                if !replica::visualizer_value(&key, &value) {
                    return Err(Error::InvalidInput);
                }
                let service = "flutter_backup:_musicVisualizer";
                let mut saved: serde_json::Map<String, Value> =
                    self.repository.load_document(self.scope(), service)?;
                saved.insert(key.clone(), value.clone());
                let tx = self.repository.db.unchecked_transaction()?;
                if let Some((account, device)) = self.worker.identity() {
                    replica::stage_visualizer(&tx, account, device, &key, value)?;
                }
                tx.execute(
                    "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                    rusqlite::params![self.scope(), service, encode(&saved)?],
                )?;
                tx.commit()?;
                return self.visualizer_settings();
            }
            Command::AdjustSubtitleStyle {
                key,
                value,
                relative,
            } => {
                let (default, min, max) = match key.as_str() {
                    "sub-scale" | "secondary-sub-scale" => (1.0, 0.4, 2.5),
                    "sub-delay" | "secondary-sub-delay" => (0.0, -8.0, 8.0),
                    "sub-pos" => (100.0, 0.0, 100.0),
                    "secondary-sub-pos" => (0.0, 0.0, 100.0),
                    _ => return Err(Error::InvalidInput),
                };
                if !value.is_finite() {
                    return Err(Error::InvalidInput);
                }
                let style = backup::subtitle_style(
                    &self.repository,
                    &self.media_scope(),
                    self.scope(),
                    self.worker.account(),
                )?;
                let old = style
                    .get(&key)
                    .and_then(Value::as_str)
                    .and_then(|text| text.parse().ok())
                    .unwrap_or(default);
                let adjusted = if relative { old + value } else { value };
                let text = format!("{:.3}", adjusted.clamp(min, max));
                let value = json!(text);
                let mut saved: serde_json::Map<String, Value> = self
                    .repository
                    .load_document(self.scope(), "flutter_backup:video:subtitleStyle")?;
                saved.insert(key.clone(), value.clone());
                let tx = self.repository.db.unchecked_transaction()?;
                if let Some((account, device)) = self.worker.identity() {
                    replica::stage_subtitle_style(&tx, account, device, &key, value.clone())?;
                }
                tx.execute("INSERT OR REPLACE INTO app_document VALUES(?1,'flutter_backup:video:subtitleStyle',?2)",
                    rusqlite::params![self.scope(),encode(&saved)?])?;
                tx.commit()?;
                return Ok(json!({(key):value}));
            }
            Command::SetVideoOrientation {
                id,
                expected_account,
                orientation,
            } => {
                if !matches!(
                    orientation.as_str(),
                    "free"
                        | "video"
                        | "portrait"
                        | "landscape"
                        | "reversePortrait"
                        | "reverseLandscape"
                        | "sensorPortrait"
                        | "sensorLandscape"
                ) {
                    return Err(Error::InvalidInput);
                }
                let telegram = expected_account.is_some();
                let (scope, _) =
                    self.bookmark_scope(telegram, true, expected_account.as_deref())?;
                let id = if telegram && backup::telegram_message_id(&id) {
                    format!("telegram:{id}")
                } else if !telegram
                    && let Some(digest) = id
                        .strip_prefix("device:")
                        .filter(|hash| backup::fingerprint(hash))
                {
                    format!("file:{digest}")
                } else {
                    return Err(Error::InvalidInput);
                };
                let service = "flutter_backup:video:orientations";
                let previous: Value = self.repository.load_document(&scope, service)?;
                let mut saved = previous.as_object().cloned().unwrap_or_default();
                let value = json!(orientation);
                if saved.len() >= 10_000 && !saved.contains_key(&id) {
                    return Err(Error::Limit);
                }
                saved.insert(id.clone(), value.clone());
                let tx = self.repository.db.unchecked_transaction()?;
                if telegram && let Some((owner, device)) = self.worker.identity() {
                    replica::stage_explicit(
                        &tx,
                        owner,
                        device,
                        vec![replica::Field {
                            path: vec!["videoRecord".into(), "orientations".into(), id],
                            value,
                        }],
                        false,
                    )?;
                }
                tx.execute(
                    "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                    rusqlite::params![scope, service, encode(&saved)?],
                )?;
                tx.commit()?;
                return Ok(json!({}));
            }
            Command::SetVideoTools { settings } => {
                let view = settings.view()?;
                self.repository
                    .save_document(self.scope(), "local_video_tools", &settings)?;
                return Ok(view);
            }
            Command::SetVideoPresentation { key, slot, value } => {
                let reset = key == "controlLayouts"
                    && slot
                        .as_deref()
                        .is_some_and(|zone| backup::VIDEO_ZONES.contains(&zone))
                    && value.is_null();
                if !reset && !backup::valid_presentation(&key, slot.as_deref(), &value) {
                    return Err(Error::InvalidInput);
                }
                let service = format!("flutter_backup:video:{key}");
                let stored: Value = if let Some(slot) = &slot {
                    let mut saved: serde_json::Map<String, Value> =
                        self.repository.load_document(self.scope(), &service)?;
                    saved.insert(slot.clone(), value.clone());
                    Value::Object(saved)
                } else {
                    value.clone()
                };
                let tx = self.repository.db.unchecked_transaction()?;
                if let Some((owner, device)) = self.worker.identity() {
                    let path = if let Some(slot) = slot {
                        vec!["videoRecord".into(), key, slot]
                    } else {
                        vec!["videoSetting".into(), key]
                    };
                    let field = replica::Field { path, value };
                    if reset {
                        replica::stage_deleted_field(&tx, owner, device, field)?;
                    } else {
                        replica::stage_explicit(&tx, owner, device, vec![field], false)?;
                    }
                }
                tx.execute(
                    "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                    rusqlite::params![self.scope(), service, encode(&stored)?],
                )?;
                tx.commit()?;
                return self.video_presentation(self.scope());
            }
            Command::SetLibraryOrder { video, sort } => {
                let mut preferences = self.preferences.clone();
                if video {
                    if sort == repository::LibrarySort::MostPlayed {
                        return Err(Error::InvalidInput);
                    }
                    preferences.video_library_sort = sort;
                } else {
                    preferences.library_sort = sort;
                }
                self.repository
                    .save_document(self.scope(), "preferences", &preferences)?;
                self.preferences = preferences;
                ("preferences", json!(self.preferences))
            }
            Command::SetVideoBehavior {
                start_in_video,
                speed,
                autoplay,
                auto_advance,
                pitch_correction,
                seek_seconds,
                auto_skip,
            } => {
                let mut preferences = self.preferences.clone();
                if let Some(value) = start_in_video {
                    preferences.set_start_in_video(value);
                }
                if let Some(value) = speed {
                    preferences.video_speed = value;
                }
                if let Some(value) = autoplay {
                    preferences.video_autoplay = value;
                }
                if let Some(value) = auto_advance {
                    preferences.video_auto_advance = value;
                }
                if let Some(value) = pitch_correction {
                    preferences.video_pitch_correction = value;
                }
                if let Some(value) = seek_seconds {
                    preferences.video_seek_seconds = value;
                }
                if let Some(value) = auto_skip {
                    preferences.video_auto_skip = value;
                }
                preferences.validate()?;
                self.repository
                    .save_document(self.scope(), "preferences", &preferences)?;
                self.preferences = preferences;
                ("preferences", json!(self.preferences))
            }
            Command::SetAutoMix { enabled } => {
                let mut preferences = self.preferences.clone();
                preferences.auto_mix = enabled;
                self.repository
                    .save_document(self.scope(), "preferences", &preferences)?;
                self.preferences = preferences;
                if !enabled && let Some(player) = &mut self.desktop_mpv {
                    let _ = player.handle(super::desktop_mpv::Request::CancelMix, None);
                }
                ("preferences", json!(self.preferences))
            }
            Command::SetVolume { volume } => {
                if !volume.is_finite() {
                    return Err(Error::InvalidInput);
                }
                let mut preferences = self.preferences.clone();
                preferences.volume = volume.clamp(0.0, 100.0);
                if preferences == self.preferences {
                    return Ok(json!(self.preferences));
                }
                self.repository
                    .save_document(self.scope(), "preferences", &preferences)?;
                self.preferences = preferences;
                ("preferences", json!(self.preferences))
            }
            Command::AdvanceQueue { automatic } => {
                let Some(index) = self.queue.next(self.preferences.repeat, automatic) else {
                    return Ok(json!({"selected":null}));
                };
                self.edit_queue(QueueEdit::Select { index })?;
                (
                    "queue",
                    json!({"count":self.queue.ids.len(),"selected":index,"id":self.queue.ids[index]}),
                )
            }
            Command::EditQueue { edit } => {
                let inserted = self.edit_queue(edit)?;
                (
                    "queue",
                    json!({"count":self.queue.ids.len(), "selected":self.queue.selected, "inserted":inserted}),
                )
            }
            Command::SetWatched {
                id,
                telegram,
                expected_account,
                watched,
            } => {
                valid_key(&id, 512)?;
                let (scope, _) =
                    self.bookmark_scope(telegram, true, expected_account.as_deref())?;
                let identity = self.artwork_identity(telegram, true, &id)?;
                let tx = self.repository.db.unchecked_transaction()?;
                if watched {
                    tx.execute(
                        "INSERT OR IGNORE INTO native_video_watched VALUES(?1,?2,?3)",
                        rusqlite::params![scope, telegram, id],
                    )?;
                } else {
                    tx.execute(
                        "DELETE FROM native_video_watched WHERE scope=?1 AND telegram=?2 AND id=?3",
                        rusqlite::params![scope, telegram, id],
                    )?;
                }
                tx.execute(
                    "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                    rusqlite::params![scope, format!("watched_override:{id}"), encode(&watched)?],
                )?;
                if let (Some(identity), Some((account, device))) =
                    (identity, self.worker.identity())
                {
                    replica::stage_watched(&tx, account, device, telegram, identity, watched)?;
                }
                tx.commit()?;
                ("activity", json!({"id":id,"watched":watched}))
            }
            Command::SavePortableQueue {
                expected_account,
                queue,
            } => {
                self.save_portable_queue(&expected_account, queue)?;
                return Ok(json!({}));
            }
            Command::ApplyPortableSettings {
                expected_account,
                expected_worker,
                cursor,
                records,
            } => {
                let (scope, _) = self.bookmark_scope(true, false, Some(&expected_account))?;
                if self.worker.account() != Some(expected_worker.as_str())
                    || cursor != Replica::native_cursor(&self.repository.db, &expected_worker)?
                {
                    return Err(Error::StaleGeneration);
                }
                let projection = portable_queue::project(records)?;
                self.repository.save_document(
                    &scope,
                    &format!("portable_settings:{expected_worker}"),
                    &json!({"cursor":cursor,"fields":projection["settings"]}),
                )?;
                return Ok(json!({}));
            }
            Command::RecordPlaybackSamples {
                batch,
                expected_account,
                samples,
            } => {
                let telegram = expected_account.is_some();
                if samples
                    .iter()
                    .any(|sample| sample.media.telegram != telegram)
                {
                    return Err(Error::InvalidInput);
                }
                let (scope, _) =
                    self.bookmark_scope(telegram, false, expected_account.as_deref())?;
                return activity::record_samples(&self.repository.db, &scope, &batch, &samples);
            }
            Command::RecordPlaybackActivity { input } => {
                let (scope, _) = self.bookmark_scope(
                    input.media.telegram,
                    input.media.video,
                    input.expected_account.as_deref(),
                )?;
                return activity::record(
                    &self.repository.db,
                    &mut self.playback_activity,
                    scope,
                    input,
                );
            }
            Command::BindLocalMedia {
                id,
                path,
                fd,
                start,
                length,
                digest,
            } => {
                let Some(key) = id
                    .strip_prefix("device:")
                    .filter(|key| backup::fingerprint(key))
                else {
                    return Err(Error::InvalidInput);
                };
                let digest = match (path, fd, digest) {
                    (None, None, Some(digest))
                        if backup::fingerprint(&digest) && start == 0 && length.is_none() =>
                    {
                        digest
                    }
                    (Some(path), None, None)
                        if path.is_absolute() && start == 0 && length.is_none() =>
                    {
                        if !std::fs::metadata(&path).is_ok_and(|entry| entry.is_file()) {
                            return Err(Error::InvalidInput);
                        }
                        let file = std::fs::File::open(path).map_err(|_| Error::Storage)?;
                        backup::media_fingerprint(file, start, length)?
                    }
                    (None, Some(fd), None) => {
                        let file =
                            crate::device_index::document_file(fd).ok_or(Error::InvalidInput)?;
                        backup::media_fingerprint(file, start, length)?
                    }
                    _ => return Err(Error::InvalidInput),
                };
                let service = format!("local_media_identity:device:{key}");
                let old: Option<String> = self.repository.load_document(self.scope(), &service)?;
                if old.as_deref() != Some(digest.as_str()) {
                    self.repository
                        .save_document(self.scope(), &service, &digest)?;
                }
                return Ok(json!({"linked":true}));
            }
            Command::SavePlaybackBookmark {
                telegram,
                video,
                expected_account,
                bookmark,
            } => {
                valid_key(&bookmark.id, 512)?;
                if bookmark.position_ms > 31_536_000_000 || bookmark.duration_ms > 31_536_000_000 {
                    return Err(Error::InvalidInput);
                }
                let (scope, key) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let position = bookmark.resume_position(video);
                let portable = self.portable_playback(telegram, video, &bookmark.id)?;
                if let (Some((kind, identity)), Some((account, device))) =
                    (portable, self.worker.identity())
                {
                    let previous: Option<PlaybackBookmark> = if video {
                        self.repository
                            .load_document(&scope, &format!("video_position:{}", bookmark.id))?
                    } else {
                        self.repository.load_document(&scope, key)?
                    };
                    let tx = self.repository.db.unchecked_transaction()?;
                    if previous.as_ref().is_none_or(|old| {
                        old.id != bookmark.id || old.resume_position(video) != position
                    }) {
                        replica::stage_playback_position(
                            &tx, account, device, kind, identity, position,
                        )?;
                    }
                    Repository::write_playback_bookmark(&tx, &scope, key, &bookmark, video)?;
                    tx.commit()?;
                } else if video {
                    self.repository
                        .save_video_bookmark(&scope, key, &bookmark)?;
                } else {
                    self.repository.save_document(&scope, key, &bookmark)?;
                }
                return Ok(json!({"position_ms":position}));
            }
            Command::PlaybackFeedback { playback } => {
                if playback.revision < self.playback.revision {
                    return Err(Error::StaleGeneration);
                }
                self.playback = playback;
                ("playback", json!(self.playback))
            }
            Command::LibraryApply { delta } => {
                let count = self.repository.apply(self.scope(), delta)?;
                ("library", json!({"changed":count}))
            }
            Command::TelegramResume { enabled } => {
                self.set_telegram_resume(enabled)?;
                ("telegram", self.telegram_session())
            }
            Command::DesktopSavedLibrary {
                root,
                account,
                request,
            } => {
                if !root.is_absolute() {
                    return Err(Error::InvalidInput);
                }
                let selected = self
                    .saved_telegram_account()?
                    .filter(|id| id.len() == 64 && id.bytes().all(|byte| byte.is_ascii_hexdigit()));
                if account.is_some() && account != selected {
                    return Err(Error::StaleGeneration);
                }
                let mut request = request;
                let plays = if request["video"] == false
                    && matches!(request["op"].as_str(), Some("page" | "capture"))
                    && (request["sort"] == "mostPlayed"
                        || request.get("sort").is_none()
                            && self.preferences.library_sort == repository::LibrarySort::MostPlayed)
                {
                    selected
                        .as_deref()
                        .map(|account| self.saved_play_counts(account))
                        .transpose()?
                        .unwrap_or_else(|| json!({}))
                } else {
                    json!({})
                };
                if request["video"] == true && request["sort"] == "mostPlayed" {
                    request["sort"] = json!("title");
                }
                return crate::offline_index::desktop_saved(
                    &root,
                    selected.as_deref(),
                    account.is_some(),
                    request,
                    json!(self.preferences.library_sort),
                    json!(self.preferences.video_library_sort),
                    plays,
                );
            }
            Command::DesktopMpv { request } => {
                use super::desktop_mpv::{Player, Request};
                if let Request::Open { library } = request {
                    if self.desktop_mpv.is_none() {
                        if !library.is_absolute() || !library.is_file() {
                            return Err(Error::NotFound);
                        }
                        let mut player = Player::open(&library)?;
                        let plan = self
                            .repository
                            .load_document::<audio::Profile>(self.scope(), "audio_profile")?
                            .options()?;
                        if plan["enabled"] == true {
                            player.audio_profile(&plan)?;
                        }
                        self.desktop_mpv = Some(player);
                    }
                    return Ok(json!({}));
                }
                let player = self.desktop_mpv.as_mut().ok_or(Error::InvalidTransition)?;
                let stream = if let Request::Load { source, .. } = &request
                    && let Some(telegram) = &self.desktop_telegram
                    && telegram
                        .lock()
                        .map_err(|_| Error::Closed)?
                        .owns_stream(source)
                {
                    Some(source.clone())
                } else {
                    None
                };
                if let Request::StepStream { step } = request {
                    if !player.has_remote_stream() {
                        return Err(Error::InvalidTransition);
                    }
                    let telegram = self
                        .desktop_telegram
                        .as_ref()
                        .ok_or(Error::InvalidTransition)?;
                    let mut broker = telegram.lock().map_err(|_| Error::Closed)?;
                    let planned = broker.step_stream(step, self.preferences.repeat)?;
                    drop(broker);
                    if planned {
                        let _ = player.handle(Request::CancelMix, None);
                    }
                    return Ok(json!({"accepted":planned}));
                }
                if let Request::SelectVideoQueue { ticket, index } = request {
                    if !player.has_remote_stream() {
                        return Err(Error::InvalidTransition);
                    }
                    let telegram = self
                        .desktop_telegram
                        .as_ref()
                        .ok_or(Error::InvalidTransition)?;
                    let planned = telegram
                        .lock()
                        .map_err(|_| Error::Closed)?
                        .select_video_queue(ticket, index)?;
                    if planned {
                        let _ = player.handle(Request::CancelMix, None);
                    }
                    return Ok(json!({"accepted":planned}));
                }
                let polling = matches!(request, Request::Poll);
                let remote = player.has_remote_stream();
                let mixable = player.mixes_remote();
                let playback_scope = telegram_scope(
                    self.account.as_deref().unwrap_or(""),
                    self.telegram_account.as_deref().unwrap_or(""),
                );
                let mut result = player.handle(request, stream.as_deref())?;
                let mut queue_change = None;
                let mut prepare = None;
                if polling
                    && remote
                    && let Some(telegram) = &self.desktop_telegram
                {
                    let mut broker = telegram.lock().map_err(|_| Error::Closed)?;
                    let video = broker.video_stream_queue();
                    if video
                        && result["outcome"] == "ended"
                        && !self.preferences.video_auto_advance
                        && !broker.manual_step()
                    {
                        broker.finish_stream_queue();
                    }
                    if let Some(key) = result["mixed"].as_str() {
                        if let Some(media) = broker.adopt_mix(key) {
                            result["stream_transition"] = media;
                            result
                                .as_object_mut()
                                .ok_or(Error::Storage)?
                                .remove("mixed");
                        }
                    } else if broker.waiting_for_next(result["outcome"] == "ended") {
                        let manual = broker.manual_step();
                        if !manual
                            && self.preferences.repeat == Repeat::One
                            && let Some(url) = broker.replay_stream()
                        {
                            drop(broker);
                            if video {
                                player.advance_video_stream(
                                    &url,
                                    0,
                                    self.preferences.video_speed,
                                    self.preferences.video_pitch_correction,
                                    false,
                                )?;
                            } else {
                                player.advance_stream(&url)?;
                            }
                            result = player.handle(Request::Poll, None)?;
                            broker = telegram.lock().map_err(|_| Error::Closed)?;
                        } else {
                            let candidate = broker.poll_mix(self.preferences.repeat).ok().flatten();
                            let position = if video {
                                if let Some(id) = broker
                                    .next_stream_media()
                                    .and_then(|media| media["id"].as_str())
                                {
                                    let bookmark: Option<PlaybackBookmark> =
                                        self.repository.load_document(
                                            &playback_scope,
                                            &format!("video_position:{id}"),
                                        )?;
                                    match bookmark {
                                        Some(bookmark) => bookmark.resume_position(true),
                                        None => activity::imported_position(
                                            &self.repository.db,
                                            &playback_scope,
                                            id,
                                        )?,
                                    }
                                } else {
                                    0
                                }
                            } else {
                                0
                            };
                            drop(broker);
                            let advanced = candidate.as_ref().is_some_and(|(url, _)| {
                                if video {
                                    player
                                        .advance_video_stream(
                                            url,
                                            position,
                                            self.preferences.video_speed,
                                            self.preferences.video_pitch_correction,
                                            manual && result["paused"] == true,
                                        )
                                        .is_ok()
                                } else {
                                    player.advance_stream(url).is_ok()
                                }
                            });
                            let switched = advanced
                                .then(|| player.handle(Request::Poll, None))
                                .transpose()?;
                            broker = telegram.lock().map_err(|_| Error::Closed)?;
                            if let (Some((_, key)), Some(snapshot)) = (candidate, switched)
                                && let Some(mut media) = broker.adopt_mix(&key)
                            {
                                result = snapshot;
                                media["manual"] = json!(manual);
                                result["stream_transition"] = media;
                            } else if broker.resolving_mix() {
                                result["outcome"] = Value::Null;
                            } else if manual && result["active"] == true {
                                broker.cancel_step();
                            } else {
                                broker.finish_stream_queue();
                                result["outcome"] = json!("ended");
                            }
                        }
                    } else if mixable
                        && self.preferences.auto_mix
                        && self.preferences.repeat != Repeat::One
                        && result["ready"] == true
                        && result["paused"] == false
                        && result["buffering"] == false
                        && result["speed"].as_f64() == Some(1.0)
                        && super::desktop_mpv::mix_window(
                            result["duration_ms"].as_u64().unwrap_or_default(),
                            result["position_ms"].as_u64().unwrap_or_default(),
                        )
                        .0
                    {
                        prepare = broker.poll_mix(self.preferences.repeat).ok().flatten();
                    } else if result["outcome"].is_string()
                        || !self.preferences.auto_mix
                        || self.preferences.repeat == Repeat::One
                    {
                        broker.cancel_mix();
                    }
                    result["stream_previous"] = json!(broker.can_step(-1, self.preferences.repeat));
                    result["stream_next"] = json!(broker.can_step(1, self.preferences.repeat));
                    if result["stream_transition"].is_object() {
                        queue_change = broker.portable_queue().ok().flatten();
                    }
                }
                if let Some((url, key)) = prepare {
                    let _ = player.prepare_mix(url.clone(), key, Some(&url));
                }
                if let Some(queue) = queue_change
                    && let Some(account) = result["stream_transition"]["account"].as_str()
                {
                    let _ = self.save_portable_queue(account, queue);
                }
                return Ok(result);
            }
            Command::DesktopTelegram { request } => {
                use super::desktop_telegram::{DesktopTelegram, Request};
                if matches!(
                    request,
                    Request::StopStream
                        | Request::Close
                        | Request::SignOut
                        | Request::SuspendForBackup
                ) && let Some(player) = &mut self.desktop_mpv
                {
                    player.stop_remote();
                }
                return match request {
                    Request::Open {
                        library,
                        root,
                        credentials,
                        windows_vault,
                        version,
                    } => {
                        if self.desktop_telegram.is_some() {
                            return Err(Error::InvalidTransition);
                        }
                        let account = self
                            .telegram_account
                            .as_deref()
                            .ok_or(Error::InvalidTransition)?;
                        let session = DesktopTelegram::open(
                            library,
                            root,
                            credentials,
                            windows_vault,
                            version,
                            account,
                        )?;
                        let status = session.snapshot();
                        let session = std::sync::Arc::new(std::sync::Mutex::new(session));
                        session
                            .lock()
                            .map_err(|_| Error::Closed)?
                            .bind_stream(std::sync::Arc::downgrade(&session));
                        self.desktop_telegram = Some(session);
                        Ok(status)
                    }
                    Request::CatalogueRefreshCommit {
                        chat,
                        revision,
                        offset,
                        results,
                        expected_account,
                    } => {
                        let session = self
                            .desktop_telegram
                            .as_ref()
                            .ok_or(Error::InvalidTransition)?;
                        let inherited = self.catalogue_inherited_edits(chat, &expected_account)?;
                        session.lock().map_err(|_| Error::Closed)?.commit_catalogue(chat, &expected_account,
                            json!({"operation":"video_mixed_refresh_commit","chat":chat,"revision":revision,
                                "offset":offset,"results":results,"edits":inherited["edits"],"pins":inherited["pins"]}))
                    }
                    Request::PrepareSeries {
                        chat,
                        revision,
                        provider,
                    } => {
                        let session = self
                            .desktop_telegram
                            .as_ref()
                            .ok_or(Error::InvalidTransition)?;
                        let pins = self.video_season_pins(&self.media_scope(), chat)?;
                        return session
                            .lock()
                            .map_err(|_| Error::Closed)?
                            .prepare_series(chat, revision, provider, pins);
                    }
                    Request::SuspendForBackup => {
                        if let Some(session) = self.desktop_telegram.take() {
                            session
                                .lock()
                                .map_err(|_| Error::Closed)?
                                .suspend_for_backup()?;
                        }
                        Ok(json!({"state":"disconnected"}))
                    }
                    Request::FallbackVideo {
                        source,
                        step,
                        ended,
                    } => {
                        let session = self
                            .desktop_telegram
                            .as_ref()
                            .ok_or(Error::InvalidTransition)?;
                        session.lock().map_err(|_| Error::Closed)?.fallback_video(
                            &source,
                            step,
                            ended.unwrap_or(false),
                            self.preferences.video_auto_advance,
                            self.preferences.repeat,
                        )
                    }
                    Request::Close => {
                        self.close_desktop_telegram();
                        Ok(json!({"state":"disconnected"}))
                    }
                    request => {
                        let session = self
                            .desktop_telegram
                            .as_mut()
                            .ok_or(Error::InvalidTransition)?;
                        let capture = matches!(
                            request,
                            Request::Stream {
                                queue: Some(_),
                                video: false,
                                ..
                            }
                        );
                        let (result, queue) = {
                            let mut broker = session.lock().map_err(|_| Error::Closed)?;
                            let result = broker.handle(request)?;
                            let queue = if capture {
                                broker.portable_queue().ok().flatten()
                            } else {
                                None
                            };
                            (result, queue)
                        };
                        if let Some(queue) = queue
                            && let Some(account) = result["account"].as_str()
                        {
                            let _ = self.save_portable_queue(account, queue);
                        }
                        if result["signed_out"].as_bool() == Some(true)
                            && result["state"].as_str() == Some("authorizationStateClosed")
                        {
                            self.commit_telegram_session(None, false)?;
                        }
                        Ok(result)
                    }
                };
            }
            Command::TelegramAuthorization { state } => {
                valid_key(&state, 128)?;
                let authorization = Authorization::from_td(&state);
                match authorization {
                    Authorization::Ready => self.set_telegram_resume(true)?,
                    Authorization::Parameters | Authorization::Closing | Authorization::Closed => {}
                    _ => self.set_telegram_resume(false)?,
                }
                self.authorization = authorization;
                ("telegram", self.telegram_session())
            }
            Command::StartJob { request } => {
                let id = self.jobs.start(request, self.authorization)?;
                ("jobs", self.jobs.get(id)?)
            }
            Command::ClaimJobs { limit } => return self.jobs.claim(limit),
            Command::FinishJob { id, lease, outcome } => {
                let state = self.jobs.finish(id, lease, outcome)?;
                ("jobs", json!({"id":id, "state":state}))
            }
            Command::ProgressJob {
                id,
                lease,
                completed,
                total,
            } => {
                self.jobs.progress(id, lease, completed, total)?;
                ("jobs", json!({"id":id,"completed":completed,"total":total}))
            }
            Command::CancelJob { id } => {
                self.jobs.cancel(id)?;
                ("jobs", json!({"id":id, "state":"cancelled"}))
            }
            Command::MigrateFlutterData {
                text,
                root,
                expected_account,
            } => {
                let fields = backup::migration_fields(&text, &self.repository.db)?;
                return self.restore_flutter_data(
                    fields,
                    root,
                    expected_account.as_deref(),
                    None,
                    true,
                );
            }
            Command::MigrateFlutterDataFile {
                source,
                root,
                expected_account,
            } => {
                use std::io::Read;
                const LIMIT: u64 = 64 * 1024 * 1024;
                if !source.is_absolute() || !source.is_file() {
                    return Err(Error::InvalidInput);
                }
                let file = std::fs::File::open(source).map_err(|_| Error::Storage)?;
                let metadata = file.metadata().map_err(|_| Error::Storage)?;
                if !metadata.is_file() || metadata.len() > LIMIT {
                    return Err(Error::Limit);
                }
                let mut text = String::new();
                file.take(LIMIT + 1)
                    .read_to_string(&mut text)
                    .map_err(|_| Error::InvalidInput)?;
                if text.len() as u64 > LIMIT {
                    return Err(Error::Limit);
                }
                let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
                let fields = backup::migration_fields(text, &self.repository.db)?;
                return self.restore_flutter_data(
                    fields,
                    root,
                    expected_account.as_deref(),
                    None,
                    true,
                );
            }
            Command::RestoreAccountData {
                text,
                root,
                expected_account,
                artifacts,
            } => {
                let fields = backup::verify(&text)?;
                return self.restore_flutter_data(
                    fields,
                    root,
                    expected_account.as_deref(),
                    artifacts,
                    false,
                );
            }
            Command::UndoAccountArtifacts { expected_account } => {
                let scope = expected_account
                    .as_deref()
                    .map(|account| self.bookmark_scope(true, false, Some(account)))
                    .transpose()?
                    .map(|(scope, _)| scope);
                let removed = account_backup::Artifacts::undo(
                    &self.repository.db,
                    self.scope(),
                    scope.as_deref(),
                )?;
                let plan = self
                    .repository
                    .load_document::<audio::Profile>(self.scope(), "audio_profile")?
                    .options()?;
                if removed > 0
                    && let Some(player) = &mut self.desktop_mpv
                {
                    player.audio_profile(&plan)?;
                }
                return Ok(json!({"removed":removed}));
            }
            Command::HandoverInstalledAccount {
                source,
                target,
                credentials,
                source_vault,
                target_vault,
            } => {
                if self.desktop_telegram.is_some()
                    || self.telegram_account.is_some()
                    || self.saved_telegram_account()?.is_some()
                {
                    return Err(Error::InvalidTransition);
                }
                return account_backup::handover(
                    &source,
                    &target,
                    credentials,
                    source_vault.as_deref(),
                    target_vault.as_deref(),
                );
            }
            Command::InstallAccountBackup {
                payload,
                database,
                account,
                windows_vault,
            } => {
                if self.desktop_telegram.is_some() || self.telegram_account.is_some() {
                    return Err(Error::InvalidTransition);
                }
                return account_backup::install(
                    &payload,
                    &database,
                    &account,
                    windows_vault.as_deref(),
                );
            }
            Command::WorkerStart {
                login,
                nonce,
                now_ms,
                library_root,
            } => {
                let mut device = self
                    .repository
                    .load_document::<Option<String>>(self.scope(), "native_worker_device")?;
                if login.is_some() && device.is_none() {
                    valid_key(&nonce, 64)?;
                    if nonce.len() < 32 {
                        return Err(Error::InvalidInput);
                    }
                    device = Some(worker::id(&(nonce, "device"))?);
                    self.repository
                        .save_document(self.scope(), "native_worker_device", &device)?;
                }
                let music = match (library_root, self.saved_telegram_account()?) {
                    (Some(root), Some(account)) => {
                        let path = self.music_collection_repository(root, &account)?;
                        let scope = telegram_scope(self.scope(), &account);
                        Some((account, path, scope))
                    }
                    _ => None,
                };
                return self
                    .worker
                    .start(login, device.unwrap_or_default(), now_ms, music);
            }
            Command::WorkerReply { reply } => {
                let local = self.scope().to_owned();
                let linked = self
                    .repository
                    .load_document::<Option<String>>(&local, "native_worker_account")?;
                let previous = self.preferences.clone();
                let result = self.worker.reply(
                    reply,
                    worker::Context {
                        db: &mut self.repository.db,
                        local: &local,
                        preferences: &mut self.preferences,
                        linked: linked.as_deref(),
                    },
                );
                self.emit_projected_preferences(previous);
                if self.worker.account().is_none() {
                    self.clear_online_room();
                }
                return result;
            }
            Command::WorkerAbort { lease } => {
                self.worker.abort(lease);
                return Ok(self.worker.state());
            }
            Command::WorkerStageCredential {
                expected_worker,
                verification,
                request,
            } => {
                let (account, device) = self.worker.identity().ok_or(Error::InvalidTransition)?;
                if account != expected_worker {
                    return Err(Error::StaleGeneration);
                }
                let staged = replica::stage_credential(
                    &mut self.repository.db,
                    account,
                    device,
                    &verification,
                    request,
                )?;
                return Ok(json!({"staged":staged}));
            }
            Command::WorkerRestore { saved } => return self.restore_worker(saved),
            Command::WorkerSaveWindows { path } => {
                let mut bytes =
                    serde_json::to_vec(&self.worker.saved_session()).map_err(|_| Error::Storage)?;
                let result = crate::telegram_auth::vault::write_private_document(&path, &mut bytes);
                bytes.fill(0);
                result.ok_or(Error::Storage)?;
                return Ok(self.worker.state());
            }
            Command::WorkerRestoreWindows { path } => {
                let saved = crate::telegram_auth::vault::read_private_document(&path)
                    .ok_or(Error::Storage)?;
                return self.restore_worker(saved);
            }
            Command::WorkerLogout => {
                let result = self.worker.logout()?;
                self.clear_online_room();
                return Ok(result);
            }
            Command::SyncEdit { edit } => {
                let scope = self.account.as_deref().ok_or(Error::InvalidTransition)?;
                let previous = self.preferences.clone();
                let changed =
                    Replica::edit(&mut self.repository.db, scope, edit, &mut self.preferences)?;
                self.emit_projected_preferences(previous);
                ("sync", json!({"changed":changed}))
            }
            Command::SyncApply { page } => ("sync", self.apply_sync(page)?),
            Command::SyncPull {
                device,
                base_cursor,
                page,
                retry_ids,
            } => (
                "sync",
                self.apply_sync(page.normalize(device, base_cursor, retry_ids)?)?,
            ),
            Command::SyncCheckpoint { checkpoint } => (
                "sync",
                replica::checkpoint(&mut self.repository.db, checkpoint)?,
            ),
            Command::SyncAdoptCheckpoint { device, revision } => {
                let account = self.account.as_deref().ok_or(Error::InvalidTransition)?;
                (
                    "sync",
                    replica::adopt_compat(&mut self.repository.db, account, &device, revision)?,
                )
            }
            Command::SyncPreview {
                account,
                device,
                cursor,
                end,
                changes,
            } => {
                return replica::preview_compat(
                    &self.repository.db,
                    &account,
                    &device,
                    cursor,
                    end,
                    &changes,
                );
            }
            Command::SyncReconcile {
                device,
                cursor,
                end,
                changes,
            } => {
                // Staging is intentionally free of events until the legacy
                // host has committed and applied the complete settings file.
                return replica::reconcile(&device, cursor, end, changes);
            }
            Command::RoomChannelStart { id } => return self.start_room_channel(id),
            Command::RoomChannelReply { lease, response } => {
                return self.advance_room_channel(lease, response);
            }
            Command::RoomChannelAbort { lease } => {
                if self
                    .room_channel
                    .as_ref()
                    .is_some_and(|job| job.lease == lease)
                {
                    self.room_channel = None;
                    if let Some(client) = &self.desktop_telegram {
                        client
                            .lock()
                            .map_err(|_| Error::Closed)?
                            .abort_room_request();
                    }
                }
                return Ok(json!({}));
            }
            Command::DesktopRoomChannel { id } => {
                let client = self
                    .desktop_telegram
                    .clone()
                    .ok_or(Error::InvalidTransition)?;
                let plan = self.start_room_channel(id)?;
                return self.dispatch_desktop_room_channel(&client, plan);
            }
            Command::DesktopRoomChannelPoll { lease } => {
                if self
                    .room_channel
                    .as_ref()
                    .is_none_or(|job| job.lease != lease)
                {
                    return Err(Error::StaleGeneration);
                }
                let client = self
                    .desktop_telegram
                    .clone()
                    .ok_or(Error::InvalidTransition)?;
                let answer = client
                    .lock()
                    .map_err(|_| Error::Closed)?
                    .room_request_reply();
                let Some(answer) = answer else {
                    return Ok(json!({"lease":lease}));
                };
                let plan = self.advance_room_channel(lease, answer)?;
                return self.dispatch_desktop_room_channel(&client, plan);
            }
            Command::OnlineRoomStart { request, now_ms } => {
                let ready = self.authorization == Authorization::Ready
                    || self
                        .desktop_telegram
                        .as_ref()
                        .and_then(|client| client.lock().ok())
                        .is_some_and(|client| client.require_ready().is_ok());
                self.online_room_lease =
                    self.online_room_lease.checked_add(1).ok_or(Error::Limit)?;
                if self
                    .room_recovery
                    .as_ref()
                    .is_some_and(|saved| saved.expired(now_ms))
                {
                    self.clear_online_room();
                }
                if !self.online_room.active() && self.room_recovery.is_some() {
                    let Some((origin, _)) = self.worker.access(now_ms).filter(|_| ready) else {
                        return if matches!(request, room::Online::Poll { .. }) {
                            Ok(json!({"deferred":true}))
                        } else {
                            Err(Error::InvalidTransition)
                        };
                    };
                    let saved = self.room_recovery.take().ok_or(Error::InvalidTransition)?;
                    if self.telegram_account.as_deref() == Some(saved.telegram.as_str())
                        && self.worker.account() == Some(saved.worker.as_str())
                    {
                        self.online_room.restore(
                            &mut self.room,
                            origin,
                            &saved,
                            self.online_room_lease,
                        )?;
                        self.room_recovery = Some(saved);
                    }
                }
                if matches!(request, room::Online::Poll { .. }) && !self.online_room.active() {
                    return Ok(json!({"deferred":true}));
                }
                let result = self.online_room.start(
                    request,
                    self.worker.access(now_ms),
                    ready,
                    self.online_room_lease,
                );
                self.checkpoint_online_room()?;
                return result;
            }
            Command::OnlineRoomReply {
                lease,
                status,
                body,
                received_ms,
                sent_ms,
            } => {
                let result = self.online_room.reply(
                    &mut self.room,
                    lease,
                    status,
                    body,
                    received_ms,
                    sent_ms,
                );
                self.checkpoint_online_room()?;
                return result;
            }
            Command::OnlineRoomRestore { saved } => return self.restore_online_room(saved),
            Command::OnlineRoomRestoreWindows { path } => {
                let saved = crate::telegram_auth::vault::read_private_document(&path)
                    .ok_or(Error::Storage)?;
                if saved.is_null() {
                    return Ok(json!({}));
                }
                let saved = serde_json::from_value(saved).map_err(|_| Error::InvalidInput)?;
                return self.restore_online_room(saved);
            }
            Command::OnlineRoomSaveWindows { path } => {
                let mut bytes = encode(&self.room_recovery)?.into_bytes();
                let result = crate::telegram_auth::vault::write_private_document(&path, &mut bytes);
                bytes.fill(0);
                result.ok_or(Error::Storage)?;
                return Ok(json!({}));
            }
            Command::OnlineRoomStream { id, token } => {
                let source = self.online_room.source(&self.room, &id)?;
                let client = self
                    .desktop_telegram
                    .as_ref()
                    .ok_or(Error::InvalidTransition)?;
                return client.lock().map_err(|_| Error::Closed)?.stream_room(
                    source.chat,
                    source.message,
                    source.username,
                    source.bot,
                    token,
                );
            }
            Command::OnlineRoomAbort { lease, clock_ms } => {
                self.online_room.abort(&mut self.room, lease, clock_ms);
                return Ok(json!({}));
            }
            Command::RoomBegin { id } => {
                self.room.begin(id, self.sequence + 1)?;
                ("room", self.room.view(0))
            }
            Command::RoomSnapshot {
                lease,
                snapshot,
                received_ms,
                sent_ms,
            } => {
                self.room.validate_lease(lease)?;
                self.room.install(snapshot, received_ms, sent_ms)?;
                ("room", self.room.view(received_ms))
            }
            Command::RoomDisconnected { lease, terminal } => {
                self.room.validate_lease(lease)?;
                let retry_ms = self.room.disconnected(terminal)?;
                let mut view = self.room.view(0);
                view["retry_ms"] = json!(retry_ms);
                ("room", view)
            }
            Command::RoomSample {
                lease,
                server_ms,
                received_ms,
                sent_ms,
            } => {
                self.room.validate_lease(lease)?;
                self.room.sample(server_ms, received_ms, sent_ms)?;
                return Ok(self.room.view(received_ms));
            }
            Command::RoomLeave { lease } => {
                self.room.validate_lease(lease)?;
                self.room = Room::default();
                ("room", self.room.view(0))
            }
        };
        self.emit(service, change.clone());
        Ok(change)
    }

    fn dispatch_desktop_room_channel(
        &mut self,
        client: &std::sync::Mutex<super::desktop_telegram::DesktopTelegram>,
        plan: Value,
    ) -> Result<Value> {
        let Some(request) = plan.get("request") else {
            return Ok(plan);
        };
        let result = client
            .lock()
            .map_err(|_| Error::Closed)
            .and_then(|mut client| client.room_request(request.clone()));
        if let Err(error) = result {
            self.room_channel = None;
            return Err(error);
        }
        Ok(json!({"lease":plan["lease"]}))
    }

    fn start_room_channel(&mut self, id: Option<String>) -> Result<Value> {
        if self.room_channel.is_some() {
            return Err(Error::Busy);
        }
        let telegram = self
            .telegram_account
            .as_deref()
            .ok_or(Error::InvalidTransition)?;
        let scope = telegram_scope(self.scope(), telegram);
        let marker = self
            .room_recovery
            .as_ref()
            .map(room::Recovery::marker)
            .transpose()?;
        let lease = self.online_room_lease.checked_add(1).ok_or(Error::Limit)?;
        let next = if let Some(id) = id {
            let (chat, link) = self.online_room.private_channel(&self.room, &id)?;
            let room = marker.ok_or(Error::InvalidTransition)?;
            Some(room_channels::Enrollment::join(
                lease, scope, room, chat, link,
            ))
        } else {
            room_channels::Enrollment::cleanup(lease, &self.repository, scope, marker.as_deref())?
        };
        if let Some((job, plan)) = next {
            self.online_room_lease = lease;
            self.room_channel = Some(job);
            Ok(plan)
        } else {
            Ok(json!({"done":true}))
        }
    }

    fn advance_room_channel(&mut self, lease: u64, response: Value) -> Result<Value> {
        if self
            .room_channel
            .as_ref()
            .is_none_or(|job| job.lease != lease)
        {
            return Err(Error::StaleGeneration);
        }
        let job = self.room_channel.take().ok_or(Error::InvalidTransition)?;
        let marker = self
            .room_recovery
            .as_ref()
            .map(room::Recovery::marker)
            .transpose()?;
        if !job.still_authorized(marker.as_deref()) {
            return Err(Error::InvalidTransition);
        }
        let (job, plan) = job.reply(&self.repository, response)?;
        self.room_channel = job;
        Ok(plan)
    }

    fn checkpoint_online_room(&mut self) -> Result<()> {
        if self.online_room.active() {
            if let (Some(worker), Some(telegram)) =
                (self.worker.account(), self.telegram_account.as_deref())
                && let Some(saved) = self.online_room.recovery(worker, telegram)
            {
                if self.room_recovery.is_none() {
                    self.repository.save_document(
                        self.scope(),
                        "native_room_marker",
                        &Some(saved.marker()?),
                    )?;
                }
                self.room_recovery = Some(saved);
            }
        } else if self.room_recovery.take().is_some() {
            self.repository
                .save_document(self.scope(), "native_room_marker", &None::<String>)?;
        }
        Ok(())
    }

    fn clear_online_room(&mut self) {
        self.room = Room::default();
        self.online_room = room::OnlineRoom::default();
        if self.room_recovery.take().is_some() {
            let _ =
                self.repository
                    .save_document(self.scope(), "native_room_marker", &None::<String>);
        }
    }

    fn restore_online_room(&mut self, saved: room::Recovery) -> Result<Value> {
        saved.validate()?;
        let marker = self
            .repository
            .load_document::<Option<String>>(self.scope(), "native_room_marker")?;
        if marker.as_deref() == Some(saved.marker()?.as_str())
            && self.room_recovery.is_none()
            && !self.online_room.active()
            && self.worker.account() == Some(saved.worker.as_str())
            && self.saved_telegram_account()?.as_deref() == Some(saved.telegram.as_str())
            && self.repository.load_document::<bool>(
                &telegram_scope(self.scope(), &saved.telegram),
                "telegram_resume",
            )?
        {
            self.room_recovery = Some(saved);
        }
        Ok(json!({}))
    }

    fn restore_worker(&mut self, saved: Value) -> Result<Value> {
        if saved.is_null() {
            return Ok(self.worker.state());
        }
        let device = self
            .repository
            .load_document::<Option<String>>(self.scope(), "native_worker_device")?
            .ok_or(Error::InvalidTransition)?;
        let account = self
            .repository
            .load_document::<Option<String>>(self.scope(), "native_worker_account")?
            .ok_or(Error::InvalidTransition)?;
        self.worker.restore(saved, &device, &account)?;
        Ok(self.worker.state())
    }

    fn apply_sync(&mut self, page: MergePage) -> Result<Value> {
        let scope = self.account.as_deref().ok_or(Error::InvalidTransition)?;
        let previous = self.preferences.clone();
        let result = Replica::apply(&mut self.repository.db, scope, page, &mut self.preferences)?;
        self.emit_projected_preferences(previous);
        Ok(result)
    }

    fn emit_projected_preferences(&mut self, previous: Preferences) {
        if previous != self.preferences {
            self.emit("preferences", json!(self.preferences));
        }
    }

    pub fn query(&self, query: Query) -> Result<Value> {
        if self.closed {
            return Err(Error::Closed);
        }
        match query {
            Query::StandaloneAndroidUpdate { installed, release } => {
                update::standalone_android(&installed, release)
            }
            Query::VerifyUpdateArtifact { path, size, sha256 } => {
                update::verify_artifact(&path, size, &sha256)
            }
            Query::StandaloneUpdate {
                platform,
                installed,
                release,
            } => update::standalone(
                platform,
                installed.as_deref().unwrap_or(env!("CARGO_PKG_VERSION")),
                release,
            ),
            Query::CatalogLyrics {
                title,
                artist,
                duration_ms,
                response,
            } => provider_policy::catalog_lyrics(&title, &artist, duration_ms, &response),
            Query::ConfiguredLyricSources => Ok(self.preferences.lyric_sources()),
            Query::LyricLookup {
                source,
                title,
                artist,
                duration_ms,
            } => provider_policy::lyric_url(source, &title, &artist, duration_ms),
            Query::LyricResponse {
                source,
                title,
                artist,
                duration_ms,
                response,
            } => provider_policy::lyric_response(source, &title, &artist, duration_ms, &response),
            Query::SavedLyricSource {
                id,
                telegram,
                expected_account,
                direction,
            } => {
                let (_, stored) =
                    self.saved_lyric_record(&id, telegram, expected_account.as_deref())?;
                let Some(stored) = stored else {
                    return Ok(json!({"found":false}));
                };
                let direction = direction
                    .as_deref()
                    .map(repository::translation_direction)
                    .unwrap_or_else(|| self.preferences.translation().0);
                let translation = stored.translation(direction);
                Ok(json!({
                    "found":true, "text":stored.text, "qrc":stored.qrc,
                    "revision":stored.revision(), "translation":translation,
                }))
            }
            Query::PrepareLyricTranslation {
                id,
                telegram,
                expected_account,
                deepl,
                direction,
            } => {
                let (_, stored) =
                    self.saved_lyric_record(&id, telegram, expected_account.as_deref())?;
                let stored = stored.ok_or(Error::NotFound)?;
                let (configured, mut providers) = self.preferences.translation();
                if direction
                    .as_deref()
                    .is_some_and(|name| !repository::valid_direction(name))
                {
                    return Err(Error::InvalidInput);
                }
                let direction = direction
                    .as_deref()
                    .map(repository::translation_direction)
                    .unwrap_or(configured);
                if deepl {
                    providers = vec![provider_policy::Translator::DeepL];
                }
                let document = stored.display(direction).ok_or(Error::InvalidInput)?;
                let mut plan =
                    provider_policy::lyric_translation_plan(&document, direction, &providers)?;
                plan["direction"] = json!(direction);
                plan["revision"] = json!(stored.revision());
                plan["translation"] = document["translation"].clone();
                Ok(plan)
            }
            Query::LyricTranslationResponse {
                provider,
                response,
                count,
            } => provider_policy::lyric_translation_response(provider, &response, count),
            Query::SavedLyrics {
                id,
                telegram,
                expected_account,
            } => {
                let (_, stored) =
                    self.saved_lyric_record(&id, telegram, expected_account.as_deref())?;
                Ok(stored
                    .and_then(|record| record.display(self.preferences.translation().0))
                    .unwrap_or_else(|| json!({"found":false})))
            }
            Query::LyricsSourceOrder { first, fallback } => {
                Ok(provider_policy::lyric_sources(first, fallback))
            }
            Query::StreamRange { header, size, head } => {
                transfer::range(header.as_deref(), size, head)
            }
            Query::PlaybackActivityHistory {
                telegram,
                video,
                limit,
                expected_account,
            } => {
                let (scope, _) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let mut report =
                    activity::history(&self.repository.db, &scope, telegram, video, limit)?;
                if video && let Some(rows) = report["recent"].as_array_mut() {
                    for row in rows {
                        if let Some(id) = row["id"].as_str() {
                            row["watched"] = json!(self.video_watched(&scope, telegram, id)?);
                        }
                    }
                }
                Ok(report)
            }
            Query::MeasurePlaybackActivity {
                video,
                previous,
                frame,
                count,
            } => Ok(json!(activity::measure(video, previous, frame, count))),
            Query::PlaybackBookmark {
                telegram,
                video,
                id,
                expected_account,
            } => {
                valid_key(&id, 512)?;
                let (scope, key) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let latest = self
                    .repository
                    .load_document::<Option<PlaybackBookmark>>(&scope, key)?;
                let mark = match latest.filter(|entry| entry.id == id) {
                    // A legacy client may have updated the latest bookmark since migration.
                    Some(entry) => Some(entry),
                    None if video => self
                        .repository
                        .load_document(&scope, &format!("video_position:{id}"))?,
                    None => None,
                };
                if let Some((kind, identity)) = self.portable_playback(telegram, video, &id)? {
                    let synced = self
                        .worker
                        .account()
                        .map(|account| {
                            replica::live_field(
                                &self.repository.db,
                                account,
                                vec!["portable".into(), kind.into(), identity.clone()],
                            )
                        })
                        .transpose()?
                        .flatten();
                    let installed = if mark.is_none() && synced.is_none() {
                        let key = if telegram {
                            "telegramMusicPositions"
                        } else {
                            kind
                        };
                        let values: Value = self.repository.load_document(
                            if telegram { &scope } else { self.scope() },
                            &format!("flutter_backup:portable:{key}"),
                        )?;
                        values[identity].as_u64()
                    } else {
                        None
                    };
                    if let Some(position) = synced.and_then(|value| value.as_u64()).or(installed) {
                        let end = mark.as_ref().map_or(0, |entry| entry.duration_ms);
                        let position = if end > 0
                            && position >= end.saturating_sub(if video { 0 } else { 500 })
                        {
                            0
                        } else {
                            position
                        };
                        return Ok(json!({"position_ms":position}));
                    }
                }
                let position = match mark {
                    Some(entry) => entry.resume_position(video),
                    None if telegram && video => {
                        let imported =
                            activity::imported_position(&self.repository.db, &scope, &id)?;
                        if imported > 0 {
                            imported
                        } else {
                            let positions: Value = self
                                .repository
                                .load_document(&scope, "flutter_backup:video:positions")?;
                            positions[format!("telegram:{id}")]
                                .as_u64()
                                .filter(|ms| *ms <= 31_536_000_000)
                                .unwrap_or_default()
                        }
                    }
                    None => 0,
                };
                Ok(json!({"position_ms":position}))
            }
            Query::VideoTimeline {
                telegram,
                id,
                expected_account,
            } => {
                valid_key(&id, 512)?;
                let (scope, _) =
                    self.bookmark_scope(telegram, true, expected_account.as_deref())?;
                let watched = self.video_watched(&scope, telegram, &id)?;
                let id = if telegram {
                    format!("telegram:{id}")
                } else {
                    id.strip_prefix("device:")
                        .filter(|id| backup::fingerprint(id))
                        .map_or(id.clone(), |hash| format!("file:{hash}"))
                };
                let mut view = backup::timeline(
                    &self.repository,
                    &scope,
                    self.scope(),
                    &id,
                    self.worker.account(),
                )?;
                view["watched"] = json!(watched);
                if let Some(presentation) = self.video_presentation(&scope)?.as_object() {
                    view.as_object_mut()
                        .ok_or(Error::Storage)?
                        .extend(presentation.clone());
                }
                let orientation = self
                    .worker
                    .account()
                    .map(|owner| {
                        replica::live_field(
                            &self.repository.db,
                            owner,
                            vec!["videoRecord".into(), "orientations".into(), id.clone()],
                        )
                    })
                    .transpose()?
                    .flatten();
                let local: Value = self
                    .repository
                    .load_document(self.scope(), "flutter_backup:video:orientations")?;
                let scoped: Value = self
                    .repository
                    .load_document(&scope, "flutter_backup:video:orientations")?;
                view["orientation"] = orientation
                    .or_else(|| local.get(&id).cloned())
                    .or_else(|| scoped.get(&id).cloned())
                    .unwrap_or(Value::Null);
                if let Some(chat) = id
                    .strip_prefix("telegram:")
                    .and_then(|key| key.split_once(':').map(|(chat, _)| chat))
                {
                    view["channel_settings"] = json!(backup::channel_preferences(
                        &self.repository,
                        &scope,
                        chat,
                        self.worker.account()
                    )?);
                }
                Ok(view)
            }
            Query::StreamWindow {
                size,
                offset,
                available,
                window_end,
                preload,
            } => transfer::stream_window(size, offset, available, window_end, preload),
            Query::DownloadPoll { input } => Ok(input.plan()),
            Query::TranslationBatches { provider, lengths } => {
                provider_policy::translation_batches(provider, &lengths)
            }
            Query::ExportAccountData {
                root,
                expected_account,
                created_at,
                device_seed,
            } => {
                let extract = |result: Value| -> Result<serde_json::Map<String, Value>> {
                    backup::verify(result["text"].as_str().ok_or(Error::Storage)?)
                };
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                let path = self.music_collection_repository(root, &expected_account)?;
                let collections = crate::music_repository::collections::export_portable(&path)
                    .map_err(collection_backup_error)?;
                let mut data = extract(backup::export(&self.preferences, &created_at)?)?;
                data.extend(extract(activity::export_video(
                    &self.repository.db,
                    &scope,
                    &created_at,
                )?)?);
                data.extend(extract(backup::export_collections(
                    collections,
                    &created_at,
                )?)?);
                backup::restore_retained(&self.repository, &scope, &mut data)?;
                if let Some(presentation) = self.video_presentation(&scope)?.as_object()
                    && let Some(video) = data
                        .get_mut("_videoPlayback")
                        .and_then(Value::as_object_mut)
                {
                    video.extend(presentation.clone());
                }
                let visualizer = self.visualizer_settings()?;
                let stored = data.entry("_musicVisualizer").or_insert_with(|| json!({}));
                if let (Some(stored), Some(settings)) =
                    (stored.as_object_mut(), visualizer.as_object())
                {
                    stored.extend(settings.clone());
                }
                let subtitles = backup::subtitle_style(
                    &self.repository,
                    &scope,
                    self.scope(),
                    self.worker.account(),
                )?;
                if !subtitles.is_empty() {
                    data["_videoPlayback"]["subtitleStyle"] = Value::Object(subtitles);
                }
                let mut device = self
                    .repository
                    .load_document::<Option<String>>(self.scope(), "native_worker_device")?;
                if device.is_none()
                    && let Some(seed) = device_seed
                {
                    valid_key(&seed, 64)?;
                    if seed.len() < 32 {
                        return Err(Error::InvalidInput);
                    }
                    device = Some(worker::id(&(seed, "device"))?);
                    self.repository
                        .save_document(self.scope(), "native_worker_device", &device)?;
                }
                if let Some(device) = device.as_deref() {
                    let counters = sync_activity::read(
                        &self.repository.db,
                        device,
                        self.scope(),
                        Some(&scope),
                    )?;
                    sync_activity::merge_backup(&mut data, counters);
                }
                backup::encode_backup(&data, &created_at)
            }
            Query::ExportSelectedBackup {
                root,
                expected_account,
                created_at,
                device_seed,
                sections,
            } => {
                let mut data = if let Some(account) = expected_account {
                    let (scope, _) = self.bookmark_scope(true, true, Some(&account))?;
                    let result = self.query(Query::ExportAccountData {
                        root,
                        expected_account: account,
                        created_at: created_at.clone(),
                        device_seed: Some(device_seed),
                    })?;
                    let mut data = backup::verify(result["text"].as_str().ok_or(Error::Storage)?)?;
                    backup::merge_recent_ids(
                        &self.repository,
                        self.scope(),
                        Some(&scope),
                        &mut data,
                    )?;
                    data
                } else {
                    let result = backup::export(&self.preferences, &created_at)?;
                    let mut data = backup::verify(result["text"].as_str().ok_or(Error::Storage)?)?;
                    backup::restore_retained(&self.repository, self.scope(), &mut data)?;
                    backup::merge_recent_ids(&self.repository, self.scope(), None, &mut data)?;
                    if let Some(presentation) = self.video_presentation(self.scope())?.as_object()
                        && let Some(video) = data["_videoPlayback"].as_object_mut()
                    {
                        video.extend(presentation.clone());
                    }
                    data.insert("_musicVisualizer".into(), self.visualizer_settings()?);
                    let subtitles = backup::subtitle_style(
                        &self.repository,
                        self.scope(),
                        self.scope(),
                        self.worker.account(),
                    )?;
                    if !subtitles.is_empty() {
                        data["_videoPlayback"]["subtitleStyle"] = Value::Object(subtitles);
                    }
                    valid_key(&device_seed, 64)?;
                    if device_seed.len() < 32 {
                        return Err(Error::InvalidInput);
                    }
                    let mut device = self
                        .repository
                        .load_document::<Option<String>>(self.scope(), "native_worker_device")?;
                    if device.is_none() {
                        device = Some(worker::id(&(device_seed, "device"))?);
                        self.repository.save_document(
                            self.scope(),
                            "native_worker_device",
                            &device,
                        )?;
                    }
                    let device = device.ok_or(Error::Storage)?;
                    let counters =
                        sync_activity::read(&self.repository.db, &device, self.scope(), None)?;
                    sync_activity::merge_backup(&mut data, counters);
                    data
                };
                backup::select_sections(&mut data, &sections)?;
                backup::encode_backup(&data, &created_at)
            }
            Query::AccountBackupParameters => Ok(account_backup::parameters()),
            Query::WrapAccountBackup { salt, sealed } => account_backup::wrap(salt, sealed),
            Query::UnwrapAccountBackup { text } => account_backup::unwrap(&text),
            Query::InspectAccountBackup { payload } => account_backup::inspect(&payload),
            Query::CaptureAccountBackup {
                backup,
                database,
                credentials,
                windows_vault,
                include_native,
            } => {
                if database.is_some() && self.desktop_telegram.is_some() {
                    return Err(Error::InvalidTransition);
                }
                let native = if database.is_some() && include_native.unwrap_or(true) {
                    let account = self
                        .saved_telegram_account()?
                        .ok_or(Error::InvalidTransition)?;
                    let (scope, _) = self.bookmark_scope(true, false, Some(&account))?;
                    Some(account_backup::Artifacts::read(
                        &self.repository,
                        self.scope(),
                        &scope,
                    )?)
                } else {
                    None
                };
                account_backup::capture(backup, database, credentials, windows_vault, native)
            }
            Query::WorkerLyrics {
                id,
                expected_account,
            } => {
                let (scope, saved) = self.saved_lyric_record(&id, true, Some(&expected_account))?;
                let mut result = json!({"compressed":null,"portable_revision":null});
                if let Some(account) = self.worker.account()
                    && backup::telegram_message_id(&id)
                    && saved
                        .as_ref()
                        .is_none_or(|lyrics| lyrics.portable_revision.is_some())
                    && !self
                        .repository
                        .load_document::<bool>(&scope, &format!("lyrics_sync_disabled:{id}"))?
                    && let Some(compressed) = replica::portable_content(
                        &self.repository.db,
                        account,
                        "lyrics",
                        &id,
                        2 * 1024 * 1024,
                    )?
                {
                    let revision = worker::id(&compressed)?;
                    if saved.and_then(|lyrics| lyrics.portable_revision).as_deref()
                        != Some(revision.as_str())
                    {
                        result = json!({"compressed":compressed,"portable_revision":revision});
                    }
                }
                Ok(result)
            }
            Query::WorkerTmdb => {
                let user = self.worker.sync_user().ok_or(Error::InvalidTransition)?;
                let account = self.worker.account().ok_or(Error::InvalidTransition)?;
                replica::tmdb_credential(&self.repository.db, account, user)
            }
            Query::WorkerCredentialParameters => {
                let account = self.worker.account().ok_or(Error::InvalidTransition)?;
                let user = self.worker.sync_user().ok_or(Error::InvalidTransition)?;
                replica::credential_parameters(&self.repository.db, account, user)
            }
            Query::WorkerDeepL => {
                let user = self.worker.sync_user().ok_or(Error::InvalidTransition)?;
                let account = self.worker.account().ok_or(Error::InvalidTransition)?;
                replica::selected_deepl(&self.repository.db, account, user)
            }
            Query::WorkerSession => Ok(json!({"saved":self.worker.saved_session()})),
            Query::OnlineRoomRecovery => Ok(json!({"saved":self.room_recovery})),
            Query::ImportedFlutterActivity => {
                let saved = self
                    .saved_telegram_account()?
                    .map(|account| telegram_scope(self.scope(), &account));
                if let Some(scope) = saved {
                    let report = sync_activity::imported(&self.repository, &scope)?;
                    if report["available"] == true {
                        return Ok(report);
                    }
                }
                sync_activity::imported(&self.repository, self.scope())
            }
            Query::VideoTools => self.video_tools(),
            Query::VideoHdrPlan { profile } => {
                video_render::hdr(&profile).ok_or(Error::InvalidInput)
            }
            Query::VideoAmbientPlan {
                mode,
                width,
                height,
                aspect,
            } => Ok(json!({"filter":video_render::ambient(&mode, width, height, aspect)})),
            Query::CatalogueInheritedEdits {
                chat,
                expected_account,
            } => self.catalogue_inherited_edits(chat, &expected_account),
            Query::VideoStreamQueuePage { offset, limit } => self
                .desktop_telegram
                .as_ref()
                .ok_or(Error::NotFound)?
                .lock()
                .map_err(|_| Error::Closed)?
                .video_queue_page(offset, limit),
            Query::VideoPresentation => self.video_presentation(&self.media_scope()),
            Query::SavedPlayCounts { expected_account } => {
                self.saved_play_counts(&expected_account)
            }
            Query::WorkerActivity => self.worker.account().map_or_else(
                || Ok(json!({"available":false})),
                |account| sync_activity::summary(&self.repository.db, account),
            ),
            Query::WorkerState => Ok(self.worker.state()),
            Query::State => Ok(self.state()),
            Query::AndroidDownload { expected_account } => {
                let (scope, _) = self.bookmark_scope(true, false, Some(&expected_account))?;
                let download: Option<AndroidDownload> =
                    self.repository.load_document(&scope, "android_download")?;
                Ok(json!({"download":download}))
            }
            Query::ExportMusicCollections {
                root,
                expected_account,
                created_at,
            } => {
                let path = self.music_collection_repository(root, &expected_account)?;
                let collections = crate::music_repository::collections::export_portable(&path)
                    .map_err(collection_backup_error)?;
                backup::export_collections(collections, &created_at)
            }
            Query::ExportVideoHistory {
                created_at,
                expected_account,
            } => {
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                activity::export_video(&self.repository.db, &scope, &created_at)
            }
            Query::ExportPreferenceBackup { created_at } => {
                backup::export(&self.preferences, &created_at)
            }
            Query::AudioProfile => self
                .repository
                .load_document::<audio::Profile>(self.scope(), "audio_profile")?
                .options(),
            Query::WindowsTmdbToken { path } => {
                let record = crate::telegram_auth::vault::read_private_document(&path);
                let token = record
                    .as_ref()
                    .filter(|record| {
                        record["owner"].is_null()
                            || record["owner"].as_str() == self.worker.account()
                    })
                    .and_then(|record| record["token"].as_str())
                    .filter(|token| metadata_provider::valid_token(token));
                Ok(json!({"token":token}))
            }
            Query::MetadataLookup { title } => metadata_provider::lookup(&title),
            Query::VideoSeasonPins {
                chat,
                expected_account,
            } => {
                let (scope, _) = self.bookmark_scope(true, true, Some(&expected_account))?;
                Ok(json!(self.video_season_pins(&scope, chat)?))
            }
            Query::ChannelSeriesProvider { title, response } => {
                metadata_provider::channel_series(&title, response)
            }
            Query::MixedProviderEvidence { tmdb, anime } => {
                Ok(json!({"recipe":metadata_provider::mixed_evidence(tmdb, anime)?}))
            }
            Query::MetadataMatches {
                title,
                year,
                response,
                anime,
                alternate,
            } => metadata_provider::select(&title, year, response, anime, alternate),
            Query::MetadataSeason { record, response } => match response {
                Some(response) => metadata_provider::season_response(record, &response),
                None => metadata_provider::season_request(&record),
            },
            Query::MediaMetadata {
                id,
                telegram,
                video,
                expected_account,
            } => {
                valid_key(&id, 512)?;
                let (scope, _) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let record = self.media_metadata(
                    &scope,
                    &format!("metadata:{video}:{id}"),
                    telegram,
                    video,
                    &id,
                )?;
                Ok(record.map_or_else(
                    || json!({"record":null,"poster_url":null}),
                    |record| record.view(),
                ))
            }
            Query::PortableQueue { expected_account } => {
                let (scope, _) = self.bookmark_scope(true, false, Some(&expected_account))?;
                let queue: Option<portable_queue::Queue> = self
                    .repository
                    .load_document(&scope, "portable_music_queue")?;
                Ok(json!({"queue":queue}))
            }
            Query::QueueManifests {
                expected_account,
                changes_only,
            } => {
                let (scope, _) = self.bookmark_scope(true, false, Some(&expected_account))?;
                let owner = self.worker.account().ok_or(Error::InvalidTransition)?;
                let cursor = Replica::native_cursor(&self.repository.db, owner)?;
                if changes_only == Some(true) {
                    let last: Value = self
                        .repository
                        .load_document(&scope, &format!("portable_settings:{owner}"))?;
                    if last["cursor"].as_i64() == Some(cursor) {
                        return Ok(json!({"unchanged":true}));
                    }
                }
                Ok(
                    json!({"owner":owner,"cursor":cursor,"manifests":replica::preference_manifests(&self.repository.db, owner)?}),
                )
            }
            Query::ChannelPreferences {
                expected_account,
                video,
            } => {
                let (scope, _) = self.bookmark_scope(true, video, Some(&expected_account))?;
                let key = if video {
                    "_hiddenVideoChannelIds"
                } else {
                    "_hiddenMusicChannelIds"
                };
                let imported: Value = self
                    .repository
                    .load_document(&scope, &format!("flutter_backup:{key}"))?;
                let mut hidden: std::collections::BTreeSet<i64> = imported
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_i64)
                    .collect();
                let mut settings = Value::Null;
                if let Some(owner) = self.worker.account() {
                    settings = self
                        .repository
                        .load_document(&scope, &format!("portable_settings:{owner}"))?;
                    let prefix = if video {
                        "hidden:video:"
                    } else {
                        "hidden:music:"
                    };
                    for (key, value) in settings["fields"].as_object().into_iter().flatten() {
                        if value == true
                            && let Some(id) = key
                                .strip_prefix(prefix)
                                .and_then(|id| id.parse::<i64>().ok())
                        {
                            hidden.insert(id);
                        }
                    }
                }
                let preferred: Value = self
                    .repository
                    .load_document(&scope, "flutter_backup:selectedChannels")?;
                let preferred: Vec<_> = preferred
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|row| row["id"].as_i64())
                    .collect();
                Ok(json!({"hidden":hidden,"preferred":preferred,
                    "hdr":settings["fields"]["video:hdrProfile"],
                    "gpu_next":settings["fields"]["video:gpuNext"],
                    "match_refresh_rate":settings["fields"]["video:matchRefreshRate"]}))
            }
            Query::ProjectQueueManifests {
                expected_account,
                expected_worker,
                records,
            } => {
                self.bookmark_scope(true, false, Some(&expected_account))?;
                if self.worker.account() != Some(expected_worker.as_str()) {
                    return Err(Error::StaleGeneration);
                }
                portable_queue::project(records)
            }
            Query::ValidateArtwork { data } => Ok(json!(artwork::parse(data)?)),
            Query::ValidatePlaylistArtwork { data } => {
                Ok(json!(artwork::parse_bounded(data, 1536 * 1024)?))
            }
            Query::PlaylistArtwork {
                name,
                expected_account,
            } => {
                valid_key(&name, 60)?;
                let (scope, _) = self.bookmark_scope(true, false, Some(&expected_account))?;
                let identity = self
                    .worker
                    .account()
                    .map(|account| Replica::playlist_identity(&self.repository.db, account, &name))
                    .transpose()?;
                let (artwork, compressed) = self.artwork_view(
                    &scope,
                    &format!("playlist_artwork:{name}"),
                    "playlistArtwork",
                    identity,
                )?;
                Ok(json!({"artwork":artwork,"compressed":compressed}))
            }
            Query::MediaCacheInventory {
                telegram,
                video,
                expected_account,
                after,
                limit,
            } => self.cache_inventory(
                telegram,
                video,
                expected_account.as_deref(),
                after.as_deref(),
                limit,
            ),
            Query::Artwork {
                id,
                telegram,
                video,
                expected_account,
            } => {
                valid_key(&id, 512)?;
                let (scope, _) =
                    self.bookmark_scope(telegram, video, expected_account.as_deref())?;
                let kind = if video {
                    "videoArtwork"
                } else {
                    "mediaArtwork"
                };
                let (mut artwork, compressed) = self.artwork_view(
                    &scope,
                    &format!("artwork:{video}:{id}"),
                    kind,
                    self.artwork_identity(telegram, video, &id)?,
                )?;
                let custom = artwork.is_some() || compressed.is_some();
                if !custom {
                    let metadata = self.media_metadata(
                        &scope,
                        &format!("metadata:{video}:{id}"),
                        telegram,
                        video,
                        &id,
                    )?;
                    if let Some(record) = metadata
                        && let Some(tmdb_id) = record.tmdb_id
                    {
                        let url = self.repository.load_document::<Option<String>>(
                            &scope,
                            &format!("provider_artwork_url:{video}:{id}"),
                        )?;
                        if (url.is_some() && url == record.poster_url())
                            || (url.is_none() && record.season.is_none())
                        {
                            artwork = self
                                .repository
                                .load_document::<Option<(u64, artwork::Artwork)>>(
                                    &scope,
                                    &format!("provider_artwork:{video}:{id}"),
                                )?
                                .filter(|(id, _)| *id == tmdb_id)
                                .map(|(_, artwork)| artwork);
                        }
                    }
                }
                Ok(json!({"artwork":artwork,"custom":custom,"compressed":compressed}))
            }
            Query::VisualizerSettings => self.visualizer_settings(),
            Query::Preferences => Ok(json!(self.preferences)),
            Query::PreferenceMirror => Ok(json!({"mirror":preference_mirror(&self.preferences)?})),
            Query::MediaSources => self.repository.media_sources(&self.media_scope()),
            Query::TelegramSession => {
                let mut session = self.telegram_session();
                session["account"] = json!(self.telegram_account);
                session["saved_account"] = json!(self.saved_telegram_account()?);
                Ok(session)
            }
            Query::Queue { offset, limit } => {
                if limit > 512 {
                    return Err(Error::Limit);
                }
                let offset = offset.min(self.queue.ids.len());
                let end = (offset + limit).min(self.queue.ids.len());
                Ok(json!({"ids": &self.queue.ids[offset..end], "offset":offset,
                    "count":self.queue.ids.len(), "selected":self.queue.selected}))
            }
            Query::QueueNext { repeat, automatic } => {
                Ok(json!({"index":self.queue.next(repeat, automatic)}))
            }
            Query::AutoMixWindow {
                duration_ms,
                position_ms,
            } => {
                let (prepare, fade) = super::desktop_mpv::mix_window(duration_ms, position_ms);
                Ok(json!({"prepare":prepare,"fade_ms":fade}))
            }
            Query::AutoMixGains {
                elapsed_ms,
                span_ms,
            } => {
                let (outgoing, incoming) = super::desktop_mpv::mix_gains(elapsed_ms, span_ms)?;
                Ok(json!({"outgoing":outgoing,"incoming":incoming}))
            }
            Query::QueueDestination {
                count,
                selected,
                step,
                repeat,
                automatic,
            } => Ok(
                json!({"index":queue_destination(count, Some(selected), step, repeat, automatic)}),
            ),
            Query::Library {
                after,
                text,
                collection,
                limit,
            } => self.repository.page(
                self.scope(),
                after.as_deref(),
                text.as_deref(),
                collection.as_deref(),
                limit,
            ),
            Query::LibraryItem { id } => self.repository.item(self.scope(), &id),
            Query::Job { id } => self.jobs.get(id),
            Query::Sync { after, limit } => {
                let scope = self.account.as_deref().ok_or(Error::InvalidTransition)?;
                Replica::page(&self.repository.db, scope, after.as_deref(), limit)
            }
            Query::SyncCheckpointPage {
                account,
                device,
                after,
                limit,
            } => replica::compat_page(
                &self.repository.db,
                &account,
                &device,
                after.as_deref(),
                limit,
            ),
            Query::SyncPending { limit } => {
                let scope = self.account.as_deref().ok_or(Error::InvalidTransition)?;
                Replica::pending(&self.repository.db, scope, limit)
            }
            Query::OnlineRoomSource { id } => Ok(json!(self.online_room.source(&self.room, &id)?)),
            Query::OnlineRoomPlayback {
                id,
                position_ms,
                now_ms,
                ready,
                ended,
            } => {
                Ok(self
                    .online_room
                    .correction(&self.room, &id, position_ms, now_ms, ready, ended))
            }
            Query::OnlineRoomBotMessage { id, history } => {
                let source = self.online_room.source(&self.room, &id)?;
                let bot = source.bot.ok_or(Error::InvalidTransition)?;
                Ok(json!({"message":bot.message(&history)}))
            }
            Query::OnlineRoom { now_ms } => {
                if !self.online_room.active() && self.room_recovery.is_some() {
                    return Ok(json!({"active":false,"recovering":true}));
                }
                Ok(self.online_room.view(&self.room, now_ms))
            }
            Query::Room { now_ms } => Ok(self.room.view(now_ms)),
        }
    }

    fn state(&self) -> Value {
        json!({"generation": self.generation, "account": self.account, "telegram_account":self.telegram_account,
            "foreground": self.foreground, "authorization": self.authorization,
            "playback": self.playback, "queue_count":self.queue.ids.len(),
            "selected":self.queue.selected, "preferences":self.preferences,
            "room":self.room.view(0)})
    }

    fn close_desktop_telegram(&mut self) {
        if let Some(session) = self.desktop_telegram.take()
            && let Ok(mut session) = session.lock()
        {
            let _ = session.handle(super::desktop_telegram::Request::StopStream);
        }
    }

    pub(super) fn desktop_gl(
        &mut self,
        proc: Option<super::desktop_mpv::GlProc>,
        width: i32,
        height: i32,
    ) -> Result<()> {
        self.desktop_mpv
            .as_mut()
            .ok_or(Error::InvalidTransition)?
            .gl(proc, width, height)
    }

    fn invalidate_session(&mut self) {
        self.close_desktop_telegram();
        if let Some(player) = &mut self.desktop_mpv {
            player.stop_remote();
        }
        self.playback_activity = None;
        self.generation += 1;
        self.authorization = Authorization::default();
        self.resume_telegram = false;
        self.jobs.clear();
        self.room_channel = None;
        self.worker.reset(true);
        self.room = Room::default();
        self.online_room = room::OnlineRoom::default();
        self.events.clear();
    }

    fn bind_telegram_account(&mut self, account: Option<String>, persist: bool) -> Result<()> {
        let changed = self.telegram_account != account;
        let resume = if changed && let Some(telegram) = &account {
            self.repository
                .load_document::<bool>(&telegram_scope(self.scope(), telegram), "telegram_resume")?
        } else {
            false
        };
        if persist && self.saved_telegram_account()? != account {
            self.repository
                .save_document(self.scope(), "telegram_selected_account", &account)?;
        }
        if changed {
            if self
                .room_recovery
                .as_ref()
                .is_some_and(|saved| account.as_deref() != Some(saved.telegram.as_str()))
            {
                self.clear_online_room();
            }
            self.telegram_account = account;
            self.invalidate_session();
            self.resume_telegram = resume;
        }
        Ok(())
    }

    fn commit_telegram_session(&mut self, selection: Option<&str>, resume: bool) -> Result<()> {
        let resume_account = selection.or(self.telegram_account.as_deref());
        let resume_scope = resume_account.map(|account| telegram_scope(self.scope(), account));
        self.repository.save_telegram_selection(
            self.scope(),
            selection,
            resume_scope.as_deref(),
            resume,
        )?;
        if selection != self.telegram_account.as_deref() {
            self.telegram_account = selection.map(str::to_owned);
            self.invalidate_session();
        }
        self.resume_telegram = resume;
        if selection.is_none() && !resume {
            self.clear_online_room();
        }
        Ok(())
    }

    fn set_telegram_resume(&mut self, enabled: bool) -> Result<()> {
        if enabled != self.resume_telegram && self.telegram_account.is_some() {
            self.repository
                .save_document(&self.media_scope(), "telegram_resume", &enabled)?;
        }
        self.resume_telegram = enabled;
        Ok(())
    }

    fn restore_flutter_data(
        &mut self,
        mut fields: serde_json::Map<String, Value>,
        root: std::path::PathBuf,
        account: Option<&str>,
        artifacts: Option<account_backup::Artifacts>,
        migrate: bool,
    ) -> Result<Value> {
        if let Some(owner) = fields.remove("_nativeMusicCollectionScope")
            && !owner.is_null()
            && owner.as_str().is_none_or(|owner| Some(owner) != account)
        {
            return Err(Error::StaleGeneration);
        }
        let scope = account
            .map(|account| self.bookmark_scope(true, false, Some(account)))
            .transpose()?
            .map(|(scope, _)| scope);
        let (mut preferences, imported) = backup::preferences(&self.preferences, &fields)?;
        // Existing native preferences win on migration. Explicit backup restore
        // keeps the existing overwrite and undo behavior.
        if migrate
            && self
                .repository
                .load_document::<Option<Preferences>>(self.scope(), "preferences")?
                .is_some()
        {
            preferences = self.preferences.clone();
        }
        let video = fields
            .contains_key("videoActivity")
            .then(|| backup::video_history_fields(&mut fields))
            .transpose()?;
        let collections = (fields.contains_key("favoriteIds") || fields.contains_key("playlists"))
            .then(|| backup::collections_fields(&mut fields))
            .transpose()?;
        let installed = if migrate {
            backup::installed_media(&mut fields)
        } else {
            Default::default()
        };
        let inherited_tools = if migrate {
            fields
                .get("_videoPlayback")
                .and_then(video_tools::VideoTools::from_flutter)
                .map(|settings| serde_json::to_value(settings).map_err(|_| Error::InvalidInput))
                .transpose()?
        } else {
            None
        };
        let mut legacy = backup::retained(&fields);
        if let Some(value) = &inherited_tools {
            legacy.push(("local_video_tools".into(), value));
        }
        legacy.extend(installed.iter().map(|(key, value)| (key.clone(), value)));
        let artifacts = artifacts.unwrap_or_default();
        artifacts.validate()?;
        let collections =
            collections.filter(|value| !value.favorites.is_empty() || !value.playlists.is_empty());
        let video = video.filter(|value| !value.recent.is_empty() || !value.watched.is_empty());
        if (collections.is_some() || video.is_some()) && scope.is_none() {
            return Err(Error::InvalidTransition);
        }
        let mut changes = 0;
        if let Some(collections) = collections {
            let path =
                self.music_collection_repository(root, account.ok_or(Error::InvalidTransition)?)?;
            let result = crate::music_repository::collections::merge_portable(&path, collections)
                .map_err(collection_backup_error)?;
            for key in ["playlists", "favorites", "items"] {
                changes += result[key].as_u64().unwrap_or_default();
            }
        }
        if let (Some(scope), Some(video)) = (scope.as_deref(), video) {
            let result = activity::import_video(&self.repository.db, scope, video)?;
            changes += result["recent"].as_u64().unwrap_or_default()
                + result["watched"].as_u64().unwrap_or_default();
        }
        let applied = if preferences != self.preferences {
            let point = backup::RestorePoint {
                before: self.preferences.clone(),
                after: preferences.clone(),
            };
            self.repository
                .write_preference_restore(self.scope(), &preferences, Some(&point))?;
            self.preferences = preferences;
            self.emit("preferences", json!(self.preferences));
            imported
        } else {
            0
        };
        let restored =
            artifacts.restore(&self.repository.db, self.scope(), scope.as_deref(), legacy)?;
        if !migrate && restored > 0 {
            let plan = self
                .repository
                .load_document::<audio::Profile>(self.scope(), "audio_profile")?
                .options()?;
            if plan["enabled"] == true
                && let Some(player) = &mut self.desktop_mpv
            {
                // The committed backup is still usable if the current output
                // backend rejects a filter. It is retried on reopening mpv.
                let _ = player.audio_profile(&plan);
            }
        }
        Ok(json!({"imported":applied,"artifacts":restored,"library_entries":changes}))
    }

    fn music_collection_repository(
        &self,
        root: std::path::PathBuf,
        account: &str,
    ) -> Result<std::path::PathBuf> {
        self.bookmark_scope(true, false, Some(account))?;
        if !root.is_absolute()
            || root.as_os_str().len() > 4096
            || account.len() != 64
            || !account
                .bytes()
                .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
        {
            return Err(Error::InvalidInput);
        }
        Ok(root
            .join("library-index")
            .join(account)
            .join("music-history.sqlite3"))
    }

    fn saved_lyric_record(
        &self,
        id: &str,
        telegram: bool,
        expected_account: Option<&str>,
    ) -> Result<(String, Option<SavedLyrics>)> {
        valid_key(id, 512)?;
        let (scope, _) = self.bookmark_scope(telegram, false, expected_account)?;
        let mut stored: Option<SavedLyrics> = self
            .repository
            .load_document(&scope, &format!("lyrics:{id}"))?;
        if !telegram
            && let Some(owner) = self.worker.account()
            && let Some(digest) = backup::local_identity(&self.repository, self.scope(), id, false)?
        {
            let kind = replica::LOCAL_LYRICS_KIND;
            if replica::content_removed(&self.repository.db, owner, kind, &digest)? {
                return Ok((scope, None));
            }
            if let Some(payload) =
                replica::stored_content(&self.repository.db, owner, kind, &digest, 2 * 1024 * 1024)?
                && let Ok((text, qrc)) = serde_json::from_slice::<(String, bool)>(&payload)
                && text.len() <= crate::lyrics::MAX_INPUT
                && stored
                    .as_ref()
                    .is_none_or(|old| old.text != text || old.qrc != qrc)
            {
                let lyrics = SavedLyrics {
                    text,
                    qrc,
                    translations: Vec::new(),
                    portable_revision: None,
                };
                if lyrics.display(self.preferences.translation().0).is_some() {
                    stored = Some(lyrics);
                }
            }
        }
        Ok((scope, stored))
    }

    fn save_local_lyric_edit(
        &self,
        db: &rusqlite::Connection,
        scope: &str,
        id: &str,
        source: Option<(&str, bool)>,
    ) -> Result<()> {
        if id
            .strip_prefix("device:")
            .is_none_or(|key| !backup::fingerprint(key))
        {
            return Ok(());
        }
        let payload = source.map(|source| encode(&source)).transpose()?;
        if let Some(digest) = backup::local_identity(&self.repository, self.scope(), id, false)?
            && let Some((owner, device)) = self.worker.identity()
        {
            replica::stage_content(
                db,
                owner,
                device,
                replica::LOCAL_LYRICS_KIND,
                &digest,
                payload.as_ref().map(|text| text.as_bytes()),
            )?;
        }
        db.execute(
            "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
            rusqlite::params![
                scope,
                format!("local_lyrics_edit:{id}"),
                payload.as_deref().unwrap_or("null")
            ],
        )?;
        Ok(())
    }

    fn save_portable_queue(&self, account: &str, mut queue: portable_queue::Queue) -> Result<()> {
        queue.validate()?;
        let (scope, _) = self.bookmark_scope(true, false, Some(account))?;
        let tx = self.repository.db.unchecked_transaction()?;
        if let Some((owner, device)) = self.worker.identity() {
            let service = format!("portable_music_queue:{owner}");
            let previous = self.repository.load_document(&scope, &service)?;
            queue.stage(&tx, owner, device, previous)?;
            tx.execute(
                "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                rusqlite::params![scope, service, encode(&queue)?],
            )?;
        }
        tx.execute(
            "INSERT OR REPLACE INTO app_document VALUES(?1,'portable_music_queue',?2)",
            rusqlite::params![scope, encode(&queue)?],
        )?;
        tx.commit()?;
        Ok(())
    }

    fn video_watched(&self, scope: &str, telegram: bool, id: &str) -> Result<bool> {
        if let (Some(identity), Some(account)) = (
            self.artwork_identity(telegram, true, id)?,
            self.worker.account(),
        ) && let Some(watched) = replica::watched_value(
            &self.repository.db,
            account,
            replica::watched_field(telegram, identity),
        )? {
            return Ok(watched);
        }
        if let Some(watched) = self
            .repository
            .load_document::<Option<bool>>(scope, &format!("watched_override:{id}"))?
        {
            return Ok(watched);
        }
        let native: bool = self.repository.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM native_video_watched WHERE scope=?1 AND telegram=?2 AND id=?3)
             OR (?2 AND EXISTS(SELECT 1 FROM fallback_video_watched WHERE scope=?1 AND id=?3))",
            rusqlite::params![scope,telegram,id], |row| row.get(0))?;
        if native || telegram {
            return Ok(native);
        }
        if let Some(identity) = backup::local_identity(&self.repository, self.scope(), id, true)? {
            let portable: Value = self
                .repository
                .load_document(self.scope(), "flutter_backup:portable:localVideo")?;
            if let Some(watched) = portable[format!("{identity}:watched")].as_bool() {
                return Ok(watched);
            }
        }
        let files: Value = self
            .repository
            .load_document(scope, "flutter_backup:video:watchedFiles")?;
        let file = id
            .strip_prefix("device:")
            .map(|hash| format!("file:{hash}"));
        Ok(files.as_array().into_iter().flatten().any(|item| {
            item.as_str()
                .is_some_and(|saved| saved == id || Some(saved) == file.as_deref())
        }))
    }

    fn media_metadata(
        &self,
        scope: &str,
        key: &str,
        telegram: bool,
        video: bool,
        id: &str,
    ) -> Result<Option<metadata_provider::Record>> {
        if !telegram
            && let Some(owner) = self.worker.account()
            && let Some(digest) = backup::local_identity(&self.repository, self.scope(), id, video)?
        {
            let identity = format!("{video}:{digest}");
            let kind = replica::LOCAL_METADATA_KIND;
            if replica::content_removed(&self.repository.db, owner, kind, &identity)? {
                return Ok(None);
            }
            if let Some(bytes) =
                replica::stored_content(&self.repository.db, owner, kind, &identity, 32768)?
                && let Ok(record) = serde_json::from_slice::<metadata_provider::Record>(&bytes)
                && record.validate().is_ok()
            {
                return Ok(Some(record));
            }
        }
        self.repository.load_document(scope, key)
    }

    fn artwork_identity(&self, telegram: bool, video: bool, id: &str) -> Result<Option<String>> {
        if telegram {
            return Ok(backup::telegram_message_id(id).then(|| id.to_owned()));
        }
        Ok(
            backup::local_identity(&self.repository, self.scope(), id, video)?
                .map(|id| format!("media:{id}")),
        )
    }

    fn set_artwork(
        &self,
        scope: &str,
        key: &str,
        kind: &str,
        identity: Option<String>,
        data: Option<String>,
    ) -> Result<()> {
        use base64::{Engine, engine::general_purpose::STANDARD};
        let artwork = data.map(artwork::parse).transpose()?;
        let tx = self.repository.db.unchecked_transaction()?;
        if let (Some(identity), Some((account, device))) = (identity, self.worker.identity()) {
            let bytes = artwork
                .as_ref()
                .map(|artwork| STANDARD.decode(&artwork.data))
                .transpose()
                .map_err(|_| Error::InvalidInput)?;
            replica::stage_content(&tx, account, device, kind, &identity, bytes.as_deref())?;
            tx.execute(
                "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
                rusqlite::params![scope, format!("{key}:worker"), encode(&account)?],
            )?;
        } else {
            tx.execute(
                "DELETE FROM app_document WHERE account=?1 AND service=?2",
                rusqlite::params![scope, format!("{key}:worker")],
            )?;
        }
        tx.execute(
            "INSERT OR REPLACE INTO app_document VALUES(?1,?2,?3)",
            rusqlite::params![scope, key, encode(&artwork)?],
        )?;
        tx.commit()?;
        Ok(())
    }

    fn artwork_view(
        &self,
        scope: &str,
        key: &str,
        kind: &str,
        identity: Option<String>,
    ) -> Result<(Option<artwork::Artwork>, Option<String>)> {
        let mut local: Option<artwork::Artwork> = self.repository.load_document(scope, key)?;
        if let (Some(identity), Some(account)) = (identity, self.worker.account()) {
            let owner: Option<String> = self
                .repository
                .load_document(scope, &format!("{key}:worker"))?;
            if local.is_none() || owner.as_deref() == Some(account) {
                if replica::content_removed(&self.repository.db, account, kind, &identity)? {
                    local = None;
                } else if let Some(bytes) = replica::portable_content(
                    &self.repository.db,
                    account,
                    kind,
                    &identity,
                    if kind == "playlistArtwork" {
                        1536 * 1024
                    } else {
                        512 * 1024
                    },
                )? {
                    return Ok((local, Some(bytes)));
                }
            }
        }
        Ok((local, None))
    }

    fn video_season_pins(&self, scope: &str, chat: i64) -> Result<BTreeMap<String, u32>> {
        let mut pins = self.video_season_pin_records(scope, chat)?;
        pins.retain(|_, season| *season > 0);
        Ok(pins)
    }

    fn video_season_pin_records(&self, scope: &str, chat: i64) -> Result<BTreeMap<String, u32>> {
        let prefix = format!("video_season_pin:{chat}:");
        let last = format!("video_season_pin:{chat};");
        let mut query = self.repository.db.prepare_cached(
            "SELECT service,body FROM app_document WHERE account=?1 AND service>=?2 AND service<?3 LIMIT 4096")?;
        let rows = query.query_map(rusqlite::params![scope, prefix, last], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        let mut pins = BTreeMap::new();
        for row in rows {
            let (key, raw) = row?;
            if let Some(id) = key.strip_prefix("video_season_pin:") {
                pins.insert(id.to_owned(), decode(&raw)?);
            }
        }
        if let Some(owner) = self.worker.account() {
            pins.extend(replica::season_pin_projection(
                &self.repository.db,
                owner,
                chat,
            )?);
        }
        Ok(pins)
    }

    fn visualizer_settings(&self) -> Result<Value> {
        let service = "flutter_backup:_musicVisualizer";
        let local: Value = self.repository.load_document(self.scope(), service)?;
        let scoped: Value = self
            .repository
            .load_document(&self.media_scope(), service)?;
        let mut result = json!({"spectrum":"line","palette":"prism","fps":30,"songMotion":true,"preset":"",
            "cycle":true,"cycleSeconds":30,"rotation":{"catalogue":"","seed":0,"position":0}});
        for key in [
            "spectrum",
            "palette",
            "fps",
            "songMotion",
            "preset",
            "cycle",
            "cycleSeconds",
            "rotation",
        ] {
            let remote = self
                .worker
                .account()
                .map(|account| {
                    replica::live_field(
                        &self.repository.db,
                        account,
                        vec!["visualizer".into(), key.into()],
                    )
                })
                .transpose()?
                .flatten();
            if let Some(value) = [remote.as_ref(), local.get(key), scoped.get(key)]
                .into_iter()
                .flatten()
                .find(|value| replica::visualizer_value(key, value))
            {
                result[key] = value.clone();
            }
        }
        Ok(result)
    }

    fn portable_playback(
        &self,
        telegram: bool,
        video: bool,
        id: &str,
    ) -> Result<Option<(&'static str, String)>> {
        if telegram {
            return Ok((!video && backup::telegram_message_id(id))
                .then(|| ("musicPositions", id.to_owned())));
        }
        Ok(
            backup::local_identity(&self.repository, self.scope(), id, video)?.map(|digest| {
                if video {
                    ("localVideo", format!("{digest}:position"))
                } else {
                    ("musicPositions", format!("media:{digest}"))
                }
            }),
        )
    }

    fn bookmark_scope(
        &self,
        telegram: bool,
        video: bool,
        expected: Option<&str>,
    ) -> Result<(String, &'static str)> {
        let scope = if telegram {
            if let Some(expected) = expected {
                if self.saved_telegram_account()?.as_deref() != Some(expected) {
                    return Err(Error::StaleGeneration);
                }
                telegram_scope(self.scope(), expected)
            } else if self.telegram_account.is_none() {
                return Err(Error::InvalidTransition);
            } else {
                self.media_scope()
            }
        } else {
            if expected.is_some() {
                return Err(Error::InvalidInput);
            }
            self.scope().to_owned()
        };
        Ok((
            scope,
            if video {
                "video_bookmark"
            } else {
                "music_bookmark"
            },
        ))
    }

    fn saved_telegram_account(&self) -> Result<Option<String>> {
        self.repository
            .load_document(self.scope(), "telegram_selected_account")
    }

    fn telegram_session(&self) -> Value {
        json!({
            "authorization":self.authorization,
            "resume_saved_session":self.resume_telegram,
            "typed_lifecycle":true,
            "restore_protocol":1,
            "recover_account":true,
            "protected_bootstrap":true,
            "prepare_sign_in":true,
            "restore_startup_proxy":true,
            "managed_repair":true,
            "reconnect_repair":true,
            "chat_state":true,
            "reopen_closed_session":self.foreground
                && self.telegram_account.is_some()
                && self.resume_telegram
                && matches!(self.authorization, Authorization::Closed),
        })
    }

    fn saved_play_counts(&self, expected: &str) -> Result<Value> {
        let (scope, _) = self.bookmark_scope(true, false, Some(expected))?;
        let mut query = self.repository.db.prepare_cached(
            "SELECT id,plays FROM native_playback_activity
             WHERE scope=?1 AND telegram=1 AND video=0 AND plays>0 ORDER BY plays DESC,id LIMIT 50000")?;
        let mut counts: std::collections::BTreeMap<String, (u64, u64)> = query
            .query_map([scope], |row| Ok((row.get(0)?, (row.get(1)?, 0))))?
            .collect::<rusqlite::Result<_>>()?;
        if let Some((owner, device)) = self.worker.identity() {
            let mut query = self.repository.db.prepare_cached(
                "SELECT json_extract(body,'$.path[1]'),json_extract(body,'$.path[2]'),json_extract(body,'$.value.plays')
                 FROM app_record WHERE account=?1 AND json_extract(body,'$.path[0]')='listenTrack'
                 AND json_extract(body,'$.value.plays')>0 ORDER BY version DESC,id")?;
            let mut rows = query.query([owner])?;
            while let Some(row) = rows.next()? {
                let id: String = row.get(0)?;
                if !backup::telegram_message_id(&id)
                    || counts.len() >= 50_000 && !counts.contains_key(&id)
                {
                    continue;
                }
                let origin: String = row.get(1)?;
                let plays: u64 = row.get(2)?;
                let total = counts.entry(id).or_default();
                if origin == device {
                    total.0 = total.0.max(plays);
                } else {
                    total.1 = total.1.saturating_add(plays);
                }
            }
        }
        Ok(json!(
            counts
                .into_iter()
                .map(|(id, (own, other))| (id, own.saturating_add(other)))
                .collect::<std::collections::BTreeMap<_, _>>()
        ))
    }

    fn catalogue_inherited_edits(&self, chat: i64, expected_account: &str) -> Result<Value> {
        let (scope, _) = self.bookmark_scope(true, true, Some(expected_account))?;
        let edits: Option<serde_json::Map<String, Value>> = self
            .repository
            .load_document(&scope, "flutter_catalogue_edits")?;
        let pins = self.video_season_pin_records(&scope, chat)?;
        Ok(json!({"edits":edits,"pins":pins}))
    }

    fn video_tools(&self) -> Result<Value> {
        self.repository
            .load_document::<video_tools::VideoTools>(self.scope(), "local_video_tools")?
            .view()
    }

    fn video_presentation(&self, scope: &str) -> Result<Value> {
        let get = |path| -> Result<Option<Value>> {
            self.worker
                .account()
                .map(|owner| replica::live_field(&self.repository.db, owner, path))
                .transpose()
                .map(Option::flatten)
        };
        let scopes = [self.scope(), scope];
        let mut result = serde_json::Map::new();
        for key in backup::VIDEO_PRESENTATION {
            let mut value = get(vec!["videoSetting".into(), key.into()])?;
            for scope in scopes {
                if value.is_none() {
                    value = self
                        .repository
                        .load_document(scope, &format!("flutter_backup:video:{key}"))?;
                }
            }
            if let Some(value) = value {
                result.insert(key.into(), value);
            }
        }
        let mut layouts = serde_json::Map::new();
        for scope in scopes.into_iter().rev() {
            let stored: Value = self
                .repository
                .load_document(scope, "flutter_backup:video:controlLayouts")?;
            if let Some(stored) = stored.as_object() {
                layouts.extend(stored.clone());
            }
        }
        if let Some(owner) = self.worker.account() {
            for zone in backup::VIDEO_ZONES {
                match replica::field_state(
                    &self.repository.db,
                    owner,
                    vec!["videoRecord".into(), "controlLayouts".into(), zone.into()],
                )? {
                    Some(Some(value))
                        if backup::valid_presentation("controlLayouts", Some(zone), &value) =>
                    {
                        layouts.insert(zone.into(), value);
                    }
                    Some(None) => {
                        layouts.remove(zone);
                    }
                    _ => {}
                }
            }
        }
        layouts.retain(|_, value| !value.is_null());
        result.insert("controlLayouts".into(), Value::Object(layouts));
        Ok(Value::Object(result))
    }

    fn media_scope(&self) -> String {
        telegram_scope(self.scope(), self.telegram_account.as_deref().unwrap_or(""))
    }

    pub fn media_source(&self, scope: &str) -> Result<repository::MediaSource> {
        self.repository.media_source(&self.media_scope(), scope)
    }

    fn emit(&mut self, service: &'static str, change: Value) {
        self.sequence += 1;
        if self.events.len() >= EVENT_LIMIT {
            self.events.pop_front();
        }
        self.events.push_back(Event {
            sequence: self.sequence,
            generation: self.generation,
            service,
            change,
        });
    }

    pub fn subscribe(&self) -> Result<u64> {
        if self.closed {
            return Err(Error::Closed);
        }
        Ok(self.sequence)
    }

    pub fn events(&self, cursor: &mut u64, limit: usize) -> Result<Value> {
        if self.closed {
            return Err(Error::Closed);
        }
        if !(1..=64).contains(&limit) {
            return Err(Error::Limit);
        }
        if self
            .events
            .front()
            .is_some_and(|event| event.sequence > cursor.saturating_add(1))
        {
            *cursor = self.sequence;
            return Ok(json!({"reset": self.state(), "sequence":self.sequence, "events":[]}));
        }
        let events: Vec<_> = self
            .events
            .iter()
            .filter(|event| event.sequence > *cursor)
            .take(limit)
            .collect();
        if let Some(last) = events.last() {
            *cursor = last.sequence;
        }
        Ok(json!({"events": events, "sequence":cursor}))
    }
}

fn telegram_scope(local: &str, telegram: &str) -> String {
    // Length framing separates the primary and Telegram account identifiers.
    format!("{}:{local}{telegram}", local.len())
}

fn preference_mirror(preferences: &Preferences) -> Result<String> {
    Ok(format!("{:x}", Sha256::digest(encode(preferences)?)))
}

fn load_account(
    repository: &Repository,
    account: Option<&str>,
) -> Result<(Preferences, Queue, usize)> {
    if let Some(account) = account {
        valid_key(account, 128)?;
    }
    let scope = account.unwrap_or("");
    let preferences: Preferences = repository.load_document(scope, "preferences")?;
    let mut queue: Queue = repository.load_document(scope, "queue")?;
    preferences.validate()?;
    queue.validate()?;
    let edits = repository.queue_edits(scope)?;
    let count = edits.len();
    for edit in edits {
        queue.validate_edit(&edit).map_err(|_| Error::Storage)?;
        queue.apply(edit);
    }
    Ok((preferences, queue, count))
}

fn valid_key(value: &str, max: usize) -> Result<()> {
    if value.is_empty() || value.len() > max || value.chars().any(char::is_control) {
        Err(Error::InvalidInput)
    } else {
        Ok(())
    }
}

fn encode<T: Serialize>(value: &T) -> Result<String> {
    serde_json::to_string(value).map_err(|_| Error::InvalidInput)
}

fn decode<T: serde::de::DeserializeOwned>(value: &str) -> Result<T> {
    serde_json::from_str(value).map_err(|_| Error::Storage)
}

#[cfg(test)]
mod queue_tests {
    use super::*;

    #[test]
    fn undo_preference_restore_preserves_subsequent_changes() {
        let mut app = Application::open(Configuration {
            storage: None,
            account: None,
        })
        .unwrap();
        let restored = serde_json::from_value(json!({"volume":42.0,"repeat":"all"})).unwrap();
        let text = backup::export(&restored, "2026-12-14T00:00:00Z").unwrap()["text"]
            .as_str()
            .unwrap()
            .to_owned();
        let mut run = |command| {
            app.command(Envelope {
                generation: 1,
                command,
            })
            .unwrap()
        };
        run(Command::RestorePreferenceBackup { text });
        run(Command::SetVolume { volume: 55.0 });
        assert_eq!(run(Command::UndoPreferenceRestore)["undone"], 1);
        assert_eq!(run(Command::UndoPreferenceRestore)["undone"], 0);
        let preferences = app.query(Query::Preferences).unwrap();
        assert_eq!(preferences["volume"], 55.0);
        assert_eq!(preferences["repeat"], "off");
    }

    #[test]
    fn captured_queue_repeat_and_manual_navigation() {
        assert_eq!(queue_destination(10, Some(9), 1, Repeat::Off, true), None);
        assert_eq!(
            queue_destination(10, Some(9), 1, Repeat::One, true),
            Some(9)
        );
        assert_eq!(queue_destination(10, Some(9), 1, Repeat::One, false), None);
        assert_eq!(
            queue_destination(10, Some(9), 1, Repeat::All, false),
            Some(0)
        );
        assert_eq!(
            queue_destination(10, Some(0), -1, Repeat::All, false),
            Some(9)
        );
        assert_eq!(queue_destination(0, Some(0), -1, Repeat::All, false), None);
    }

    #[test]
    fn native_bootstrap_binds_the_validated_vault_and_clears_resume_on_sign_out() {
        let mut app = Application::open(Configuration {
            storage: None,
            account: None,
        })
        .unwrap();
        let generation = app.generation().unwrap();
        let raw = r#"{"apiId":23,"apiHash":"01234567890123456789012345678901","databaseKey":"encryption\/key","libraryIndexScope":"signed-in\/account"}"#;
        let response = app
            .command(Envelope {
                generation,
                command: Command::BootstrapTelegramAccount {
                    windows_vault: None,
                    credentials: Some(raw.into()),
                },
            })
            .unwrap();
        assert_eq!(response["generation"], generation + 1);
        assert_ne!(response["account"], response["media_cache"]);
        assert!(!response.to_string().contains("encryption/key"));
        assert_eq!(
            app.query(Query::TelegramSession).unwrap()["resume_saved_session"],
            true
        );
        assert!(
            app.command(Envelope {
                generation,
                command: Command::ForgetTelegramAccount
            })
            .is_err()
        );
        app.command(Envelope {
            generation: generation + 1,
            command: Command::ForgetTelegramAccount,
        })
        .unwrap();
        let session = app.query(Query::TelegramSession).unwrap();
        assert_eq!(session["resume_saved_session"], false);
        assert_eq!(session["saved_account"], Value::Null);
    }

    #[test]
    fn playback_bookmarks_are_account_scoped_and_completed_tracks_start_over() {
        let config = Configuration {
            storage: None,
            account: Some("installation".into()),
        };
        let mut app = Application::open(config).unwrap();
        let run = |app: &mut Application, command| {
            app.command(Envelope {
                generation: app.generation().unwrap(),
                command,
            })
            .unwrap()
        };
        let bind = |app: &mut Application, account: &str| {
            run(
                app,
                Command::SetTelegramAccount {
                    account: Some(account.into()),
                },
            )
        };
        let query = |app: &Application| {
            app.query(Query::PlaybackBookmark {
                telegram: true,
                video: true,
                expected_account: None,
                id: "-8:1".into(),
            })
            .unwrap()["position_ms"]
                .as_u64()
                .unwrap()
        };
        let save = |app: &mut Application, id: &str, position_ms| {
            run(
                app,
                Command::SavePlaybackBookmark {
                    telegram: true,
                    video: true,
                    expected_account: None,
                    bookmark: PlaybackBookmark {
                        id: id.into(),
                        position_ms,
                        duration_ms: 10_000,
                    },
                },
            )
        };
        bind(&mut app, "account-one");
        save(&mut app, "-8:1", 2_000);
        save(&mut app, "-8:2", 3_000);
        assert_eq!(query(&app), 2_000);
        bind(&mut app, "account-two");
        assert_eq!(query(&app), 0);
        bind(&mut app, "account-one");
        assert_eq!(query(&app), 2_000);
        save(&mut app, "-8:1", 9_990);
        assert_eq!(query(&app), 9_990);
        save(&mut app, "-8:1", 10_000);
        assert_eq!(query(&app), 0);
    }

    #[test]
    fn standalone_telegram_scope_restores_and_forgets_the_saved_account() {
        let root = std::env::temp_dir().join(format!(
            "auralis-standalone-telegram-{}",
            std::process::id()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let config = || Configuration {
            storage: Some(
                root.join("application.sqlite3")
                    .to_string_lossy()
                    .into_owned(),
            ),
            account: Some("installation".into()),
        };
        let bind = |app: &mut Application, account| {
            app.command(Envelope {
                generation: app.generation().unwrap(),
                command: Command::SetTelegramAccount { account },
            })
            .unwrap()
        };
        let scope = "d".repeat(64);
        {
            let mut app = Application::open(config()).unwrap();
            bind(&mut app, Some(scope.clone()));
            app.command(Envelope {
                generation: app.generation().unwrap(),
                command: Command::TelegramAuthorization {
                    state: "authorizationStateReady".into(),
                },
            })
            .unwrap();
        }
        let mut app = Application::open(config()).unwrap();
        let saved = app.query(Query::TelegramSession).unwrap();
        assert_eq!(saved["account"], Value::Null);
        assert_eq!(saved["saved_account"], scope);
        let generation = app.generation().unwrap();
        let recovered = app
            .command(Envelope {
                generation,
                command: Command::RecoverTelegramAccount,
            })
            .unwrap();
        assert_eq!(recovered["telegram_account"], scope);
        assert_eq!(app.generation().unwrap(), generation + 1);
        assert_eq!(
            app.query(Query::TelegramSession).unwrap()["resume_saved_session"],
            true
        );
        bind(&mut app, None);
        drop(app);
        let app = Application::open(config()).unwrap();
        assert_eq!(
            app.query(Query::TelegramSession).unwrap()["saved_account"],
            Value::Null
        );
        drop(app);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn journal_commit_precedes_mutation_and_older_writer_supersedes_unflushed_edits() {
        let config = || Configuration {
            storage: None,
            account: Some("account".into()),
        };
        let mut app = Application::open(config()).unwrap();
        // Exercise the durable branch on a private connection and reopen the
        // account from SQLite without calling the graceful checkpoint.
        app.durable = true;
        app.edit_queue(QueueEdit::Replace {
            ids: ["a", "b", "a"].map(String::from).to_vec(),
            selected: Some(2),
        })
        .unwrap();
        app.edit_queue(QueueEdit::Move { from: 0, to: 2 }).unwrap();
        app.edit_queue(QueueEdit::Insert {
            id: "next".into(),
            next: true,
        })
        .unwrap();
        let (_, replay, count) = load_account(&app.repository, Some("account")).unwrap();
        assert_eq!(count, 2);
        assert_eq!(replay.ids, ["b", "a", "next", "a"]);
        assert_eq!(replay.selected, Some(1));
        assert!(
            load_account(&app.repository, Some("other"))
                .unwrap()
                .1
                .ids
                .is_empty()
        );
        app.repository
            .db
            .execute_batch(
                "CREATE TRIGGER reject_edit BEFORE INSERT ON app_queue_edit
             BEGIN SELECT RAISE(ABORT, 'fixture'); END;",
            )
            .unwrap();
        assert!(app.edit_queue(QueueEdit::Select { index: 0 }).is_err());
        assert_eq!(app.queue.selected, Some(1));

        app.repository
            .db
            .execute(
                "UPDATE app_document SET body=?1 WHERE service='queue' AND account='account'",
                [r#"{"ids":["legacy"],"selected":0}"#],
            )
            .unwrap();
        let (_, legacy, count) = load_account(&app.repository, Some("account")).unwrap();
        assert_eq!(legacy.ids, ["legacy"]);
        assert_eq!(count, 0);
    }
}
