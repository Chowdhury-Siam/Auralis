//! A local room projection. Authenticated Worker snapshots remain authoritative.
use super::{Error, Result, valid_key};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct RoomSnapshot {
    revision: u64,
    server_ms: i64,
    member_present: bool,
    live: bool,
    queue: Vec<String>,
    track: Option<String>,
    playing: bool,
    position_ms: i64,
    updated_ms: i64,
    duration_ms: i64,
}

pub struct Room {
    id: Option<String>,
    snapshot: Option<RoomSnapshot>,
    lease: Option<u64>,
    connected: bool,
    retry_count: u32,
    offset: i64,
    best_rtt: i64,
    last_sample: i64,
}

impl Default for Room {
    fn default() -> Self {
        Self {
            id: None,
            snapshot: None,
            lease: None,
            connected: false,
            retry_count: 0,
            offset: 0,
            best_rtt: 1 << 30,
            last_sample: 0,
        }
    }
}

impl Room {
    pub fn begin(&mut self, id: String, lease: u64) -> Result<()> {
        valid_key(&id, 128)?;
        if self.id.is_some() {
            return Err(Error::InvalidTransition);
        }
        self.id = Some(id);
        self.lease = Some(lease);
        Ok(())
    }

    pub fn validate_lease(&self, lease: Option<u64>) -> Result<()> {
        if lease.is_some() && lease != self.lease {
            Err(Error::StaleGeneration)
        } else {
            Ok(())
        }
    }

    pub fn install(
        &mut self,
        snapshot: RoomSnapshot,
        received: i64,
        sent: Option<i64>,
    ) -> Result<()> {
        if self.id.is_none() {
            return Err(Error::InvalidTransition);
        }
        if self
            .snapshot
            .as_ref()
            .is_some_and(|current| snapshot.revision < current.revision)
        {
            return Err(Error::StaleGeneration);
        }
        if snapshot.queue.len() > 1000 || snapshot.position_ms < 0 || snapshot.duration_ms < 0 {
            return Err(Error::InvalidInput);
        }
        let mut ids = BTreeSet::new();
        for id in &snapshot.queue {
            valid_key(id, 128)?;
            if !ids.insert(id) {
                return Err(Error::InvalidInput);
            }
        }
        if snapshot.track.as_ref().is_some_and(|id| !ids.contains(id)) {
            return Err(Error::InvalidInput);
        }
        if let Some(sent) = sent {
            self.sample(snapshot.server_ms, received, sent)?;
        }
        if snapshot.live {
            self.connected = snapshot.member_present;
            self.retry_count = 0;
        } else if !snapshot.member_present {
            self.connected = false;
        }
        self.snapshot = Some(snapshot);
        Ok(())
    }

    pub fn sample(&mut self, server: i64, received: i64, sent: i64) -> Result<()> {
        if self.id.is_none() {
            return Err(Error::InvalidTransition);
        }
        let rtt = received.saturating_sub(sent);
        if rtt >= 0 && (rtt < self.best_rtt || received.saturating_sub(self.last_sample) > 60_000) {
            self.best_rtt = rtt;
            self.last_sample = received;
            self.offset = server.saturating_sub(sent.saturating_add(rtt / 2));
        }
        Ok(())
    }

    pub fn disconnected(&mut self, terminal: bool) -> Result<Option<u32>> {
        if self.id.is_none() {
            return Err(Error::InvalidTransition);
        }
        if terminal {
            *self = Self::default();
            return Ok(None);
        }
        self.connected = false;
        let delay = 1000 << self.retry_count;
        self.retry_count = (self.retry_count + 1).min(4);
        Ok(Some(delay))
    }

    pub fn view(&self, now: i64) -> Value {
        let position = self.snapshot.as_ref().map(|snapshot| {
            crate::application::room_position(
                snapshot.position_ms,
                snapshot.updated_ms,
                now.saturating_add(self.offset),
                snapshot.duration_ms,
                snapshot.playing,
            )
        });
        json!({"id":self.id,"lease":self.lease,"connected":self.connected,"snapshot":self.snapshot,
            "position_ms":position,"server_offset_ms":self.offset})
    }
}

// The REST snapshot has the same shape as the existing Worker WebSocket
// frame. Membership secrets stay in this transport and never reach room views.
#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Online {
    Create {
        name: String,
    },
    Join {
        name: String,
        invite: String,
    },
    Poll {
        clock_ms: Option<i64>,
    },
    Leave,
    Permissions {
        member_id: String,
        permissions: Vec<Permission>,
    },
    Remove {
        member_id: String,
    },
    RequestBot {
        proof: String,
    },
    ConfigureBot {
        token: Option<String>,
    },
    Control {
        control: Control,
        position_ms: Option<i64>,
    },
    Queue {
        id: String,
        title: String,
        artist: String,
        duration_ms: i64,
        play: bool,
        username: Option<String>,
        invite: Option<String>,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Control {
    Play,
    Pause,
    Seek,
    Skip,
    Ended,
}

#[derive(Clone, Copy, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Permission {
    Play,
    Pause,
    Seek,
    Skip,
    Queue,
}

