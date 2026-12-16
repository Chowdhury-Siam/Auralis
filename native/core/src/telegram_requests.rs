//! Request lifetimes for one serialized TDLib transport. TDLib owns network I/O.
use serde::Deserialize;
use std::{
    collections::{BTreeMap, VecDeque},
    ffi::{CStr, CString},
    time::{Duration, Instant},
};

const MAX_PENDING: usize = 512;
const MAX_RUNNING: usize = 32;
const MAX_BACKGROUND: usize = 24;
const MAX_QUEUED_BYTES: usize = 8 * 1024 * 1024;

#[derive(Deserialize)]
struct Envelope<'a> {
    #[serde(rename = "@extra")]
    extra: Option<&'a str>,
    #[serde(rename = "@type")]
    kind: Option<&'a str>,
}

struct Request {
    deadline: Instant,
    priority: bool,
    body: Option<CString>,
}

#[derive(Default)]
pub(crate) struct Requests {
    enabled: bool,
    last_id: u64,
    pending: BTreeMap<String, Request>,
    foreground: VecDeque<String>,
    background: VecDeque<String>,
    queued_bytes: usize,
    running: usize,
    running_background: usize,
}

fn request_id(key: &str) -> Option<u64> {
    let id = key.strip_prefix("auralis-media:").unwrap_or(key);
    if id.is_empty() || id.starts_with('0') || !id.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    id.parse().ok()
}

pub(crate) fn is_repair_key(key: &str) -> bool {
    key.strip_prefix("auralis-repair:")
        .is_some_and(|serial| request_id(serial).is_some() && !serial.contains(':'))
}

pub(crate) fn is_chat_key(key: &str) -> bool {
    key.strip_prefix("auralis-chat:")
        .is_some_and(|id| request_id(id).is_some() && !id.contains(':'))
}

impl Requests {
    pub fn submit(&mut self, body: &CStr, timeout: u32, now: Instant) -> bool {
        self.admit(body, timeout, now, false)
    }

    pub fn submit_internal(&mut self, body: &CStr, timeout: u32, now: Instant) -> bool {
        self.admit(body, timeout, now, true)
    }

    fn admit(&mut self, body: &CStr, timeout: u32, now: Instant, internal: bool) -> bool {
        if !(1..=3_600_000).contains(&timeout)
            || self.pending.len() == MAX_PENDING
            || body.to_bytes().len() > MAX_QUEUED_BYTES - self.queued_bytes
        {
            return false;
        }
        let Ok(Envelope {
            extra: Some(key),
            kind: Some(kind),
        }) = serde_json::from_slice(body.to_bytes())
        else {
            return false;
        };
        let host_id = request_id(key);
        if internal {
            if !(kind == "searchChatMessages" && is_repair_key(key)
                || kind == "getChat" && is_chat_key(key))
                || self.pending.contains_key(key)
            {
                return false;
            }
        } else if host_id.is_none_or(|id| id <= self.last_id) {
            return false;
        }
        let priority = matches!(
            kind,
            "readFilePart"
                | "downloadFile"
                | "cancelDownloadFile"
                | "getFileDownloadedPrefixSize"
                | "getFile"
                | "getAuthorizationState"
                | "setTdlibParameters"
                | "logOut"
        ) || kind.starts_with("checkAuthentication")
            || kind.starts_with("setAuthentication")
            || kind.starts_with("requestAuthentication");
        let queue = if priority {
            &mut self.foreground
        } else {
            &mut self.background
        };
        queue.push_back(key.to_owned());
        self.enabled = true;
        if let Some(id) = host_id {
            self.last_id = id;
        }
        self.queued_bytes += body.to_bytes().len();
        self.pending.insert(
            key.to_owned(),
            Request {
                deadline: now + Duration::from_millis(timeout.into()),
                priority,
                body: Some(body.to_owned()),
            },
        );
        true
    }

    pub fn reserve_local(&mut self, key: &str) -> bool {
        let Some(id) = request_id(key) else {
            return false;
        };
        if id <= self.last_id {
            return false;
        }
        self.enabled = true;
        self.last_id = id;
        true
    }

