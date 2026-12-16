//! Merge-only Worker transport planning. Hosts execute bounded HTTPS requests
//! and return their results against the issued lease.
use super::{Error, Replica, Result, WorkerPage, decode, repository::Preferences};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::path::PathBuf;

pub(super) fn id(value: &impl Serialize) -> Result<String> {
    Ok(URL_SAFE_NO_PAD.encode(Sha256::digest(super::encode(value)?)))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Login {
    origin: String,
    username: String,
    password: String,
    platform: String,
}

fn origin(input: &str) -> Result<String> {
    let host = input
        .trim()
        .trim_end_matches('/')
        .strip_prefix("https://")
        .ok_or(Error::InvalidInput)?;
    if host.len() > 253
        || !host.contains('.')
        || !host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        })
    {
        return Err(Error::InvalidInput);
    }
    Ok(format!("https://{}", host.to_ascii_lowercase()))
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    user_id: String,
    device_id: String,
    username: String,
    access_token: String,
    refresh_token: String,
    expires_at: i64,
}

impl Session {
    fn check(&self, device: &str, now: i64) -> Result<()> {
        if self.device_id != device
            || self.expires_at <= now
            || [
                &self.user_id,
                &self.username,
                &self.access_token,
                &self.refresh_token,
            ]
            .iter()
            .any(|value| {
                value.is_empty() || value.len() > 4096 || value.chars().any(char::is_control)
            })
            || !self
                .access_token
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || b"-_.".contains(&byte))
        {
            return Err(Error::InvalidInput);
        }
        Ok(())
    }
}

enum Step {
    Health(Value),
    Login,
    Refresh,
    Status,
    Pull(i64),
    Push,
    Logout,
}

#[derive(Default)]
pub(super) struct Worker {
    origin: String,
    device: String,
    account: Option<String>,
    session: Option<Session>,
    exchange: Option<(u64, Step)>,
    serial: u64,
    remaining: u8,
    music: Option<(String, PathBuf, String)>,
}

impl Worker {
    pub fn access(&self, now_ms: i64) -> Option<(&str, &str)> {
        let session = self
            .session
            .as_ref()
            .filter(|session| session.expires_at > now_ms)?;
        Some((&self.origin, &session.access_token))
    }

    pub(super) fn account(&self) -> Option<&str> {
        self.account.as_deref()
    }

    pub(super) fn identity(&self) -> Option<(&str, &str)> {
        Some((self.account.as_deref()?, &self.device))
    }

    pub(super) fn sync_user(&self) -> Option<&str> {
        self.session
            .as_ref()
            .map(|session| session.user_id.as_str())
    }

    pub fn state(&self) -> Value {
        json!({"signed_in":self.session.is_some(), "busy":self.exchange.is_some(),
            "username":self.session.as_ref().map(|session| &session.username),"owner":self.account})
    }

    pub fn saved_session(&self) -> Value {
        self.session.as_ref().map_or(Value::Null, |session| {
            json!({
                "origin":self.origin, "session":session,
            })
        })
    }

    pub fn restore(&mut self, saved: Value, device: &str, linked: &str) -> Result<()> {
        if self.exchange.is_some() || self.session.is_some() {
            return Err(Error::InvalidTransition);
        }
        let address = origin(saved["origin"].as_str().ok_or(Error::InvalidInput)?)?;
        let session: Session =
            serde_json::from_value(saved["session"].clone()).map_err(|_| Error::InvalidInput)?;
        session.check(device, 0)?;
        if id(&(&address, &session.user_id))? != linked {
            return Err(Error::InvalidTransition);
        }
        self.origin = address;
        self.device = device.to_owned();
        self.account = Some(linked.to_owned());
        self.session = Some(session);
        Ok(())
    }

    fn request(
        &mut self,
        step: Step,
        path: &str,
        body: Option<Value>,
        authenticated: bool,
    ) -> Result<Value> {
        self.serial = self.serial.checked_add(1).ok_or(Error::Limit)?;
        self.exchange = Some((self.serial, step));
        let token = authenticated
            .then(|| self.session.as_ref().map(|session| &session.access_token))
            .flatten();
        Ok(
            json!({"lease":self.serial,"url":format!("{}{path}", self.origin),
            "method":if body.is_some() {"POST"} else {"GET"},"body":body,"token":token}),
        )
    }

