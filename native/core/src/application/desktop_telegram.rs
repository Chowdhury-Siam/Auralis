//! Serialized desktop adapter over TDLib's existing authorization and scanner.
use super::{
    desktop_stream::{Reply, Stream},
    service::{Error, portable_queue, room::BotSource},
};
use crate::telegram::Transport;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    ffi::CString,
    fs,
    path::PathBuf,
    sync::{Mutex, Weak},
    time::{Duration, Instant},
};

type Result<T> = std::result::Result<T, Error>;

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Request {
    Open {
        library: PathBuf,
        root: PathBuf,
        credentials: Option<String>,
        windows_vault: Option<PathBuf>,
        version: String,
    },
    Poll,
    Submit {
        value: String,
    },
    Discover,
    Publish {
        chat: i64,
        video: bool,
    },
    MusicCollections,
    HomeMix {
        day: i64,
        recent_ids: Vec<String>,
        #[serde(default)]
        hidden_channels: Vec<i64>,
        expected_account: String,
    },
    Browse {
        chat: i64,
        video: bool,
        offset: usize,
        search: String,
        revision: Option<Value>,
        membership: Option<String>,
    },
    CatalogueRefreshPlan {
        chat: i64,
        revision: i64,
        expected_account: String,
        #[serde(default)]
        scheduled: bool,
    },
    CatalogueRefreshCommit {
        chat: i64,
        revision: i64,
        offset: usize,
        results: BTreeMap<String, Value>,
        expected_account: String,
    },
    CataloguePage {
        chat: i64,
        revision: i64,
        offset: usize,
        group: Option<String>,
        projection: Option<String>,
    },
    PrepareSeries {
        chat: i64,
        revision: i64,
        provider: Option<Value>,
    },
    SeriesPage {
        chat: i64,
        revision: i64,
        ticket: u64,
        edition: Option<usize>,
        offset: usize,
    },
    Save {
        chat: i64,
        message: i64,
        video: bool,
    },
    CancelDownload,
    EditMusic {
        chat: i64,
        id: String,
        title: Option<String>,
        artist: Option<String>,
        album: Option<String>,
    },
    Stream {
        chat: i64,
        message: i64,
        video: bool,
        token: String,
        queue: Option<StreamCapture>,
    },
    ResumeMusic {
        queue: portable_queue::Queue,
        token: String,
        seed: String,
    },
    StopStream,
    FallbackVideo {
        source: String,
        step: Option<i8>,
        target: Option<usize>,
        ended: Option<bool>,
    },
    Saved {
        video: bool,
        offset: usize,
        revision: Option<i64>,
    },
    SavedPath {
        video: bool,
        id: String,
    },
    Close,
    SuspendForBackup,
    SignOut,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct StreamCapture {
    position: usize,
    revision: Value,
    membership: Option<String>,
    seed: String,
    series_ticket: Option<u64>,
    edition: Option<usize>,
    projection: Option<String>,
}

struct StreamQueue {
    video: bool,
    ticket: Option<u64>,
    restored: Vec<portable_queue::Track>,
    index: usize,
    count: usize,
    seed: String,
    attempted: bool,
    ended: bool,
    step: Option<i8>,
}

struct MixTarget {
    index: usize,
    key: String,
    media: Value,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct DownloadIntent {
    chat: i64,
    message: i64,
    video: bool,
    title: String,
}

enum Job {
    Authorization,
    Discover(bool),
    Publish {
        video: bool,
    },
    Watch,
    RoomPublicChat {
        media: DownloadIntent,
        token: String,
    },
    RoomBotUser {
        bot: BotSource,
        token: String,
    },
    RoomBotChat {
        bot: BotSource,
        token: String,
    },
    RoomBotStarted {
        bot: BotSource,
        token: String,
    },
    RoomBotHistory {
        bot: BotSource,
        token: String,
    },
    RoomChannel,
    Resolve {
        media: DownloadIntent,
        token: Option<String>,
    },
    ResolveMix {
        media: DownloadIntent,
        target: MixTarget,
    },
    Download {
        track: Value,
        downloaded: u64,
        last_change: Instant,
    },
    CancelDownload,
    SignOut,
}

pub(super) struct DesktopTelegram {
    transport: Transport,
    root: PathBuf,
    account: String,
    channels: BTreeMap<i64, String>,
    state: String,
    next: u64,
    pending: Option<(String, Job)>,
    completed: u64,
    scan_id: Option<String>,
    restore_watches: [bool; 2],
    error: Option<&'static str>,
    signed_out: bool,
    saved: Option<(PathBuf, Value)>,
    restore_download: Option<DownloadIntent>,
    stream: Option<Stream>,
    stream_queue: Option<StreamQueue>,
    mix_stream: Option<(Stream, MixTarget)>,
    room_bot_started: Option<String>,
    room_bot_retry: Option<Instant>,
    room_channel_reply: Option<Value>,
    broker: Weak<Mutex<Self>>,
    stream_reply: BTreeMap<String, Option<Reply>>,
}

// This adapter only opens trusted packaged TDLib. Its documented client
// functions can run on different threads. The app handle serializes all calls
// (including receive, which has a single consumer) and destruction.
unsafe impl Send for DesktopTelegram {}

impl DesktopTelegram {
    pub(super) fn open(
        library: PathBuf,
        root: PathBuf,
        credentials: Option<String>,
        windows_vault: Option<PathBuf>,
        version: String,
        expected: &str,
    ) -> Result<Self> {
        if !library.is_absolute() || !root.is_absolute() || !library.is_file() {
            return Err(Error::InvalidInput);
        }
        let (account, _) = match (credentials.as_deref(), windows_vault.as_deref()) {
            (Some(text), None) => crate::telegram_auth::vault::identity(text.as_bytes()),
            (None, Some(path)) => crate::telegram_auth::vault::windows_identity(path),
            _ => None,
        }
        .ok_or(Error::InvalidInput)?;
        if account != expected {
            return Err(Error::StaleGeneration);
        }
        let scoped = root.join("accounts").join(&account);
        let database = scoped.join("database");
        let files = scoped.join("cache");
        fs::create_dir_all(&database).map_err(|_| Error::Storage)?;
        fs::create_dir_all(&files).map_err(|_| Error::Storage)?;
        let transport = unsafe { Transport::open_library(&library) }.ok_or(Error::NotFound)?;
        let restore_download = crate::cache::read(&scoped.join("pending-download.json"), 4096)
            .ok()
            .flatten()
            .and_then(|bytes| serde_json::from_slice::<DownloadIntent>(&bytes).ok())
            .filter(|media| media.chat != 0 && media.message > 0 && media.title.len() <= 1024);
        let mut session = Self {
            transport,
            root,
            account,
            channels: BTreeMap::new(),
            state: "connecting".into(),
            next: 0,
            pending: None,
            completed: 0,
            scan_id: None,
            restore_watches: [false; 2],
            error: None,
            signed_out: false,
            saved: None,
            restore_download,
            stream: None,
            stream_queue: None,
            mix_stream: None,
            room_bot_started: None,
            room_bot_retry: None,
            room_channel_reply: None,
            broker: Weak::new(),
            stream_reply: BTreeMap::new(),
        };
        let mut target = json!({"account":session.account,"database_directory":database,"files_directory":files,
            "device_model":"Auralis Desktop","system_version":std::env::consts::OS,"application_version":version});
        let restore = if let Some(path) = windows_vault {
            target["path"] = json!(path);
            json!({"op":"restore_windows_vault","vault":target})
        } else {
            json!({"op":"restore_platform_vault","credentials":credentials,"vault":target})
        };
        session.authorize(restore, Job::Authorization)?;
        Ok(session)
    }

    pub(super) fn snapshot(&self) -> Value {
        let channels: Vec<_> = self
            .channels
            .iter()
            .map(|(id, title)| json!({"id":id,"title":title}))
            .collect();
        let download = self.pending.as_ref().and_then(|(_, job)| match job {
            Job::Resolve { token: None, .. } => Some(json!({"bytes":0,"size":null})),
            Job::Download {
                track, downloaded, ..
            } => Some(
                json!({"bytes":downloaded,"size":track["size"].as_u64().filter(|size| *size > 0)}),
            ),
            _ => None,
        });
        json!({"state":self.state,"account":self.account,"channels":channels,
            "busy":self.pending.is_some(),"completed":self.completed,"error":self.error,
            "signed_out":self.signed_out,"saved_path":self.saved.as_ref().map(|saved| &saved.0),
            "saved_media":self.saved.as_ref().map(|saved| &saved.1),"download":download,
            "stream_url":self.stream.as_ref().map(|stream| &stream.url)})
    }

    pub(super) fn fallback_video(
        &mut self,
        source: &str,
        step: Option<i8>,
        ended: bool,
        autoplay: bool,
        repeat: super::service::Repeat,
    ) -> Result<Value> {
        self.poll();
        if !self.video_stream_queue()
            || self
                .stream
                .as_ref()
                .is_none_or(|stream| stream.url != source)
        {
            return Ok(json!({"previous":false,"next":false,"pending":false}));
        }
        let capabilities = |broker: &Self| {
            json!({
                "previous":broker.can_step(-1, repeat),
                "next":broker.can_step(1, repeat),
                "pending":false
            })
        };
        if ended {
            if !autoplay {
                return Ok(capabilities(self));
            }
            if repeat == super::service::Repeat::One
                && let Some(url) = self.replay_stream()
            {
                let mut result = capabilities(self);
                result["replay"] = json!(url);
                return Ok(result);
            }
            self.waiting_for_next(true);
        } else if let Some(step) = step
            && !self.step_stream(step, repeat)?
        {
            return Ok(capabilities(self));
        }
        if !self.waiting_for_next(false) {
            return Ok(capabilities(self));
        }
        if let Some((_, key)) = self.poll_mix(repeat)?
            && let Some(media) = self.adopt_mix(&key)
        {
            let mut result = capabilities(self);
            result["media"] = media;
            return Ok(result);
        }
        if self.resolving_mix() {
            let mut result = capabilities(self);
            result["pending"] = json!(true);
            return Ok(result);
        }
        if self.manual_step() {
            self.cancel_step();
        } else {
            self.finish_stream_queue();
        }
        Ok(capabilities(self))
    }

    pub(super) fn handle(&mut self, request: Request) -> Result<Value> {
        match request {
            Request::Poll => self.poll(),
            Request::Submit { value } => {
                self.authorize(json!({"op":"submit", "value":value}), Job::Authorization)?
            }
            Request::SignOut => {
                self.authorize(json!({"op":"sign_out"}), Job::SignOut)?;
                self.clear_stream();
            }
            Request::Discover => self.discover(false)?,
            Request::Publish { chat, video } => {
                self.require_ready()?;
                let title = self.channels.get(&chat).ok_or(Error::NotFound)?;
                let repository = self.repository(video);
                fs::create_dir_all(repository.parent().ok_or(Error::Storage)?)
                    .map_err(|_| Error::Storage)?;
                self.scan(
                    json!({"op":"start","chat_id":chat,"title":title,"repository":repository,
                    "publish_only":true,"video":video}),
                    Job::Publish { video },
                )?;
            }
            Request::MusicCollections => {
                self.require_ready()?;
                let path = self.repository(false);
                if !path.is_file() {
                    return Ok(json!({"names":[]}));
                }
                return crate::music_repository::request(
                    &path,
                    br#"{"operation":"collections_names"}"#,
                )?
                .ok_or(Error::NotFound);
            }
            Request::HomeMix {
                day,
                mut recent_ids,
                hidden_channels,
                expected_account,
            } => {
                self.require_ready()?;
                if self.account != expected_account
                    || recent_ids.len() > 12
                    || hidden_channels.len() > 4096
                    || !(20000101..=99991231).contains(&day)
                {
                    return Err(Error::InvalidInput);
                }
                let repository = self.repository(false);
                let mut channels = Vec::new();
                if repository.is_file() {
                    for offset in (0..512).step_by(128) {
                        let request =
                            json!({"operation":"published_channels","offset":offset,"limit":128});
                        let page = crate::music_repository::request(
                            &repository,
                            &serde_json::to_vec(&request).map_err(|_| Error::InvalidInput)?,
                        )?
                        .ok_or(Error::NotFound)?;
                        let rows = page["channels"].as_array().ok_or(Error::InvalidInput)?;
                        channels.extend(
                            rows.iter()
                                .filter_map(|row| row["id"].as_i64())
                                .filter(|id| !hidden_channels.contains(id)),
                        );
                        if rows.len() < 128 {
                            break;
                        }
                    }
                }
                if channels.is_empty() {
                    return Ok(json!({"account":self.account,"tracks":[],"familiar":false}));
                }
                let query = |view: &str, limit: usize, ids: &[String], membership: Option<&str>| {
                    let input = json!({"channels":channels,"view":view,"sort":"title","search":"",
                        "offset":0,"limit":limit,"ids":ids,"membership":membership,"mix_seed":day});
                    let bytes = serde_json::to_vec(&input).map_err(|_| Error::InvalidInput)?;
                    crate::music_repository::request(&repository, &bytes)?.ok_or(Error::NotFound)
                };
                if let Ok(favorites) = query("favorites", 128, &[], Some(""))
                    && let Some(rows) = favorites["rows"].as_array()
                {
                    recent_ids.extend(
                        rows.iter()
                            .filter_map(|row| row["id"].as_str().map(str::to_owned)),
                    );
                }
                let mix = query("mix", 24, &recent_ids, None)?;
                let tracks = portable_queue::Queue::from_rows(&mix["rows"], 0, false)?.tracks;
                return Ok(
                    json!({"account":self.account,"tracks":tracks,"familiar":mix["familiar"].as_bool().unwrap_or(false)}),
                );
            }
            Request::Browse {
                chat,
                video,
                offset,
                search,
                revision,
                membership,
            } => {
                self.require_ready()?;
                let repository = self.repository(video);
                if !repository.is_file() {
                    return Ok(json!({"count":0,"rows":[],"revision":null}));
                }
                if video && membership.is_some() {
                    return Err(Error::InvalidInput);
                }
                let view = match membership.as_deref() {
                    None => "songs",
                    Some("") => "favorites",
                    Some(_) => "ordered",
                };
                let request = json!({"channels":[chat],"view":view,
                    "sort":if video {"newest"} else {"title"},"offset":offset,"limit":64,
                    "search":search,"revision":revision,"membership":membership});
                let input = serde_json::to_vec(&request).map_err(|_| Error::InvalidInput)?;
                return crate::music_repository::request(&repository, &input)?
                    .ok_or(Error::NotFound);
            }
            Request::CatalogueRefreshPlan {
                chat,
                revision,
                expected_account,
                scheduled,
            } => {
                self.require_ready()?;
                if self.account != expected_account || !self.channels.contains_key(&chat) {
                    return Err(Error::NotFound);
                }
                return self.video_series(json!({"operation":"video_mixed_refresh_plan","chat":chat,"revision":revision,"scheduled":scheduled}));
            }
            Request::CatalogueRefreshCommit {
                chat,
                revision,
                offset,
                results,
                expected_account,
            } => {
                return self.commit_catalogue(
                    chat,
                    &expected_account,
                    json!({"operation":"video_mixed_refresh_commit",
                    "chat":chat,"revision":revision,"offset":offset,"results":results}),
                );
            }
            Request::CataloguePage {
                chat,
                revision,
                offset,
                group,
                projection,
            } => {
                self.require_ready()?;
                if !self.channels.contains_key(&chat) {
                    return Err(Error::NotFound);
                }
                let result =
                    self.video_series(json!({"operation":"video_mixed_window","chat":chat,
                    "revision":revision,"offset":offset,"limit":64,"sort":"title","text":"",
                    "group":group,"projection":projection}))?;
                let groups = result["groups"].as_array().into_iter().flatten().filter_map(|row| {
                    Some(json!({"id":row[0].as_str()?,"title":row[4][0].as_str()?,"members":row[1].as_u64()?}))
                }).collect::<Vec<_>>();
                return Ok(
                    json!({"rows":if group.is_some() { result["tracks"].clone() } else { json!(groups) },
                    "revision":[revision],"projection":result["projection"],"count":result["count"]}),
                );
            }
            Request::PrepareSeries {
                chat,
                revision,
                provider,
            } => {
                return self.prepare_series(chat, revision, provider, BTreeMap::new());
            }
            Request::SeriesPage {
                chat,
                revision,
                ticket,
                edition,
                offset,
            } => {
                self.require_ready()?;
                if !self.channels.contains_key(&chat) {
                    return Err(Error::NotFound);
                }
                let mut result = self.video_series(json!({"operation":"video_series_page","chat":chat,
                    "revision":revision,"ticket":ticket,"edition":edition,"offset":offset,"limit":64,"sort":"title"}))?;
                let presentation: BTreeMap<String, String> = result["presentation"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|row| Some((row[0].as_str()?.into(), row[2].as_str()?.into())))
                    .collect();
                if let Some(rows) = result["rows"].as_array_mut() {
                    for row in rows {
                        if let Some(title) = row["id"].as_str().and_then(|id| presentation.get(id))
                        {
                            row["title"] = json!(title);
                        }
                    }
                }
                result["revision"] = json!([revision]);
                return Ok(result);
            }
            Request::Save {
                chat,
                message,
                video,
            } => {
                self.require_ready()?;
                if self.pending.is_some() {
                    return Err(Error::Busy);
                }
                let media = self.media_intent(chat, message, video)?;
                let bytes = serde_json::to_vec(&media).map_err(|_| Error::InvalidInput)?;
                crate::cache::write(&self.download_journal(), &bytes)
                    .map_err(|_| Error::Storage)?;
                self.restore_download = None;
                self.resolve(media, None)?;
                self.saved = None;
            }
            Request::CancelDownload => {
                self.clear_download_journal()?;
                self.cancel_download()?;
            }
            Request::EditMusic {
                chat,
                id,
                title,
                artist,
                album,
            } => {
                self.require_ready()?;
                let Some((channel, message)) = id.split_once(':') else {
                    return Err(Error::InvalidInput);
                };
                if !self.channels.contains_key(&chat)
                    || channel.parse::<i64>().ok() != Some(chat)
                    || !message.parse::<i64>().is_ok_and(|id| id > 0)
                {
                    return Err(Error::InvalidInput);
                }
                let repository = self.repository(false);
                if !repository.is_file() {
                    return Err(Error::NotFound);
                }
                let request = json!({"operation":"metadata_override", "id":id, "title":title,
                                     "artist":artist, "album":album});
                crate::music_repository::request(&repository, request.to_string().as_bytes())?
                    .ok_or(Error::NotFound)?;
            }
            Request::Stream {
                chat,
                message,
                video,
                token,
                queue,
            } => {
                if !Self::stream_token(&token) {
                    return Err(Error::InvalidInput);
                }
                let order = if let Some(capture) = queue {
                    Some(self.capture_stream_queue(chat, message, video, capture)?)
                } else {
                    None
                };
                self.cancel_mix();
                self.resolve(self.media_intent(chat, message, video)?, Some(token))?;
                self.clear_stream();
                self.stream_queue = order;
            }
            Request::ResumeMusic {
                mut queue,
                token,
                seed,
            } => {
                if !Self::stream_token(&token) || !Self::stream_token(&seed) {
                    return Err(Error::InvalidInput);
                }
                queue.validate()?;
                let track = queue.tracks.get(queue.selected).ok_or(Error::NotFound)?;
                let media = self.track_intent(&track.id)?;
                self.cancel_mix();
                self.resolve(media, Some(token))?;
                self.clear_stream();
                self.stream_queue = Some(StreamQueue {
                    video: false,
                    ticket: None,
                    index: queue.selected,
                    count: queue.tracks.len(),
                    restored: queue.tracks,
                    seed,
                    attempted: false,
                    ended: false,
                    step: None,
                    target: None,
                });
            }
            Request::FallbackVideo { .. } => return Err(Error::InvalidTransition),
            Request::StopStream => {
                self.clear_stream();
                if self.pending.as_ref().is_some_and(|(_, job)| {
                    matches!(
                        job,
                        Job::Resolve { token: Some(_), .. }
                            | Job::ResolveMix { .. }
                            | Job::RoomPublicChat { .. }
                            | Job::RoomBotUser { .. }
                            | Job::RoomBotChat { .. }
                            | Job::RoomBotStarted { .. }
                            | Job::RoomBotHistory { .. }
                    )
                }) && let Some((key, _)) = self.pending.take()
                {
                    self.transport.cancel(&key);
                }
            }
            Request::Saved {
                video,
                offset,
                revision,
            } => {
                let root = self.offline();
                if !root.is_dir() {
                    return Ok(json!({"count":0,"rows":[],"revision":null}));
                }
                return self.offline_request(json!({"op":"page","video":video,"offset":offset,
                    "limit":64,"revision":revision}));
            }
            Request::SavedPath { video, id } => {
                return self.offline_request(json!({"op":"locate","video":video,"id":id}));
            }
            Request::Open { .. } | Request::Close | Request::SuspendForBackup => {
                return Err(Error::InvalidTransition);
            }
        }
        Ok(self.snapshot())
    }

    fn cancel_download(&mut self) -> Result<()> {
        let file = match self.pending.as_ref().map(|(_, job)| job) {
            Some(Job::Resolve { token: None, .. }) => None,
            Some(Job::Download { track, .. }) => track["file"].as_i64(),
            _ => return Ok(()),
        };
        if let Some((key, _)) = self.pending.take() {
            self.transport.cancel(&key);
        }
        if let Some(id) = file {
            self.request(
                json!({"@type":"cancelDownloadFile","file_id":id,"only_if_pending":false}),
                Job::CancelDownload,
                5_000,
            )?;
        }
        Ok(())
    }

    fn media_intent(&self, chat: i64, message: i64, video: bool) -> Result<DownloadIntent> {
        let title = self.channels.get(&chat).ok_or(Error::NotFound)?;
        if chat == 0 || message <= 0 {
            return Err(Error::NotFound);
        }
        Ok(DownloadIntent {
            chat,
            message,
            video,
            title: title.clone(),
        })
    }

    pub(super) fn stream_room(
        &mut self,
        chat: i64,
        message: i64,
        username: Option<String>,
        bot: Option<BotSource>,
        token: String,
    ) -> Result<Value> {
        self.require_ready()?;
        if token.len() != 64 || !token.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return Err(Error::InvalidInput);
        }
        self.cancel_mix();
        let media = DownloadIntent {
            chat,
            message,
            video: false,
            title: self.channels.get(&chat).cloned().unwrap_or_default(),
        };
        if let Some(bot) = bot {
            if self
                .room_bot_retry
                .is_some_and(|retry| retry > Instant::now())
            {
                return Err(Error::Busy);
            }
            self.room_bot_retry = Some(Instant::now() + Duration::from_secs(5));
            if self.room_bot_started.as_deref() == Some(bot.proof.as_str()) {
                self.room_bot_history(bot, token)?;
            } else {
                self.request(
                    json!({"@type":"searchPublicChat","username":bot.username}),
                    Job::RoomBotChat { bot, token },
                    10_000,
                )?;
            }
        } else if let Some(username) = username.filter(|_| !self.channels.contains_key(&chat)) {
            self.request(
                json!({"@type":"searchPublicChat","username":username}),
                Job::RoomPublicChat { media, token },
                10_000,
            )?;
        } else {
            self.resolve(media, Some(token))?;
        }
        self.clear_stream();
        Ok(self.snapshot())
    }

    pub(super) fn room_request(&mut self, request: Value) -> Result<()> {
        self.require_ready()?;
        self.room_channel_reply = None;
        self.request(request, Job::RoomChannel, 8000)
    }

    pub(super) fn room_request_reply(&mut self) -> Option<Value> {
        self.poll();
        self.room_channel_reply.take()
    }

    pub(super) fn abort_room_request(&mut self) {
        self.room_channel_reply = None;
        if self
            .pending
            .as_ref()
            .is_some_and(|(_, job)| matches!(job, Job::RoomChannel))
            && let Some((key, _)) = self.pending.take()
        {
            self.transport.cancel(&key);
        }
    }

    fn room_bot_history(&mut self, bot: BotSource, token: String) -> Result<()> {
        self.request(
            json!({"@type":"getChatHistory","chat_id":bot.id,"from_message_id":0,
            "offset":0,"limit":30,"only_local":false}),
            Job::RoomBotHistory { bot, token },
            10_000,
        )
    }

    fn resolve(&mut self, media: DownloadIntent, token: Option<String>) -> Result<()> {
        self.require_ready()?;
        self.request(
            json!({"@type":"getMessage","chat_id":media.chat,"message_id":media.message}),
            Job::Resolve { media, token },
            15_000,
        )
    }

    fn download_journal(&self) -> PathBuf {
        self.root
            .join("accounts")
            .join(&self.account)
            .join("pending-download.json")
    }

    fn clear_download_journal(&mut self) -> Result<()> {
        self.restore_download = None;
        match fs::remove_file(self.download_journal()) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(Error::Storage),
            _ => Ok(()),
        }
    }

    fn stream_token(token: &str) -> bool {
        token.len() == 64 && token.bytes().all(|byte| byte.is_ascii_hexdigit())
    }

    fn clear_stream(&mut self) {
        self.stream = None;
        self.stream_queue = None;
        self.mix_stream = None;
        for key in std::mem::take(&mut self.stream_reply).keys() {
            self.transport.cancel(key);
        }
    }

    pub(super) fn commit_catalogue(
        &self,
        chat: i64,
        account: &str,
        request: Value,
    ) -> Result<Value> {
        self.require_ready()?;
        if self.account != account || !self.channels.contains_key(&chat) {
            return Err(Error::NotFound);
        }
        self.video_series(request)
    }

    pub(super) fn prepare_series(
        &self,
        chat: i64,
        revision: i64,
        provider: Option<Value>,
        pins: BTreeMap<String, u32>,
    ) -> Result<Value> {
        self.require_ready()?;
        let name = self.channels.get(&chat).ok_or(Error::NotFound)?;
        let fallback = json!({"names":[name],"providers":[],"base":null});
        let policy = provider
            .and_then(|response| super::service::channel_series_provider(name, response).ok())
            .unwrap_or(fallback);
        self.video_series(json!({"operation":"video_series_prepare","chat":chat,"revision":revision,
            "names":policy["names"],"providers":policy["providers"],"base":policy["base"],"pins":pins}))
    }

    fn video_series(&self, request: Value) -> Result<Value> {
        let bytes = serde_json::to_vec(&request).map_err(|_| Error::InvalidInput)?;
        crate::music_repository::request(&self.repository(true), &bytes)?
            .ok_or(Error::StaleGeneration)
    }

    fn music_queue(&self, request: Value) -> Result<Value> {
        let input = serde_json::to_vec(&request).map_err(|_| Error::InvalidInput)?;
        crate::music_repository::request(&self.repository(false), &input)?.ok_or(Error::NotFound)
    }

    fn capture_stream_queue(
        &self,
        chat: i64,
        message: i64,
        video: bool,
        capture: StreamCapture,
    ) -> Result<StreamQueue> {
        if !Self::stream_token(&capture.seed) {
            return Err(Error::InvalidInput);
        }
        self.require_ready()?;
        let view = match capture.membership.as_deref() {
            None => "songs",
            Some("") => "favorites",
            Some(_) => "ordered",
        };
        let id = format!("{chat}:{message}");
        let ticket = if video {
            if !self.channels.contains_key(&chat) {
                return Err(Error::NotFound);
            }
            let revision = capture.revision[0].as_i64().ok_or(Error::StaleGeneration)?;
            let request = if let Some(series) = capture.series_ticket {
                json!({"operation":"video_series_capture","chat":chat,"revision":revision,"ticket":series,
                    "edition":capture.edition,"sort":"title","media":id})
            } else if capture.projection.is_some() {
                json!({"operation":"video_mixed_capture","chat":chat,"revision":revision,"media":id,
                       "projection":capture.projection})
            } else {
                json!({"operation":"video_capture_browse","chat":chat,"revision":revision,"media":id,
                       "position":capture.position,"sort":"newest"})
            };
            self.video_series(request)?
        } else {
            self.music_queue(json!({"operation":"queue_create","id":id,
                "selected":capture.position,"query":{"channels":[chat],"view":view,"sort":"title",
                    "offset":0,"limit":64,"search":"","revision":capture.revision,"membership":capture.membership}}))?
        };
        Ok(StreamQueue {
            video,
            ticket: Some(ticket["queue"].as_u64().ok_or(Error::StaleGeneration)?),
            restored: Vec::new(),
            index: ticket["selected"]
                .as_u64()
                .and_then(|value| usize::try_from(value).ok())
                .ok_or(Error::Storage)?,
            count: ticket["count"]
                .as_u64()
                .and_then(|value| usize::try_from(value).ok())
                .ok_or(Error::Storage)?,
            seed: capture.seed,
            attempted: false,
            ended: false,
            step: None,
            target: None,
        })
    }

    fn track_intent(&self, id: &str) -> Result<DownloadIntent> {
        let (chat, message) = id.split_once(':').ok_or(Error::InvalidInput)?;
        self.media_intent(
            chat.parse().map_err(|_| Error::InvalidInput)?,
            message.parse().map_err(|_| Error::InvalidInput)?,
            false,
        )
    }

    pub(super) fn portable_queue(&self) -> Result<Option<portable_queue::Queue>> {
        let Some(queue) = self.stream_queue.as_ref().filter(|queue| !queue.video) else {
            return Ok(None);
        };
        if let Some(ticket) = queue.ticket {
            let start = (queue.index / portable_queue::LIMIT) * portable_queue::LIMIT;
            let end = queue.count.min(start + portable_queue::LIMIT);
            let mut rows = Vec::new();
            for offset in (start..end).step_by(128) {
                let page = self.music_queue(
                    json!({"operation":"queue_window","queue":ticket,"offset":offset,
                    "limit":(end-offset).min(128)}),
                )?;
                rows.extend(
                    page["rows"]
                        .as_array()
                        .ok_or(Error::Storage)?
                        .iter()
                        .cloned(),
                );
            }
            portable_queue::Queue::from_rows(&Value::Array(rows), queue.index - start, false)
                .map(Some)
        } else {
            Ok(Some(portable_queue::Queue {
                tracks: queue.restored.clone(),
                selected: queue.index,
                shuffled: false,
            }))
        }
    }

    pub(super) fn video_queue_page(&self, offset: usize, limit: usize) -> Result<Value> {
        if !(1..=64).contains(&limit) {
            return Err(Error::Limit);
        }
        let queue = self
            .stream_queue
            .as_ref()
            .filter(|queue| queue.video)
            .ok_or(Error::NotFound)?;
        let ticket = queue.ticket.ok_or(Error::NotFound)?;
        if offset >= queue.count {
            return Err(Error::InvalidInput);
        }
        let page = self.video_series(
            json!({"operation":"queue_window","queue":ticket,"offset":offset,"limit":limit}),
        )?;
        Ok(json!({
            "ticket":ticket,"selected":queue.index,"count":queue.count,"rows":page["rows"]
        }))
    }

    pub(super) fn select_video_queue(&mut self, ticket: u64, index: usize) -> Result<bool> {
        let queue = self.stream_queue.as_ref().ok_or(Error::NotFound)?;
        if !queue.video || queue.ticket != Some(ticket) || index >= queue.count {
            return Err(Error::StaleGeneration);
        }
        if index == queue.index {
            return Ok(false);
        }
        self.cancel_mix();
        let queue = self.stream_queue.as_mut().ok_or(Error::NotFound)?;
        queue.step = None;
        queue.target = Some(index);
        queue.attempted = false;
        Ok(true)
    }

    pub(super) fn video_stream_queue(&self) -> bool {
        self.stream_queue.as_ref().is_some_and(|queue| queue.video)
    }

    pub(super) fn next_stream_media(&self) -> Option<&Value> {
        self.mix_stream.as_ref().map(|(_, target)| &target.media)
    }

    pub(super) fn poll_mix(
        &mut self,
        repeat: super::service::Repeat,
    ) -> Result<Option<(String, String)>> {
        self.poll();
        if let Some((stream, target)) = &self.mix_stream {
            return Ok(Some((stream.url.clone(), target.key.clone())));
        }
        let Some(queue) = self
            .stream_queue
            .as_ref()
            .filter(|queue| !queue.attempted && queue.count > 1)
        else {
            return Ok(None);
        };
        if self.stream.is_none() || self.pending.is_some() {
            return Ok(None);
        }
        let Some(index) = queue
            .target
            .or_else(|| {
                super::service::queue_destination(
                    queue.count,
                    Some(queue.index),
                    queue.step.unwrap_or(1),
                    repeat,
                    queue.step.is_none(),
                )
            })
            .filter(|index| *index != queue.index)
        else {
            return Ok(None);
        };
        let track = if let Some(ticket) = queue.ticket {
            let request =
                json!({"operation":"queue_window","queue":ticket,"offset":index,"limit":1});
            let row = if queue.video {
                self.video_series(request)?
            } else {
                self.music_queue(request)?
            };
            let row = &row["rows"][0];
            portable_queue::Track {
                id: row["id"].as_str().ok_or(Error::NotFound)?.to_owned(),
                title: row["title"].as_str().unwrap_or_default().into(),
                artist: row["artist"].as_str().unwrap_or_default().into(),
            }
        } else {
            queue.restored.get(index).cloned().ok_or(Error::NotFound)?
        };
        let (chat, message) = track.id.split_once(':').ok_or(Error::InvalidInput)?;
        let media = self.media_intent(
            chat.parse().map_err(|_| Error::InvalidInput)?,
            message.parse().map_err(|_| Error::InvalidInput)?,
            queue.video,
        )?;
        let request = json!({"@type":"getMessage","chat_id":media.chat,"message_id":media.message});
        let key = format!(
            "{:x}",
            Sha256::digest(format!("auralis-crossfade:{}:{}", queue.seed, self.next))
        );
        let target = MixTarget {
            index,
            key,
            media: json!({"id":track.id,"title":track.title,"artist":track.artist,
            "account":self.account,"video":queue.video}),
        };
        self.request(request, Job::ResolveMix { media, target }, 8_000)?;
        if let Some(queue) = &mut self.stream_queue {
            queue.attempted = true;
        }
        Ok(None)
    }

    pub(super) fn adopt_mix(&mut self, key: &str) -> Option<Value> {
        if self
            .mix_stream
            .as_ref()
            .is_none_or(|(_, target)| target.key != key)
        {
            return None;
        }
        let (stream, target) = self.mix_stream.take()?;
        let queue = self.stream_queue.as_mut()?;
        queue.index = target.index;
        queue.attempted = false;
        queue.ended = false;
        queue.step = None;
        queue.target = None;
        let mut media = target.media;
        media["url"] = json!(stream.url);
        self.stream = Some(stream);
        Some(media)
    }

    pub(super) fn waiting_for_next(&mut self, ended: bool) -> bool {
        let Some(queue) = &mut self.stream_queue else {
            return false;
        };
        queue.ended |= ended;
        queue.ended || queue.step.is_some() || queue.target.is_some()
    }

    pub(super) fn can_step(&self, step: i8, repeat: super::service::Repeat) -> bool {
        self.stream_queue.as_ref().is_some_and(|queue| {
            super::service::queue_destination(queue.count, Some(queue.index), step, repeat, false)
                .is_some_and(|index| index != queue.index)
        })
    }

    pub(super) fn step_stream(&mut self, step: i8, repeat: super::service::Repeat) -> Result<bool> {
        if !matches!(step, -1 | 1) {
            return Err(Error::InvalidInput);
        }
        if !self.can_step(step, repeat) {
            return Ok(false);
        }
        self.cancel_mix();
        if let Some(queue) = &mut self.stream_queue {
            queue.step = Some(step);
            queue.target = None;
            queue.attempted = false;
        }
        Ok(true)
    }

    pub(super) fn manual_step(&self) -> bool {
        self.stream_queue
            .as_ref()
            .is_some_and(|queue| queue.step.is_some() || queue.target.is_some())
    }

    pub(super) fn cancel_step(&mut self) {
        self.cancel_mix();
        if let Some(queue) = &mut self.stream_queue {
            queue.step = None;
            queue.target = None;
        }
    }

    pub(super) fn replay_stream(&mut self) -> Option<String> {
        self.cancel_mix();
        let queue = self.stream_queue.as_mut()?;
        queue.ended = false;
        queue.attempted = false;
        Some(self.stream.as_ref()?.url.clone())
    }

    pub(super) fn resolving_mix(&self) -> bool {
        self.pending
            .as_ref()
            .is_some_and(|(_, job)| matches!(job, Job::ResolveMix { .. }))
    }

    pub(super) fn finish_stream_queue(&mut self) {
        self.cancel_mix();
        self.stream_queue = None;
    }

    pub(super) fn cancel_mix(&mut self) {
        self.mix_stream = None;
        if self
            .pending
            .as_ref()
            .is_some_and(|(_, job)| matches!(job, Job::ResolveMix { .. }))
            && let Some((key, _)) = self.pending.take()
        {
            self.transport.cancel(&key);
        }
    }

    pub(super) fn owns_stream(&self, url: &str) -> bool {
        self.stream.as_ref().is_some_and(|stream| stream.url == url)
            || self
                .mix_stream
                .as_ref()
                .is_some_and(|(stream, _)| stream.url == url)
    }

    pub(super) fn bind_stream(&mut self, broker: Weak<Mutex<Self>>) {
        self.broker = broker;
    }

    pub(super) fn stream_send(&mut self, mut data: Value, bytes: bool) -> Result<String> {
        self.require_ready()?;
        if self.stream_reply.len() >= 8 {
            return Err(Error::Busy);
        }
        self.next = self.next.checked_add(1).ok_or(Error::Limit)?;
        let key = if bytes {
            format!("auralis-media:{}", self.next)
        } else {
            self.next.to_string()
        };
        data["@extra"] = json!(key);
        let request = CString::new(data.to_string()).map_err(|_| Error::InvalidInput)?;
        if !self.transport.submit(&request, 3500) {
            return Err(Error::Busy);
        }
        self.stream_reply.insert(key.clone(), None);
        Ok(key)
    }

    pub(super) fn stream_reply(&mut self, key: &str, poll: bool) -> Option<Reply> {
        if !poll {
            self.stream_reply.remove(key);
            self.transport.cancel(key);
            return None;
        }
        self.poll();
        if self.stream_reply.get(key).is_some_and(Option::is_some) {
            return self.stream_reply.remove(key).flatten();
        }
        None
    }

    fn offline(&self) -> PathBuf {
        self.root
            .join("accounts")
            .join(&self.account)
            .join("offline")
    }

    fn offline_request(&self, command: Value) -> Result<Value> {
        let result = crate::offline_index::request(&self.offline(), command.to_string().as_bytes())
            .map_err(|_| Error::Storage)?;
        serde_json::from_slice(&result).map_err(|_| Error::Storage)
    }

    pub(super) fn require_ready(&self) -> Result<()> {
        (self.state == "authorizationStateReady")
            .then_some(())
            .ok_or(Error::InvalidTransition)
    }

    fn repository(&self, video: bool) -> PathBuf {
        self.root
            .join("library-index")
            .join(&self.account)
            .join(if video {
                "video-history.sqlite3"
            } else {
                "music-history.sqlite3"
            })
    }

    fn payload(&mut self, mut data: Value) -> Result<(String, Vec<u8>)> {
        if self.pending.is_some() || self.room_channel_reply.is_some() {
            return Err(Error::Busy);
        }
        self.next = self.next.checked_add(1).ok_or(Error::Limit)?;
        let key = self.next.to_string();
        data["@extra"] = json!(key);
        self.error = None;
        Ok((
            key,
            serde_json::to_vec(&data).map_err(|_| Error::InvalidInput)?,
        ))
    }

    fn authorize(&mut self, data: Value, job: Job) -> Result<()> {
        let (key, body) = self.payload(data)?;
        if self.transport.authorize(&body, 30_000) != 1 {
            return Err(Error::InvalidTransition);
        }
        self.pending = Some((key, job));
        Ok(())
    }

    fn scan(&mut self, data: Value, job: Job) -> Result<()> {
        let (key, body) = self.payload(data)?;
        if self.transport.scan_command(&body, 45_000) != 1 {
            return Err(Error::InvalidTransition);
        }
        self.pending = Some((key, job));
        Ok(())
    }

    fn request(&mut self, data: Value, job: Job, timeout: u32) -> Result<()> {
        let (key, body) = self.payload(data)?;
        let command = CString::new(body).map_err(|_| Error::InvalidInput)?;
        if !self.transport.submit(&command, timeout) {
            return Err(Error::Busy);
        }
        self.pending = Some((key, job));
        Ok(())
    }

    fn discover(&mut self, archive: bool) -> Result<()> {
        self.require_ready()?;
        self.scan(json!({"op":"discover","list":{"@type":if archive {"chatListArchive"} else {"chatListMain"}},
            "collect":true,"known":self.channels.keys().take(2048).collect::<Vec<_>>()}), Job::Discover(archive))
    }

    pub(super) fn suspend_for_backup(&mut self) -> Result<()> {
        self.require_ready()?;
        self.clear_stream();
        self.transport.send(c"{\"@type\":\"close\"}");
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(15);
        while self.state != "authorizationStateClosed" {
            if std::time::Instant::now() >= deadline {
                return Err(Error::Busy);
            }
            self.poll();
            std::thread::sleep(std::time::Duration::from_millis(25));
        }
        Ok(())
    }

    fn poll(&mut self) {
        let mut bytes = self.transport.poll_media();
        let mut events = Vec::new();
        while bytes.len() >= 8 {
            let head = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
            let payload = u32::from_le_bytes(bytes[4..8].try_into().unwrap());
            let size = head.saturating_add(if payload == u32::MAX {
                0
            } else {
                payload as usize
            });
            let Some(body) = bytes[8..].get(..size) else {
                break;
            };
            if payload == u32::MAX
                && let Ok(event) = serde_json::from_slice::<Value>(body)
            {
                events.push(event);
            }
            if payload != u32::MAX
                && let Ok(key) = std::str::from_utf8(&body[..head])
                && let Some(reply) = self.stream_reply.get_mut(key)
            {
                *reply = Some(Reply::Bytes(body[head..].to_vec()));
            }
            bytes = &bytes[8 + size..];
        }
        for event in events {
            if let Some(key) = event["@extra"].as_str()
                && let Some(reply) = self.stream_reply.get_mut(key)
            {
                *reply = Some(Reply::Json(event));
                continue;
            }
            let state = event["authorization_state"]["@type"].as_str().or_else(|| {
                event["@type"]
                    .as_str()
                    .filter(|kind| kind.starts_with("authorizationState"))
            });
            if let Some(state) = state {
                if state == "authorizationStateReady" && self.state != state {
                    self.restore_watches = [true; 2];
                }
                self.state = state.to_owned();
                if state == "authorizationStateLoggingOut" {
                    self.signed_out = true;
                }
                if state != "authorizationStateReady" {
                    self.clear_stream();
                }
                if state == "authorizationStateClosed" {
                    self.channels.clear();
                    if self.signed_out && self.clear_download_journal().is_err() {
                        self.error = Some("telegram_download_cleanup_failed");
                    }
                }
            }
            if let Some(chat) = event["auralis_chat_state"]["id"].as_i64() {
                if event["auralis_chat_state"]["listed"].as_bool() == Some(false) {
                    self.channels.remove(&chat);
                } else if let Some(title) = event["auralis_chat_state"]["title"].as_str() {
                    self.add_channel(chat, title);
                }
            }
            if event["@type"] == "updateFile"
                && let Some((
                    _,
                    Job::Download {
                        track,
                        downloaded,
                        last_change,
                    },
                )) = &mut self.pending
                && event["file"]["id"] == track["file"]
                && let Some(bytes) = event["file"]["local"]["downloaded_size"].as_u64()
                && bytes != *downloaded
            {
                *downloaded = bytes;
                *last_change = Instant::now();
            }
            if self
                .pending
                .as_ref()
                .is_some_and(|(key, _)| event["@extra"].as_str() == Some(key))
            {
                let (_, job) = self.pending.take().unwrap();
                if matches!(job, Job::RoomChannel) {
                    self.room_channel_reply = Some(event);
                    continue;
                }
                let is_mix = matches!(job, Job::ResolveMix { .. });
                if matches!(
                    event["@type"].as_str(),
                    Some("error" | "auralisRequestTimeout")
                ) || self.finish(job, &event).is_err()
                {
                    if is_mix {
                        continue;
                    }
                    self.error = Some("telegram_request_failed");
                    self.cancel_scan();
                }
            }
        }
        if self.pending.as_ref().is_some_and(|(_, job)| {
            matches!(job, Job::Download { last_change, .. } if last_change.elapsed() > Duration::from_secs(120))
        }) {
            let _ = self.cancel_download();
            self.error = Some("telegram_download_stalled");
        }
        if self.room_channel_reply.is_none()
            && self.pending.is_none()
            && self.state == "authorizationStateReady"
        {
            if let Some(media) = self.restore_download.take() {
                if self.resolve(media, None).is_ok() {
                    return;
                }
                self.error = Some("telegram_download_recovery_failed");
            }
            for video in [false, true] {
                if !std::mem::take(&mut self.restore_watches[usize::from(video)]) {
                    continue;
                }
                if !self.repository(video).is_file() {
                    continue;
                }
                if self.watch(video).is_err() {
                    self.error = Some("telegram_watch_failed");
                }
                if self.pending.is_some() {
                    break;
                }
            }
        }
    }

    fn cancel_scan(&mut self) {
        if let Some(scan) = self.scan_id.take() {
            let command = json!({"op":"cancel","scan":scan});
            self.transport
                .scan_command(command.to_string().as_bytes(), 0);
        }
    }

    fn watch(&mut self, video: bool) -> Result<()> {
        let path = self.repository(video);
        let mut channels = Vec::new();
        for offset in (0..2048).step_by(128) {
            let request = json!({"operation":"published_channels","offset":offset,"limit":128});
            let result = crate::music_repository::request(&path, request.to_string().as_bytes())?
                .ok_or(Error::NotFound)?;
            let rows = result["channels"].as_array().ok_or(Error::Storage)?;
            channels.extend(
                rows.iter()
                    .filter_map(|row| Some(json!([row["id"].as_i64()?, row["title"].as_str()?]))),
            );
            if rows.len() < 128 {
                break;
            }
        }
        if channels.is_empty() {
            return Ok(());
        }
        let attached = if video {
            self.transport.attach_video(&path)
        } else {
            self.transport.attach_music(&path)
        };
        if !attached {
            return Err(Error::Storage);
        }
        for channel in &channels {
            if let (Some(id), Some(title)) = (channel[0].as_i64(), channel[1].as_str()) {
                self.add_channel(id, title);
            }
        }
        self.scan(
            json!({"op":"watch","channels":channels,"video":video,"catch_up":true}),
            Job::Watch,
        )
    }

    fn add_channel(&mut self, id: i64, title: &str) {
        if self.channels.len() < 2048 || self.channels.contains_key(&id) {
            self.channels.insert(id, title.chars().take(256).collect());
        }
    }

    fn finish(&mut self, job: Job, event: &Value) -> Result<()> {
        let job = match job {
            Job::RoomBotUser { bot, token } => {
                if event["id"].as_i64() != Some(bot.id) || event["type"]["@type"] != "userTypeBot" {
                    return Err(Error::InvalidInput);
                }
                return self.request(
                    json!({"@type":"sendBotStartMessage","bot_user_id":bot.id,
                    "chat_id":bot.id,"parameter":bot.proof}),
                    Job::RoomBotStarted { bot, token },
                    10_000,
                );
            }
            Job::RoomBotChat { bot, token } => {
                if event["id"].as_i64() != Some(bot.id)
                    || event["type"]["@type"] != "chatTypePrivate"
                    || event["type"]["user_id"].as_i64() != Some(bot.id)
                {
                    return Err(Error::InvalidInput);
                }
                return self.request(
                    json!({"@type":"getUser","user_id":bot.id}),
                    Job::RoomBotUser { bot, token },
                    10_000,
                );
            }
            Job::RoomBotStarted { bot, token } => {
                if event["sending_state"]["@type"] == "messageSendingStateFailed" {
                    return Err(Error::InvalidInput);
                }
                self.room_bot_started = Some(bot.proof.clone());
                return self.room_bot_history(bot, token);
            }
            Job::RoomBotHistory { bot, token } => {
                let Some(message) = bot.message(event) else {
                    return Ok(());
                };
                return self.resolve(
                    DownloadIntent {
                        chat: bot.id,
                        message,
                        video: false,
                        title: String::new(),
                    },
                    Some(token),
                );
            }
            Job::RoomPublicChat { mut media, token } => {
                if event["id"].as_i64() != Some(media.chat) {
                    return Err(Error::NotFound);
                }
                media.title = event["title"]
                    .as_str()
                    .unwrap_or_default()
                    .chars()
                    .take(256)
                    .collect();
                return self.resolve(media, Some(token));
            }
            Job::ResolveMix { media, target } => {
                if self.stream_queue.is_none()
                    || event["id"].as_i64() != Some(media.message)
                    || event["chat_id"].as_i64() != Some(media.chat)
                {
                    return Err(Error::StaleGeneration);
                }
                let row = if media.video {
                    crate::telegram_scan::video_track(event, media.chat, &media.title)
                } else {
                    crate::telegram_scan::music_track(event, media.chat, &media.title)
                }
                .ok_or(Error::NotFound)?;
                let file = row["file"]
                    .as_i64()
                    .filter(|file| *file > 0)
                    .ok_or(Error::NotFound)?;
                let size = row["size"]
                    .as_u64()
                    .filter(|size| *size > 0 && *size <= i64::MAX as u64)
                    .ok_or(Error::NotFound)?;
                if !media.video
                    && self
                        .stream
                        .as_ref()
                        .is_some_and(|stream| stream.file == file)
                {
                    return Ok(());
                }
                let stream = Stream::start(
                    self.broker.clone(),
                    target.key.clone(),
                    file,
                    size,
                    row["mime"].as_str().unwrap_or(""),
                )?;
                self.mix_stream = Some((stream, target));
                return Ok(());
            }
            Job::Resolve { media, token } => {
                let DownloadIntent {
                    chat,
                    message,
                    video,
                    title,
                } = media;
                if event["id"].as_i64() != Some(message) || event["chat_id"].as_i64() != Some(chat)
                {
                    return Err(Error::InvalidInput);
                }
                let resolve = if video {
                    crate::telegram_scan::video_track
                } else {
                    crate::telegram_scan::music_track
                };
                let mut track = resolve(event, chat, &title).ok_or(Error::NotFound)?;
                let id = track["file"]
                    .as_i64()
                    .filter(|id| *id > 0)
                    .ok_or(Error::InvalidInput)?;
                if let Some(token) = token {
                    let size = track["size"]
                        .as_u64()
                        .filter(|size| *size > 0 && *size <= i64::MAX as u64)
                        .ok_or(Error::InvalidInput)?;
                    self.stream = Some(Stream::start(
                        self.broker.clone(),
                        token,
                        id,
                        size,
                        track["mime"].as_str().unwrap_or(""),
                    )?);
                    self.completed = self.completed.wrapping_add(1);
                    return Ok(());
                }
                if self.stream.as_ref().is_some_and(|stream| stream.file == id)
                    || self
                        .mix_stream
                        .as_ref()
                        .is_some_and(|(stream, _)| stream.file == id)
                {
                    return Err(Error::Busy);
                }
                track["video"] = json!(video);
                track["duration"] = json!(
                    track["duration_seconds"]
                        .as_i64()
                        .unwrap_or(0)
                        .saturating_mul(1000)
                );
                return self.request(
                    json!({"@type":"downloadFile","file_id":id,"priority":8,
                    "offset":0,"limit":0,"synchronous":true}),
                    Job::Download {
                        track,
                        downloaded: 0,
                        last_change: Instant::now(),
                    },
                    3_600_000,
                );
            }
            Job::Download { mut track, .. } => {
                if event["id"] != track["file"]
                    || event["local"]["is_downloading_completed"].as_bool() != Some(true)
                {
                    return Err(Error::InvalidInput);
                }
                let source = event["local"]["path"].as_str().ok_or(Error::InvalidInput)?;
                if track["size"].as_u64().unwrap_or(0) == 0 {
                    track["size"] = json!(event["size"].as_u64().ok_or(Error::InvalidInput)?);
                }
                let saved = self.offline_request(
                    json!({"op":"store_telegram_file","source_path":source,"track":&track}),
                )?;
                let path = PathBuf::from(saved["path"].as_str().ok_or(Error::Storage)?);
                self.saved = Some((
                    path,
                    json!({"id":track["id"],"title":track["title"],
                    "artist":track["artist"],"video":track["video"]}),
                ));
                self.clear_download_journal()?;
                self.completed = self.completed.wrapping_add(1);
                return Ok(());
            }
            Job::CancelDownload => return Ok(()),
            other => other,
        };
        if matches!(job, Job::Authorization | Job::SignOut) {
            if matches!(job, Job::SignOut) {
                self.signed_out = true;
                if self.state == "authorizationStateClosed" {
                    self.clear_download_journal()?;
                }
            }
            return Ok(());
        }
        if let Job::Discover(_) = job
            && let Some(rows) = event["tracks"].as_array()
        {
            for row in rows {
                if let (Some(id), Some(title)) = (row["id"].as_i64(), row["title"].as_str()) {
                    self.add_channel(id, title);
                }
            }
        }
        if event["done"].as_bool() == Some(false) {
            let scan = event["scan"].as_str().ok_or(Error::InvalidInput)?;
            self.scan_id = Some(scan.to_owned());
            return self.scan(json!({"op":"next","scan":scan}), job);
        }
        self.scan_id = None;
        if let Job::Publish { video } = job {
            return self.watch(video);
        }
        if matches!(job, Job::Discover(false)) {
            return self.discover(true);
        }
        self.completed = self.completed.wrapping_add(1);
        Ok(())
    }
}

