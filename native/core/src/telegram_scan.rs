//! Bounded TDLib history scans. The caller advances only after consuming a page.
use crate::music_repository::{Changes, Repair, Stage};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json, value::RawValue};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    path::Path,
};

const MAX_SCANS: usize = 8;
const MAX_CURSORS: usize = 4096;
const MAX_PAGE_BYTES: usize = 8 * 1024 * 1024;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Command {
    Start {
        #[serde(rename = "@extra")]
        key: String,
        chat_id: i64,
        title: String,
        repository: Option<String>,
        #[serde(default)]
        publish_only: bool,
        #[serde(default)]
        restart: bool,
        #[serde(default)]
        video: bool,
        #[serde(default)]
        incremental: bool,
    },
    Repair {
        #[serde(rename = "@extra")]
        key: String,
        chat_id: i64,
        title: String,
        repository: String,
        #[serde(default)]
        video: bool,
    },
    Watch {
        #[serde(rename = "@extra")]
        key: String,
        channels: Vec<(i64, String)>,
        #[serde(default)]
        video: bool,
        #[serde(default)]
        catch_up: bool,
    },
    RepairWatched {
        #[serde(rename = "@extra")]
        key: String,
        chat_id: Option<i64>,
        #[serde(default)]
        video: bool,
    },
    Discover {
        #[serde(rename = "@extra")]
        key: String,
        list: ChatList,
        collect: bool,
        known: Vec<i64>,
    },
    Next {
        #[serde(rename = "@extra")]
        key: String,
        scan: String,
    },
    Cancel {
        scan: String,
    },
}

#[derive(Deserialize, Serialize)]
#[serde(tag = "@type", deny_unknown_fields)]
pub(crate) enum ChatList {
    #[serde(rename = "chatListMain")]
    Main,
    #[serde(rename = "chatListArchive")]
    Archive,
    #[serde(rename = "chatListFolder")]
    Folder { chat_folder_id: i32 },
}

enum DiscoveryStep {
    Load,
    Read,
    Resolve(i64),
}

struct Discovery {
    list: ChatList,
    collect: bool,
    known: BTreeSet<i64>,
    unknown: VecDeque<i64>,
    step: DiscoveryStep,
    pending: Option<String>,
    pages: usize,
}

impl Discovery {
    fn dispatch(&mut self, key: String) -> Result<Dispatch, i32> {
        if self.pending.is_some() {
            return Err(-2);
        }
        let network = match self.step {
            DiscoveryStep::Load => json!({
                "@type":"loadChats","@extra":key,"chat_list":self.list,"limit":100
            }),
            DiscoveryStep::Read => json!({
                "@type":"getChats","@extra":key,"chat_list":self.list,"limit":100
            }),
            DiscoveryStep::Resolve(chat) => json!({
                "@type":"getChat","@extra":key,"chat_id":chat
            }),
        };
        self.pending = Some(key);
        Ok(Dispatch::Network(network))
    }

    fn reply(
        &mut self,
        scan: &str,
        key: &str,
        kind: &str,
        bytes: &[u8],
    ) -> (bool, Option<Vec<u8>>) {
        self.pending = None;
        let mut chats = Vec::new();
        let next = match self.step {
            DiscoveryStep::Load => {
                let end = kind == "error"
                    && serde_json::from_slice::<Value>(bytes)
                        .is_ok_and(|reply| reply["code"] == 404);
                if !end && kind != "ok" {
                    return (true, None);
                }
                self.pages += 1;
                if matches!(self.list, ChatList::Folder { .. }) && !end {
                    if self.pages >= MAX_CURSORS {
                        return (
                            true,
                            Some(error(
                                key,
                                500,
                                "Telegram chat-list pagination did not finish.",
                            )),
                        );
                    }
                    Some(DiscoveryStep::Load)
                } else {
                    self.collect.then_some(DiscoveryStep::Read)
                }
            }
            DiscoveryStep::Read => {
                if kind == "error" {
                    return (true, None);
                }
                let ids = serde_json::from_slice::<Value>(bytes)
                    .ok()
                    .and_then(|reply| {
                        let ids = reply["chat_ids"].as_array()?;
                        (ids.len() <= 100)
                            .then(|| ids.iter().filter_map(Value::as_i64).collect::<Vec<_>>())
                    });
                let Some(ids) = ids.filter(|_| kind == "chats") else {
                    return (
                        true,
                        Some(error(key, 500, "Telegram returned an invalid chat list.")),
                    );
                };
                self.unknown.extend(
                    ids.into_iter()
                        .filter(|id| *id != 0 && self.known.insert(*id)),
                );
                self.unknown.pop_front().map(DiscoveryStep::Resolve)
            }
            DiscoveryStep::Resolve(chat) => {
                if kind == "chat"
                    && let Ok(reply) = serde_json::from_slice::<Value>(bytes)
                    && reply["id"] == chat
                    && reply["title"].is_string()
                    && reply["type"]["@type"] == "chatTypeSupergroup"
                    && reply["type"]["is_channel"] == true
                {
                    // Pass only the fields used by the existing channel projection.
                    chats.push(json!({
                        "id":chat,"title":reply["title"],"type":reply["type"],
                        "photo":reply["photo"],"chat_lists":reply["chat_lists"],
                        "auralis_chat_state":reply["auralis_chat_state"],
                    }));
                }
                self.unknown.pop_front().map(DiscoveryStep::Resolve)
            }
        };
        let done = next.is_none();
        if let Some(next) = next {
            self.step = next;
        }
        (done, frame(scan, key, done, chats, None))
    }
}