    pub fn start(
        &mut self,
        login: Option<Login>,
        device: String,
        now: i64,
        music: Option<(String, PathBuf, String)>,
    ) -> Result<Value> {
        if self.exchange.is_some() {
            return Err(Error::Busy);
        }
        self.remaining = 18;
        self.music = music;
        if let Some(login) = login {
            if self.session.is_some() {
                return Err(Error::InvalidTransition);
            }
            self.origin = origin(&login.origin)?;
            let platform = match login.platform.as_str() {
                "android" => "android",
                "windows" => "windows",
                // Released Workers accept the desktop device class as windows.
                "macos" => "windows",
                _ => return Err(Error::InvalidInput),
            };
            let password_len = login.password.encode_utf16().count();
            if !(8..=256).contains(&password_len) || login.username.len() > 128 {
                return Err(Error::InvalidInput);
            }
            self.device = device;
            let body = json!({"username":login.username.trim().to_ascii_lowercase(),
            "password":login.password,"deviceId":self.device,"platform":platform,
            "deviceName":format!("Auralis for {}", match login.platform.as_str() {
                "android" => "Android", "macos" => "macOS", _ => "Windows",
            })});
            return self.request(Step::Health(body), "/health", None, false);
        }
        self.authenticated_start(now)
    }

    fn authenticated_start(&mut self, now: i64) -> Result<Value> {
        let session = self.session.as_ref().ok_or(Error::InvalidTransition)?;
        if session.expires_at <= now.saturating_add(5000) {
            let body = json!({"deviceId":self.device,"refreshToken":session.refresh_token});
            self.request(Step::Refresh, "/v1/auth/refresh", Some(body), false)
        } else {
            self.request(Step::Status, "/v1/sync/status", None, true)
        }
    }

    pub fn abort(&mut self, lease: u64) {
        if self
            .exchange
            .as_ref()
            .is_some_and(|(active, _)| *active == lease)
        {
            self.exchange = None;
        }
    }

    pub fn logout(&mut self) -> Result<Value> {
        self.exchange = None;
        if self.session.is_none() {
            return Ok(json!({"done":true}));
        }
        self.request(Step::Logout, "/v1/auth/logout", Some(json!({})), true)
            .inspect(|_| {
                self.session = None;
                self.account = None;
            })
    }

    fn pull(&mut self, cursor: i64) -> Result<Value> {
        if self.remaining == 0 {
            return Ok(json!({"done":true,"more":true}));
        }
        self.remaining -= 1;
        self.request(
            Step::Pull(cursor),
            &format!("/v1/sync/pull?cursor={cursor}&limit=25"),
            None,
            true,
        )
    }

