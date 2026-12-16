use crate::telegram_library::Module;

#[path = "telegram_chat.rs"]
mod chat_projection;
use std::{
    ffi::{CStr, c_char, c_void},
    ptr::NonNull,
    time::{Duration, Instant},
};

pub type Create = unsafe extern "C" fn() -> *mut c_void;
pub type Send = unsafe extern "C" fn(*mut c_void, *const c_char);
pub type Receive = unsafe extern "C" fn(*mut c_void, f64) -> *const c_char;
pub type Destroy = unsafe extern "C" fn(*mut c_void);

#[path = "telegram_repair_jobs.rs"]
mod repair_jobs;

const MAX_BATCH: usize = 64;
const TARGET_BYTES: usize = 256 * 1024;

struct Restore {
    key: String,
    parameters: Option<serde_json::Value>,
    deadline: Instant,
}

impl Restore {
    fn token(&self, stage: &str) -> String {
        format!("auralis-restore:{stage}:{}", self.key)
    }

    fn wire(&self, mut message: serde_json::Value, stage: &str) -> std::ffi::CString {
        message["@extra"] = serde_json::json!(self.token(stage));
        std::ffi::CString::new(message.to_string()).expect("JSON contains no literal nul")
    }
}

/// One TDLib client, with its own ordered event queue. The owner serializes
/// calls and must keep the TDLib module loaded through destruction.
pub struct Transport {
    client: NonNull<c_void>,
    _module: Option<Module>,
    send: Send,
    receive: Receive,
    destroy: Destroy,
    batch: Vec<u8>,
    requests: crate::telegram_requests::Requests,
    authorization: crate::telegram_auth::Authorization,
    restore: Option<Restore>,
    startup_proxy: Option<(String, &'static str, Instant)>,
    scans: crate::telegram_scan::Scans,
    repairs: repair_jobs::RepairJobs,
    chats: chat_projection::Chats,
    music_live: Option<crate::music_repository::Live>,
    video_live: Option<crate::music_repository::Live>,
    repository_paths: [Option<String>; 2],
    local_replies: std::collections::VecDeque<Vec<u8>>,
    scan_replay: Option<(String, String, Vec<u8>)>,
}

impl Transport {
    /// # Safety
    /// Every function must belong to the same live TDLib module and have the
    /// semantics of the corresponding td_json_client_* function.
    pub unsafe fn new(
        create: Create,
        send: Send,
        receive: Receive,
        destroy: Destroy,
    ) -> Option<Self> {
        Some(Self {
            client: NonNull::new(unsafe { create() })?,
            _module: None,
            send,
            receive,
            destroy,
            batch: Vec::new(),
            requests: Default::default(),
            authorization: Default::default(),
            restore: None,
            startup_proxy: None,
            scans: Default::default(),
            repairs: Default::default(),
            chats: Default::default(),
            music_live: None,
            video_live: None,
            repository_paths: Default::default(),
            local_replies: Default::default(),
            scan_replay: None,
        })
    }

    /// # Safety
    /// The module at `path` must be a trusted TDLib implementation.
    pub unsafe fn open_library(path: &std::path::Path) -> Option<Self> {
        type Execute = unsafe extern "C" fn(*const c_char) -> *const c_char;

        let module = Module::open(path)?;
        let create = module.symbol(c"td_json_client_create")?;
        let send = module.symbol(c"td_json_client_send")?;
        let receive = module.symbol(c"td_json_client_receive")?;
        let destroy = module.symbol(c"td_json_client_destroy")?;
        let execute = module.symbol(c"td_execute")?;
        let mut transport = unsafe {
            let execute = std::mem::transmute::<*mut c_void, Execute>(execute.as_ptr());
            execute(c"{\"@type\":\"setLogVerbosityLevel\",\"new_verbosity_level\":0}".as_ptr());
            Self::new(
                std::mem::transmute::<*mut c_void, Create>(create.as_ptr()),
                std::mem::transmute::<*mut c_void, Send>(send.as_ptr()),
                std::mem::transmute::<*mut c_void, Receive>(receive.as_ptr()),
                std::mem::transmute::<*mut c_void, Destroy>(destroy.as_ptr()),
            )?
        };
        transport._module = Some(module);
        Some(transport)
    }

