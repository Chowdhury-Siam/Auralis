//! Hosts claim bounded work, execute I/O, and report a typed result. TDLib
//! payloads and provider tokens travel only through host-owned adapters.
use super::{Authorization, Error, Result, valid_key};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};

const JOB_LIMIT: usize = 512;
const RUN_LIMIT: usize = 8;
const BACKGROUND_LIMIT: usize = RUN_LIMIT - 2;

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "snake_case")]
pub enum JobKind {
    Stream,
    TelegramRequest,
    Preload,
    Download,
    TelegramScan,
    Metadata,
    Artwork,
    Lyrics,
    Translation,
    Background,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Provider {
    Embedded,
    Telegram,
    Tmdb,
    Lrclib,
    LyricsOvh,
    JapaneseCatalogs,
    Google,
    MyMemory,
    DeepL,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Request {
    // A single existing host I/O effect. Its underlying request, credentials
    // and bytes stay in the host. Typed jobs below retain their retry rules.
    Adapter {
        service: JobKind,
    },
    Stream {
        media_id: String,
        offset: u64,
        length: u32,
    },
    #[serde(rename = "telegram_request")]
    Telegram {
        request: String,
    },
    Preload {
        media_id: String,
    },
    Download {
        media_id: String,
    },
    TelegramScan {
        channel_id: i64,
        after_message_id: Option<i64>,
    },
    Metadata {
        media_id: String,
    },
    Artwork {
        media_id: String,
    },
    Lyrics {
        media_id: String,
        #[serde(default)]
        providers: Vec<Provider>,
    },
    Translation {
        media_id: String,
        language: String,
        #[serde(default)]
        providers: Vec<Provider>,
    },
}

impl Request {
    fn validate(&self, authorization: Authorization) -> Result<()> {
        match self {
            Self::Adapter { .. } => {}
            Self::Telegram { request } => valid_key(request, 96)?,
            Self::TelegramScan { channel_id, .. } => {
                if *channel_id == 0 {
                    return Err(Error::InvalidInput);
                }
            }
            Self::Stream {
                media_id,
                offset,
                length,
            } => {
                valid_key(media_id, 512)?;
                if *length == 0
                    || *length > 4 * 1024 * 1024
                    || offset.checked_add(u64::from(*length)).is_none()
                {
                    return Err(Error::InvalidInput);
                }
            }
            Self::Preload { media_id }
            | Self::Download { media_id }
            | Self::Metadata { media_id }
            | Self::Artwork { media_id } => valid_key(media_id, 512)?,
            Self::Lyrics {
                media_id,
                providers,
            } => {
                valid_key(media_id, 512)?;
                if providers.len() > 4
                    || providers.iter().any(|provider| {
                        !matches!(
                            provider,
                            Provider::Embedded
                                | Provider::Lrclib
                                | Provider::LyricsOvh
                                | Provider::JapaneseCatalogs
                        )
                    })
                {
                    return Err(Error::InvalidInput);
                }
            }
            Self::Translation {
                media_id,
                language,
                providers,
            } => {
                valid_key(media_id, 512)?;
                if language.is_empty()
                    || language.len() > 20
                    || !language
                        .bytes()
                        .all(|byte| byte.is_ascii_alphabetic() || byte == b'-')
                    || providers.len() > 3
                    || providers.iter().any(|provider| {
                        !matches!(
                            provider,
                            Provider::Google | Provider::MyMemory | Provider::DeepL
                        )
                    })
                {
                    return Err(Error::InvalidInput);
                }
            }
        }
        if matches!(self, Self::TelegramScan { .. }) && authorization != Authorization::Ready {
            return Err(Error::InvalidTransition);
        }
        Ok(())
    }

    fn kind(&self) -> JobKind {
        match self {
            Self::Adapter { service } => *service,
            Self::Stream { .. } => JobKind::Stream,
            Self::Telegram { .. } => JobKind::TelegramRequest,
            Self::Preload { .. } => JobKind::Preload,
            Self::Download { .. } => JobKind::Download,
            Self::TelegramScan { .. } => JobKind::TelegramScan,
            Self::Metadata { .. } => JobKind::Metadata,
            Self::Artwork { .. } => JobKind::Artwork,
            Self::Lyrics { .. } => JobKind::Lyrics,
            Self::Translation { .. } => JobKind::Translation,
        }
    }

    fn providers(&self) -> &[Provider] {
        match self {
            Self::Lyrics { providers, .. } if !providers.is_empty() => providers,
            Self::Lyrics { .. } => &[Provider::Embedded, Provider::Lrclib, Provider::LyricsOvh],
            Self::Translation { providers, .. } if !providers.is_empty() => providers,
            Self::Translation { .. } => &[Provider::Google, Provider::MyMemory],
            Self::Artwork { .. } => &[Provider::Embedded, Provider::Telegram, Provider::Tmdb],
            Self::Metadata { .. } => &[Provider::Embedded, Provider::Tmdb],
            _ => &[],
        }
    }
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(tag = "status", rename_all = "snake_case", deny_unknown_fields)]
pub enum Outcome {
    Success { reference: Option<String> },
    Missing,
    Retryable,
    Failed,
}

#[derive(Clone, Copy, Serialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Queued,
    Running,
    Complete,
    Failed,
    Cancelled,
}

struct Job {
    request: Request,
    status: Status,
    provider: usize,
    attempts: u8,
    reference: Option<String>,
    lease: u64,
    progress: Option<(u64, u64)>,
}

impl Job {
    fn is_active(&self) -> bool {
        matches!(self.status, Status::Queued | Status::Running)
    }