struct Scan {
    chat_id: i64,
    title: String,
    documents: bool,
    video: bool,
    cursor: i64,
    seen: BTreeSet<i64>,
    pending: Option<String>,
    stage: Option<Stage>,
    repair: Option<Repair>,
    publish_only: bool,
    replay_after: i64,
    reconcile_after: Option<i64>,
    finished: bool,
}

pub(crate) enum Dispatch {
    Network(Value),
    Replay(Vec<u8>),
}

impl Scan {
    fn dispatch(&mut self, scan: &str, key: String) -> Result<Dispatch, i32> {
        if let Some(repair) = &mut self.repair
            && repair.deleting()
        {
            let done = repair.remove_missing().map_err(|_| -3)?;
            self.finished = done;
            return frame::<Value>(scan, &key, done, Vec::new(), None)
                .map(Dispatch::Replay)
                .ok_or(-3);
        }
        if let Some(after) = self.reconcile_after
            && let Some(stage) = &self.stage
        {
            let (mut changes, cursor, done) = stage.reconcile(after).map_err(|_| -3)?;
            if self.video {
                changes.set_video();
            }
            self.reconcile_after = (!done).then_some(cursor);
            self.finished = done;
            return frame::<Value>(scan, &key, done, Vec::new(), Some(changes))
                .map(Dispatch::Replay)
                .ok_or(-3);
        }
        if !self.publish_only
            && let Some(stage) = &self.stage
            && self.replay_after < stage.position.count
        {
            let tracks = stage.replay(self.replay_after).map_err(|_| -3)?;
            if tracks.is_empty() {
                return Err(-3);
            }
            self.replay_after += tracks.len() as i64;
            return frame(scan, &key, false, tracks, None)
                .map(Dispatch::Replay)
                .ok_or(-3);
        }
        let request = self.request(&key);
        self.pending = Some(key);
        Ok(Dispatch::Network(request))
    }

    fn request(&self, key: &str) -> Value {
        let filter = if self.documents {
            "searchMessagesFilterDocument"
        } else if self.video {
            "searchMessagesFilterVideo"
        } else {
            "searchMessagesFilterAudio"
        };
        json!({
            "@type":"searchChatMessages", "@extra":key, "chat_id":self.chat_id,
            "topic_id":null, "query":"", "sender_id":null, "from_message_id":self.cursor,
            "offset":0, "limit":if self.video { 40 } else { 100 }, "filter":{"@type":filter}
        })
    }
}

#[derive(Deserialize)]
struct Page<'a> {
    #[serde(borrow)]
    messages: Vec<&'a RawValue>,
    #[serde(default)]
    next_from_message_id: i64,
}

#[derive(Default)]
pub(crate) struct Scans {
    media: BTreeMap<String, Scan>,
    discovery: BTreeMap<String, Discovery>,
}

impl Scans {
    pub fn scanning(&self, chat: i64, video: bool) -> bool {
        self.media
            .values()
            .any(|scan| scan.chat_id == chat && scan.video == video)
    }