    pub fn send(&self, request: &CStr) {
        unsafe { (self.send)(self.client.as_ptr(), request.as_ptr()) };
    }

    /// The first event can exceed TARGET_BYTES. Every event received is
    /// returned exactly once, including large events and close notifications.
    pub fn poll(&mut self) -> &[u8] {
        self.batch.clear();
        self.batch.push(b'[');
        for index in 0..MAX_BATCH {
            let event = unsafe { (self.receive)(self.client.as_ptr(), 0.0) };
            if event.is_null() {
                break;
            }
            if index != 0 {
                self.batch.push(b',');
            }
            self.batch
                .extend_from_slice(unsafe { CStr::from_ptr(event) }.to_bytes());
            if self.batch.len() >= TARGET_BYTES {
                break;
            }
        }
        if self.batch.len() == 1 {
            self.batch.clear();
        } else {
            self.batch.push(b']');
        }
        &self.batch
    }
    pub fn submit(&mut self, request: &CStr, timeout_ms: u32) -> bool {
        let waiting = self.requests.has_waiting();
        if !self.requests.submit(request, timeout_ms, Instant::now()) {
            return false;
        }
        if !waiting {
            self.dispatch();
        }
        true
    }

    pub fn auth_state(&self) -> i32 {
        self.authorization.state()
    }

