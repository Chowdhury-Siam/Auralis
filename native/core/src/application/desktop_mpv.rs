//! Shared libmpv transport for standalone desktop clients.
use super::service::Error;
use crate::telegram_library::Module;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    ffi::{CStr, CString, c_char, c_void},
    path::{Path, PathBuf},
    ptr::{NonNull, null_mut},
    time::Instant,
};

type Result<T> = std::result::Result<T, Error>;
type Context = *mut c_void;
type Proc = unsafe extern "C" fn(Context, *const c_char) -> Context;
pub(super) type GlProc = Proc;

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum Request {
    Open {
        library: PathBuf,
    },
    Load {
        source: String,
        position_ms: u64,
        volume: f64,
        #[serde(default)]
        paused: bool,
        speed: Option<f64>,
        #[serde(default)]
        audio_only: bool,
        pitch_correction: Option<bool>,
        #[serde(default)]
        hdr_window: bool,
    },
    PrepareMix {
        source: String,
        key: String,
    },
    CancelMix,
    StepStream {
        step: i8,
    },
    SelectVideoQueue {
        ticket: u64,
        index: usize,
    },
    Pause {
        paused: bool,
    },
    Seek {
        position_ms: u64,
    },
    Volume {
        volume: f64,
    },
    Speed {
        speed: f64,
    },
    VideoTransform {
        zoom: f64,
        x: f64,
        y: f64,
    },
    VideoFit {
        mode: String,
    },
    VideoAmbient {
        mode: String,
        aspect: f64,
    },
    VideoHdr {
        profile: String,
        assets: PathBuf,
    },
    VideoOptions {
        options: std::collections::BTreeMap<String, String>,
        bindings: std::collections::BTreeMap<String, Vec<String>>,
    },
    VideoCommand {
        args: Vec<String>,
    },
    Fullscreen {
        enabled: bool,
    },
    CycleFullscreen,
    SaveFrame {
        path: PathBuf,
        subtitles: bool,
    },
    VideoKeys {
        enabled: bool,
        hold: bool,
        delay_ms: u64,
        rate: f64,
    },
    AddSubtitle {
        path: PathBuf,
    },
    CycleSubtitle,
    SubtitleTracks,
    SecondarySubtitleTracks,
    AudioTracks,
    SelectAudio {
        id: i64,
    },
    SubtitleDelay {
        milliseconds: i64,
    },
    SubtitleScale {
        scale: f64,
    },
    ChannelPreferences {
        options: Value,
    },
    SubtitleStyle {
        options: std::collections::BTreeMap<String, String>,
    },
    AdjustSubtitleScale {
        delta: f64,
    },
    AdjustSubtitleDelay {
        milliseconds: i64,
    },
    SelectSubtitle {
        id: Option<i64>,
    },
    SelectSecondarySubtitle {
        id: Option<i64>,
    },
    SecondarySubtitleDelay {
        milliseconds: i64,
        relative: bool,
    },
    SecondarySubtitleScale {
        scale: f64,
        relative: bool,
    },
    Stop,
    Poll,
}

#[repr(C)]
struct Event {
    id: i32,
    error: i32,
    reply: u64,
    data: Context,
}

#[repr(C)]
struct ClientMessage {
    count: i32,
    args: *const *const c_char,
}

#[repr(C)]
struct EndFile {
    reason: i32,
    error: i32,
    entry: i64,
}

#[repr(C)]
struct Param {
    kind: i32,
    value: Context,
}

#[repr(C)]
struct GlInit {
    proc: Proc,
    context: Context,
    extra_exts: *const c_char,
}

#[repr(C)]
struct Framebuffer {
    fbo: i32,
    width: i32,
    height: i32,
    format: i32,
}

type StringOption = unsafe extern "C" fn(Context, *const c_char, *const c_char) -> i32;
type RenderCreate = unsafe extern "C" fn(*mut Context, Context, *mut Param) -> i32;
type RenderDraw = unsafe extern "C" fn(Context, *mut Param) -> i32;
type Destroy = unsafe extern "C" fn(Context);

struct Fade {
    incoming: Box<Player>,
    key: String,
    started: Option<(Instant, u64)>,
}

pub(super) fn mix_window(duration: u64, position: u64) -> (bool, Option<u64>) {
    let remaining = duration.saturating_sub(position);
    let prepare = duration > 20_000 && (1000..=12_000).contains(&remaining);
    (
        prepare,
        (prepare && remaining <= 2800).then(|| (remaining - 400).min(1600)),
    )
}

pub(super) fn mix_gains(elapsed: u64, span: u64) -> Result<(f64, f64)> {
    if !(550..=2400).contains(&span) {
        return Err(Error::InvalidInput);
    }
    let angle = (elapsed.min(span) as f64 / span as f64) * std::f64::consts::FRAC_PI_2;
    Ok((angle.cos().max(0.0).cbrt(), angle.sin().cbrt()))
}

pub(super) struct Player {
    context: NonNull<c_void>,
    destroy: Destroy,
    option: StringOption,
    command: unsafe extern "C" fn(Context, *const *const c_char) -> i32,
    property: unsafe extern "C" fn(Context, *const c_char, i32, Context) -> i32,
    free: Destroy,
    event: unsafe extern "C" fn(Context, f64) -> *const Event,
    module: Module,
    render: Option<(NonNull<c_void>, RenderDraw, Destroy)>,
    active: bool,
    remote: bool,
    loaded: bool,
    entry: Option<i64>,
    resume_ms: u64,
    resume_paused: bool,
    outcome: Option<&'static str>,
    library: PathBuf,
    headless: bool,
    hdr_window: bool,
    auxiliary: Option<Box<Player>>,
    fade: Option<Fade>,
    output_volume: f64,
    profile: Option<(String, String)>,
    client_name: Option<String>,
    shortcuts: Vec<&'static str>,
    space: Option<(Instant, Option<f64>)>,
    hold_speed: Option<(u64, f64)>,
    video_options: Vec<(CString, String)>,
    hdr_options: Vec<(CString, String)>,
    hdr_shaders: Vec<PathBuf>,
    ambient: Option<(String, f64)>,
    ambient_dimensions: Option<(u32, u32, u64)>,
}

