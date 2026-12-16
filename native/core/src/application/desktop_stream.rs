//! Capability-protected range delivery for desktop media players.
use super::{
    desktop_telegram::DesktopTelegram,
    service::{Error, transfer},
};
use serde_json::{Value, json};
use std::{
    io::{self, Read, Write},
    net::{Ipv4Addr, TcpListener, TcpStream},
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    thread,
    time::{Duration, Instant},
};

type Broker = Weak<Mutex<DesktopTelegram>>;
const POLL: Duration = Duration::from_millis(35);

pub(super) struct Stream {
    enabled: Arc<AtomicBool>,
    pub(super) url: String,
    pub(super) file: i64,
}

impl Stream {
    pub(super) fn start(
        broker: Broker,
        token: String,
        file: i64,
        size: u64,
        mime: &str,
    ) -> Result<Self, Error> {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).map_err(|_| Error::Storage)?;
        listener.set_nonblocking(true).map_err(|_| Error::Storage)?;
        let address = listener.local_addr().map_err(|_| Error::Storage)?;
        let route = format!("/{token}/media");
        let mime = mime
            .split('/')
            .count()
            .eq(&2)
            .then_some(mime)
            .filter(|value| {
                value.len() <= 100
                    && value
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"/.+-".contains(&b))
            })
            .unwrap_or("application/octet-stream")
            .to_owned();
        let source = Arc::new(Source {
            broker,
            enabled: Arc::new(AtomicBool::new(true)),
            route,
            file,
            size,
            mime,
            window: Mutex::new(None),
        });
        let stream = Self {
            url: format!("http://{address}{}", source.route),
            enabled: source.enabled.clone(),
            file,
        };
        // A player may issue a seek or probe while another response is open.
        for _ in 0..3 {
            let listener = listener.try_clone().map_err(|_| Error::Storage)?;
            let source = Arc::clone(&source);
            thread::Builder::new()
                .name("auralis-stream".into())
                .spawn(move || {
                    while source.active() {
                        match listener.accept() {
                            Ok((connection, _)) => {
                                let _ = source.serve(connection);
                            }
                            Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                                thread::sleep(POLL)
                            }
                            Err(_) => break,
                        }
                    }
                })
                .map_err(|_| Error::Storage)?;
        }
        Ok(stream)
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        self.enabled.store(false, Ordering::Release);
    }
}

struct Source {
    broker: Broker,
    enabled: Arc<AtomicBool>,
    route: String,
    file: i64,
    size: u64,
    mime: String,
    window: Mutex<Option<(u64, u64, Instant)>>,
}

impl Source {
    fn active(&self) -> bool {
        self.enabled.load(Ordering::Acquire) && self.broker.strong_count() > 0
    }

    fn serve(&self, mut connection: TcpStream) -> io::Result<()> {
        connection.set_write_timeout(Some(Duration::from_secs(3)))?;
        let deadline = Instant::now() + Duration::from_secs(4);
        let mut header = [0; 8192];
        let mut length = 0;
        let end = loop {
            let remaining = deadline
                .checked_duration_since(Instant::now())
                .filter(|time| !time.is_zero())
                .ok_or(io::ErrorKind::TimedOut)?;
            connection.set_read_timeout(Some(remaining))?;
            let count = connection.read(&mut header[length..])?;
            if count == 0 {
                return Err(io::ErrorKind::InvalidData.into());
            }
            length += count;
            if let Some(end) = memchr::memmem::find(&header[..length], b"\r\n\r\n") {
                break end;
            }
        };
        let lines = std::str::from_utf8(&header[..end]).map_err(|_| io::ErrorKind::InvalidData)?;
        let mut lines = lines.split("\r\n");
        let mut request = lines.next().unwrap_or("").split_ascii_whitespace();
        let method = request.next().unwrap_or("");
        if !matches!(method, "GET" | "HEAD")
            || request.next() != Some(self.route.as_str())
            || !matches!(request.next(), Some("HTTP/1.0" | "HTTP/1.1"))
            || request.next().is_some()
        {
            return connection.write_all(
                b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            );
        }
        let mut range = None;
        for line in lines {
            let (name, value) = line.split_once(':').ok_or(io::ErrorKind::InvalidData)?;
            if name.eq_ignore_ascii_case("range") && range.replace(value.trim()).is_some() {
                return Err(io::ErrorKind::InvalidData.into());
            }
        }

        let plan = transfer::range(range, self.size as i64, method == "HEAD")
            .map_err(|_| io::ErrorKind::InvalidData)?;
        let status = match plan["status"].as_u64() {
            Some(200) => "200 OK",
            Some(206) => "206 Partial Content",
            _ => "416 Range Not Satisfiable",
        };
        let mut position = plan["start"].as_u64().unwrap_or(0);
        let end = position + plan["length"].as_u64().unwrap_or(0);
        let body = plan["body"].as_bool() == Some(true);
        // Fetch the first part before committing success headers.
        let first = if body && self.active() {
            match self.read(position, end) {
                Ok(part) => part,
                Err(_) => return connection.write_all(b"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"),
            }
        } else {
            Vec::new()
        };
        if !self.active() {
            return Err(io::ErrorKind::ConnectionAborted.into());
        }
        write!(
            connection,
            "HTTP/1.1 {status}\r\nConnection: close\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nContent-Type: {}\r\nContent-Length: {}\r\n",
            self.mime,
            end - position
        )?;
        if let Some(value) = plan["content_range"].as_str() {
            write!(connection, "Content-Range: {value}\r\n")?;
        }
        connection.write_all(b"\r\n")?;
        if body {
            connection.write_all(&first)?;
            position += first.len() as u64;
            while position < end && self.active() {
                let part = self.read(position, end)?;
                connection.write_all(&part)?;
                position += part.len() as u64;
            }
        }
        Ok(())
    }

