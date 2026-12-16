//! ABI 1 application extension. Integer handles are never reused. Closing a
//! handle removes it from the registry before releasing its service resources.
use super::service::{Application, Configuration, Envelope, Error, INPUT_LIMIT, Query};
use crate::media_cursor::MediaCursor;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    path::Path,
    ptr, slice,
    sync::{
        Arc, Mutex, MutexGuard, OnceLock,
        atomic::{AtomicU64, Ordering},
    },
};

const MAX_APPLICATIONS: usize = 64;
const MAX_SUBSCRIPTIONS: usize = 32;
const MAX_READERS: usize = 8;

type Handle = u64;
type App = Arc<Mutex<HandleState>>;
type Result<T> = std::result::Result<T, Error>;

struct HandleState {
    application: Application,
    subscriptions: BTreeMap<Handle, u64>,
    readers: BTreeMap<Handle, MediaCursor>,
    transports: BTreeMap<Handle, BTreeSet<Handle>>,
}

fn applications() -> &'static Mutex<BTreeMap<Handle, App>> {
    static APPS: OnceLock<Mutex<BTreeMap<Handle, App>>> = OnceLock::new();
    APPS.get_or_init(|| Mutex::new(BTreeMap::new()))
}

fn next_handle() -> Handle {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

fn lock<T>(value: &Mutex<T>) -> Result<MutexGuard<'_, T>> {
    value.lock().map_err(|_| Error::Closed)
}

fn lookup(handle: Handle) -> Result<App> {
    lock(applications())?
        .get(&handle)
        .cloned()
        .ok_or(Error::Closed)
}

fn access<T>(handle: Handle, operation: impl FnOnce(&mut HandleState) -> Result<T>) -> Result<T> {
    let app = lookup(handle)?;
    let mut app = lock(&app)?;
    operation(&mut app)
}

unsafe fn request<T: serde::de::DeserializeOwned>(data: *const u8, length: usize) -> Result<T> {
    if data.is_null() || length == 0 || length > INPUT_LIMIT {
        return Err(Error::InvalidInput);
    }
    serde_json::from_slice(unsafe { slice::from_raw_parts(data, length) })
        .map_err(|_| Error::InvalidInput)
}

// Backup exchanges may carry full Flutter JSON. Unrelated commands keep
// the ordinary cap.
unsafe fn account_request<T: serde::de::DeserializeOwned>(
    data: *const u8,
    length: usize,
    allow: impl FnOnce(&T) -> bool,
) -> Result<T> {
    if data.is_null() || length > isize::MAX as usize {
        return Err(Error::InvalidInput);
    }
    if length <= INPUT_LIMIT {
        return unsafe { request(data, length) };
    }
    if length > 130 * 1024 * 1024 {
        return Err(Error::Limit);
    }
    let bytes = unsafe { slice::from_raw_parts(data, length) };
    let value = serde_json::from_slice(bytes).map_err(|_| Error::InvalidInput)?;
    if !allow(&value) {
        return Err(Error::Limit);
    }
    Ok(value)
}

fn finish(output_length: Option<&mut usize>, result: Result<Value>) -> *mut u8 {
    let response = match result {
        Ok(value) => json!({"ok":true,"value":value}),
        Err(error) => json!({"ok":false,"error":error}),
    };
    finish_bytes(output_length, serde_json::to_vec(&response).ok())
}