// All client calls are serialized by the application handle. The macOS host
// calls rendering only on its main thread with its OpenGL context current.
unsafe impl Send for Player {}

macro_rules! symbol {
    ($module:expr, $name:expr, $signature:ty) => {{
        let pointer = $module.symbol($name).ok_or(Error::NotFound)?;
        // The explicit C signature matches the public libmpv headers.
        unsafe { std::mem::transmute::<*mut c_void, $signature>(pointer.as_ptr()) }
    }};
}

impl Player {
    pub(super) fn open(path: &Path) -> Result<Self> {
        Self::open_mode(path, false, false)
    }

    fn open_mode(path: &Path, headless: bool, hdr_window: bool) -> Result<Self> {
        let module = Module::open(path).ok_or(Error::NotFound)?;
        let api = symbol!(
            module,
            c"mpv_client_api_version",
            unsafe extern "C" fn() -> std::ffi::c_ulong
        );
        let version = unsafe { api() };
        if version < ((1 << 16) | 108) {
            return Err(Error::NotFound);
        }
        let create = symbol!(module, c"mpv_create", unsafe extern "C" fn() -> Context);
        let initialize = symbol!(
            module,
            c"mpv_initialize",
            unsafe extern "C" fn(Context) -> i32
        );
        let destroy = symbol!(module, c"mpv_terminate_destroy", Destroy);
        let initial_option = symbol!(module, c"mpv_set_option_string", StringOption);
        let option = symbol!(module, c"mpv_set_property_string", StringOption);
        let command = symbol!(
            module,
            c"mpv_command",
            unsafe extern "C" fn(Context, *const *const c_char) -> i32
        );
        let property = symbol!(
            module,
            c"mpv_get_property",
            unsafe extern "C" fn(Context, *const c_char, i32, Context) -> i32
        );
        let free = symbol!(module, c"mpv_free", Destroy);
        let event = symbol!(
            module,
            c"mpv_wait_event",
            unsafe extern "C" fn(Context, f64) -> *const Event
        );
        let context = NonNull::new(unsafe { create() }).ok_or(Error::InvalidTransition)?;
        let client_name = module.symbol(c"mpv_client_name").and_then(|symbol| {
            let function = unsafe {
                std::mem::transmute::<*mut c_void, unsafe extern "C" fn(Context) -> *const c_char>(
                    symbol.as_ptr(),
                )
            };
            let name = unsafe { function(context.as_ptr()) };
            if name.is_null() {
                return None;
            }
            unsafe { CStr::from_ptr(name) }
                .to_str()
                .ok()
                .filter(|name| {
                    name.bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
                })
                .map(str::to_owned)
        });
        let player = Self {
            context,
            destroy,
            option,
            command,
            property,
            free,
            event,
            module,
            render: None,
            active: false,
            remote: false,
            loaded: false,
            entry: None,
            resume_ms: 0,
            resume_paused: false,
            outcome: None,
            client_name,
            shortcuts: Vec::new(),
            space: None,
            hold_speed: None,
            video_options: Vec::new(),
            hdr_options: Vec::new(),
            hdr_shaders: Vec::new(),
            ambient: None,
            ambient_dimensions: None,
            library: path.to_path_buf(),
            headless,
            hdr_window,
            auxiliary: None,
            fade: None,
            output_volume: 70.0,
            profile: None,
        };
        let output = if headless {
            c"null"
        } else if hdr_window {
            c"gpu-next"
        } else if cfg!(target_os = "macos") {
            c"libmpv"
        } else {
            c"gpu-next,gpu"
        };
        let decoding = if cfg!(target_os = "macos") {
            c"videotoolbox-copy"
        } else {
            c"auto-safe"
        };
        for (key, value) in [
            (c"config", c"no"),
            (c"load-scripts", c"no"),
            (c"idle", c"yes"),
            (c"vo", output),
            (c"hwdec", decoding),
            (c"osc", c"no"),
        ] {
            checked(unsafe { initial_option(context.as_ptr(), key.as_ptr(), value.as_ptr()) })?;
        }
        if headless {
            checked(unsafe { initial_option(context.as_ptr(), c"vid".as_ptr(), c"no".as_ptr()) })?;
        }
        if hdr_window {
            for (key, value) in [
                (c"gpu-api", c"vulkan"),
                (c"gpu-context", c"macvk"),
                (c"target-colorspace-hint", c"yes"),
                (c"input-default-bindings", c"yes"),
                (c"input-vo-keyboard", c"yes"),
            ] {
                checked(unsafe { initial_option(context.as_ptr(), key.as_ptr(), value.as_ptr()) })?;
            }
        }
        if cfg!(windows) && !headless {
            for (key, value) in [
                (c"gpu-context", c"d3d11"),
                (c"target-colorspace-hint", c"yes"),
                (c"input-default-bindings", c"yes"),
                (c"input-vo-keyboard", c"yes"),
            ] {
                let _ = unsafe { initial_option(context.as_ptr(), key.as_ptr(), value.as_ptr()) };
            }
        }
        checked(unsafe { initialize(context.as_ptr()) })?;
        Ok(player)
    }

