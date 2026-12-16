//! Normalize live TDLib channel and list notifications for native consumers.
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::CString,
    time::Instant,
};

#[derive(Default)]
pub(super) struct Chats {
    channels: BTreeMap<i64, Value>,
    lists: BTreeMap<i64, BTreeSet<i64>>,
    folders: Vec<Value>,
    non_channels: BTreeSet<i64>,
    lookup_queue: BTreeSet<i64>,
    lookups: BTreeMap<String, i64>,
    serial: u64,
}

fn order(position: &Value) -> i64 {
    position["order"]
        .as_i64()
        .or_else(|| position["order"].as_str()?.parse().ok())
        .unwrap_or_default()
}

// Main and archive are distinct lists even though both appear in Browse.
fn list_id(list: &Value) -> Option<i64> {
    match list["@type"].as_str()? {
        "chatListMain" => Some(-1),
        "chatListArchive" => Some(-2),
        "chatListFolder" => folder(list).filter(|id| *id >= 0),
        _ => None,
    }
}

impl Chats {
    fn upsert(&mut self, chat: &Value) -> Option<i64> {
        let id = chat["id"].as_i64()?;
        if chat["type"]["@type"] != "chatTypeSupergroup" || chat["type"]["is_channel"] != true {
            self.channels.remove(&id);
            self.lists.remove(&id);
            self.non_channels.insert(id);
            return Some(id);
        }
        self.non_channels.remove(&id);
        let members = self.lists.entry(id).or_default();
        if chat["chat_lists"].is_array() || chat["positions"].is_array() {
            members.clear();
            members.extend(
                chat["chat_lists"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(list_id),
            );
            members.extend(
                chat["positions"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter(|position| order(position) > 0)
                    .filter_map(|position| list_id(&position["list"])),
            );
        }
        self.channels.insert(
            id,
            json!({"title":chat["title"],
            "photo":chat["photo"]["small"]["id"],"preview":chat["photo"]["minithumbnail"]["data"]}),
        );
        Some(id)
    }

    fn snapshot(&self, id: i64) -> Option<Value> {
        let lists = self.lists.get(&id);
        let mut channel = self.channels.get(&id)?.clone();
        channel["id"] = json!(id);
        channel["listed"] = json!(lists.is_some_and(|lists| lists.iter().any(|id| *id < 0)));
        channel["folders"] = json!(
            lists
                .into_iter()
                .flatten()
                .filter(|id| **id >= 0)
                .collect::<Vec<_>>()
        );
        Some(channel)
    }

    pub(super) fn schedule(
        &mut self,
        requests: &mut crate::telegram_requests::Requests,
        now: Instant,
    ) {
        const MAX_PENDING: usize = 8;
        while self.lookups.len() < MAX_PENDING {
            let Some(id) = self.lookup_queue.pop_first() else {
                break;
            };
            if self.channels.contains_key(&id) || self.non_channels.contains(&id) {
                continue;
            }
            self.serial += 1;
            let key = format!("auralis-chat:{}", self.serial);
            let wire =
                CString::new(json!({"@type":"getChat","chat_id":id,"@extra":key}).to_string())
                    .expect("serialized JSON");
            if !requests.submit_internal(&wire, 30_000, now) {
                self.lookup_queue.insert(id);
                break;
            }
            self.lookups.insert(key, id);
        }
    }

    pub(super) fn expire(&mut self, key: &str) {
        self.lookups.remove(key);
    }

    pub(super) fn resolve(&mut self, key: &str, kind: &str, bytes: &[u8]) -> Option<Vec<u8>> {
        let id = self.lookups.remove(key)?;
        if kind != "chat" || self.channels.contains_key(&id) {
            return None;
        }
        let mut chat: Value = serde_json::from_slice(bytes).ok()?;
        if chat["id"] != id {
            return None;
        }
        // TDLib can return a snapshot queued before the latest list updates.
        if self.lists.contains_key(&id) {
            chat.as_object_mut()?.remove("chat_lists");
            chat.as_object_mut()?.remove("positions");
        }
        self.upsert(&chat)?;
        let snapshot = self.snapshot(id)?;
        serde_json::to_vec(&json!({"@type":"auralisChatResolved","auralis_chat_state":snapshot}))
            .ok()
    }

    pub(super) fn observe(&mut self, kind: &str, bytes: &[u8]) -> Option<Vec<u8>> {
        if !matches!(
            kind,
            "chat"
                | "updateNewChat"
                | "updateChatTitle"
                | "updateChatPhoto"
                | "updateChatAddedToList"
                | "updateChatRemovedFromList"
                | "updateChatPosition"
                | "updateChatFolders"
                | "updateChatLastMessage"
                | "updateConnectionState"
        ) {
            return None;
        }
        let mut event: Value = serde_json::from_slice(bytes).ok()?;
        let id = match kind {
            "chat" => self.upsert(&event),
            "updateNewChat" => self.upsert(&event["chat"]),
            "updateChatTitle" | "updateChatPhoto" => {
                let id = event["chat_id"].as_i64()?;
                if let Some(row) = self.channels.get_mut(&id) {
                    if kind == "updateChatTitle" {
                        row["title"] = event["title"].clone();
                    } else {
                        row["photo"] = event["photo"]["small"]["id"].clone();
                        row["preview"] = event["photo"]["minithumbnail"]["data"].clone();
                    }
                }
                Some(id)
            }
            "updateChatAddedToList" | "updateChatRemovedFromList" | "updateChatPosition" => {
                let id = event["chat_id"].as_i64()?;
                let (list, active) = match kind {
                    "updateChatPosition" => {
                        (&event["position"]["list"], order(&event["position"]) > 0)
                    }
                    _ => (&event["chat_list"], kind == "updateChatAddedToList"),
                };
                if let Some(list) = list_id(list) {
                    let members = self.lists.entry(id).or_default();
                    if active {
                        members.insert(list);
                        if !self.channels.contains_key(&id)
                            && !self.non_channels.contains(&id)
                            && !self.lookups.values().any(|pending| *pending == id)
                            && self.lookup_queue.len() < 2048
                        {
                            self.lookup_queue.insert(id);
                        }
                    } else {
                        members.remove(&list);
                        if members.is_empty() {
                            self.lookup_queue.remove(&id);
                        }
                    }
                }
                Some(id)
            }
            "updateChatLastMessage" => {
                let id = event["chat_id"].as_i64()?;
                if let Some(positions) = event["positions"].as_array() {
                    let lists = self.lists.entry(id).or_default();
                    lists.retain(|id| *id >= 0);
                    lists.extend(
                        positions
                            .iter()
                            .filter(|position| order(position) > 0)
                            .filter_map(|position| list_id(&position["list"])),
                    );
                }
                Some(id)
            }
            "updateChatFolders" => {
                let folders = event["chat_folders"].as_array()?;
                self.folders = folders.iter().filter_map(|row| {
                    Some(json!({"id":row["id"].as_i64()?,"name":row["name"]["text"]["text"].as_str()?}))
                }).collect();
                let active: BTreeSet<_> = self
                    .folders
                    .iter()
                    .filter_map(|row| row["id"].as_i64())
                    .collect();
                for lists in self.lists.values_mut() {
                    lists.retain(|id| *id < 0 || active.contains(id));
                }
                None
            }
            _ => None,
        };
        if let Some(id) = id {
            event["auralis_chat_state"] = self.snapshot(id).unwrap_or(Value::Null);
        }
        // Preserve the older projection fields for previously packaged hosts.
        let bytes = serde_json::to_vec(&event).ok()?;
        project(kind, &bytes).or(Some(bytes))
    }
}

fn folder(list: &Value) -> Option<i64> {
    (list["@type"] == "chatListFolder")
        .then(|| list["chat_folder_id"].as_i64())
        .flatten()
}

pub(crate) fn project(kind: &str, bytes: &[u8]) -> Option<Vec<u8>> {
    if !matches!(
        kind,
        "updateNewChat"
            | "updateChatAddedToList"
            | "updateChatRemovedFromList"
            | "updateChatPosition"
            | "updateChatFolders"
            | "updateChatTitle"
            | "updateChatPhoto"
            | "updateConnectionState"
    ) {
        return None;
    }
    let mut update: Value = serde_json::from_slice(bytes).ok()?;
    let projection = match kind {
        "updateNewChat" => {
            let chat = &update["chat"];
            let id = chat["id"].as_i64()?;
            let channel =
                chat["type"]["@type"] == "chatTypeSupergroup" && chat["type"]["is_channel"] == true;
            let list = chat["chat_lists"].as_array();
            json!({
                "operation":"chat", "id":id, "channel":channel,
                "listed":list.is_some_and(|rows| !rows.is_empty()) ||
                    chat["positions"].as_array().is_some_and(|rows| !rows.is_empty()),
                "folders":list.into_iter().flatten().filter_map(folder).collect::<Vec<_>>(),
            })
        }
        "updateChatPosition" => {
            let position = &update["position"];
            let order = order(position);
            json!({
                "operation":"position", "id":update["chat_id"].as_i64()?,
                "listed":order > 0, "folder":folder(&position["list"]),
            })
        }
        "updateChatFolders" => {
            let folders = update["chat_folders"].as_array()?.iter().filter_map(|record| {
                Some(json!({"id":record["id"].as_i64()?,"name":record["name"]["text"]["text"].as_str()?}))
            }).collect::<Vec<_>>();
            json!({"operation":"folders","folders":folders})
        }
        "updateChatTitle" => json!({
            "operation":"title","id":update["chat_id"].as_i64()?,"title":update["title"].as_str()?,
        }),
        "updateChatPhoto" => json!({
            "operation":"photo","id":update["chat_id"].as_i64()?,
            "photo":update["photo"]["small"]["id"].as_i64(),
            "preview":update["photo"]["minithumbnail"]["data"].as_str(),
        }),
        "updateConnectionState" => {
            let state = match update["state"]["@type"].as_str()? {
                "connectionStateReady" => "Connected",
                "connectionStateUpdating" => "Syncing",
                "connectionStateWaitingForNetwork" => "Waiting for network",
                _ => "Connecting",
            };
            json!({"operation":"connection","state":state})
        }
        _ => json!({
            "operation":if kind == "updateChatAddedToList" { "add" } else { "remove" },
            "id":update["chat_id"].as_i64()?, "folder":folder(&update["chat_list"]),
        }),
    };
    update["auralis_chat_projection"] = projection;
    serde_json::to_vec(&update).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ordered_chat_state_keeps_other_lists_when_one_membership_is_removed() {
        let mut chats = Chats::default();
        let mut apply = |kind, event: Value| {
            let frame = chats.observe(kind, event.to_string().as_bytes()).unwrap();
            serde_json::from_slice::<Value>(&frame).unwrap()["auralis_chat_state"].clone()
        };
        let id = -17;
        assert_eq!(
            apply(
                "updateNewChat",
                json!({"chat":{"id":id,"title":"Old",
            "type":{"@type":"chatTypeSupergroup","is_channel":true},
            "chat_lists":[{"@type":"chatListMain"},{"@type":"chatListArchive"}],
            "positions":[{"list":{"@type":"chatListFolder","chat_folder_id":2},"order":"123"}]}})
            )["folders"],
            json!([2])
        );
        assert_eq!(
            apply(
                "updateChatRemovedFromList",
                json!({"chat_id":id,
            "chat_list":{"@type":"chatListMain"}})
            )["listed"],
            true
        );
        let state = apply("updateChatTitle", json!({"chat_id":id,"title":"New"}));
        assert_eq!(state["title"], "New");
        assert_eq!(state["folders"], json!([2]));
        let state = apply(
            "updateChatPosition",
            json!({"chat_id":id,
            "position":{"list":{"@type":"chatListFolder","chat_folder_id":2},"order":"0"}}),
        );
        assert_eq!(state["folders"], json!([]));
    }

    #[test]
    fn native_lookup_cannot_readd_membership_removed_while_the_reply_was_pending() {
        use crate::telegram_requests::Requests;
        let mut chats = Chats::default();
        let mut requests = Requests::default();
        let event = br#"{"chat_id":-18,"chat_list":{"@type":"chatListMain"}}"#;
        chats.observe("updateChatAddedToList", event).unwrap();
        chats.schedule(&mut requests, Instant::now());
        let request: Value = serde_json::from_slice(requests.next().unwrap().to_bytes()).unwrap();
        assert_eq!(request["chat_id"], -18);
        chats.observe("updateChatRemovedFromList", event).unwrap();
        let frame = chats
            .resolve(
                request["@extra"].as_str().unwrap(),
                "chat",
                br#"{
            "id":-18,"title":"Channel","type":{"@type":"chatTypeSupergroup","is_channel":true},
            "chat_lists":[{"@type":"chatListMain"}]
        }"#,
            )
            .unwrap();
        let snapshot = serde_json::from_slice::<Value>(&frame).unwrap();
        assert_eq!(snapshot["auralis_chat_state"]["listed"], false);
        assert_eq!(snapshot["@extra"], Value::Null);
    }
}