fn finish_bytes(output_length: Option<&mut usize>, bytes: Option<Vec<u8>>) -> *mut u8 {
    let Some(output_length) = output_length else {
        return ptr::null_mut();
    };
    *output_length = 0;
    let Some(bytes) = bytes else {
        return ptr::null_mut();
    };
    *output_length = bytes.len();
    Box::into_raw(bytes.into_boxed_slice()).cast()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_app_open(
    data: *const u8,
    length: usize,
    output_length: *mut usize,
) -> *mut u8 {
    let Some(output_length) = (unsafe { output_length.as_mut() }) else {
        return ptr::null_mut();
    };
    let result = (|| {
        let configuration: Configuration = unsafe { request(data, length) }?;
        let app = Application::open(configuration)?;
        let mut registry = lock(applications())?;
        if registry.len() >= MAX_APPLICATIONS {
            return Err(Error::Limit);
        }
        let handle = next_handle();
        registry.insert(
            handle,
            Arc::new(Mutex::new(HandleState {
                application: app,
                subscriptions: BTreeMap::new(),
                readers: BTreeMap::new(),
                transports: BTreeMap::new(),
            })),
        );
        Ok(json!({"handle":handle,"generation":1}))
    })();
    finish(Some(output_length), result)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_app_command(
    handle: Handle,
    data: *const u8,
    length: usize,
    output_length: *mut usize,
) -> *mut u8 {
    let Some(output_length) = (unsafe { output_length.as_mut() }) else {
        return ptr::null_mut();
    };
    let result = (|| {
        let envelope: Envelope = unsafe {
            account_request(data, length, |envelope: &Envelope| {
                matches!(
                    envelope.command,
                    super::service::Command::InstallAccountBackup { .. }
                        | super::service::Command::RestoreAccountData { .. }
                        | super::service::Command::MigrateFlutterData { .. }
                )
            })
        }?;
        access(handle, |app| {
            let generation = app.application.generation()?;
            let result = app.application.command(envelope);
            if app.application.generation()? != generation {
                app.readers.clear();
                app.transports.clear();
            }
            result
        })
    })();
    finish(Some(output_length), result)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_app_query(
    handle: Handle,
    data: *const u8,
    length: usize,
    output_length: *mut usize,
) -> *mut u8 {
    let Some(output_length) = (unsafe { output_length.as_mut() }) else {
        return ptr::null_mut();
    };
    let result = (|| {
        let query: Query = unsafe {
            account_request(data, length, |query| {
                matches!(
                    query,
                    Query::WrapAccountBackup { .. }
                        | Query::UnwrapAccountBackup { .. }
                        | Query::InspectAccountBackup { .. }
                )
            })
        }?;
        access(handle, |app| app.application.query(query))
    })();
    finish(Some(output_length), result)
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_close(handle: Handle) -> i32 {
    let Ok(mut registry) = lock(applications()) else {
        return 0;
    };
    let Some(app) = registry.remove(&handle) else {
        return 0;
    };
    drop(registry);
    if let Ok(mut app) = lock(&app) {
        app.application.close();
        app.subscriptions.clear();
        app.readers.clear();
        app.transports.clear();
    }
    1
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_subscribe(handle: Handle) -> Handle {
    access(handle, |app| {
        if app.subscriptions.len() >= MAX_SUBSCRIPTIONS {
            return Err(Error::Limit);
        }
        let cursor = app.application.subscribe()?;
        let subscription = next_handle();
        app.subscriptions.insert(subscription, cursor);
        Ok(subscription)
    })
    .unwrap_or_default()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_app_poll(
    handle: Handle,
    subscription: Handle,
    limit: usize,
    output_length: *mut usize,
) -> *mut u8 {
    let Some(output_length) = (unsafe { output_length.as_mut() }) else {
        return ptr::null_mut();
    };
    let result = access(handle, |app| {
        let cursor = app
            .subscriptions
            .get_mut(&subscription)
            .ok_or(Error::NotFound)?;
        app.application.events(cursor, limit)
    });
    finish(Some(output_length), result)
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_unsubscribe(handle: Handle, subscription: Handle) -> i32 {
    access(handle, |app| {
        Ok(i32::from(app.subscriptions.remove(&subscription).is_some()))
    })
    .unwrap_or_default()
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LibrarySource {
    generation: u64,
    path: Option<String>,
    scope: String,
    legacy_stamp: Option<i64>,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_app_media_open(
    handle: Handle,
    data: *const u8,
    length: usize,
) -> Handle {
    let result = (|| {
        let source: LibrarySource = unsafe { request(data, length) }?;
        access(handle, |app| {
            if app.readers.len() >= MAX_READERS {
                return Err(Error::Limit);
            }
            if app.application.generation()? != source.generation {
                return Err(Error::StaleGeneration);
            }
            let (path, stamp) = match (source.path, source.legacy_stamp) {
                (Some(path), Some(stamp))
                    if path.len() <= 4096
                        && Path::new(&path).is_absolute()
                        && !path.contains('\0') =>
                {
                    (path, stamp)
                }
                (None, None) => {
                    let stored = app.application.media_source(&source.scope)?;
                    (stored.path, stored.legacy_stamp)
                }
                _ => return Err(Error::InvalidInput),
            };
            let cursor = MediaCursor::open(Path::new(&path), &source.scope, stamp)
                .map_err(|_| Error::Storage)?
                .ok_or(Error::NotFound)?;
            let reader = next_handle();
            app.readers.insert(reader, cursor);
            Ok(reader)
        })
    })();
    result.unwrap_or_default()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_app_media_read(
    handle: Handle,
    reader: Handle,
    offset: usize,
    limit: usize,
    output_length: *mut usize,
) -> *mut u8 {
    let Some(output_length) = (unsafe { output_length.as_mut() }) else {
        return ptr::null_mut();
    };
    let result = access(handle, |app| {
        app.readers
            .get(&reader)
            .ok_or(Error::NotFound)?
            .read_at(offset, limit)
            .map_err(|_| Error::Storage)
    });
    finish_bytes(Some(output_length), result.ok())
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_media_close(handle: Handle, reader: Handle) -> i32 {
    access(handle, |app| {
        Ok(i32::from(app.readers.remove(&reader).is_some()))
    })
    .unwrap_or_default()
}

// These handles track TDLib correlation only. Credentials and TDLib buffers
// never enter the application event feed or the SQLite repository.
#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_td_open(handle: Handle) -> Handle {
    access(handle, |app| {
        app.application.generation()?;
        if app.transports.len() >= 8 {
            return Err(Error::Limit);
        }
        let transport = next_handle();
        app.transports.insert(transport, BTreeSet::new());
        Ok(transport)
    })
    .unwrap_or_default()
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_td_begin(handle: Handle, transport: Handle) -> Handle {
    access(handle, |app| {
        let pending = app.transports.get_mut(&transport).ok_or(Error::NotFound)?;
        if pending.len() >= 4096 {
            return Err(Error::Limit);
        }
        let request = next_handle();
        pending.insert(request);
        Ok(request)
    })
    .unwrap_or_default()
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_td_finish(handle: Handle, transport: Handle, request: Handle) -> i32 {
    access(handle, |app| {
        let pending = app.transports.get_mut(&transport).ok_or(Error::NotFound)?;
        Ok(i32::from(pending.remove(&request)))
    })
    .unwrap_or_default()
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_td_close(handle: Handle, transport: Handle) -> i32 {
    access(handle, |app| {
        Ok(i32::from(app.transports.remove(&transport).is_some()))
    })
    .unwrap_or_default()
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_app_mpv_gl(
    app: u64,
    proc: Option<super::desktop_mpv::GlProc>,
    width: i32,
    height: i32,
) -> i32 {
    access(app, |state| {
        state.application.desktop_gl(proc, width, height)
    })
    .is_ok()
    .into()
}