    fn music_path<'a>(
        &'a self,
        db: &Connection,
        account: &str,
    ) -> Result<Option<(&'a std::path::Path, &'a str)>> {
        use rusqlite::OptionalExtension;
        let Some((telegram, path, scope)) = &self.music else {
            return Ok(None);
        };
        let linked: Option<String> = db
            .query_row(
                "SELECT body FROM app_document WHERE account=?1 AND service='native_worker_music'",
                [account],
                |row| row.get(0),
            )
            .optional()?;
        if let Some(linked) = linked {
            return Ok((decode::<String>(&linked)? == *telegram)
                .then_some((path.as_path(), scope.as_str())));
        }
        db.execute(
            "INSERT INTO app_document VALUES(?1,'native_worker_music',?2)
            ON CONFLICT(account,service) DO NOTHING",
            rusqlite::params![account, super::encode(telegram)?],
        )?;
        Ok(Some((path.as_path(), scope.as_str())))
    }

    pub fn reply(&mut self, reply: Reply, context: Context<'_>) -> Result<Value> {
        let Reply {
            lease,
            status,
            body,
            now_ms,
            nonce,
        } = reply;
        let Context {
            db,
            local,
            preferences,
            linked,
        } = context;
        if self
            .exchange
            .as_ref()
            .is_none_or(|(active, _)| *active != lease)
        {
            return Err(Error::StaleGeneration);
        }
        let (_, step) = self.exchange.take().ok_or(Error::StaleGeneration)?;
        if matches!(&step, Step::Logout) {
            return Ok(json!({"done":true}));
        }
        if !(200..300).contains(&status) || body["ok"] != true {
            // Health is handled by the same status/ok check as authenticated calls.
            if matches!(&step, Step::Refresh) && status == 401 {
                self.session = None;
                self.account = None;
            }
            return Ok(json!({"done":true,"http_error":status}));
        }
        match step {
            Step::Health(login) => {
                if body["service"] != "auralis-sync" || body["mergeProtocol"] != 1 {
                    return Err(Error::InvalidInput);
                }
                self.request(Step::Login, "/v1/auth/login", Some(login), false)
            }
            Step::Login | Step::Refresh => {
                let session: Session =
                    serde_json::from_value(body).map_err(|_| Error::InvalidInput)?;
                session.check(&self.device, now_ms)?;
                let account = id(&(&self.origin, &session.user_id))?;
                if linked.is_some_and(|linked| linked != account.as_str())
                    || self
                        .account
                        .as_ref()
                        .is_some_and(|active| active != &account)
                {
                    return Err(Error::InvalidTransition);
                }
                db.execute(
                    "INSERT INTO app_document VALUES(?1,'native_worker_account',?2)
                     ON CONFLICT(account,service) DO NOTHING",
                    rusqlite::params![local, super::encode(&account)?],
                )?;
                self.account = Some(account);
                self.session = Some(session);
                self.request(Step::Status, "/v1/sync/status", None, true)
            }
            Step::Status => {
                let session = self.session.as_ref().ok_or(Error::InvalidTransition)?;
                let account = self.account.as_deref().ok_or(Error::InvalidTransition)?;
                let cursor = Replica::native_cursor(db, account)?;
                if body["userId"].as_str() != Some(session.user_id.as_str())
                    || body["deviceId"].as_str() != Some(self.device.as_str())
                    || body["serverCursor"]
                        .as_i64()
                        .is_none_or(|server| server < cursor)
                {
                    return Err(Error::InvalidTransition);
                }
                let scope = self.music_path(db, account)?.map(|(_, scope)| scope);
                let fields = super::sync_activity::read(db, &self.device, local, scope)?;
                Replica::stage_activity(db, account, fields, now_ms, &nonce)?;
                super::replica::capture_local_media(db, account, &self.device, local)?;
                super::replica::capture_season_pins(db, account, &self.device, local)?;
                self.pull(cursor)
            }
            Step::Pull(base) => {
                let account = self.account.as_deref().ok_or(Error::InvalidTransition)?;
                let music = self
                    .music_path(db, account)?
                    .map(|(path, scope)| {
                        Ok::<_, Error>((
                            path,
                            scope,
                            crate::music_repository::collections::read_sync(path, account)?,
                        ))
                    })
                    .transpose()?;
                if let Some((_, _, snapshot)) = &music {
                    Replica::stage_music(db, account, snapshot, now_ms, &nonce)?;
                }
                let page: WorkerPage = decode(&super::encode(&body)?)?;
                let (page, more) = page.normalize_native(self.device.clone(), base, &nonce)?;
                let result = Replica::apply_native(
                    db,
                    account,
                    local,
                    page,
                    preferences,
                    (now_ms, &nonce),
                    music.as_ref().map(|(_, scope, _)| *scope),
                )?;
                let cursor = result["cursor"].as_i64().ok_or(Error::Storage)?;
                if let Some((path, _, snapshot)) = music {
                    let desired = Replica::music_projection(db, account)?;
                    if !crate::music_repository::collections::write_sync(
                        path,
                        account,
                        snapshot.revision,
                        desired,
                        super::replica::portable_id,
                    )? {
                        return Ok(json!({"done":true,"more":true}));
                    }
                }
                if more {
                    return self.pull(cursor);
                }
                super::replica::release_waiting_credential(db, account, &self.device)?;
                let pending = Replica::pending(db, account, 25)?;
                if pending["operations"].as_array().is_none_or(Vec::is_empty) {
                    return Ok(json!({"done":true}));
                }
                if self.remaining == 0 {
                    return Ok(json!({"done":true,"more":true}));
                }
                self.request(Step::Push, "/v1/sync/push", Some(pending), true)
            }
            Step::Push => {
                let account = self.account.as_deref().ok_or(Error::InvalidTransition)?;
                self.pull(Replica::native_cursor(db, account)?)
            }
            Step::Logout => unreachable!(),
        }
    }

    pub fn reset(&mut self, keep_session: bool) {
        self.exchange = None;
        self.music = None;
        if !keep_session {
            self.session = None;
            self.account = None;
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Reply {
    lease: u64,
    status: u16,
    body: Value,
    now_ms: i64,
    nonce: String,
}

pub(super) struct Context<'a> {
    pub db: &'a mut Connection,
    pub local: &'a str,
    pub preferences: &'a mut Preferences,
    pub linked: Option<&'a str>,
}