    pub fn has_waiting(&self) -> bool {
        !self.foreground.is_empty() || !self.background.is_empty()
    }

    pub fn next(&mut self) -> Option<CString> {
        if self.running >= MAX_RUNNING {
            return None;
        }
        let key = self.foreground.pop_front().or_else(|| {
            if self.running_background < MAX_BACKGROUND {
                self.background.pop_front()
            } else {
                None
            }
        })?;
        let request = self.pending.get_mut(&key)?;
        let body = request.body.take()?;
        self.queued_bytes -= body.to_bytes().len();
        self.running += 1;
        self.running_background += usize::from(!request.priority);
        Some(body)
    }

    pub fn cancel(&mut self, key: &str) -> bool {
        let Some(request) = self.pending.remove(key) else {
            return false;
        };
        if let Some(body) = request.body {
            self.queued_bytes -= body.to_bytes().len();
            let queue = if request.priority {
                &mut self.foreground
            } else {
                &mut self.background
            };
            queue.retain(|queued| queued != key);
        } else {
            self.running -= 1;
            self.running_background -= usize::from(!request.priority);
        }
        true
    }

    pub fn expire(&mut self, now: Instant, limit: usize) -> Vec<String> {
        let keys: Vec<_> = self
            .pending
            .iter()
            .filter(|(_, request)| now >= request.deadline)
            .take(limit)
            .map(|(key, _)| key.clone())
            .collect();
        for key in &keys {
            self.cancel(key);
        }
        keys
    }

    pub fn accept<'a>(&mut self, event: &'a [u8]) -> Option<(Option<&'a str>, Option<&'a str>)> {
        if !self.enabled {
            return Some((None, None));
        }
        let Ok(Envelope { extra, kind }) = serde_json::from_slice(event) else {
            return Some((None, None));
        };
        if let Some(key) =
            extra.filter(|key| request_id(key).is_some() || is_repair_key(key) || is_chat_key(key))
        {
            if self
                .pending
                .get(key)
                .is_none_or(|request| request.body.is_some())
                || !self.cancel(key)
            {
                return None;
            }
        }
        Some((extra, kind))
    }

    pub fn clear(&mut self) {
        // Keep filtering late managed replies after shutdown begins.
        *self = Self {
            enabled: self.enabled,
            last_id: self.last_id,
            ..Self::default()
        };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn submit(requests: &mut Requests, id: u64, kind: &str, now: Instant) {
        assert!(requests.submit(
            &CString::new(format!(r#"{{"@type":"{kind}","@extra":"{id}"}}"#)).unwrap(),
            10,
            now,
        ));
    }

    #[test]
    fn reserves_slots_and_dispatches_media_before_waiting_search() {
        let mut requests = Requests::default();
        let now = Instant::now();
        for id in 1..=25 {
            submit(&mut requests, id, "searchChatMessages", now);
            if id <= 24 {
                assert!(requests.next().is_some());
            }
        }
        assert!(requests.next().is_none());
        submit(&mut requests, 26, "readFilePart", now);
        assert!(
            requests
                .next()
                .unwrap()
                .to_str()
                .unwrap()
                .contains("readFilePart")
        );
        assert!(requests.cancel("1"));
        assert!(
            requests
                .next()
                .unwrap()
                .to_str()
                .unwrap()
                .contains(r#""25""#)
        );
    }

    #[test]
    fn expiration_releases_queued_bytes_and_inflight_slots() {
        let mut requests = Requests::default();
        let now = Instant::now();
        submit(&mut requests, 1, "getFile", now);
        assert!(requests.next().is_some());
        submit(&mut requests, 2, "searchChatMessages", now);
        assert_eq!(
            requests.expire(now + Duration::from_millis(10), 64),
            ["1", "2"]
        );
        assert_eq!(requests.running, 0);
        assert_eq!(requests.queued_bytes, 0);
        assert!(requests.accept(br#"{"@extra":"1","@type":"ok"}"#).is_none());
        assert!(
            requests
                .accept(br#"{"@type":"updateAuthorizationState"}"#)
                .is_some()
        );
        requests.clear();
        assert!(!requests.submit(c"{\"@type\":\"getFile\",\"@extra\":\"2\"}", 10, now));
    }
}