    fn args(&self, args: &[&str]) -> Result<()> {
        let strings = args
            .iter()
            .map(|value| CString::new(*value))
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|_| Error::InvalidInput)?;
        let mut args: Vec<_> = strings.iter().map(|arg| arg.as_ptr()).collect();
        args.push(std::ptr::null());
        checked(unsafe { (self.command)(self.context.as_ptr(), args.as_ptr()) })
    }

    fn set(&self, key: &CStr, value: &str) -> Result<()> {
        let value = CString::new(value).map_err(|_| Error::InvalidInput)?;
        checked(unsafe { (self.option)(self.context.as_ptr(), key.as_ptr(), value.as_ptr()) })
    }

    fn get<T: Default>(&self, key: &CStr, format: i32) -> Option<T> {
        let mut value = T::default();
        let status = unsafe {
            (self.property)(
                self.context.as_ptr(),
                key.as_ptr(),
                format,
                (&mut value as *mut T).cast(),
            )
        };
        (status >= 0).then_some(value)
    }

    fn tracks(&self, kind: &str, secondary: bool) -> Value {
        let secondary_id = if secondary {
            self.get::<i64>(c"secondary-sid", 4)
        } else {
            None
        };
        let count = self.get::<i64>(c"track-list/count", 4).unwrap_or(0);
        let mut tracks = Vec::new();
        for index in 0..count.clamp(0, 1024) {
            let key = |name| CString::new(format!("track-list/{index}/{name}")).unwrap();
            if self.string(&key("type")).as_deref() != Some(kind) {
                continue;
            }
            if let Some(id) = self.get::<i64>(&key("id"), 4) {
                tracks.push(json!({
                    "id": id,
                    "title": self.string(&key("title")),
                    "language": self.string(&key("lang")),
                    "selected": if secondary { secondary_id == Some(id) }
                        else { self.get::<i32>(&key("selected"), 3).unwrap_or(0) != 0 },
                }));
            }
        }
        json!({"tracks":tracks})
    }

    fn string(&self, key: &CStr) -> Option<String> {
        let mut pointer: *mut c_char = null_mut();
        let status = unsafe {
            (self.property)(
                self.context.as_ptr(),
                key.as_ptr(),
                1,
                (&mut pointer as *mut *mut c_char).cast(),
            )
        };
        if status < 0 {
            return None;
        }
        let pointer = NonNull::new(pointer)?;
        let value = unsafe { CStr::from_ptr(pointer.as_ptr()) }
            .to_string_lossy()
            .chars()
            .take(160)
            .collect();
        unsafe { (self.free)(pointer.as_ptr().cast()) };
        Some(value)
    }

    fn milliseconds(&self, property: &CStr) -> u64 {
        let seconds: f64 = self.get(property, 5).unwrap_or(0.0);
        (seconds * 1000.0).clamp(0.0, 31_536_000_000.0) as u64
    }

    pub(super) fn stop_remote(&mut self) {
        if self.remote || self.auxiliary.as_ref().is_some_and(|player| player.remote) {
            let _ = self.stop();
        }
    }

    fn stop(&mut self) -> Result<()> {
        self.fade = None;
        self.auxiliary = None;
        self.active = false;
        self.remote = false;
        self.loaded = false;
        self.entry = None;
        self.outcome = None;
        self.args(&["stop"])
    }

    pub(super) fn audio_profile(&mut self, plan: &Value) -> Result<()> {
        let replaygain = plan["replaygain"].as_str().ok_or(Error::InvalidInput)?;
        let filters = plan["filters"].as_str().ok_or(Error::InvalidInput)?;
        self.cancel_fade();
        self.set(c"replaygain", replaygain)?;
        self.set(c"af", filters)?;
        if let Some(audio) = &self.auxiliary {
            audio.set(c"replaygain", replaygain)?;
            audio.set(c"af", filters)?;
        }
        self.profile = Some((replaygain.to_owned(), filters.to_owned()));
        Ok(())
    }

    fn auxiliary_player(&self, hdr: bool) -> Result<Box<Self>> {
        let player = Self::open_mode(&self.library, !hdr, hdr)?;
        if let Some((gain, filters)) = &self.profile {
            player.set(c"replaygain", gain)?;
            player.set(c"af", filters)?;
        }
        Ok(Box::new(player))
    }

    fn cancel_fade(&mut self) {
        if self.fade.take().is_some()
            && let Some(audio) = &self.auxiliary
        {
            let _ = audio.set(c"volume", &self.output_volume.to_string());
        }
    }

    pub(super) fn prepare_mix(
        &mut self,
        source: String,
        key: String,
        stream: Option<&str>,
    ) -> Result<Value> {
        if self
            .auxiliary
            .as_ref()
            .is_none_or(|player| !player.headless)
            || key.len() > 80
            || key.is_empty()
        {
            return Err(Error::InvalidTransition);
        }
        if self.fade.as_ref().is_some_and(|fade| fade.key == key) {
            return Ok(json!({}));
        }
        self.cancel_fade();
        let mut incoming = self.auxiliary_player(false)?;
        incoming.handle(
            Request::Load {
                source,
                position_ms: 0,
                volume: 0.0,
                paused: true,
                speed: Some(1.0),
                audio_only: false,
                pitch_correction: None,
                hdr_window: false,
            },
            stream,
        )?;
        self.fade = Some(Fade {
            incoming,
            key,
            started: None,
        });
        Ok(json!({}))
    }

    pub(super) fn advance_stream(&mut self, url: &str) -> Result<()> {
        let mut player = self.auxiliary_player(false)?;
        player.handle(
            Request::Load {
                source: url.to_owned(),
                position_ms: 0,
                volume: self.output_volume,
                paused: false,
                speed: Some(1.0),
                audio_only: false,
                pitch_correction: None,
                hdr_window: false,
            },
            Some(url),
        )?;
        self.fade = None;
        self.auxiliary = Some(player);
        Ok(())
    }

    pub(super) fn has_remote_stream(&self) -> bool {
        self.remote || self.auxiliary.as_ref().is_some_and(|player| player.remote)
    }

    pub(super) fn advance_video_stream(
        &mut self,
        url: &str,
        position_ms: u64,
        speed: f64,
        pitch_correction: bool,
        paused: bool,
    ) -> Result<()> {
        let current = self.auxiliary.as_deref().unwrap_or(self);
        let volume = current
            .get::<f64>(c"volume", 5)
            .unwrap_or(self.output_volume);
        let hdr_window = current.hdr_window;
        self.handle(
            Request::Load {
                source: url.to_owned(),
                position_ms,
                volume,
                paused,
                speed: Some(speed),
                audio_only: false,
                pitch_correction: Some(pitch_correction),
                hdr_window,
            },
            Some(url),
        )?;
        Ok(())
    }

    pub(super) fn mixes_remote(&self) -> bool {
        self.auxiliary
            .as_ref()
            .is_some_and(|player| player.headless && player.remote)
    }

    fn poll_audio(&mut self) -> Result<Value> {
        let Some(mut audio) = self.auxiliary.take() else {
            return Err(Error::InvalidTransition);
        };
        let result = audio.handle(Request::Poll, None);
        self.auxiliary = Some(audio);
        let mut result = result?;
        result["mix_supported"] = json!(true);
        if self.fade.is_none() {
            return Ok(result);
        }
        if result["ready"] != true
            || result["paused"] == true
            || result["buffering"] == true
            || result["speed"].as_f64() != Some(1.0)
        {
            self.cancel_fade();
            return Ok(result);
        }
        let duration = result["duration_ms"].as_u64().unwrap_or_default();
        let position = result["position_ms"].as_u64().unwrap_or_default();
        let Some(mut fade) = self.fade.take() else {
            return Ok(result);
        };
        let fallback = |audio: &Self, volume: f64| {
            let _ = audio.set(c"volume", &volume.to_string());
        };
        let (prepare, span) = mix_window(duration, position);
        fade.incoming.tick();
        let audio = self.auxiliary.as_ref().ok_or(Error::InvalidTransition)?;
        if !fade.incoming.active || (!prepare && fade.started.is_none()) {
            fallback(audio, self.output_volume);
            return Ok(result);
        }
        if fade.started.is_none()
            && let Some(span) = span
            && fade.incoming.loaded
            && fade.incoming.milliseconds(c"duration") >= 10_000
        {
            if fade.incoming.set(c"pause", "no").is_err() {
                return Ok(result);
            }
            fade.started = Some((Instant::now(), span));
        }
        if let Some((start, span)) = fade.started {
            let elapsed = start.elapsed().as_millis() as u64;
            if fade.incoming.get::<i32>(c"paused-for-cache", 3) == Some(1) {
                fallback(audio, self.output_volume);
                return Ok(result);
            }
            let (outgoing, incoming) = mix_gains(elapsed, span)?;
            if audio
                .set(c"volume", &(self.output_volume * outgoing).to_string())
                .is_err()
                || fade
                    .incoming
                    .set(c"volume", &(self.output_volume * incoming).to_string())
                    .is_err()
            {
                fallback(audio, self.output_volume);
                return Ok(result);
            }
            if elapsed >= span {
                let switched = fade.incoming.handle(Request::Poll, None);
                if let Ok(snapshot) = switched
                    && snapshot["ready"] == true
                {
                    result = snapshot;
                    result["mixed"] = json!(fade.key);
                    result["mix_supported"] = json!(true);
                    self.auxiliary = Some(fade.incoming);
                } else {
                    fallback(audio, self.output_volume);
                }
                return Ok(result);
            }
        }
        self.fade = Some(fade);
        Ok(result)
    }

    pub(super) fn handle(&mut self, request: Request, stream: Option<&str>) -> Result<Value> {
        let request = match request {
            Request::Load {
                source,
                position_ms,
                volume,
                paused,
                speed,
                audio_only,
                pitch_correction,
                hdr_window,
            } if !self.headless
                && !self.hdr_window
                && (audio_only || (hdr_window && cfg!(target_os = "macos"))) =>
            {
                let mut player = self.auxiliary_player(hdr_window)?;
                if hdr_window {
                    for property in [
                        c"sub-delay",
                        c"sub-scale",
                        c"sid",
                        c"aid",
                        c"secondary-sid",
                        c"secondary-sub-delay",
                        c"secondary-sub-scale",
                    ] {
                        if let Some(value) = self.string(property) {
                            let _ = player.set(property, &value);
                        }
                    }
                }
                player.handle(
                    Request::Load {
                        source,
                        position_ms,
                        volume,
                        paused,
                        speed,
                        audio_only: false,
                        pitch_correction,
                        hdr_window: false,
                    },
                    stream,
                )?;
                let _ = self.stop();
                self.output_volume = volume;
                self.auxiliary = Some(player);
                return Ok(json!({}));
            }
            Request::PrepareMix { source, key } => return self.prepare_mix(source, key, stream),
            Request::CancelMix => {
                self.cancel_fade();
                return Ok(json!({}));
            }
            Request::Poll
                if self
                    .auxiliary
                    .as_ref()
                    .is_some_and(|player| player.headless) =>
            {
                return self.poll_audio();
            }
            request => request,
        };
        if self.auxiliary.is_some() {
            match &request {
                Request::Load { .. } | Request::Stop => {
                    self.fade = None;
                    self.auxiliary = None;
                }
                _ => {
                    let defer_volume = matches!(&request, Request::Volume { .. })
                        && self
                            .fade
                            .as_ref()
                            .is_some_and(|fade| fade.started.is_some());
                    match &request {
                        Request::Volume { volume } if (0.0..=100.0).contains(volume) => {
                            self.output_volume = *volume;
                            if defer_volume {
                                return Ok(json!({}));
                            }
                        }
                        Request::Pause { .. } | Request::Seek { .. } | Request::Speed { .. } => {
                            self.cancel_fade()
                        }
                        _ => {}
                    }
                    return self
                        .auxiliary
                        .as_mut()
                        .ok_or(Error::InvalidTransition)?
                        .handle(request, None);
                }
            }
        }
        match request {
            Request::Open { .. } => return Err(Error::InvalidTransition),
            Request::Load {
                source,
                position_ms,
                volume,
                paused,
                speed,
                pitch_correction,
                ..
            } => {
                if source.len() > 8192
                    || position_ms > 31_536_000_000
                    || !(0.0..=100.0).contains(&volume)
                    || speed.is_some_and(|speed| !(0.25..=4.0).contains(&speed))
                {
                    return Err(Error::InvalidInput);
                }
                let remote = stream == Some(source.as_str());
                let local = Path::new(&source);
                if !(remote || local.is_absolute() && local.is_file()) {
                    return Err(Error::InvalidInput);
                }
                if cfg!(target_os = "macos")
                    && !self.headless
                    && !self.hdr_window
                    && self.render.is_none()
                {
                    return Err(Error::InvalidTransition);
                }
                self.tick();
                self.shortcuts.clear();
                self.space = None;
                self.reset_hdr();
                self.reset_video_options();
                self.ambient = None;
                self.ambient_dimensions = None;
                if !self.headless {
                    let _ = self.args(&["vf", "remove", "@auralis-ambient"]);
                }
                if cfg!(windows) || self.hdr_window {
                    let _ = self.args(&["disable-section", "auralis-video"]);
                }
                self.set(c"volume", &volume.to_string())?;
                if let Some(speed) = speed {
                    self.set(c"speed", &speed.to_string())?;
                }
                if let Some(enabled) = pitch_correction {
                    self.set(
                        c"audio-pitch-correction",
                        if enabled { "yes" } else { "no" },
                    )?;
                }
                if !self.headless {
                    for setting in [c"video-zoom", c"video-pan-x", c"video-pan-y"] {
                        let _ = self.set(setting, "0");
                    }
                }
                self.set(c"pause", "yes")?;
                self.args(&["loadfile", &source, "replace"])?;
                self.resume_ms = position_ms;
                self.resume_paused = paused;
                self.active = true;
                self.remote = remote;
                self.loaded = false;
                self.outcome = None;
                self.entry = None;
            }
            Request::Pause { paused } if self.loaded => {
                self.set(c"pause", if paused { "yes" } else { "no" })?
            }
            Request::Seek { position_ms } if self.loaded && position_ms <= 31_536_000_000 => {
                self.args(&["seek", &format_seconds(position_ms), "absolute+exact"])?;
            }
            Request::Volume { volume } if (0.0..=100.0).contains(&volume) => {
                self.set(c"volume", &volume.to_string())?
            }
            Request::Speed { speed } if self.loaded && (0.25..=4.0).contains(&speed) => {
                self.set(c"speed", &speed.to_string())?
            }
            Request::VideoCommand { args }
                if self.loaded && super::service::video_tools::command(&args) =>
            {
                let args: Vec<_> = args.iter().map(String::as_str).collect();
                self.args(&args)?;
            }
            Request::VideoOptions { options, bindings } if self.loaded => {
                self.configure_video_options(options, bindings)?;
            }
            Request::VideoAmbient { mode, aspect }
                if self.loaded && matches!(mode.as_str(), "off" | "glow" | "frame") =>
            {
                let _ = self.args(&["vf", "remove", "@auralis-ambient"]);
                self.ambient = (mode != "off").then_some((mode, aspect));
                self.ambient_dimensions = None;
                self.refresh_ambient();
            }
            Request::VideoHdr { profile, assets } if self.loaded => {
                self.configure_hdr(&profile, &assets)?
            }
            Request::VideoFit { mode }
                if self.loaded && matches!(mode.as_str(), "fit" | "crop" | "stretch") =>
            {
                self.set(c"keepaspect", if mode == "stretch" { "no" } else { "yes" })?;
                self.set(c"panscan", if mode == "crop" { "1" } else { "0" })?;
            }
            Request::VideoTransform { zoom, x, y }
                if self.loaded
                    && (-1.0..=2.0).contains(&zoom)
                    && (-1.0..=1.0).contains(&x)
                    && (-1.0..=1.0).contains(&y) =>
            {
                for (key, value) in [
                    (c"video-zoom", zoom),
                    (c"video-pan-x", x),
                    (c"video-pan-y", y),
                ] {
                    self.set(key, &value.to_string())?;
                }
            }
            Request::VideoKeys {
                enabled,
                hold,
                delay_ms,
                rate,
            } if (250..=800).contains(&delay_ms) && (1.25..=3.0).contains(&rate) => {
                self.configure_video_keys(enabled, hold.then_some((delay_ms, rate)))?;
            }
            Request::SaveFrame { path, subtitles }
                if self.loaded
                    && path.is_absolute()
                    && path.extension().and_then(std::ffi::OsStr::to_str) == Some("png") =>
            {
                self.args(&[
                    "screenshot-to-file",
                    path.to_str().ok_or(Error::InvalidInput)?,
                    if subtitles { "subtitles" } else { "video" },
                ])?;
            }
            Request::CycleFullscreen if self.loaded => self.args(&["cycle", "fullscreen"])?,
            Request::Fullscreen { enabled } if self.loaded => {
                self.set(c"fullscreen", if enabled { "yes" } else { "no" })?;
            }
            Request::AddSubtitle { path }
                if self.loaded && path.is_absolute() && path.is_file() =>
            {
                self.args(&[
                    "sub-add",
                    path.to_str().ok_or(Error::InvalidInput)?,
                    "select",
                ])?;
            }
            Request::CycleSubtitle if self.loaded => self.args(&["cycle", "sid"])?,
            Request::SubtitleTracks if self.loaded => return Ok(self.tracks("sub", false)),
            Request::SecondarySubtitleTracks if self.loaded => return Ok(self.tracks("sub", true)),
            Request::SelectSecondarySubtitle { id }
                if self.loaded && id.is_none_or(|id| id > 0) =>
            {
                self.set(
                    c"secondary-sid",
                    &id.map_or_else(|| "no".into(), |id| id.to_string()),
                )?;
            }
            Request::SecondarySubtitleDelay {
                milliseconds,
                relative,
            } if self.loaded && (-30_000..=30_000).contains(&milliseconds) => {
                let previous = if relative {
                    self.get::<f64>(c"secondary-sub-delay", 5).unwrap_or(0.0)
                } else {
                    0.0
                };
                let seconds = (previous + milliseconds as f64 / 1000.0).clamp(-30.0, 30.0);
                self.set(c"secondary-sub-delay", &seconds.to_string())?;
            }
            Request::SecondarySubtitleScale { scale, relative }
                if self.loaded && scale.is_finite() =>
            {
                let previous = if relative {
                    self.get::<f64>(c"secondary-sub-scale", 5).unwrap_or(1.0)
                } else {
                    0.0
                };
                self.set(
                    c"secondary-sub-scale",
                    &(previous + scale).clamp(0.25, 4.0).to_string(),
                )?;
            }
            Request::AudioTracks if self.loaded => return Ok(self.tracks("audio", false)),
            Request::SelectAudio { id } if self.loaded && id > 0 => {
                self.set(c"aid", &id.to_string())?
            }
            Request::SubtitleScale { scale } if self.loaded && (0.25..=4.0).contains(&scale) => {
                self.set(c"sub-scale", &scale.to_string())?;
            }
            Request::AdjustSubtitleScale { delta }
                if self.loaded && (-0.5..=0.5).contains(&delta) =>
            {
                let current = self.get::<f64>(c"sub-scale", 5).unwrap_or(1.0);
                self.set(
                    c"sub-scale",
                    &(current + delta).clamp(0.25, 4.0).to_string(),
                )?;
            }
            Request::ChannelPreferences { options } if self.loaded => {
                for (key, kind, property) in
                    [("audio", "audio", c"aid"), ("subtitles", "sub", c"sid")]
                {
                    let choice = &options[key];
                    if !super::service::backup::valid_channel_preference(key, choice) {
                        continue;
                    }
                    let Some(id) = choice["id"].as_str() else {
                        continue;
                    };
                    if id == "no" {
                        self.set(property, id)?;
                        continue;
                    }
                    let tracks = self.tracks(kind, false);
                    let candidates = tracks["tracks"].as_array().into_iter().flatten();
                    let title = choice["title"].as_str();
                    let language = choice["language"].as_str();
                    let matches = |track: &Value| {
                        title.is_none_or(|title| track["title"].as_str() == Some(title))
                            && language
                                .is_none_or(|language| track["language"].as_str() == Some(language))
                    };
                    let exact = candidates.clone().find(|track| {
                        matches(track) && track["id"].as_i64() == id.parse::<i64>().ok()
                    });
                    let mut by_metadata = candidates
                        .filter(|track| (title.is_some() || language.is_some()) && matches(track));
                    let selected = exact.or_else(|| {
                        let first = by_metadata.next()?;
                        by_metadata.next().is_none().then_some(first)
                    });
                    if let Some(id) = selected.and_then(|track| track["id"].as_i64()) {
                        self.set(property, &id.to_string())?;
                    }
                }
                if let Some(volume) = options["volume"]
                    .as_f64()
                    .filter(|volume| (0.0..=130.0).contains(volume))
                {
                    self.set(c"volume", &volume.to_string())?;
                }
                if let Some(brightness) = options["pictureBrightness"]
                    .as_f64()
                    .filter(|brightness| (-100.0..=100.0).contains(brightness))
                {
                    self.set(c"brightness", &brightness.round().to_string())?;
                }
            }
            Request::SubtitleStyle { options }
                if options.len() <= super::service::backup::SUBTITLE_KEYS.len() =>
            {
                if options
                    .iter()
                    .any(|(key, value)| !super::service::backup::subtitle_value(key, value))
                {
                    return Err(Error::InvalidInput);
                }
                for (key, value) in options {
                    let option = CString::new(key).map_err(|_| Error::InvalidInput)?;
                    // Older libmpv builds omit some secondary subtitle properties.
                    let _ = self.set(&option, &value);
                }
            }
            Request::SubtitleDelay { milliseconds }
                if self.loaded && (-30_000..=30_000).contains(&milliseconds) =>
            {
                self.set(c"sub-delay", &(milliseconds as f64 / 1000.0).to_string())?;
            }
            Request::AdjustSubtitleDelay { milliseconds }
                if self.loaded && (-5_000..=5_000).contains(&milliseconds) =>
            {
                let previous = self.get::<f64>(c"sub-delay", 5).unwrap_or(0.0);
                let seconds = (previous + milliseconds as f64 / 1000.0).clamp(-30.0, 30.0);
                self.set(c"sub-delay", &seconds.to_string())?;
            }
            Request::SelectSubtitle { id } if self.loaded && id.is_none_or(|id| id > 0) => {
                self.set(
                    c"sid",
                    &id.map_or_else(|| "no".to_owned(), |id| id.to_string()),
                )?;
            }
            Request::Stop => self.stop()?,
            Request::Poll => {
                self.tick();
                self.refresh_ambient();
                let paused = self.get::<i32>(c"pause", 3).unwrap_or(1) != 0;
                let buffering = self.get::<i32>(c"paused-for-cache", 3).unwrap_or(0) != 0;
                return Ok(json!({
                    "active":self.active, "ready":self.loaded, "paused":paused, "buffering":buffering,
                    "position_ms":self.milliseconds(c"time-pos"), "duration_ms":self.milliseconds(c"duration"),
                    "speed":self.get::<f64>(c"speed", 5).unwrap_or(1.0), "outcome":self.outcome.take(),
                    "shortcuts":std::mem::take(&mut self.shortcuts),
                    "hdr_input":matches!(self.string(c"video-params/gamma").as_deref(), Some("pq" | "hlg")),
                    "hdr_window":self.hdr_window,
                }));
            }
            _ => return Err(Error::InvalidInput),
        }
        Ok(json!({}))
    }

    fn refresh_ambient(&mut self) {
        let Some((mode, aspect)) = &self.ambient else {
            return;
        };
        if !self.loaded
            || matches!(
                self.string(c"video-params/gamma").as_deref(),
                Some("pq" | "hlg")
            )
        {
            return;
        }
        let dimension = |key| {
            self.get::<i64>(key, 4)
                .and_then(|value| u32::try_from(value).ok())
                .unwrap_or(0)
        };
        let aspect = if *aspect == 0.0 {
            f64::from(dimension(c"osd-width")) / f64::from(dimension(c"osd-height").max(1))
        } else {
            *aspect
        };
        let (width, height) = (dimension(c"width"), dimension(c"height"));
        if width == 0 || height == 0 || !(0.45..=3.3).contains(&aspect) {
            return;
        }
        let stamp = (width, height, (aspect * 1000.0).round() as u64);
        if self.ambient_dimensions == Some(stamp) {
            return;
        }
        let filter = super::service::video_render::ambient(mode, width, height, aspect);
        let _ = self.args(&["vf", "remove", "@auralis-ambient"]);
        if let Some(filter) = filter {
            let _ = self.args(&["vf", "add", &filter]);
        }
        self.ambient_dimensions = Some(stamp);
    }

    fn reset_hdr(&mut self) {
        for shader in std::mem::take(&mut self.hdr_shaders) {
            if let Some(shader) = shader.to_str() {
                let _ = self.args(&["change-list", "glsl-shaders", "remove", shader]);
            }
        }
        for (key, value) in std::mem::take(&mut self.hdr_options) {
            let _ = self.set(&key, &value);
        }
    }

    fn configure_hdr(&mut self, profile: &str, assets: &Path) -> Result<()> {
        self.reset_hdr();
        if profile == "off" || self.string(c"current-vo").as_deref() != Some("gpu-next") {
            return Ok(());
        }
        if !assets.is_absolute() {
            return Err(Error::InvalidInput);
        }
        let plan = super::service::video_render::hdr(profile).ok_or(Error::InvalidInput)?;
        let shaders: Vec<_> = plan["shaders"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .map(|name| assets.join(name))
            .collect();
        if shaders
            .iter()
            .any(|path| !path.is_file() || path.to_str().is_none())
        {
            return Err(Error::NotFound);
        }
        for (name, value) in plan["options"].as_object().ok_or(Error::InvalidInput)? {
            let key = CString::new(name.as_str()).map_err(|_| Error::InvalidInput)?;
            if let (Some(previous), Some(value)) = (self.string(&key), value.as_str())
                && self.set(&key, value).is_ok()
            {
                self.hdr_options.push((key, previous));
            }
        }
        for path in shaders {
            if let Err(error) = self.args(&[
                "change-list",
                "glsl-shaders",
                "append",
                path.to_str().ok_or(Error::InvalidInput)?,
            ]) {
                self.reset_hdr();
                return Err(error);
            }
            self.hdr_shaders.push(path);
        }
        Ok(())
    }

    fn reset_video_options(&mut self) {
        for (name, value) in std::mem::take(&mut self.video_options) {
            let _ = self.set(&name, &value);
        }
        if cfg!(windows) || self.hdr_window {
            let _ = self.args(&["disable-section", "auralis-user-video"]);
        }
    }

    fn configure_video_options(
        &mut self,
        options: std::collections::BTreeMap<String, String>,
        bindings: std::collections::BTreeMap<String, Vec<String>>,
    ) -> Result<()> {
        use super::service::video_tools;
        if options.len() > 64
            || bindings.len() > 128
            || options.iter().any(|(key, value)| {
                !video_tools::option(key)
                    || value.len() > 512
                    || value.chars().any(char::is_control)
            })
            || bindings.iter().any(|(key, args)| {
                key.is_empty()
                    || key.len() > 64
                    || !key
                        .bytes()
                        .all(|byte| byte.is_ascii_alphanumeric() || b"+_-".contains(&byte))
                    || !video_tools::command(args)
            })
        {
            return Err(Error::InvalidInput);
        }
        self.reset_video_options();
        for (name, value) in options {
            let key = CString::new(name).map_err(|_| Error::InvalidInput)?;
            if let Some(previous) = self.string(&key)
                && self.set(&key, &value).is_ok()
            {
                self.video_options.push((key, previous));
            }
        }
        if (cfg!(windows) || self.hdr_window) && !bindings.is_empty() {
            let mut section = String::new();
            for (key, args) in bindings {
                let arguments = args
                    .iter()
                    .map(|word| serde_json::to_string(word).unwrap_or_default())
                    .collect::<Vec<_>>()
                    .join(" ");
                section.push_str(&format!("{key} {arguments}\n"));
            }
            self.args(&["define-section", "auralis-user-video", &section, "force"])?;
            self.args(&["enable-section", "auralis-user-video"])?;
        }
        Ok(())
    }

    fn configure_video_keys(&mut self, enabled: bool, hold: Option<(u64, f64)>) -> Result<()> {
        if self.headless || !(cfg!(windows) || self.hdr_window) {
            return Ok(());
        }
        let Some(client) = &self.client_name else {
            return Ok(());
        };
        if !enabled {
            self.hold_speed = None;
            let bindings = "SPACE ignore\nLEFT ignore\nRIGHT ignore\nUP ignore\nDOWN ignore\nn ignore\np ignore\nf ignore\nESC set fullscreen no";
            self.args(&["define-section", "auralis-video", bindings, "force"])?;
            return self.args(&["enable-section", "auralis-video"]);
        }
        let mut bindings = format!("SPACE script-binding {client}/auralis-space\n");
        for (key, action) in [
            ("LEFT", "left"),
            ("RIGHT", "right"),
            ("UP", "up"),
            ("DOWN", "down"),
            ("n", "next"),
            ("p", "previous"),
        ] {
            bindings.push_str(&format!(
                "{key} script-message-to {client} auralis-key {action}\n"
            ));
        }
        bindings.push_str("f cycle fullscreen\nESC set fullscreen no\n");
        self.args(&["define-section", "auralis-video", &bindings, "force"])?;
        self.args(&["enable-section", "auralis-video"])?;
        self.hold_speed = hold;
        Ok(())
    }

    fn shortcut_event(&mut self, data: Context) {
        let Some(message) = (unsafe { data.cast::<ClientMessage>().as_ref() }) else {
            return;
        };
        if !(2..=8).contains(&message.count) || message.args.is_null() {
            return;
        }
        let args = unsafe { std::slice::from_raw_parts(message.args, message.count as usize) };
        let read = |index: usize| {
            let &arg = args.get(index)?;
            (!arg.is_null()).then(|| unsafe { CStr::from_ptr(arg) }.to_bytes())
        };
        match (read(0), read(1)) {
            (Some(b"auralis-key"), Some(key)) => {
                let command = match key {
                    b"left" => "left",
                    b"right" => "right",
                    b"up" => "up",
                    b"down" => "down",
                    b"next" => "next",
                    b"previous" => "previous",
                    _ => return,
                };
                if self.shortcuts.len() < 8 {
                    self.shortcuts.push(command);
                }
            }
            (Some(b"key-binding"), Some(b"auralis-space")) => {
                match read(2).and_then(|state| state.first().copied()) {
                    Some(b'd') if self.space.is_none() => self.space = Some((Instant::now(), None)),
                    Some(b'u') => {
                        if let Some((_, speed)) = self.space.take() {
                            if let Some(speed) = speed {
                                let _ = self.set(c"speed", &speed.to_string());
                            } else {
                                let _ = self.args(&["cycle", "pause"]);
                            }
                        }
                    }
                    _ => {}
                }
            }
            _ => {}
        }
    }

    fn tick(&mut self) {
        for _ in 0..128 {
            let event = unsafe { (self.event)(self.context.as_ptr(), 0.0).as_ref() };
            let Some(event) = event else { break };
            match event.id {
                0 => break, // NONE
                1 | 24 => {
                    // SHUTDOWN or QUEUE_OVERFLOW
                    if self.active {
                        self.outcome = Some("failed");
                    }
                    self.active = false;
                    self.loaded = false;
                }
                6 if self.active => {
                    // START_FILE
                    self.entry = unsafe { event.data.cast::<i64>().as_ref() }.copied();
                    self.loaded = false;
                }
                8 if self.active && self.entry.is_some() => {
                    // FILE_LOADED
                    if self.resume_ms > 0 {
                        let _ =
                            self.args(&["seek", &format_seconds(self.resume_ms), "absolute+exact"]);
                    }
                    self.loaded = self
                        .set(c"pause", if self.resume_paused { "yes" } else { "no" })
                        .is_ok();
                }
                7 if self.active => {
                    // END_FILE
                    if let Some(end) = unsafe { event.data.cast::<EndFile>().as_ref() }
                        && self.entry == Some(end.entry)
                    {
                        self.loaded = false;
                        self.active = false;
                        self.entry = None;
                        self.outcome = Some(match end.reason {
                            0 => "ended",
                            2 | 3 => "stopped",
                            _ => "failed",
                        });
                    }
                }
                16 if self.loaded => self.shortcut_event(event.data),
                _ => {}
            }
        }
        if self.loaded
            && let (Some((started, None)), Some((delay, rate))) = (self.space, self.hold_speed)
            && started.elapsed().as_millis() >= delay.into()
            && self.get::<i32>(c"pause", 3) == Some(0)
            && let Some(speed) = self.get::<f64>(c"speed", 5)
            && self.set(c"speed", &rate.to_string()).is_ok()
        {
            self.space = Some((started, Some(speed)));
        }
    }

    pub(super) fn gl(&mut self, proc: Option<GlProc>, width: i32, height: i32) -> Result<()> {
        if !cfg!(target_os = "macos") {
            return Err(Error::InvalidTransition);
        }
        if width == 0 && height == 0 {
            let _ = self.stop();
            self.release_renderer();
            return Ok(());
        }
        if !(1..=16384).contains(&width) || !(1..=16384).contains(&height) {
            return Err(Error::InvalidInput);
        }
        if self.render.is_none() {
            let create = symbol!(self.module, c"mpv_render_context_create", RenderCreate);
            let draw = symbol!(self.module, c"mpv_render_context_render", RenderDraw);
            let free = symbol!(self.module, c"mpv_render_context_free", Destroy);
            let mut gl = GlInit {
                proc: proc.ok_or(Error::InvalidInput)?,
                context: null_mut(),
                extra_exts: std::ptr::null(),
            };
            let mut args = [
                Param {
                    kind: 1,
                    value: c"opengl".as_ptr().cast_mut().cast(),
                },
                Param {
                    kind: 2,
                    value: (&mut gl as *mut GlInit).cast(),
                },
                Param {
                    kind: 0,
                    value: null_mut(),
                },
            ];
            let mut context = null_mut();
            checked(unsafe { create(&mut context, self.context.as_ptr(), args.as_mut_ptr()) })?;
            self.render = Some((
                NonNull::new(context).ok_or(Error::InvalidTransition)?,
                draw,
                free,
            ));
        }
        let (context, draw, _) = self.render.ok_or(Error::InvalidTransition)?;
        let mut fbo = Framebuffer {
            fbo: 0,
            width,
            height,
            format: 0,
        };
        let mut flip = 1_i32;
        let mut block = 0_i32;
        let mut args = [
            Param {
                kind: 3,
                value: (&mut fbo as *mut Framebuffer).cast(),
            },
            Param {
                kind: 4,
                value: (&mut flip as *mut i32).cast(),
            },
            Param {
                kind: 12,
                value: (&mut block as *mut i32).cast(),
            },
            Param {
                kind: 0,
                value: null_mut(),
            },
        ];
        checked(unsafe { draw(context.as_ptr(), args.as_mut_ptr()) })
    }

    fn release_renderer(&mut self) {
        if let Some((context, _, free)) = self.render.take() {
            unsafe { free(context.as_ptr()) };
        }
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        self.release_renderer();
        unsafe { (self.destroy)(self.context.as_ptr()) };
    }
}

fn checked(result: i32) -> Result<()> {
    if result < 0 {
        Err(Error::InvalidTransition)
    } else {
        Ok(())
    }
}

fn format_seconds(position: u64) -> String {
    format!("{}.{:03}", position / 1000, position % 1000)
}