enum Exchange {
    Enter(Option<String>),
    Snapshot,
    Control,
    RequestBot { track: String, proof: String },
    VerifyBot { secret: String, id: i64 },
    BotUpdates,
    BotForward { recipient: i64, track: String },
    Leave,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Recovery {
    pub worker: String,
    pub telegram: String,
    code: String,
    token: String,
    member: String,
    expires_at: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    delivery: Option<BotDelivery>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    bot_request: Option<(String, String)>,
}

impl Recovery {
    pub fn validate(&self) -> Result<()> {
        valid_key(&self.telegram, 128)?;
        if !code(&self.code, 26)
            || !opaque_room_value(&self.token, 43)
            || !opaque_room_value(&self.member, 36)
            || self.expires_at <= 0
        {
            return Err(Error::InvalidInput);
        }
        if self.bot_request.as_ref().is_some_and(|(track, proof)| {
            !opaque_room_value(track, 36) || !opaque_room_value(proof, 32)
        }) || self.delivery.as_ref().is_some_and(|bot| !bot.validate())
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }

    pub fn marker(&self) -> Result<String> {
        super::worker::id(&(&self.worker, &self.telegram, &self.member))
    }

    pub fn expired(&self, now_ms: i64) -> bool {
        self.expires_at <= now_ms
    }
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct BotDelivery {
    secret: String,
    id: i64,
    username: String,
    offset: Option<i64>,
    recipients: BTreeMap<String, i64>,
    sent: BTreeSet<(i64, String)>,
    #[serde(skip)]
    retry: BTreeMap<(i64, String), i64>,
    #[serde(skip)]
    next_at: i64,
}

impl BotDelivery {
    fn validate(&self) -> bool {
        bot_id(&self.secret) == Some(self.id)
            && public_username(&self.username)
            && self.recipients.len() <= 48
            && self.sent.len() <= 48
            && self
                .recipients
                .iter()
                .all(|(proof, user)| opaque_room_value(proof, 32) && *user > 0)
            && self
                .sent
                .iter()
                .all(|(user, track)| *user > 0 && opaque_room_value(track, 36))
            && self.offset.is_none_or(|offset| offset >= 0)
    }
}

fn bot_id(secret: &str) -> Option<i64> {
    let (id, key) = secret.split_once(':')?;
    if secret.len() > 150
        || !(30..=128).contains(&key.len())
        || !id.bytes().all(|byte| byte.is_ascii_digit())
        || !key
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"-_".contains(&byte))
    {
        return None;
    }
    id.parse::<i64>().ok().filter(|id| *id > 0)
}

struct DeliveryRequest<'a> {
    track: &'a str,
    proof: &'a str,
    chat: i64,
    post: i64,
}

fn bot_request(lease: u64, secret: &str, method: &str, body: Value) -> Value {
    json!({"lease":lease, "method":"POST", "url":format!("https://api.telegram.org/bot{secret}/{method}"),
        "body":body,"token":null})
}

fn server_post(message: i64) -> Option<i64> {
    (message > 0 && message & ((1 << 20) - 1) == 0).then_some(message >> 20)
}

#[derive(Default)]
pub(super) struct OnlineRoom {
    origin: String,
    code: String,
    token: String,
    member: String,
    exchange: Option<(u64, Exchange)>,
    snapshot: Value,
    retry_at_ms: i64,
    bot_request: Option<(String, String)>,
    delivery: Option<BotDelivery>,
    after_snapshot: bool,
}

fn code(value: &str, length: usize) -> bool {
    value.len() == length
        && value
            .bytes()
            .all(|byte| b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains(&byte))
}

fn identifier(value: &Value) -> Result<&str> {
    value
        .as_str()
        .filter(|value| opaque_room_value(value, 36))
        .ok_or(Error::InvalidInput)
}

fn opaque_room_value(value: &str, length: usize) -> bool {
    value.len() == length
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"-_".contains(&byte))
}

fn invite_code(input: &str, origin: &str) -> Result<String> {
    let input = input.trim();
    let prefix = format!("{origin}/listen/");
    let input = if let Some(value) = input.strip_prefix(&prefix) {
        value
    } else if let Some((value, host)) = input.split_once('@') {
        if origin.strip_prefix("https://") != Some(host) {
            return Err(Error::InvalidInput);
        }
        value
    } else {
        input
    };
    let input = input.replace(['-', ' '], "").to_ascii_uppercase();
    if !code(&input, 26) {
        return Err(Error::InvalidInput);
    }
    Ok(input)
}

