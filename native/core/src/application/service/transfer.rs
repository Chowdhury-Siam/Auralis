use super::{Error, Result};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub fn range(header: Option<&str>, size: i64, head: bool) -> Result<Value> {
    if header.is_some_and(|header| header.len() > 8192) {
        return Err(Error::Limit);
    }
    let bounds = if let Some(header) = header {
        crate::media_bytes::byte_range(header.as_bytes(), size)
    } else {
        (size > 0).then(|| (0, size - 1))
    };
    let Some((start, end)) = bounds else {
        return Ok(
            json!({"status":416, "length":0, "content_range":format!("bytes */{size}"), "body":false}),
        );
    };
    Ok(json!({
        "status": if header.is_some() { 206 } else { 200 },
        "start":start, "end":end, "length":end - start + 1,
        "content_range":header.map(|_| format!("bytes {start}-{end}/{size}")),
        "body":!head,
    }))
}

// Lengths are bounded independently of media size or decoder read-ahead.
const READ_BYTES: u64 = 256 * 1024;
const WINDOW_BYTES: u64 = 4 * 1024 * 1024;
const PRELOAD_BYTES: u64 = 512 * 1024;

pub fn stream_window(
    size: u64,
    offset: u64,
    available: u64,
    window_end: Option<u64>,
    preload: bool,
) -> Result<Value> {
    if size == 0 || offset > size || size > i64::MAX as u64 {
        return Err(Error::InvalidInput);
    }
    let remaining = size - offset;
    let read = remaining.min(READ_BYTES).min(available);
    let limit = if preload { PRELOAD_BYTES } else { WINDOW_BYTES };
    let download = if remaining > 0 && read == 0 && window_end.is_none_or(|end| offset >= end) {
        remaining.min(limit)
    } else {
        0
    };
    Ok(json!({"read":read, "download":download, "eof":remaining == 0}))
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct DownloadProgress {
    requested: bool,
    waiting_for_stream: bool,
    last_bytes: i64,
    deadline_ms: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DownloadPoll {
    previous: Option<DownloadProgress>,
    now_ms: u64,
    streaming: bool,
    downloaded: i64,
    expected: i64,
}

impl DownloadPoll {
    pub fn plan(self) -> Value {
        let mut state = self.previous.unwrap_or(DownloadProgress {
            requested: false,
            waiting_for_stream: false,
            last_bytes: -1,
            deadline_ms: self.now_ms.saturating_add(120_000),
        });
        let action = if self.streaming {
            state.waiting_for_stream = true;
            "wait"
        } else if !state.requested || state.waiting_for_stream {
            state.requested = true;
            state.waiting_for_stream = false;
            "request"
        } else if self.now_ms > state.deadline_ms {
            "stalled"
        } else {
            "wait"
        };
        if state.waiting_for_stream || self.downloaded != state.last_bytes {
            state.last_bytes = self.downloaded;
            state.deadline_ms = self.now_ms.saturating_add(120_000);
        }
        let progress = (self.downloaded > 0 && self.expected > 0)
            .then(|| (self.downloaded as f64 / self.expected as f64).min(0.99));
        json!({"state":state,"action":action,"progress":progress})
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn full_and_partial_ranges_plan_body_and_response_headers() {
        assert_eq!(range(None, 100, false).unwrap()["length"], 100);
        let partial = range(Some("bytes=-30"), 100, true).unwrap();
        assert_eq!(partial["status"], 206);
        assert_eq!(partial["content_range"], "bytes 70-99/100");
        assert_eq!(partial["body"], false);
        assert_eq!(
            range(Some("bytes=100-"), 100, false).unwrap()["status"],
            416
        );
    }

    #[test]
    fn stream_windows_bound_memory_preload_retries_and_end_of_file() {
        let size = 1 << 35;
        let cold = stream_window(size, 900, 0, None, false).unwrap();
        assert_eq!(cold["download"], 4 * 1024 * 1024);
        assert_eq!(
            stream_window(size, 900, 0, None, true).unwrap()["download"],
            512 * 1024
        );
        assert_eq!(
            stream_window(size, 901, 0, Some(1800), false).unwrap()["download"],
            0
        );
        assert_eq!(
            stream_window(size, size - 3, 80, None, false).unwrap()["read"],
            3
        );
        assert_eq!(
            stream_window(size, size, 0, None, false).unwrap()["eof"],
            true
        );
        assert!(stream_window(size, size + 1, 0, None, false).is_err());
    }

    #[test]
    fn paused_download_resumes_after_the_stream_releases_its_tdlib_file() {
        let poll = |previous, now_ms, streaming| {
            let input: DownloadPoll = serde_json::from_value(json!({
                "previous":previous, "now_ms":now_ms, "streaming":streaming,
                "downloaded":5, "expected":10
            }))
            .unwrap();
            input.plan()
        };
        let first = poll(Value::Null, 0, false);
        assert_eq!(first["action"], "request");
        let waiting = poll(first["state"].clone(), 200_000, true);
        assert_eq!(waiting["action"], "wait");
        let released = poll(waiting["state"].clone(), 210_000, false);
        assert_eq!(released["action"], "request");
        let stalled = poll(released["state"].clone(), 320_001, false);
        assert_eq!(stalled["action"], "stalled");
        assert_eq!(stalled["progress"], 0.5);
    }
}