impl Drop for DesktopTelegram {
    fn drop(&mut self) {
        self.transport
            .send(&CString::new("{\"@type\":\"close\"}").unwrap());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::{c_char, c_void};

    unsafe extern "C" fn create() -> *mut c_void {
        std::ptr::dangling_mut::<u8>().cast()
    }
    unsafe extern "C" fn send(_: *mut c_void, _: *const c_char) {}
    unsafe extern "C" fn receive(_: *mut c_void, _: f64) -> *const c_char {
        std::ptr::null()
    }
    unsafe extern "C" fn destroy(_: *mut c_void) {}

    #[test]
    fn saves_verified_media_only_in_its_telegram_account() {
        let root =
            std::env::temp_dir().join(format!("auralis-desktop-download-{}", std::process::id()));
        let account = "a".repeat(64);
        let cache = root.join("accounts").join(&account).join("cache");
        fs::create_dir_all(&cache).unwrap();
        let source = cache.join("media.mp3");
        fs::write(&source, b"audio").unwrap();
        let foreign = root.join("outside.mp3");
        fs::write(&foreign, b"audio").unwrap();
        let transport = unsafe { Transport::new(create, send, receive, destroy) }.unwrap();
        let mut adapter = DesktopTelegram {
            transport,
            root: root.clone(),
            account,
            channels: BTreeMap::new(),
            state: "authorizationStateReady".into(),
            next: 0,
            pending: None,
            completed: 0,
            scan_id: None,
            restore_watches: [false; 2],
            error: None,
            signed_out: false,
            saved: None,
            restore_download: None,
            stream: None,
            stream_queue: None,
            mix_stream: None,
            broker: Weak::new(),
            stream_reply: BTreeMap::new(),
            room_bot_started: None,
            room_bot_retry: None,
            room_channel_reply: None,
        };
        let track = json!({"id":"-200:15","title":"Name","artist":"","source":"Channel",
            "mime":"audio/mpeg","video":false,"size":5,"duration":2100,"date":0,"file":42});
        let event = |path: &std::path::Path, id, finished| {
            json!({"id":id,"local":{
            "path":path,"is_downloading_completed":finished}})
        };
        for value in [
            event(&foreign, 42, true),
            event(&source, 44, true),
            event(&source, 42, false),
        ] {
            assert!(
                adapter
                    .finish(
                        Job::Download {
                            track: track.clone(),
                            downloaded: 0,
                            last_change: Instant::now(),
                        },
                        &value
                    )
                    .is_err()
            );
            assert!(adapter.saved.is_none());
        }
        adapter
            .finish(
                Job::Download {
                    track,
                    downloaded: 0,
                    last_change: Instant::now(),
                },
                &event(&source, 42, true),
            )
            .unwrap();
        let saved = &adapter.saved.as_ref().unwrap().0;
        assert!(saved.starts_with(adapter.offline()));
        assert_eq!(fs::read(saved).unwrap(), b"audio");
        let page = adapter
            .handle(Request::Saved {
                video: false,
                offset: 0,
                revision: None,
            })
            .unwrap();
        assert_eq!(page["rows"][0]["id"], "-200:15");
        adapter.account = "b".repeat(64);
        let page = adapter
            .handle(Request::Saved {
                video: false,
                offset: 0,
                revision: None,
            })
            .unwrap();
        assert_eq!(page["count"], 0);
        fs::remove_dir_all(root).unwrap();
    }
}
