//! Drive a bounded number of publication repairs without host page continuations.
use crate::telegram_requests::{Requests, is_repair_key};
use crate::telegram_scan::{Dispatch, Scans};
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    ffi::CString,
    path::Path,
    time::{Duration, Instant},
};

const MAX_JOBS: usize = 2;
const PAGE_TIMEOUT: u32 = 30_000;

struct Job {
    channel: (i64, bool),
    scan: String,
    pending: Option<String>,
    deadline: Instant,
    automatic: bool,
}

pub(super) struct Start {
    pub host: String,
    pub channel: (i64, String),
    pub repository: String,
    pub video: bool,
    pub timeout: u32,
    pub automatic: bool,
}

#[derive(Default)]
pub(super) struct RepairJobs {
    jobs: BTreeMap<String, Job>,
    sequence: u64,
    watched: BTreeMap<(i64, bool), String>,
    queued: std::collections::BTreeSet<(i64, bool)>,
    initial: std::collections::BTreeSet<(i64, bool)>,
    connected: bool,
}

impl RepairJobs {
    fn key(&mut self) -> String {
        self.sequence += 1;
        format!("auralis-repair:{}", self.sequence)
    }

    pub(super) fn start(
        &mut self,
        requests: &mut Requests,
        scans: &mut Scans,
        Start {
            host,
            channel,
            repository,
            video,
            timeout,
            automatic,
        }: Start,
    ) -> i32 {
        if self.jobs.len() >= MAX_JOBS || scans.scanning(channel.0, video) {
            return 0;
        }
        if !(1..=3_600_000).contains(&timeout)
            || !Path::new(&repository).is_absolute()
            || (!automatic && !requests.reserve_local(&host))
        {
            return -1;
        }
        let watched = (channel.0, video);
        let scan = self.key();
        let dispatch = match scans.start(
            scan.clone(),
            channel,
            Some(repository),
            (true, true, video, true),
        ) {
            Ok(dispatch) => dispatch,
            Err(code) => return code,
        };
        let now = Instant::now();
        self.jobs.insert(
            host.clone(),
            Job {
                channel: watched,
                scan: scan.clone(),
                pending: None,
                deadline: now + Duration::from_millis(timeout.into()),
                automatic,
            },
        );
        if self.dispatch(requests, &host, scan, dispatch, now).is_err() {
            self.cancel(requests, scans, &host);
            return 0;
        }
        1
    }

    fn dispatch(
        &mut self,
        requests: &mut Requests,
        host: &str,
        key: String,
        dispatch: Dispatch,
        now: Instant,
    ) -> Result<Option<Value>, ()> {
        match dispatch {
            Dispatch::Network(request) => {
                let body = CString::new(request.to_string()).map_err(|_| ())?;
                let job = self.jobs.get_mut(host).ok_or(())?;
                let remaining = job.deadline.saturating_duration_since(now).as_millis();
                let timeout = u32::try_from(remaining)
                    .unwrap_or(u32::MAX)
                    .min(PAGE_TIMEOUT);
                if !requests.submit_internal(&body, timeout, now) {
                    return Err(());
                }
                job.pending = Some(key);
                Ok(None)
            }
            Dispatch::Replay(bytes) => {
                Ok(self.page(host, serde_json::from_slice(&bytes).map_err(|_| ())?))
            }
        }
    }

    fn page(&mut self, host: &str, page: Value) -> Option<Value> {
        if page["done"] == true {
            let job = self.jobs.remove(host)?;
            if job.automatic {
                return Some(automatic_result(job.channel, true));
            }
            Some(json!({"@type":"auralisMusicScanPage","@extra":host,
                "scan":host,"done":true,"tracks":[]}))
        } else {
            None
        }
    }

    fn host_for(&self, key: &str) -> Option<String> {
        self.jobs
            .iter()
            .find(|(_, job)| job.pending.as_deref() == Some(key))
            .map(|(host, _)| host.clone())
    }

    pub(super) fn scanning(&self, chat: i64, video: bool) -> bool {
        self.jobs.values().any(|job| job.channel == (chat, video))
    }

    pub(super) fn cancel(
        &mut self,
        requests: &mut Requests,
        scans: &mut Scans,
        host: &str,
    ) -> bool {
        let Some(job) = self.jobs.remove(host) else {
            return false;
        };
        if let Some(key) = scans.cancel(&job.scan).or(job.pending) {
            requests.cancel(&key);
        }
        true
    }

    fn failed(&mut self, host: &str, event: Value) -> Value {
        self.jobs
            .get(host)
            .filter(|job| job.automatic)
            .map_or(event, |job| automatic_result(job.channel, false))
    }