impl OnlineRoom {
    pub fn recovery(&self, worker: &str, telegram: &str) -> Option<Recovery> {
        Some(Recovery {
            worker: worker.to_owned(),
            telegram: telegram.to_owned(),
            code: self.code.clone(),
            token: self.token.clone(),
            member: self.member.clone(),
            expires_at: self.snapshot["expiresAt"].as_i64()?,
            delivery: self.delivery.clone(),
            bot_request: self.bot_request.clone(),
        })
    }

    pub fn restore(
        &mut self,
        room: &mut Room,
        origin: &str,
        recovery: &Recovery,
        lease: u64,
    ) -> Result<()> {
        room.begin(recovery.code[..10].to_owned(), lease)?;
        self.origin = origin.to_owned();
        self.code = recovery.code.clone();
        self.token = recovery.token.clone();
        self.member = recovery.member.clone();
        self.delivery = recovery.delivery.clone();
        self.bot_request = recovery.bot_request.clone();
        Ok(())
    }

    pub fn active(&self) -> bool {
        !self.token.is_empty()
    }

    pub fn start(
        &mut self,
        action: Online,
        account: Option<(&str, &str)>,
        telegram_ready: bool,
        lease: u64,
    ) -> Result<Value> {
        if self.exchange.is_some() {
            return Err(Error::Busy);
        }
        if let Online::Poll {
            clock_ms: Some(clock),
        } = &action
            && telegram_ready
            && self.after_snapshot
            && *clock >= self.retry_at_ms
            && let Some(request) = self.delivery_request(lease, *clock)
        {
            return Ok(request);
        }
        let (exchange, method, path, body, token) = match action {
            Online::Create { name } | Online::Join { name, invite: _ }
                if !telegram_ready
                    || !self.token.is_empty()
                    || name.trim().is_empty()
                    || name.trim().encode_utf16().count() > 40 =>
            {
                return Err(Error::InvalidTransition);
            }
            Online::Create { name } => {
                let (origin, token) = account.ok_or(Error::InvalidTransition)?;
                self.origin = origin.to_owned();
                (
                    Exchange::Enter(None),
                    "POST",
                    "/v1/rooms".into(),
                    Some(json!({"name":name,"telegramReady":true})),
                    token,
                )
            }
            Online::Join { name, invite } => {
                let (origin, token) = account.ok_or(Error::InvalidTransition)?;
                self.origin = origin.to_owned();
                let code = invite_code(&invite, origin)?;
                let path = format!("/v1/rooms/{code}/join");
                (
                    Exchange::Enter(Some(code)),
                    "POST",
                    path,
                    Some(json!({"name":name,"telegramReady":true})),
                    token,
                )
            }
            _ if self.token.is_empty() => return Err(Error::InvalidTransition),
            Online::ConfigureBot { token } => {
                let Some(secret) = token else {
                    self.delivery = None;
                    return Ok(json!({"deferred":true}));
                };
                let id = bot_id(&secret)
                    .filter(|_| telegram_ready)
                    .ok_or(Error::InvalidInput)?;
                let request = bot_request(lease, &secret, "getMe", json!({}));
                self.exchange = Some((lease, Exchange::VerifyBot { secret, id }));
                return Ok(request);
            }
            Online::Poll { clock_ms } => {
                if clock_ms.is_some_and(|clock| clock < self.retry_at_ms) {
                    return Ok(json!({"deferred":true}));
                }
                (
                    Exchange::Snapshot,
                    "GET",
                    format!("/v1/rooms/{}/member", self.code),
                    None,
                    self.token.as_str(),
                )
            }
            Online::Leave => (
                Exchange::Leave,
                "DELETE",
                format!("/v1/rooms/{}/member", self.code),
                None,
                self.token.as_str(),
            ),
            Online::Permissions {
                member_id,
                mut permissions,
            } => {
                self.moderation_target(&member_id)?;
                if permissions.len() > 5 {
                    return Err(Error::InvalidInput);
                }
                permissions.sort_by_key(|permission| *permission as u8);
                permissions.dedup();
                (
                    Exchange::Control,
                    "POST",
                    format!("/v1/rooms/{}/command", self.code),
                    Some(
                        json!({"action":"permissions","memberId":member_id,"permissions":permissions}),
                    ),
                    self.token.as_str(),
                )
            }
            Online::Remove { member_id } => {
                self.moderation_target(&member_id)?;
                (
                    Exchange::Control,
                    "POST",
                    format!("/v1/rooms/{}/command", self.code),
                    Some(json!({"action":"remove","memberId":member_id})),
                    self.token.as_str(),
                )
            }
            Online::RequestBot { proof } => {
                if !opaque_room_value(&proof, 32) {
                    return Err(Error::InvalidInput);
                }
                let track = self.bot_track().ok_or(Error::InvalidTransition)?;
                let track = identifier(&track["id"])?.to_owned();
                let body = json!({"action":"requestBot","transport":"poll","requests":[{"track":track,"proof":proof}]});
                (
                    Exchange::RequestBot { track, proof },
                    "POST",
                    format!("/v1/rooms/{}/command", self.code),
                    Some(body),
                    self.token.as_str(),
                )
            }
            Online::Control {
                control,
                position_ms,
            } => {
                let track = &self.snapshot["playback"]["trackId"];
                let action = match control {
                    Control::Play => "play",
                    Control::Pause => "pause",
                    Control::Seek
                        if position_ms.is_some_and(|value| (0..=86_400_000).contains(&value)) =>
                    {
                        "seek"
                    }
                    Control::Skip => "skip",
                    Control::Ended => "ended",
                    Control::Seek => return Err(Error::InvalidInput),
                };
                (
                    Exchange::Control,
                    "POST",
                    format!("/v1/rooms/{}/command", self.code),
                    Some(json!({"action":action,"trackId":track,"position":position_ms})),
                    self.token.as_str(),
                )
            }
            Online::Queue {
                id,
                title,
                artist,
                duration_ms,
                play,
                username,
                invite,
            } => {
                let (chat, message) = media_id(&id).ok_or(Error::InvalidInput)?;
                if title.trim().is_empty()
                    || title.encode_utf16().count() > 160
                    || artist.encode_utf16().count() > 120
                    || !(0..=86_400_000).contains(&duration_ms)
                {
                    return Err(Error::InvalidInput);
                }
                let mut telegram = json!({"chat":chat,"message":message,"cacheAllowed":false});
                if let Some(bot) = self
                    .delivery
                    .as_ref()
                    .filter(|_| server_post(message).is_some())
                {
                    telegram["cacheAllowed"] = json!(true);
                    telegram["bot"] = json!({"id":bot.id,"username":bot.username});
                }
                if let Some(username) = username {
                    let username = username.trim().trim_start_matches('@');
                    if !public_username(username) {
                        return Err(Error::InvalidInput);
                    }
                    telegram["username"] = json!(username);
                }
                if let Some(invite) = invite {
                    if !private_invite(invite.trim()) || !telegram["username"].is_null() {
                        return Err(Error::InvalidInput);
                    }
                    telegram["invite"] = json!(invite.trim());
                }
                (
                    Exchange::Control,
                    "POST",
                    format!("/v1/rooms/{}/command", self.code),
                    Some(
                        json!({"action":if play {"playTelegram"} else {"queueTelegram"},
                        "title":title,"artist":artist,"duration":duration_ms,"telegram":telegram}),
                    ),
                    self.token.as_str(),
                )
            }
        };
        let result = json!({"lease":lease,"url":format!("{}{path}", self.origin),
            "method":method,"body":body,"token":token});
        self.exchange = Some((lease, exchange));
        Ok(result)
    }