    fn read(&self, offset: u64, end: u64) -> io::Result<Vec<u8>> {
        let mut window = self
            .window
            .lock()
            .map_err(|_| io::ErrorKind::ConnectionAborted)?;
        let deadline = Instant::now() + Duration::from_secs(15);
        while self.active() && Instant::now() < deadline {
            let prefix = self.exchange(
                json!({"@type":"getFileDownloadedPrefixSize","file_id":self.file,"offset":offset}),
                false,
            )?;
            let available = match prefix {
                Reply::Json(value) => value["size"].as_u64().unwrap_or(0),
                Reply::Bytes(_) => 0,
            };
            let now = Instant::now();
            let window_end = window
                .filter(|(start, end, retry)| offset >= *start && offset < *end && now < *retry)
                .map(|(_, end, _)| end);
            let plan = transfer::stream_window(self.size, offset, available, window_end, false)
                .map_err(|_| io::ErrorKind::InvalidData)?;
            let download = plan["download"].as_u64().unwrap_or(0);
            let read = plan["read"].as_u64().unwrap_or(0).min(end - offset);
            if download > 0 {
                self.exchange(
                    json!({"@type":"downloadFile","file_id":self.file,"priority":32,
                    "offset":offset,"limit":download,"synchronous":false}),
                    false,
                )?;
                *window = Some((offset, offset + download, now + Duration::from_secs(5)));
            } else if read > 0 {
                if let Ok(Reply::Bytes(bytes)) = self.exchange(
                    json!({"@type":"readFilePart",
                    "file_id":self.file,"offset":offset,"count":read}),
                    true,
                ) && !bytes.is_empty()
                    && bytes.len() as u64 <= read
                {
                    return Ok(bytes);
                }
                *window = None;
            }
            thread::sleep(POLL);
        }
        Err(io::ErrorKind::TimedOut.into())
    }

    fn exchange(&self, request: Value, bytes: bool) -> io::Result<Reply> {
        let broker = self
            .broker
            .upgrade()
            .ok_or(io::ErrorKind::ConnectionAborted)?;
        let mut state = broker
            .lock()
            .map_err(|_| io::ErrorKind::ConnectionAborted)?;
        if !self.active() {
            return Err(io::ErrorKind::ConnectionAborted.into());
        }
        let key = state
            .stream_send(request, bytes)
            .map_err(|_| io::ErrorKind::ConnectionAborted)?;
        drop(state);
        let deadline = Instant::now() + Duration::from_secs(4);
        while self.active() && Instant::now() < deadline {
            let mut state = broker
                .lock()
                .map_err(|_| io::ErrorKind::ConnectionAborted)?;
            if let Some(reply) = state.stream_reply(&key, true) {
                return match &reply {
                    Reply::Json(value)
                        if matches!(
                            value["@type"].as_str(),
                            Some("error" | "auralisRequestTimeout")
                        ) =>
                    {
                        Err(io::ErrorKind::ConnectionAborted.into())
                    }
                    _ => Ok(reply),
                };
            }
            drop(state);
            thread::sleep(POLL);
        }
        if let Ok(mut state) = broker.lock() {
            state.stream_reply(&key, false);
        }
        Err(io::ErrorKind::TimedOut.into())
    }
}

pub(super) enum Reply {
    Json(Value),
    Bytes(Vec<u8>),
}