    pub(super) fn watch(&mut self, video: bool, channels: Vec<(i64, String)>, catch_up: bool) {
        self.watched.retain(|(_, is_video), _| *is_video != video);
        self.watched
            .extend(channels.into_iter().map(|(id, title)| ((id, video), title)));
        self.queued
            .retain(|channel| self.watched.contains_key(channel));
        self.initial
            .retain(|channel| self.watched.contains_key(channel));
        if catch_up {
            self.queued.extend(
                self.watched
                    .keys()
                    .copied()
                    .filter(|channel @ (_, kind)| *kind == video && self.initial.insert(*channel)),
            );
        }
    }

    pub(super) fn dirty(&mut self, chat: Option<i64>, video: bool) {
        self.queued.extend(
            self.watched
                .keys()
                .copied()
                .filter(|&(id, is_video)| video == is_video && chat.is_none_or(|chat| chat == id)),
        );
    }

    pub(super) fn connection(&mut self, connected: bool) {
        if connected && !self.connected {
            self.queued.extend(self.watched.keys().copied());
        }
        self.connected = connected;
    }

    pub(super) fn schedule(
        &mut self,
        requests: &mut Requests,
        scans: &mut Scans,
        repository: impl Fn(bool) -> Option<String>,
    ) -> Vec<Value> {
        let canceled: Vec<_> = self
            .jobs
            .iter()
            .filter(|(_, job)| job.automatic && !self.watched.contains_key(&job.channel))
            .map(|(host, _)| host.clone())
            .collect();
        for host in canceled {
            self.cancel(requests, scans, &host);
        }
        let mut failures = Vec::new();
        if !self.connected {
            return failures;
        }
        let candidates: Vec<_> = self.queued.iter().copied().collect();
        for channel @ (id, video) in candidates {
            if self.jobs.len() >= MAX_JOBS {
                break;
            }
            if scans.scanning(id, video) {
                continue;
            }
            let Some(path) = repository(video) else {
                continue;
            };
            let host = self.key();
            let title = self.watched[&channel].clone();
            self.queued.remove(&channel);
            let status = self.start(
                requests,
                scans,
                Start {
                    host,
                    channel: (id, title),
                    repository: path,
                    video,
                    timeout: 3_600_000,
                    automatic: true,
                },
            );
            if status == 0 {
                self.queued.insert(channel);
                break;
            }
            if status < 0 {
                failures.push(automatic_result(channel, false));
            }
        }
        failures
    }

    pub(super) fn expire(
        &mut self,
        requests: &mut Requests,
        scans: &mut Scans,
        key: &str,
    ) -> Option<Value> {
        let host = self.host_for(key)?;
        let frame = self.failed(&host, timeout(&host));
        self.cancel(requests, scans, &host);
        Some(frame)
    }

    pub(super) fn reply(
        &mut self,
        requests: &mut Requests,
        scans: &mut Scans,
        key: &str,
        kind: &str,
        bytes: &[u8],
    ) -> Option<Value> {
        debug_assert!(is_repair_key(key));
        let host = self.host_for(key)?;
        self.jobs.get_mut(&host)?.pending = None;
        let frame = scans.reply(key, kind, bytes);
        let page = serde_json::from_slice::<Value>(frame.as_deref().unwrap_or(bytes)).ok();
        if let Some(page) = page.filter(|page| page["@type"] == "auralisMusicScanPage") {
            return self.page(&host, page);
        }
        let code = serde_json::from_slice::<Value>(bytes)
            .ok()
            .and_then(|error| error["code"].as_i64())
            .unwrap_or(507);
        let frame = self.failed(&host, failure(&host, code));
        self.cancel(requests, scans, &host);
        Some(frame)
    }

    pub(super) fn advance(
        &mut self,
        requests: &mut Requests,
        scans: &mut Scans,
        now: Instant,
    ) -> Vec<Value> {
        let keys: Vec<_> = self.jobs.keys().cloned().collect();
        let mut ready = Vec::new();
        for host in keys {
            let job = &self.jobs[&host];
            if job.deadline <= now {
                ready.push(self.failed(&host, timeout(&host)));
                self.cancel(requests, scans, &host);
                continue;
            }
            if job.pending.is_some() {
                continue;
            }
            let scan = job.scan.clone();
            let key = self.key();
            match scans
                .next(&scan, key.clone())
                .map_err(|_| ())
                .and_then(|dispatch| self.dispatch(requests, &host, key, dispatch, now))
            {
                Ok(Some(frame)) => ready.push(frame),
                Ok(None) => {}
                Err(()) => {
                    ready.push(self.failed(&host, failure(&host, 507)));
                    self.cancel(requests, scans, &host);
                }
            }
        }
        ready
    }
}

fn automatic_result((chat, video): (i64, bool), ok: bool) -> Value {
    json!({"@type":"auralisReconnectRepair","chat":chat,"video":video,"ok":ok})
}

fn failure(key: &str, code: i64) -> Value {
    json!({"@type":"error","@extra":key,"code":code,"message":"Could not reconcile Telegram media history."})
}

fn timeout(key: &str) -> Value {
    json!({"@type":"auralisRequestTimeout","@extra":key})
}