    fn delivery_request(&mut self, lease: u64, now: i64) -> Option<Value> {
        let bot = self.delivery.as_mut().filter(|bot| now >= bot.next_at)?;
        let requests = Self::pending_deliveries(&self.snapshot, &self.member, bot.id);
        if requests.is_empty() {
            return None;
        }
        let proofs: BTreeSet<&str> = requests.iter().map(|item| item.proof).collect();
        bot.recipients
            .retain(|proof, _| proofs.contains(proof.as_str()));
        let requested: BTreeSet<_> = requests
            .iter()
            .filter_map(|item| {
                bot.recipients
                    .get(item.proof)
                    .map(|&user| (user, item.track.to_owned()))
            })
            .collect();
        bot.sent.retain(|record| requested.contains(record));
        bot.retry.retain(|record, _| requested.contains(record));
        let mut needs_updates = false;
        let mut available = None;
        for request in requests {
            let Some(&recipient) = bot.recipients.get(request.proof) else {
                needs_updates = true;
                continue;
            };
            let key = (recipient, request.track.to_owned());
            if !bot.sent.contains(&key) && bot.retry.get(&key).is_none_or(|at| *at <= now) {
                available = Some((recipient, request));
                break;
            }
        }
        let (exchange, method, body) = if let Some((recipient, request)) = available {
            (
                Exchange::BotForward {
                    recipient,
                    track: request.track.to_owned(),
                },
                "forwardMessage",
                json!({"chat_id":recipient, "from_chat_id":request.chat, "message_id":request.post,
                    "disable_notification":true}),
            )
        } else if needs_updates {
            let mut body = json!({"allowed_updates":["message"],"timeout":0,"limit":50});
            if let Some(offset) = bot.offset {
                body["offset"] = json!(offset);
            }
            (Exchange::BotUpdates, "getUpdates", body)
        } else {
            return None;
        };
        bot.next_at = now.saturating_add(3000);
        self.after_snapshot = false;
        self.exchange = Some((lease, exchange));
        Some(bot_request(lease, &bot.secret, method, body))
    }