    pub fn start(
        &mut self,
        key: String,
        channel: (i64, String),
        repository: Option<String>,
        (publish_only, restart, video, incremental): (bool, bool, bool, bool),
    ) -> Result<Dispatch, i32> {
        let (chat_id, title) = channel;
        if chat_id == 0
            || title.len() > 2048
            || self.media.len() + self.discovery.len() >= MAX_SCANS
            || self.media.contains_key(&key)
            || ((publish_only || restart) && repository.is_none())
            || (incremental && (!publish_only || !restart))
        {
            return Err(-2);
        }
        let repair = if let Some(path) = repository.as_deref().filter(|_| incremental) {
            Repair::begin(Path::new(path), chat_id, &title).map_err(|_| -3)?
        } else {
            None
        };
        let stage = repository
            .filter(|_| repair.is_none())
            .map(|path| Stage::begin(Path::new(&path), chat_id, &title, restart))
            .transpose()
            .map_err(|_| -3)?;
        let position = stage
            .as_ref()
            .map(|stage| stage.position)
            .or_else(|| repair.as_ref().map(Repair::position))
            .unwrap_or_default();
        let mut scan = Scan {
            chat_id,
            title,
            documents: position.documents,
            video,
            cursor: position.cursor,
            seen: [position.cursor]
                .into_iter()
                .filter(|cursor| *cursor != 0)
                .collect(),
            pending: None,
            stage,
            repair,
            publish_only,
            replay_after: 0,
            reconcile_after: None,
            finished: false,
        };
        let dispatch = scan.dispatch(&key, key.clone())?;
        self.media.insert(key, scan);
        Ok(dispatch)
    }

    pub fn discover(
        &mut self,
        key: String,
        list: ChatList,
        collect: bool,
        known: Vec<i64>,
    ) -> Result<Dispatch, i32> {
        if self.media.len() + self.discovery.len() >= MAX_SCANS
            || known.len() > 2048
            || matches!(list, ChatList::Folder { chat_folder_id } if chat_folder_id <= 0)
        {
            return Err(-2);
        }
        let mut discovery = Discovery {
            list,
            collect,
            known: known.into_iter().collect(),
            unknown: VecDeque::new(),
            step: DiscoveryStep::Load,
            pending: None,
            pages: 0,
        };
        let request = discovery.dispatch(key.clone())?;
        self.discovery.insert(key, discovery);
        Ok(request)
    }

    pub fn next(&mut self, scan: &str, key: String) -> Result<Dispatch, i32> {
        if let Some(state) = self.discovery.get_mut(scan) {
            return state.dispatch(key);
        }
        let state = self.media.get_mut(scan).ok_or(-2)?;
        if state.pending.is_some() {
            return Err(-2);
        }
        let result = state.dispatch(scan, key);
        if state.finished {
            self.media.remove(scan);
        }
        result
    }

    pub fn cancel(&mut self, scan: &str) -> Option<String> {
        if let Some(state) = self.discovery.remove(scan) {
            return state.pending;
        }
        self.media.remove(scan).and_then(|scan| scan.pending)
    }

    pub fn forget_request(&mut self, key: &str) {
        self.media
            .retain(|_, state| state.pending.as_deref() != Some(key));
        self.discovery
            .retain(|_, state| state.pending.as_deref() != Some(key));
    }