    pub fn authorize(&mut self, action: &[u8], timeout_ms: u32) -> i32 {
        use crate::telegram_auth::{INVALID_INPUT, INVALID_STATE, Plan};
        let request = match self.authorization.plan(action) {
            Ok(Plan::Request(request)) => request,
            Ok(Plan::Restore {
                key,
                parameters,
                status_known,
                proxy,
                proxy_unavailable,
            }) => {
                if self.restore.is_some() {
                    return INVALID_STATE;
                }
                if !(1..=3_600_000).contains(&timeout_ms) || !self.requests.reserve_local(&key) {
                    return INVALID_INPUT;
                }
                let mut restore = Restore {
                    key,
                    parameters: Some(parameters),
                    deadline: Instant::now() + Duration::from_millis(timeout_ms.into()),
                };
                if proxy_unavailable {
                    self.local_replies
                        .push_back(br#"{"@type":"auralisTelegramStartupProxyError"}"#.to_vec());
                }
                self.startup_proxy = proxy.map(|(request, expected)| {
                    self.send(&restore.wire(request, "proxy"));
                    (
                        restore.token("proxy"),
                        expected,
                        Instant::now() + Duration::from_secs(8),
                    )
                });
                if status_known {
                    let parameters = restore.parameters.take().expect("configuration");
                    self.send(&restore.wire(parameters, "configure"));
                } else {
                    self.send(&restore.wire(
                        serde_json::json!({"@type":"getAuthorizationState"}),
                        "status",
                    ));
                }
                self.restore = Some(restore);
                return 1;
            }
            Err(code) => return code,
        };
        let Ok(body) = std::ffi::CString::new(request.to_string()) else {
            return INVALID_INPUT;
        };
        i32::from(self.submit(&body, timeout_ms))
    }

    fn acknowledge_local(&mut self, key: &str) -> i32 {
        if self.local_replies.len() >= MAX_BATCH {
            return 0;
        }
        if !self.requests.reserve_local(key) {
            return -1;
        }
        self.local_replies.push_back(
            serde_json::json!({"@type":"ok","@extra":key})
                .to_string()
                .into_bytes(),
        );
        1
    }

    pub fn scan_command(&mut self, data: &[u8], timeout_ms: u32) -> i32 {
        use crate::telegram_scan::{Command, Dispatch};
        let Ok(command) = serde_json::from_slice(data) else {
            return -1;
        };
        if let Command::Cancel { scan } = command {
            if let Some(key) = self.scans.cancel(&scan) {
                self.requests.cancel(&key);
            }
            if self
                .scan_replay
                .as_ref()
                .is_some_and(|(id, _, _)| id == &scan)
            {
                self.scan_replay = None;
            }
            return 1;
        }
        if self.scan_replay.is_some() {
            return 0;
        }
        let (scan, key, dispatch) = match command {
            Command::Watch {
                key,
                channels,
                video,
                catch_up,
            } => {
                if channels.len() > 2048 {
                    return -1;
                }
                let status = self.acknowledge_local(&key);
                if status == 1 {
                    self.repairs.watch(video, channels, catch_up);
                }
                return status;
            }
            Command::RepairWatched {
                key,
                chat_id,
                video,
            } => {
                let status = self.acknowledge_local(&key);
                if status == 1 {
                    self.repairs.dirty(chat_id, video);
                }
                return status;
            }
            Command::Repair {
                key,
                chat_id,
                title,
                repository,
                video,
            } => {
                let attach = if video {
                    self.video_live.is_none()
                } else {
                    self.music_live.is_none()
                }
                .then(|| repository.clone());
                let result = self.repairs.start(
                    &mut self.requests,
                    &mut self.scans,
                    repair_jobs::Start {
                        host: key,
                        channel: (chat_id, title),
                        repository,
                        video,
                        timeout: timeout_ms,
                        automatic: false,
                    },
                );
                if result == 1 {
                    if let Some(path) = attach {
                        if video {
                            self.attach_video(std::path::Path::new(&path));
                        } else {
                            self.attach_music(std::path::Path::new(&path));
                        }
                    }
                    self.dispatch();
                }
                return result;
            }
            Command::Start {
                key,
                chat_id,
                title,
                repository,
                publish_only,
                restart,
                video,
                incremental,
            } => {
                if repository.is_some() && self.repairs.scanning(chat_id, video) {
                    return 0;
                }
                let attach = ((video && self.video_live.is_none())
                    || (!video && publish_only && self.music_live.is_none()))
                .then(|| repository.clone())
                .flatten();
                let dispatch = self.scans.start(
                    key.clone(),
                    (chat_id, title),
                    repository,
                    (publish_only, restart, video, incremental),
                );
                if dispatch.is_ok()
                    && let Some(path) = attach
                {
                    if video {
                        self.attach_video(std::path::Path::new(&path));
                    } else {
                        self.attach_music(std::path::Path::new(&path));
                    }
                }
                (key.clone(), key, dispatch)
            }
            Command::Discover {
                key,
                list,
                collect,
                known,
            } => {
                let dispatch = self.scans.discover(key.clone(), list, collect, known);
                (key.clone(), key, dispatch)
            }
            Command::Next { key, scan } => {
                let dispatch = self.scans.next(&scan, key.clone());
                (scan, key, dispatch)
            }
            Command::Cancel { .. } => unreachable!(),
        };
        match dispatch {
            Ok(Dispatch::Network(request)) => {
                let body = std::ffi::CString::new(request.to_string())
                    .expect("encoded JSON cannot contain a literal NUL");
                if self.submit(&body, timeout_ms) {
                    return 1;
                }
                self.scans.forget_request(&key);
                0
            }
            Ok(Dispatch::Replay(bytes)) if self.requests.reserve_local(&key) => {
                self.scan_replay = Some((scan, key, bytes));
                1
            }
            Ok(Dispatch::Replay(_)) => {
                self.scans.cancel(&scan);
                0
            }
            Err(code) => code,
        }
    }

    pub fn cancel(&mut self, key: &str) -> bool {
        if self
            .repairs
            .cancel(&mut self.requests, &mut self.scans, key)
        {
            return true;
        }
        if self
            .restore
            .as_ref()
            .is_some_and(|restore| restore.key == key)
        {
            self.restore = None;
            self.startup_proxy = None;
            return true;
        }
        if self
            .scan_replay
            .as_ref()
            .is_some_and(|(_, replay, _)| replay == key)
            && let Some((scan, _, _)) = self.scan_replay.take()
        {
            self.scans.cancel(&scan);
            return true;
        }
        self.scans.forget_request(key);
        self.requests.cancel(key)
    }

    pub fn attach_music(&mut self, path: &std::path::Path) -> bool {
        self.music_live = crate::music_repository::Live::open(path).ok();
        self.repository_paths[0] = self
            .music_live
            .as_ref()
            .and_then(|_| path.to_str().map(str::to_owned));
        self.music_live.is_some()
    }

    pub fn attach_video(&mut self, path: &std::path::Path) -> bool {
        self.video_live = crate::music_repository::Live::open_for(path, true).ok();
        self.repository_paths[1] = self
            .video_live
            .as_ref()
            .and_then(|_| path.to_str().map(str::to_owned));
        self.video_live.is_some()
    }

    pub fn close_requests(&mut self) {
        self.requests.clear();
        self.restore = None;
        self.startup_proxy = None;
        self.local_replies.clear();
        self.repository_paths = Default::default();
        self.scans = Default::default();
        self.repairs = Default::default();
        self.chats = Default::default();
        self.scan_replay = None;
        self.music_live = None;
        self.video_live = None;
    }

    fn startup_proxy_failed(&mut self) {
        crate::media_bytes::push_frame(
            br#"{"@type":"auralisTelegramStartupProxyError"}"#,
            &mut self.batch,
        );
    }

    fn restore_reply(&mut self, key: &str, kind: Option<&str>, bytes: &[u8]) {
        if key.starts_with("auralis-restore:proxy:") {
            if self
                .startup_proxy
                .as_ref()
                .is_some_and(|(token, _, _)| token == key)
                && let Some((_, expected, _)) = self.startup_proxy.take()
                && kind != Some(expected)
            {
                self.startup_proxy_failed();
            }
            return;
        }
        let Some(mut restore) = self.restore.take() else {
            return;
        };
        if key == restore.token("status") {
            if let Some(parameters) = restore.parameters.take() {
                if self.authorization.takes_parameters() {
                    self.send(&restore.wire(parameters, "configure"));
                    self.restore = Some(restore);
                } else {
                    let event = serde_json::json!({
                        "@type":"error", "@extra":restore.key, "code":409,
                        "message":"TDLib did not request saved session parameters",
                    });
                    crate::media_bytes::push_frame(event.to_string().as_bytes(), &mut self.batch);
                }
            }
            return;
        }
        if key == restore.token("configure") && restore.parameters.is_none() {
            if let Ok(mut event) = serde_json::from_slice::<serde_json::Value>(bytes) {
                event["@extra"] = serde_json::json!(restore.key);
                crate::media_bytes::push_frame(event.to_string().as_bytes(), &mut self.batch);
            }
        } else {
            self.restore = Some(restore);
        }
    }

    fn dispatch(&mut self) {
        while let Some(request) = self.requests.next() {
            self.send(&request);
        }
    }

    /// Drain ordered events and execute managed TDLib requests. Legacy callers
    /// that only use send/poll retain their original behavior.
    pub fn poll_media(&mut self) -> &[u8] {
        self.poll_media_at(Instant::now())
    }

    fn poll_media_at(&mut self, now: Instant) -> &[u8] {
        self.batch.clear();
        if self
            .startup_proxy
            .as_ref()
            .is_some_and(|(_, _, deadline)| *deadline <= now)
        {
            self.startup_proxy = None;
            self.startup_proxy_failed();
        }
        for reply in self.local_replies.drain(..) {
            crate::media_bytes::push_frame(&reply, &mut self.batch);
        }
        if self
            .restore
            .as_ref()
            .is_some_and(|restore| restore.deadline <= now)
            && let Some(restore) = self.restore.take()
        {
            let event = serde_json::json!({"@type":"auralisRequestTimeout", "@extra":restore.key});
            crate::media_bytes::push_frame(event.to_string().as_bytes(), &mut self.batch);
        }
        let expired = self.requests.expire(now, MAX_BATCH);
        for key in &expired {
            if crate::telegram_requests::is_chat_key(key) {
                self.chats.expire(key);
                continue;
            }
            if crate::telegram_requests::is_repair_key(key) {
                if let Some(frame) = self
                    .repairs
                    .expire(&mut self.requests, &mut self.scans, key)
                {
                    crate::media_bytes::push_frame(frame.to_string().as_bytes(), &mut self.batch);
                }
                continue;
            }
            self.scans.forget_request(key);
            let event = format!(r#"{{"@type":"auralisRequestTimeout","@extra":"{key}"}}"#);
            crate::media_bytes::push_frame(event.as_bytes(), &mut self.batch);
        }
        if expired.len() == MAX_BATCH {
            return &self.batch;
        }
        if self.batch.len() < TARGET_BYTES
            && let Some((_, _, replay)) = self.scan_replay.take()
        {
            crate::media_bytes::push_frame(&replay, &mut self.batch);
        }
        for live in [&mut self.music_live, &mut self.video_live]
            .into_iter()
            .flatten()
        {
            for _ in 0..8 {
                if self.batch.len() >= TARGET_BYTES {
                    break;
                }
                match live.replay_one() {
                    Ok(Some(Some(change))) => {
                        if let Ok(bytes) = serde_json::to_vec(&change) {
                            crate::media_bytes::push_frame(&bytes, &mut self.batch);
                        }
                    }
                    Ok(Some(None)) => {}
                    Ok(None) | Err(_) => break,
                }
            }
        }
        self.dispatch();
        for _ in expired.len()..MAX_BATCH {
            let event = unsafe { (self.receive)(self.client.as_ptr(), 0.0) };
            if event.is_null() {
                break;
            }
            let bytes = unsafe { CStr::from_ptr(event) }.to_bytes();
            if let Some((key, kind)) = self.requests.accept(bytes) {
                if kind.is_none_or(|kind| kind.contains("uthorizationState")) {
                    self.authorization.observe(bytes);
                }
                if let Some(key) = key.filter(|key| key.starts_with("auralis-restore:")) {
                    self.restore_reply(key, kind, bytes);
                    continue;
                }
                if let Some(key) = key.filter(|key| crate::telegram_requests::is_chat_key(key)) {
                    if let Some(frame) = self.chats.resolve(key, kind.unwrap_or(""), bytes) {
                        crate::media_bytes::push_frame(&frame, &mut self.batch);
                    }
                    continue;
                }
                if let Some(key) = key.filter(|key| crate::telegram_requests::is_repair_key(key)) {
                    if let Some(frame) = self.repairs.reply(
                        &mut self.requests,
                        &mut self.scans,
                        key,
                        kind.unwrap_or(""),
                        bytes,
                    ) {
                        crate::media_bytes::push_frame(
                            frame.to_string().as_bytes(),
                            &mut self.batch,
                        );
                    }
                    continue;
                }
                if key.is_none()
                    && kind == Some("updateConnectionState")
                    && let Ok(event) = serde_json::from_slice::<serde_json::Value>(bytes)
                {
                    match event["state"]["@type"].as_str() {
                        Some("connectionStateReady") => self.repairs.connection(true),
                        Some("connectionStateUpdating") => {}
                        _ => self.repairs.connection(false),
                    }
                }
                let chat = kind.and_then(|kind| self.chats.observe(kind, bytes));
                let page = key
                    .zip(kind)
                    .and_then(|(key, kind)| {
                        self.scans
                            .reply(key, kind, chat.as_deref().unwrap_or(bytes))
                    })
                    .or(chat);
                crate::media_bytes::push_frame(page.as_deref().unwrap_or(bytes), &mut self.batch);
                if key.is_none() && (self.music_live.is_some() || self.video_live.is_some()) {
                    #[derive(serde::Deserialize)]
                    struct Kind<'a> {
                        #[serde(rename = "@type")]
                        name: &'a str,
                    }
                    let name = kind.or_else(|| {
                        serde_json::from_slice::<Kind<'_>>(bytes)
                            .ok()
                            .map(|tag| tag.name)
                    });
                    if let Some(name) = name {
                        for (live, error_type) in [
                            (&mut self.music_live, "auralisMusicSyncError"),
                            (&mut self.video_live, "auralisVideoSyncError"),
                        ] {
                            let Some(live) = live else {
                                continue;
                            };
                            match live.accept(name, bytes) {
                                Ok(Some(change)) => {
                                    if let Ok(frame) = serde_json::to_vec(&change) {
                                        crate::media_bytes::push_frame(&frame, &mut self.batch);
                                    }
                                }
                                Err(_) => {
                                    let event = serde_json::from_slice::<serde_json::Value>(bytes);
                                    let chat = event.ok().and_then(|event| {
                                        event["chat_id"]
                                            .as_i64()
                                            .or_else(|| event["message"]["chat_id"].as_i64())
                                    });
                                    self.repairs
                                        .dirty(chat, error_type == "auralisVideoSyncError");
                                    let frame = serde_json::json!({"@type":error_type,"chat":chat});
                                    crate::media_bytes::push_frame(
                                        frame.to_string().as_bytes(),
                                        &mut self.batch,
                                    );
                                }
                                Ok(None) => {}
                            }
                        }
                    }
                }
            }
            if self.batch.len() >= TARGET_BYTES {
                break;
            }
        }
        if self.batch.len() < TARGET_BYTES {
            if self.authorization.ready() {
                self.chats.schedule(&mut self.requests, now);
            }
            let failures = self
                .repairs
                .schedule(&mut self.requests, &mut self.scans, |video| {
                    self.repository_paths[usize::from(video)].clone()
                });
            for frame in failures.into_iter().chain(self.repairs.advance(
                &mut self.requests,
                &mut self.scans,
                now,
            )) {
                crate::media_bytes::push_frame(frame.to_string().as_bytes(), &mut self.batch);
            }
        }
        self.dispatch();
        &self.batch
    }
}

impl Drop for Transport {
    fn drop(&mut self) {
        unsafe { (self.destroy)(self.client.as_ptr()) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{collections::VecDeque, ffi::CString, ptr};

    #[derive(Default)]
    struct Client {
        incoming: VecDeque<CString>,
        current: Option<CString>,
    }

    unsafe extern "C" fn create() -> *mut c_void {
        Box::into_raw(Box::<Client>::default()).cast()
    }

    unsafe extern "C" fn send(client: *mut c_void, request: *const c_char) {
        let client = unsafe { &mut *client.cast::<Client>() };
        client
            .incoming
            .push_back(unsafe { CStr::from_ptr(request) }.into());
    }

    unsafe extern "C" fn receive(client: *mut c_void, _timeout: f64) -> *const c_char {
        let client = unsafe { &mut *client.cast::<Client>() };
        client.current = client.incoming.pop_front();
        client
            .current
            .as_ref()
            .map_or(ptr::null(), |request| request.as_ptr())
    }

    unsafe extern "C" fn destroy(client: *mut c_void) {
        drop(unsafe { Box::from_raw(client.cast::<Client>()) });
    }

    #[test]
    fn managed_repair_advances_pages_and_filters_without_host_requests() {
        use crate::music_repository::{Stage, request};
        use serde_json::{Value, json};

        unsafe extern "C" fn repair_fixture(client: *mut c_void, request: *const c_char) {
            let client = unsafe { &mut *client.cast::<Client>() };
            let request: Value =
                serde_json::from_slice(unsafe { CStr::from_ptr(request) }.to_bytes()).unwrap();
            let key = &request["@extra"];
            let reply = if request["@type"] == "searchChatMessages" {
                let primary = request["filter"]["@type"] == "searchMessagesFilterAudio";
                let first = request["from_message_id"] == 0;
                let messages = if primary && first {
                    vec![json!({
                        "chat_id":-17,"id":1,"date":11,
                        "content":{"@type":"messageAudio","audio":{
                            "title":"Updated","mime_type":"audio/mpeg",
                            "audio":{"id":15,"size":500},
                        }}
                    })]
                } else {
                    Vec::new()
                };
                json!({"@type":"foundChatMessages","@extra":key,"messages":messages,
                    "next_from_message_id":if primary && first { 1 } else { 0 }})
            } else {
                json!({"@type":"ok","@extra":key})
            };
            client
                .incoming
                .push_back(CString::new(reply.to_string()).unwrap());
        }

        let root =
            std::env::temp_dir().join(format!("auralis-managed-repair-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let repository = root.join("music.sqlite3");
        let tracks = vec![
            json!({"id":"-17:1","title":"Before"}),
            json!({"id":"-17:2","title":"Removed"}),
        ];
        let mut stage = Stage::begin(&repository, -17, "Channel", false).unwrap();
        stage.commit(true, 0, true, tracks).unwrap();
        let mut client =
            unsafe { Transport::new(create, repair_fixture, receive, destroy) }.unwrap();
        let start = |key| {
            json!({"op":"repair","@extra":key,"chat_id":-17,
            "title":"Channel","repository":repository})
            .to_string()
        };
        assert_eq!(client.scan_command(start("1").as_bytes(), 10_000), 1);
        assert!(client.poll_media().is_empty());
        assert!(client.poll_media().is_empty());
        let finished = client.poll_media();
        assert!(memchr::memmem::find(finished, br#""@extra":"1""#).is_some());
        assert!(memchr::memmem::find(finished, br#""done":true"#).is_some());
        let input = json!({"channels":[-17],"view":"songs","offset":0,"limit":10,
            "sort":"title","search":""})
        .to_string();
        let rows = request(&repository, input.as_bytes()).unwrap().unwrap();
        assert_eq!(rows["count"], 1);
        assert_eq!(rows["rows"][0]["title"], "Updated");
        assert!(client.submit(c"{\"@type\":\"ping\",\"@extra\":\"2\"}", 1000));
        assert!(memchr::memmem::find(client.poll_media(), br#""@extra":"2""#).is_some());
        assert_eq!(client.scan_command(start("3").as_bytes(), 10_000), 1);
        assert!(client.cancel("3"));
        assert!(client.poll_media().is_empty());
        assert_eq!(
            client.scan_command(
                br#"{"op":"watch","@extra":"4","channels":[[-17,"Channel"]]}"#,
                1000
            ),
            1
        );
        let push = |client: &mut Transport, event: &CStr| {
            let fixture = unsafe { &mut *client.client.as_ptr().cast::<Client>() };
            fixture.incoming.push_back(event.into());
        };
        push(&mut client, c"{\"@type\":\"updateConnectionState\",\"state\":{\"@type\":\"connectionStateWaitingForNetwork\"}}");
        assert!(memchr::memmem::find(client.poll_media(), b"auralisReconnectRepair").is_none());
        assert!(client.poll_media().is_empty());
        push(
            &mut client,
            c"{\"@type\":\"updateConnectionState\",\"state\":{\"@type\":\"connectionStateReady\"}}",
        );
        let mut completed = false;
        for _ in 0..12 {
            let batch = client.poll_media();
            if memchr::memmem::find(batch, b"auralisReconnectRepair").is_some() {
                assert!(memchr::memmem::find(batch, br#""ok":true"#).is_some());
                assert!(!completed);
                completed = true;
            }
        }
        assert!(completed);
        drop(client);
        drop(stage);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn restore_bootstraps_parameters_without_replaying_the_reply_or_exposing_the_key() {
        unsafe extern "C" fn restore_fixture(client: *mut c_void, request: *const c_char) {
            let client = unsafe { &mut *client.cast::<Client>() };
            let request: serde_json::Value =
                serde_json::from_slice(unsafe { CStr::from_ptr(request) }.to_bytes()).unwrap();
            let token = &request["@extra"];
            let reply = match request["@type"].as_str() {
                Some("addProxy") => {
                    assert!(client.incoming.is_empty());
                    assert_eq!(request["proxy"]["port"], 443);
                    "error"
                }
                Some("getAuthorizationState") => {
                    assert_eq!(client.incoming.len(), 1);
                    "authorizationStateWaitTdlibParameters"
                }
                Some("setTdlibParameters") => {
                    assert_eq!(request["database_encryption_key"], "fixture-vault-key");
                    "ok"
                }
                _ => panic!("unexpected TDLib request"),
            };
            client.incoming.push_back(
                CString::new(
                    serde_json::json!({
                        "@type":reply, "@extra":token,
                        "message": if reply == "error" {"sentinel-proxy-secret"} else {""},
                    })
                    .to_string(),
                )
                .unwrap(),
            );
        }

        let mut client =
            unsafe { Transport::new(create, restore_fixture, receive, destroy) }.unwrap();
        let command = serde_json::json!({
            "op":"restore", "@extra":"1",
            "startup_proxy":{"mode":"mtproto","server":"proxy.example.invalid","port":443,
                "secret":"0123456789abcdef0123456789abcdef"},
            "configuration":{
                "database_directory":"database", "files_directory":"media",
                "database_encryption_key":"fixture-vault-key", "api_id":10,
                "api_hash":"0123456789abcdef0123456789abcdef",
                "device_model":"fixture", "system_version":"Linux", "application_version":"1",
            },
        });
        assert_eq!(client.authorize(command.to_string().as_bytes(), 1000), 1);
        let reply = client.poll_media();
        assert!(memchr::memmem::find(reply, br#""@extra":"1""#).is_some());
        assert!(memchr::memmem::find(reply, b"fixture-vault-key").is_none());
        assert!(memchr::memmem::find(reply, b"auralisTelegramStartupProxyError").is_some());
        assert!(memchr::memmem::find(reply, b"sentinel-proxy-secret").is_none());
        assert!(client.poll_media().is_empty());
        assert_eq!(client.auth_state(), 1);
    }

    #[test]
    fn each_client_drains_its_own_ordered_batches_without_losing_large_events() {
        let mut one = unsafe { Transport::new(create, send, receive, destroy) }.unwrap();
        let mut two = unsafe { Transport::new(create, send, receive, destroy) }.unwrap();
        for request in 1..=70 {
            one.send(&CString::new(request.to_string()).unwrap());
        }
        let oversized = CString::new(format!("\"{}\"", "a".repeat(TARGET_BYTES))).unwrap();
        two.send(&oversized);
        two.send(c"71");
        let first = (1..=64)
            .map(|id| id.to_string())
            .collect::<Vec<_>>()
            .join(",");
        assert_eq!(one.poll(), format!("[{first}]").as_bytes());
        let batch = two.poll();
        assert_eq!(&batch[1..batch.len() - 1], oversized.as_bytes());
        assert_eq!(one.poll(), b"[65,66,67,68,69,70]");
        assert_eq!(two.poll(), b"[71]");
        assert!(one.poll().is_empty());
        assert!(two.poll().is_empty());
    }
}