    fn pending_deliveries<'a>(
        snapshot: &'a Value,
        owner: &str,
        bot: i64,
    ) -> Vec<DeliveryRequest<'a>> {
        let Some(queue) = snapshot["queue"].as_array() else {
            return Vec::new();
        };
        let Some(members) = snapshot["members"].as_array() else {
            return Vec::new();
        };
        let Some(requests) = snapshot["botRequests"].as_array() else {
            return Vec::new();
        };
        requests
            .iter()
            .take(48)
            .filter_map(|request| {
                let track = identifier(&request["track"]).ok()?;
                let member = identifier(&request["memberId"]).ok()?;
                let proof = request["proof"]
                    .as_str()
                    .filter(|proof| opaque_room_value(proof, 32))?;
                if !members
                    .iter()
                    .any(|entry| entry["id"].as_str() == Some(member) && entry["connected"] == true)
                {
                    return None;
                }
                let source = &queue
                    .iter()
                    .find(|entry| entry["id"].as_str() == Some(track))?["telegram"];
                if source["bot"]["id"].as_i64() != Some(bot)
                    || source["owner"].as_str() != Some(owner)
                    || source["cacheAllowed"] != true
                {
                    return None;
                }
                let chat = source["chat"].as_i64()?;
                let post = server_post(source["message"].as_i64()?)?;
                Some(DeliveryRequest {
                    track,
                    proof,
                    chat,
                    post,
                })
            })
            .collect()
    }

    fn handle_bot_reply(
        &mut self,
        exchange: Exchange,
        status: u16,
        body: &Value,
        now: i64,
    ) -> Result<Option<Value>> {
        let ok = status == 200 && body["ok"] == true;
        match exchange {
            Exchange::VerifyBot { id, secret } => {
                let user = &body["result"];
                if !ok || user["id"].as_i64() != Some(id) || user["is_bot"] != true {
                    return Ok(Some(json!({"done":true,"http_error":status})));
                }
                let Some(username) = user["username"]
                    .as_str()
                    .filter(|name| public_username(name))
                else {
                    return Err(Error::InvalidInput);
                };
                self.delivery = Some(BotDelivery {
                    secret,
                    id,
                    username: username.to_owned(),
                    offset: None,
                    recipients: BTreeMap::new(),
                    sent: BTreeSet::new(),
                    retry: BTreeMap::new(),
                    next_at: now,
                });
            }
            Exchange::BotUpdates => {
                let Some(bot) = self.delivery.as_mut() else {
                    return Ok(Some(json!({"done":true})));
                };
                if ok {
                    let requests = Self::pending_deliveries(&self.snapshot, &self.member, bot.id);
                    if let Some(updates) = body["result"]
                        .as_array()
                        .filter(|updates| updates.len() <= 50)
                    {
                        for update in updates {
                            if let Some(offset) = update["update_id"]
                                .as_i64()
                                .and_then(|id| id.checked_add(1))
                            {
                                bot.offset = Some(bot.offset.unwrap_or(0).max(offset));
                            }
                            let message = &update["message"];
                            if let Some(recipient) =
                                message["from"]["id"].as_i64().filter(|id| *id > 0)
                                && message["chat"]["type"] == "private"
                                && message["chat"]["id"].as_i64() == Some(recipient)
                                && let Some(proof) = message["text"]
                                    .as_str()
                                    .and_then(|text| text.strip_prefix("/start "))
                                && requests.iter().any(|entry| entry.proof == proof)
                            {
                                bot.recipients.entry(proof.to_owned()).or_insert(recipient);
                            }
                        }
                    }
                } else {
                    bot.next_at = now.saturating_add(30_000);
                }
            }
            Exchange::BotForward { recipient, track } => {
                if let Some(bot) = self.delivery.as_mut() {
                    let key = (recipient, track);
                    if ok {
                        bot.retry.remove(&key);
                        bot.sent.insert(key);
                    } else {
                        bot.retry.insert(key, now.saturating_add(30_000));
                    }
                }
            }
            _ => return Ok(None),
        }
        Ok(Some(json!({"done":true})))
    }

    fn moderation_target(&self, id: &str) -> Result<()> {
        if !opaque_room_value(id, 36) || id == self.member {
            return Err(Error::InvalidInput);
        }
        let members = self.snapshot["members"]
            .as_array()
            .ok_or(Error::InvalidTransition)?;
        let has_role = |member_id: &str, host: bool| {
            members.iter().any(|member| {
                member["id"].as_str() == Some(member_id) && member["host"].as_bool() == Some(host)
            })
        };
        if !has_role(&self.member, true) || !has_role(id, false) {
            return Err(Error::InvalidTransition);
        }
        Ok(())
    }

    fn retry(&mut self, room: &mut Room, clock_ms: i64) {
        if let Ok(Some(delay)) = room.disconnected(false) {
            self.retry_at_ms = clock_ms.saturating_add(i64::from(delay));
        }
    }

    pub fn abort(&mut self, room: &mut Room, lease: u64, clock_ms: Option<i64>) {
        if self
            .exchange
            .as_ref()
            .is_some_and(|(active, _)| *active == lease)
        {
            let exchange = self.exchange.take().map(|(_, exchange)| exchange);
            if matches!(exchange, Some(Exchange::Snapshot)) {
                self.retry(room, clock_ms.unwrap_or_default());
            }
        }
    }

    pub fn reply(
        &mut self,
        room: &mut Room,
        lease: u64,
        status: u16,
        body: Value,
        received_ms: i64,
        sent_ms: i64,
    ) -> Result<Value> {
        if self
            .exchange
            .as_ref()
            .is_none_or(|(active, _)| *active != lease)
        {
            return Err(Error::StaleGeneration);
        }
        let (_, exchange) = self.exchange.take().ok_or(Error::InvalidTransition)?;
        if matches!(
            exchange,
            Exchange::VerifyBot { .. } | Exchange::BotUpdates | Exchange::BotForward { .. }
        ) {
            return self
                .handle_bot_reply(exchange, status, &body, received_ms)?
                .ok_or(Error::InvalidTransition);
        }
        let poll = matches!(&exchange, Exchange::Snapshot);
        let failure = body["code"].as_str();
        let ended = failure == Some("ROOM_SESSION_REVOKED")
            || failure == Some("ROOM_NOT_FOUND")
            || (poll && matches!(status, 401 | 403 | 404 | 410));
        let ok = (200..300).contains(&status) && body["ok"] == true;
        if !self.token.is_empty() && (ended || matches!(&exchange, Exchange::Leave) && ok) {
            *self = Self::default();
            *room = Room::default();
            return Ok(json!({"done":true}));
        }
        if !ok {
            if poll {
                self.retry(room, received_ms);
                return Ok(json!({"done":true}));
            }
            return Ok(json!({"done":true,"http_error":status}));
        }
        let exchange = if let Exchange::RequestBot { track, proof } = exchange {
            self.bot_request = Some((track, proof));
            Exchange::Control
        } else {
            exchange
        };
        match exchange {
            Exchange::Enter(existing) => {
                let code = existing
                    .as_deref()
                    .or_else(|| body["code"].as_str())
                    .filter(|value| code(value, 26))
                    .ok_or(Error::InvalidInput)?;
                let token = body["roomToken"]
                    .as_str()
                    .filter(|value| opaque_room_value(value, 43))
                    .ok_or(Error::InvalidInput)?;
                let member = identifier(&body["memberId"])?;
                let snapshot = body["snapshot"].clone();
                let projected = project(&snapshot, member)?;
                let mut projection = Room::default();
                projection.begin(code[..10].to_owned(), lease)?;
                projection.install(projected, received_ms, Some(sent_ms))?;
                self.code = code.to_owned();
                self.token = token.to_owned();
                self.member = member.to_owned();
                self.snapshot = snapshot;
                *room = projection;
            }
            Exchange::Snapshot | Exchange::Control if body["snapshot"].is_object() => {
                let snapshot = body["snapshot"].clone();
                let projected = project(&snapshot, &self.member)?;
                if !projected.member_present {
                    *self = Self::default();
                    *room = Room::default();
                    return Ok(json!({"done":true}));
                }
                room.install(projected, received_ms, Some(sent_ms))?;
                self.snapshot = snapshot;
                self.retry_at_ms = 0;
                self.after_snapshot = poll;
            }
            Exchange::Snapshot => self.retry(room, received_ms),
            Exchange::Control => {}
            Exchange::Leave
            | Exchange::RequestBot { .. }
            | Exchange::VerifyBot { .. }
            | Exchange::BotUpdates
            | Exchange::BotForward { .. } => unreachable!(),
        }
        Ok(json!({"done":true}))
    }

    pub fn private_channel(&self, room: &Room, track_id: &str) -> Result<(i64, String)> {
        let source = self.source(room, track_id)?;
        let original = self.snapshot["queue"]
            .as_array()
            .and_then(|queue| {
                queue
                    .iter()
                    .find(|track| track["id"].as_str() == Some(track_id))
            })
            .ok_or(Error::NotFound)?;
        let link = original["telegram"]["invite"]
            .as_str()
            .filter(|link| private_invite(link))
            .ok_or(Error::InvalidTransition)?;
        Ok((source.chat, link.to_owned()))
    }

    pub fn source(&self, room: &Room, track_id: &str) -> Result<ChannelSource> {
        if !room.connected || self.snapshot["playback"]["trackId"].as_str() != Some(track_id) {
            return Err(Error::InvalidTransition);
        }
        let track = self.snapshot["queue"]
            .as_array()
            .and_then(|queue| {
                queue
                    .iter()
                    .find(|track| track["id"].as_str() == Some(track_id))
            })
            .ok_or(Error::NotFound)?;
        let source = &track["telegram"];
        let chat = source["chat"].as_i64().ok_or(Error::InvalidInput)?;
        let message = source["message"].as_i64().ok_or(Error::InvalidInput)?;
        let username = source["username"]
            .as_str()
            .filter(|value| public_username(value))
            .map(str::to_owned);
        let bot = self
            .bot_request
            .as_ref()
            .filter(|(requested, _)| requested == track_id)
            .and_then(|(_, proof)| {
                let telegram = &self.bot_track()?["telegram"];
                let id = telegram["bot"]["id"].as_i64()?;
                let caption = format!(
                    "{:x}",
                    Sha256::digest(format!("{id}:{chat}:{message}").as_bytes())
                );
                let username = telegram["bot"]["username"].as_str()?.to_owned();
                Some(BotSource {
                    id,
                    username,
                    channel: chat,
                    original: message,
                    caption: format!("Auralis {}", &caption[..24]),
                    proof: proof.clone(),
                })
            });
        Ok(ChannelSource {
            chat,
            message,
            username,
            bot,
        })
    }

    fn bot_track(&self) -> Option<&Value> {
        let id = self.snapshot["playback"]["trackId"].as_str()?;
        self.snapshot["queue"].as_array()?.iter().find(|track| {
            let source = &track["telegram"];
            track["id"].as_str() == Some(id)
                && source["owner"].as_str() != Some(self.member.as_str())
                && source["cacheAllowed"] == true
                && source["bot"]["id"].as_i64().is_some_and(|id| id > 0)
                && source["bot"]["username"]
                    .as_str()
                    .is_some_and(public_username)
        })
    }

    pub fn correction(
        &self,
        room: &Room,
        id: &str,
        position_ms: i64,
        now_ms: i64,
        ready: bool,
        ended: bool,
    ) -> Value {
        let Some(snapshot) = room
            .snapshot
            .as_ref()
            .filter(|snapshot| snapshot.track.as_deref() == Some(id) && snapshot.member_present)
        else {
            return json!({"active":false});
        };
        if !room.connected {
            return json!({"active":true,"position_ms":position_ms,"playing":false,
                "seek":false,"notify_ended":false});
        }
        let target = room.view(now_ms)["position_ms"]
            .as_i64()
            .unwrap_or_default();
        let flags = u32::from(!ready) << 1 | u32::from(ended) << 2;
        let seek = crate::application::room_correction(
            position_ms.saturating_mul(1000),
            target.saturating_mul(1000),
            0,
            2000,
            flags,
        ) == 1;
        let host = self.snapshot["members"].as_array().is_some_and(|members| {
            members.iter().any(|member| {
                member["id"].as_str() == Some(self.member.as_str()) && member["host"] == true
            })
        });
        json!({"active":true,"position_ms":target,"playing":snapshot.playing,"seek":seek,
            "notify_ended":host && ended && snapshot.duration_ms == 0 && snapshot.playing})
    }

    pub fn view(&self, room: &Room, now_ms: i64) -> Value {
        if self.token.is_empty() {
            return json!({"active":false});
        }
        let secret = self.snapshot["inviteSecret"]
            .as_str()
            .filter(|value| code(value, 16))
            .unwrap_or(&self.code[10..]);
        let member = self.snapshot["members"].as_array().and_then(|members| {
            members
                .iter()
                .find(|member| member["id"].as_str() == Some(self.member.as_str()))
        });
        let track = self.snapshot["queue"].as_array().and_then(|queue| {
            let playing = self.snapshot["playback"]["trackId"].as_str()?;
            queue
                .iter()
                .find(|track| track["id"].as_str() == Some(playing))
        });
        let channel_link = track.and_then(|track| {
            let source = &track["telegram"];
            if let Some(username) = source["username"]
                .as_str()
                .filter(|username| public_username(username))
            {
                Some(format!("https://t.me/{username}"))
            } else {
                source["invite"]
                    .as_str()
                    .filter(|link| private_invite(link))
                    .map(str::to_owned)
            }
        });
        let bot_available = self.bot_track().is_some();
        let bot_requested = self.bot_request.as_ref().is_some_and(|(id, _)| {
            track.and_then(|track| track["id"].as_str()) == Some(id.as_str())
        });
        json!({"active":true,"bot_available":bot_available,"bot_requested":bot_requested,
            "delivery_bot":self.delivery.as_ref().map(|bot| &bot.username),"invite":format!("{}/listen/{}{secret}", self.origin, &self.code[..10]),
            "member":member,"track":track,"playback":room.view(now_ms),"channel_link":channel_link,
            "private_channel":channel_link.as_deref().is_some_and(private_invite),
            "queue":self.snapshot["queue"], "members":self.snapshot["members"]})
    }
}