    /// Consume the accepted broker reply and return a page addressed to its
    /// original host request. A TDLib error keeps its existing wire format.
    pub fn reply(&mut self, key: &str, kind: &str, bytes: &[u8]) -> Option<Vec<u8>> {
        if let Some((id, state)) = self
            .discovery
            .iter_mut()
            .find(|(_, state)| state.pending.as_deref() == Some(key))
        {
            let id = id.clone();
            let (done, result) = state.reply(&id, key, kind, bytes);
            if done {
                self.discovery.remove(&id);
            }
            return result;
        }
        let (id, scan) = self
            .media
            .iter_mut()
            .find(|(_, state)| state.pending.as_deref() == Some(key))?;
        let id = id.clone();
        scan.pending = None;
        if kind == "error" {
            if let Some(repair) = &scan.repair
                && repair.is_resuming()
                && scan.cursor != 0
                && serde_json::from_slice::<Value>(bytes)
                    .is_ok_and(|reply| matches!(reply["code"].as_i64(), Some(400 | 404)))
            {
                repair.invalidate_cursor();
            }
            self.media.remove(&id);
            return None;
        }
        let page = (kind == "foundChatMessages" && bytes.len() <= MAX_PAGE_BYTES)
            .then(|| serde_json::from_slice::<Page<'_>>(bytes).ok())
            .flatten()
            .filter(|page| page.messages.len() <= 100);
        let Some(page) = page else {
            self.media.remove(&id);
            return Some(error(key, 500, "Telegram returned an invalid media page."));
        };
        let tracks = page
            .messages
            .into_iter()
            .filter_map(|message| {
                let message = serde_json::from_str(message.get()).ok()?;
                if scan.video {
                    video_track(&message, scan.chat_id, &scan.title)
                } else {
                    music_track(&message, scan.chat_id, &scan.title)
                }
            })
            .collect();
        let cursor = page.next_from_message_id;
        if cursor != 0
            && (cursor < 0
                || (scan.video || scan.repair.as_ref().is_some_and(Repair::is_resuming))
                    && scan.cursor != 0
                    && cursor >= scan.cursor
                || scan.seen.len() >= MAX_CURSORS
                || !scan.seen.insert(cursor))
        {
            if let Some(repair) = &scan.repair {
                repair.invalidate_cursor();
            }
            self.media.remove(&id);
            return Some(error(
                key,
                500,
                "Telegram media pagination did not advance.",
            ));
        }
        if let Some(repair) = &mut scan.repair {
            let Ok(reset) = repair.accept_page(cursor, tracks) else {
                self.media.remove(&id);
                return Some(error(
                    key,
                    507,
                    "Could not reconcile Telegram media history.",
                ));
            };
            let position = repair.position();
            scan.documents = position.documents;
            scan.cursor = position.cursor;
            if reset {
                scan.seen.clear();
                if scan.cursor != 0 {
                    scan.seen.insert(scan.cursor);
                }
            }
            return frame::<Value>(&id, key, false, Vec::new(), None);
        }
        let done = cursor == 0 && scan.documents;
        if cursor == 0 {
            scan.documents = true;
            scan.seen.clear();
        }
        scan.cursor = cursor;
        let tracks = if let Some(stage) = &mut scan.stage {
            match stage.commit(scan.documents, cursor, done, tracks) {
                Ok(fresh) => {
                    scan.replay_after = stage.position.count;
                    if scan.publish_only { Vec::new() } else { fresh }
                }
                Err(_) => {
                    self.media.remove(&id);
                    return Some(error(key, 507, "Could not commit Telegram media history."));
                }
            }
        } else {
            tracks
        };
        if done {
            if !scan.publish_only
                && let Some(stage) = &scan.stage
                && stage.has_publication_changes().unwrap_or(false)
            {
                scan.reconcile_after = Some(0);
                return frame(&id, key, false, tracks, None);
            }
            self.media.remove(&id);
        }
        frame(&id, key, done, tracks, None)
    }
}

fn frame<T: Serialize>(
    scan: &str,
    key: &str,
    done: bool,
    tracks: Vec<T>,
    changes: Option<Changes>,
) -> Option<Vec<u8>> {
    #[derive(Serialize)]
    struct Frame<'a, T> {
        #[serde(rename = "@type")]
        kind: &'static str,
        #[serde(rename = "@extra")]
        key: &'a str,
        scan: &'a str,
        done: bool,
        tracks: Vec<T>,
        #[serde(skip_serializing_if = "Option::is_none")]
        changes: Option<Changes>,
    }
    serde_json::to_vec(&Frame {
        kind: "auralisMusicScanPage",
        key,
        scan,
        done,
        tracks,
        changes,
    })
    .ok()
}