    fn view(&self, id: u64) -> Value {
        json!({"id":id, "request":self.request, "state":self.status,
            "provider":self.request.providers().get(self.provider),
            "attempt":self.attempts, "reference":self.reference,
            "lease":(self.lease != 0).then_some(self.lease), "progress": self.progress})
    }
}

#[derive(Default)]
pub struct Jobs {
    last: u64,
    last_lease: u64,
    jobs: BTreeMap<u64, Job>,
    queued: BTreeSet<(JobKind, u64)>,
    running: usize,
    background: usize,
}

impl Jobs {
    pub fn clear(&mut self) {
        self.jobs.clear();
        self.queued.clear();
        self.running = 0;
        self.background = 0;
    }

    pub fn start(&mut self, request: Request, authorization: Authorization) -> Result<u64> {
        request.validate(authorization)?;
        if !matches!(request, Request::Adapter { .. } | Request::Telegram { .. }) {
            if let Some((&id, _)) = self
                .jobs
                .iter()
                .find(|(_, job)| job.is_active() && job.request == request)
            {
                return Ok(id);
            }
        }
        if self.jobs.len() >= JOB_LIMIT {
            let id = self
                .jobs
                .iter()
                .find_map(|(&id, job)| (!job.is_active()).then_some(id))
                .ok_or(Error::Limit)?;
            self.jobs.remove(&id);
        }
        self.last += 1;
        self.queued.insert((request.kind(), self.last));
        self.jobs.insert(
            self.last,
            Job {
                request,
                status: Status::Queued,
                provider: 0,
                attempts: 0,
                reference: None,
                lease: 0,
                progress: None,
            },
        );
        Ok(self.last)
    }

    pub fn claim(&mut self, limit: usize) -> Result<Value> {
        if !(1..=RUN_LIMIT).contains(&limit) {
            return Err(Error::Limit);
        }
        let mut selected = Vec::new();
        while self.running < RUN_LIMIT && selected.len() < limit {
            let Some(&(kind, id)) = self.queued.first() else {
                break;
            };
            if kind > JobKind::TelegramRequest && self.background >= BACKGROUND_LIMIT {
                break;
            }
            self.queued.remove(&(kind, id));
            let job = self.jobs.get_mut(&id).ok_or(Error::InvalidTransition)?;
            job.status = Status::Running;
            self.last_lease += 1;
            job.lease = self.last_lease;
            job.progress = None;
            job.attempts += 1;
            self.running += 1;
            self.background += usize::from(kind > JobKind::TelegramRequest);
            selected.push(job.view(id));
        }
        Ok(json!({"jobs": selected}))
    }

    pub fn get(&self, id: u64) -> Result<Value> {
        Ok(self.jobs.get(&id).ok_or(Error::NotFound)?.view(id))
    }

    pub fn finish(&mut self, id: u64, lease: u64, outcome: Outcome) -> Result<Status> {
        let job = self.jobs.get_mut(&id).ok_or(Error::NotFound)?;
        if job.status != Status::Running || job.lease != lease {
            return Err(Error::InvalidTransition);
        }
        if let Outcome::Success {
            reference: Some(reference),
        } = &outcome
        {
            valid_key(reference, 512)?;
        }
        let kind = job.request.kind();
        job.lease = 0;
        self.running -= 1;
        self.background -= usize::from(kind > JobKind::TelegramRequest);
        job.status = match outcome {
            Outcome::Success { reference } => {
                job.reference = reference;
                Status::Complete
            }
            Outcome::Retryable if job.attempts < 3 => Status::Queued,
            Outcome::Missing | Outcome::Retryable
                if job.provider + 1 < job.request.providers().len() =>
            {
                job.provider += 1;
                job.attempts = 0;
                Status::Queued
            }
            _ => Status::Failed,
        };
        if job.status == Status::Queued {
            self.queued.insert((kind, id));
        }
        Ok(job.status)
    }

    pub fn progress(&mut self, id: u64, lease: u64, completed: u64, total: u64) -> Result<()> {
        let job = self.jobs.get_mut(&id).ok_or(Error::NotFound)?;
        if job.status != Status::Running || job.lease != lease {
            return Err(Error::InvalidTransition);
        }
        if completed > total
            || job
                .progress
                .is_some_and(|(previous, _)| completed < previous)
        {
            return Err(Error::InvalidInput);
        }
        job.progress = Some((completed, total));
        Ok(())
    }

    pub fn cancel(&mut self, id: u64) -> Result<()> {
        let job = self.jobs.get_mut(&id).ok_or(Error::NotFound)?;
        let kind = job.request.kind();
        match job.status {
            Status::Running => {
                self.running -= 1;
                self.background -= usize::from(kind > JobKind::TelegramRequest);
            }
            Status::Queued => {
                self.queued.remove(&(kind, id));
            }
            Status::Cancelled => return Ok(()),
            _ => return Err(Error::InvalidTransition),
        }
        job.status = Status::Cancelled;
        job.lease = 0;
        Ok(())
    }
}