#[derive(Serialize)]
pub(super) struct ChannelSource {
    pub chat: i64,
    pub message: i64,
    pub username: Option<String>,
    pub bot: Option<BotSource>,
}

#[derive(Serialize)]
pub(crate) struct BotSource {
    pub id: i64,
    pub username: String,
    pub channel: i64,
    pub original: i64,
    pub caption: String,
    pub proof: String,
}

impl BotSource {
    pub fn message(&self, history: &Value) -> Option<i64> {
        history["messages"]
            .as_array()?
            .iter()
            .take(30)
            .find_map(|message| {
                let origin = &message["forward_info"]["origin"];
                let original = origin["@type"] == "messageOriginChannel"
                    && origin["chat_id"].as_i64() == Some(self.channel)
                    && origin["message_id"].as_i64() == Some(self.original);
                (message["chat_id"].as_i64() == Some(self.id)
                    && message["sender_id"]["@type"] == "messageSenderUser"
                    && message["sender_id"]["user_id"].as_i64() == Some(self.id)
                    && (original
                        || message["content"]["caption"]["text"].as_str()
                            == Some(self.caption.as_str())))
                .then(|| message["id"].as_i64())
                .flatten()
                .filter(|id| *id > 0)
            })
    }
}

fn public_username(value: &str) -> bool {
    (5..=32).contains(&value.len())
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
}