pub(crate) fn music_track(message: &Value, chat_id: i64, source: &str) -> Option<Value> {
    if message["chat_id"].as_i64()? != chat_id {
        return None;
    }
    let content = &message["content"];
    let key = match content["@type"].as_str()? {
        "messageAudio" => "audio",
        "messageDocument" => "document",
        _ => return None,
    };
    let data = &content[key];
    let name = Path::new(data["file_name"].as_str().unwrap_or(""));
    if key == "document" {
        let extension = name.extension()?.to_str()?.to_ascii_lowercase();
        if !matches!(
            extension.as_str(),
            "mp3" | "flac" | "m4a" | "aac" | "ogg" | "opus" | "wav" | "wma"
        ) {
            return None;
        }
    }
    let area = |cover: &Value| {
        cover["width"]
            .as_i64()
            .unwrap_or(0)
            .saturating_mul(cover["height"].as_i64().unwrap_or(0))
    };
    let cover = if key == "audio" {
        let original = data
            .get("album_cover_thumbnail")
            .filter(|cover| cover.is_object());
        original
            .into_iter()
            .chain(
                data["external_album_covers"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter(|cover| cover.is_object()),
            )
            .reduce(|best, candidate| {
                if area(candidate) > area(best) {
                    candidate
                } else {
                    best
                }
            })
    } else {
        data.get("thumbnail")
    };
    let preview = if key == "audio" {
        &data["album_cover_minithumbnail"]
    } else {
        &data["minithumbnail"]
    };
    let file = &data[key];
    Some(json!({
        "id":format!("{chat_id}:{}",message["id"].as_i64()?),
        "title":data["title"].as_str().filter(|value| !value.is_empty())
            .unwrap_or_else(|| name.file_stem().and_then(|value| value.to_str()).unwrap_or("")),
        "artist":data["performer"].as_str().filter(|value| !value.is_empty()).unwrap_or(source),
        "source":source,
        "file":file["id"].as_i64()?,
        "remote":file["remote"]["unique_id"].as_str().filter(|value| !value.is_empty()),
        "cover":cover.and_then(|cover| cover["file"]["id"].as_i64()),
        "preview":preview["data"].as_str().filter(|preview| preview.len() <= 64 * 1024),
        "date":message["date"].as_i64().unwrap_or(0),
        "size":file["size"].as_i64().unwrap_or(0),
        "duration_seconds":data["duration"].as_i64().unwrap_or(0),
        "mime":data["mime_type"].as_str().unwrap_or("application/octet-stream"),
    }))
}

fn error(key: &str, code: i32, message: &str) -> Vec<u8> {
    json!({"@type":"error","@extra":key,"code":code,"message":message})
        .to_string()
        .into_bytes()
}

pub(crate) fn video_track(message: &Value, chat_id: i64, source: &str) -> Option<Value> {
    if message["chat_id"].as_i64()? != chat_id
        || !message["sending_state"].is_null()
        || !message["scheduling_state"].is_null()
    {
        return None;
    }
    let content = &message["content"];
    let key = match content["@type"].as_str()? {
        "messageVideo" => "video",
        "messageDocument" => "document",
        _ => return None,
    };
    let media = &content[key];
    let filename = media["file_name"].as_str().unwrap_or("");
    let name = filename.trim();
    let mime = media["mime_type"]
        .as_str()
        .unwrap_or("application/octet-stream");
    let basename = name.rsplit('/').next().unwrap_or(name);
    let extensions = [
        "mp4", "mkv", "webm", "mov", "avi", "m4v", "mpg", "mpeg", "ts", "m2ts", "wmv", "flv",
        "ogv", "3gp",
    ];
    let stem = basename
        .rsplit_once('.')
        .filter(|(_, ext)| extensions.contains(&ext.to_ascii_lowercase().as_str()))
        .map(|(stem, _)| stem);
    if key == "document"
        && !mime.to_ascii_lowercase().starts_with("video/")
        && stem.filter(|stem| !stem.is_empty()).is_none()
    {
        return None;
    }
    let file = &media[key];
    let file_id = file["id"].as_i64().filter(|id| *id > 0)?;
    let size = file["size"].as_i64().filter(|size| *size > 0)?;
    let caption = content["caption"]["text"].as_str().unwrap_or("").trim();
    let title = stem.unwrap_or(basename);
    let title = if title.is_empty() {
        caption
            .split('\n')
            .next()
            .filter(|line| !line.is_empty())
            .unwrap_or("Telegram video")
    } else {
        title
    };
    Some(json!({
        "id": format!("{chat_id}:{}", message["id"].as_i64()?),
        "title": title,
        "artist": "",
        "source": source,
        "file": file_id,
        "size": size,
        "remote": file["remote"]["unique_id"].as_str().filter(|id| !id.is_empty()),
        "mime": mime,
        "duration_seconds": media["duration"].as_i64().unwrap_or(0),
        "date": message["date"].as_i64().unwrap_or(0),
        "cover": media["thumbnail"]["file"]["id"].as_i64(),
        "preview": media["minithumbnail"]["data"].as_str().filter(|value| value.len() <= 64 * 1024),
        "width": media["width"].as_i64(),
        "height": media["height"].as_i64(),
        "filename": (!name.is_empty()).then_some(filename),
        "caption": (!caption.is_empty()).then_some(caption),
    }))
}

#[cfg(test)]
mod video_tests {
    use super::*;

    #[test]
    fn discovery_continues_after_load_404_and_filters_known_or_ineligible_chats() {
        let mut scans = Scans::default();
        let Dispatch::Network(load) = scans
            .discover("1".into(), ChatList::Archive, true, vec![-1])
            .unwrap()
        else {
            panic!("expected loadChats")
        };
        assert_eq!(load["@type"], "loadChats");
        scans.reply("1", "error", br#"{"code":404}"#).unwrap();
        let Dispatch::Network(read) = scans.next("1", "2".into()).unwrap() else {
            panic!("expected getChats")
        };
        assert_eq!(read["@type"], "getChats");
        scans
            .reply("2", "chats", br#"{"chat_ids":[-1,-2,-2,-3]}"#)
            .unwrap();
        let Dispatch::Network(first) = scans.next("1", "3".into()).unwrap() else {
            panic!("expected getChat")
        };
        assert_eq!(first["chat_id"], -2);
        let rejected = scans.reply("3", "chat", br#"{"id":-2,"title":"Group","type":{"@type":"chatTypeSupergroup","is_channel":false}}"#).unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&rejected).unwrap()["tracks"],
            json!([])
        );
        let Dispatch::Network(second) = scans.next("1", "4".into()).unwrap() else {
            panic!("expected getChat")
        };
        assert_eq!(second["chat_id"], -3);
        let frame = scans.reply("4", "chat", br#"{"id":-3,"title":"Channel","type":{"@type":"chatTypeSupergroup","is_channel":true}}"#).unwrap();
        let frame: Value = serde_json::from_slice(&frame).unwrap();
        assert_eq!(frame["done"], true);
        assert_eq!(frame["tracks"][0]["id"], -3);
        assert!(scans.next("1", "5".into()).is_err());
    }

    #[test]
    fn music_repair_scanner_requires_both_filters_before_deleting() {
        check_repair_scanner(false);
    }

    #[test]
    fn video_repair_scanner_requires_both_filters_before_deleting() {
        check_repair_scanner(true);
    }

    #[test]
    fn interrupted_music_and_video_repairs_wrap_before_deleting() {
        for video in [false, true] {
            for documents in [false, true] {
                check_resumed_repair(video, documents);
            }
        }
    }

    fn check_resumed_repair(video: bool, documents: bool) {
        use crate::music_repository::{Live, Stage, page};

        let directory = std::env::temp_dir().join(format!(
            "auralis-resumed-scan-{}-{video}-{documents}",
            std::process::id()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("history.sqlite3");
        let mut stage = Stage::begin(&path, -81, "Channel", false).unwrap();
        stage
            .commit(
                true,
                0,
                true,
                vec![
                    json!({"id":"-81:55","title":"Old prefix"}),
                    json!({"id":"-81:40","title":"Gone during outage"}),
                    json!({"id":"-81:15","title":"Old tail"}),
                ],
            )
            .unwrap();
        drop(stage);
        let published = || {
            rusqlite::Connection::open(&path)
                .unwrap()
                .query_row(
                    "SELECT published FROM music_channel WHERE chat=-81",
                    [],
                    |row| row.get::<_, i64>(0),
                )
                .unwrap()
        };
        let base = published();
        let primary = if video {
            "searchMessagesFilterVideo"
        } else {
            "searchMessagesFilterAudio"
        };
        let document_filter = "searchMessagesFilterDocument";
        let filter = if documents { document_filter } else { primary };
        let start = |scans: &mut Scans| {
            scans
                .start(
                    "1".into(),
                    (-81, "Channel".into()),
                    Some(path.to_str().unwrap().into()),
                    (true, true, video, true),
                )
                .unwrap()
        };
        let request = |dispatch, cursor, filter| {
            let Dispatch::Network(body) = dispatch else {
                panic!("expected history search");
            };
            assert_eq!(body["from_message_id"], cursor);
            assert_eq!(body["filter"]["@type"], filter);
        };
        let reply = |scans: &mut Scans, key, messages: Vec<Value>, cursor| {
            let body = json!({"messages":messages,"next_from_message_id":cursor});
            let frame: Value = serde_json::from_slice(
                &scans
                    .reply(key, "foundChatMessages", body.to_string().as_bytes())
                    .unwrap(),
            )
            .unwrap();
            assert_eq!(frame["tracks"], json!([]));
            assert_eq!(frame["done"], false);
        };
        let message = |id, title: &str| {
            let extension = if video { "mp4" } else { "mp3" };
            let (kind, field) = match (video, documents) {
                (_, true) => ("messageDocument", "document"),
                (true, false) => ("messageVideo", "video"),
                (false, false) => ("messageAudio", "audio"),
            };
            json!({"chat_id":-81,"id":id,"content":{
                "@type":kind,field:{
                    "file_name":format!("{title}.{extension}"),field:{"id":9,"size":20}
                }
            }})
        };
        let query = || page(&path, -81, 0, 0, 32).unwrap().unwrap();
        let mut scans = Scans::default();
        request(start(&mut scans), 0, primary);
        let first_page_key = if documents {
            reply(&mut scans, "1", vec![], 0);
            request(scans.next("1", "2".into()).unwrap(), 0, document_filter);
            "2"
        } else {
            "1"
        };
        reply(
            &mut scans,
            first_page_key,
            vec![message(55, "Before outage")],
            30,
        );
        drop(scans);

        let mut resumed = Scans::default();
        request(start(&mut resumed), 30, filter);
        reply(&mut resumed, "1", vec![message(15, "Repaired tail")], 0);
        assert!(
            query()
                .tracks
                .iter()
                .any(|row| row.get().contains("Repaired tail"))
        );
        assert_eq!(query().count, 3);
        request(resumed.next("1", "2".into()).unwrap(), 0, filter);
        // A post received during the resumed pass must win over stale search data.
        let mut live = Live::open_for(&path, video).unwrap();
        let update = json!({"message":message(61, "Live addition")});
        live.update("updateNewMessage", update.to_string().as_bytes())
            .unwrap();
        reply(
            &mut resumed,
            "2",
            vec![
                message(65, "New prefix"),
                message(61, "Stale search"),
                message(55, "Edited prefix"),
            ],
            22,
        );
        let other_filter = if documents { primary } else { document_filter };
        request(resumed.next("1", "3".into()).unwrap(), 0, other_filter);
        assert_eq!(query().count, 5);
        reply(&mut resumed, "3", vec![], 0);
        let Dispatch::Replay(bytes) = resumed.next("1", "4".into()).unwrap() else {
            panic!("expected database reconciliation");
        };
        assert_eq!(
            serde_json::from_slice::<Value>(&bytes).unwrap()["done"],
            true
        );
        let current = query();
        assert_eq!(current.count, 4);
        assert_eq!(published(), base);
        for expected in [
            "New prefix",
            "Edited prefix",
            "Repaired tail",
            "Live addition",
        ] {
            assert!(
                current
                    .tracks
                    .iter()
                    .any(|row| row.get().contains(expected))
            );
        }
        assert!(
            current
                .tracks
                .iter()
                .all(|row| !row.get().contains("-81:40"))
        );

        request(start(&mut resumed), 0, primary);
        reply(&mut resumed, "1", vec![], 30);
        resumed.cancel("1");
        request(start(&mut resumed), 30, primary);
        assert!(resumed.reply("1", "error", br#"{"code":400}"#).is_none());
        request(start(&mut resumed), 0, primary);
        resumed.cancel("1");
        drop(live);
        std::fs::remove_dir_all(directory).unwrap();
    }

    fn check_repair_scanner(video: bool) {
        use crate::music_repository::{Stage, page};

        let directory = std::env::temp_dir().join(format!(
            "auralis-repair-scan-{}-{video}",
            std::process::id()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("history.sqlite3");
        let mut stage = Stage::begin(&path, -81, "Channel", false).unwrap();
        stage
            .commit(
                true,
                0,
                true,
                vec![
                    json!({"id":"-81:1","title":"Old"}),
                    json!({"id":"-81:2","title":"Deleted"}),
                ],
            )
            .unwrap();
        let mut scans = Scans::default();
        let Dispatch::Network(first) = scans
            .start(
                "1".into(),
                (-81, "Channel".into()),
                Some(path.to_str().unwrap().into()),
                (true, true, video, true),
            )
            .unwrap()
        else {
            panic!("expected media search")
        };
        let (filter, content) = if video {
            (
                "searchMessagesFilterVideo",
                json!({
                    "@type":"messageVideo","video":{"file_name":"Edited.mp4","video":{"id":9,"size":20}}
                }),
            )
        } else {
            (
                "searchMessagesFilterAudio",
                json!({
                    "@type":"messageAudio","audio":{"title":"Edited","audio":{"id":9,"size":20}}
                }),
            )
        };
        assert_eq!(first["filter"]["@type"], filter);
        let reply = json!({"messages":[{"chat_id":-81,"id":1,"content":content}],
            "next_from_message_id":0});
        let frame = scans
            .reply("1", "foundChatMessages", reply.to_string().as_bytes())
            .unwrap();
        let progress: Value = serde_json::from_slice(&frame).unwrap();
        assert_eq!(progress["tracks"], json!([]));
        assert_eq!(progress["done"], false);
        let committed = page(&path, -81, 0, 0, 32).unwrap().unwrap();
        assert_eq!(committed.count, 2);
        let edited: Value = serde_json::from_str(committed.tracks[0].get()).unwrap();
        assert_eq!(edited["title"], "Edited");

        let Dispatch::Network(documents) = scans.next("1", "2".into()).unwrap() else {
            panic!("expected document search")
        };
        assert_eq!(documents["filter"]["@type"], "searchMessagesFilterDocument");
        let frame = scans
            .reply("2", "foundChatMessages", br#"{"messages":[]}"#)
            .unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&frame).unwrap()["done"],
            false
        );
        let Dispatch::Replay(frame) = scans.next("1", "3".into()).unwrap() else {
            panic!("expected the database reconciliation step")
        };
        let progress: Value = serde_json::from_slice(&frame).unwrap();
        assert_eq!(progress["tracks"], json!([]));
        assert_eq!(progress["done"], true);
        assert_eq!(page(&path, -81, 0, 0, 32).unwrap().unwrap().count, 1);
        assert!(scans.next("1", "4".into()).is_err());
        drop(stage);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn scans_video_then_documents_and_publishes_the_native_rows() {
        let directory =
            std::env::temp_dir().join(format!("auralis-video-scan-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("history.sqlite3");
        let mut scans = Scans::default();
        let Dispatch::Network(first) = scans
            .start(
                "1".into(),
                (-42, "Channel".into()),
                Some(path.to_str().unwrap().into()),
                (false, true, true, false),
            )
            .unwrap()
        else {
            panic!("expected a request")
        };
        assert_eq!(first["filter"]["@type"], "searchMessagesFilterVideo");
        let video = json!({"chat_id":-42,"id":7,"content":{"@type":"messageVideo","video":{
            "file_name":"Series S01E02.MKV","width":1280,"height":720,"duration":42,
            "video":{"id":3,"size":222}}}});
        let response = json!({"messages":[video],"next_from_message_id":0}).to_string();
        assert!(
            scans
                .reply("1", "foundChatMessages", response.as_bytes())
                .is_some()
        );
        assert!(
            crate::music_repository::page(&path, -42, 0, 0, 0)
                .unwrap()
                .is_none()
        );
        let Dispatch::Network(second) = scans.next("1", "2".into()).unwrap() else {
            panic!("expected a document request")
        };
        assert_eq!(second["filter"]["@type"], "searchMessagesFilterDocument");
        let document = json!({"chat_id":-42,"id":8,"content":{"@type":"messageDocument","document":{
            "file_name":"episode.webm","document":{"id":4,"size":900}}}});
        let rejected = json!({"chat_id":-42,"id":9,"content":{"@type":"messageDocument","document":{
            "file_name":"not-video.pdf","document":{"id":5,"size":900}}}});
        let response = json!({"messages":[document,rejected],"next_from_message_id":0}).to_string();
        let frame = scans
            .reply("2", "foundChatMessages", response.as_bytes())
            .unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&frame).unwrap()["done"],
            true
        );
        let page = crate::music_repository::page(&path, -42, 0, 0, 32)
            .unwrap()
            .unwrap();
        assert_eq!(page.count, 2);
        let first: Value = serde_json::from_str(page.tracks[0].get()).unwrap();
        assert_eq!(first["title"], "Series S01E02");
        assert_eq!(first["width"], 1280);
        assert_eq!(first["filename"], "Series S01E02.MKV");
        std::fs::remove_dir_all(directory).unwrap();
    }
}