fn private_invite(value: &str) -> bool {
    value
        .strip_prefix("https://t.me/+")
        .or_else(|| value.strip_prefix("https://t.me/joinchat/"))
        .is_some_and(|part| {
            (10..=100).contains(&part.len())
                && part
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || b"-_".contains(&byte))
        })
}

fn media_id(id: &str) -> Option<(i64, i64)> {
    let (chat, message) = id.split_once(':')?;
    let (chat, message) = (chat.parse::<i64>().ok()?, message.parse::<i64>().ok()?);
    ((-9_007_199_254_740_991..=-1).contains(&chat)
        && (1..=9_007_199_254_740_991).contains(&message))
    .then_some((chat, message))
}

fn project(snapshot: &Value, member: &str) -> Result<RoomSnapshot> {
    let queue = snapshot["queue"]
        .as_array()
        .filter(|queue| queue.len() <= 40)
        .ok_or(Error::InvalidInput)?;
    let members = snapshot["members"]
        .as_array()
        .filter(|members| members.len() <= 24)
        .ok_or(Error::InvalidInput)?;
    let playback = &snapshot["playback"];
    let track = if playback["trackId"].is_null() {
        None
    } else {
        Some(identifier(&playback["trackId"])?.to_owned())
    };
    let mut duration_ms = 0;
    let mut ids = Vec::with_capacity(queue.len());
    for item in queue {
        let id = identifier(&item["id"])?;
        let chat = item["telegram"]["chat"]
            .as_i64()
            .ok_or(Error::InvalidInput)?;
        let message = item["telegram"]["message"]
            .as_i64()
            .ok_or(Error::InvalidInput)?;
        let duration = item["duration"]
            .as_i64()
            .filter(|duration| (0..=86_400_000).contains(duration))
            .ok_or(Error::InvalidInput)?;
        if media_id(&format!("{chat}:{message}")).is_none()
            || item["title"]
                .as_str()
                .is_none_or(|title| title.encode_utf16().count() > 160)
            || item["artist"]
                .as_str()
                .is_none_or(|artist| artist.encode_utf16().count() > 120)
        {
            return Err(Error::InvalidInput);
        }
        if track.as_deref() == Some(id) {
            duration_ms = duration;
        }
        ids.push(id.to_owned());
    }
    Ok(RoomSnapshot {
        revision: snapshot["revision"].as_u64().ok_or(Error::InvalidInput)?,
        server_ms: snapshot["serverTime"].as_i64().ok_or(Error::InvalidInput)?,
        member_present: members
            .iter()
            .any(|item| item["id"].as_str() == Some(member)),
        live: true,
        queue: ids,
        track,
        playing: playback["playing"].as_bool().ok_or(Error::InvalidInput)?,
        position_ms: playback["position"].as_i64().ok_or(Error::InvalidInput)?,
        updated_ms: playback["updatedAt"].as_i64().ok_or(Error::InvalidInput)?,
        duration_ms,
    })
}
