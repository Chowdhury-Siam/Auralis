//! C ABI. Each unsafe export requires valid, appropriately sized pointers.
//! A handle may only be destroyed once and must outlive all calls using it.
use crate::{search::SearchIndex, snapshot, telegram};
use std::{
    ffi::{CStr, c_char, c_void},
    path::Path,
    ptr, slice,
};

#[unsafe(no_mangle)]
pub extern "C" fn auralis_core_abi() -> u32 {
    1
}

unsafe fn input<'a, T>(data: *const T, len: usize, max: usize) -> Option<&'a [T]> {
    if len == 0 {
        Some(&[])
    } else if data.is_null() || len > max {
        None
    } else {
        Some(unsafe { slice::from_raw_parts(data, len) })
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_search_create(
    text: *const u8,
    len: usize,
    ends: *const u32,
    rows: usize,
) -> *mut SearchIndex {
    let (Some(text), Some(ends)) = (
        unsafe { input(text, len, crate::search::MAX_TEXT) },
        unsafe { input(ends, rows, crate::search::MAX_ROWS) },
    ) else {
        return ptr::null_mut();
    };
    SearchIndex::new(text, ends).map_or(ptr::null_mut(), |index| Box::into_raw(Box::new(index)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_search_filter(
    index: *const SearchIndex,
    query: *const u8,
    len: usize,
    output: *mut u32,
    capacity: usize,
) -> isize {
    let (Some(index), Some(query)) = (unsafe { index.as_ref() }, unsafe {
        input(query, len, crate::search::MAX_TEXT)
    }) else {
        return -1;
    };
    if index.is_empty() {
        return 0;
    }
    if output.is_null() || capacity < index.len() {
        return -1;
    }
    let output = unsafe { slice::from_raw_parts_mut(output, index.len()) };
    index
        .matching(query, output)
        .map_or(-1, |count| count as isize)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_search_destroy(index: *mut SearchIndex) {
    if !index.is_null() {
        drop(unsafe { Box::from_raw(index) });
    }
}

unsafe fn string<'a>(input: *const c_char) -> Option<&'a str> {
    if input.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(input) }.to_str().ok()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_snapshot_read(
    path: *const c_char,
    name: *const c_char,
    legacy_stamp: i64,
    len: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(name), Some(len)) =
        (unsafe { string(path) }, unsafe { string(name) }, unsafe {
            len.as_mut()
        })
    else {
        return ptr::null_mut();
    };
    *len = 0;
    let Ok(Some(data)) = snapshot::read(Path::new(path), name, legacy_stamp) else {
        return ptr::null_mut();
    };
    *len = data.len();
    Box::into_raw(data.into_boxed_slice()).cast()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_snapshot_write(
    path: *const c_char,
    name: *const c_char,
    legacy_stamp: i64,
    data: *const u8,
    len: usize,
) -> i32 {
    let (Some(path), Some(name), Some(data)) =
        (unsafe { string(path) }, unsafe { string(name) }, unsafe {
            input(data, len, snapshot::MAX_BYTES)
        })
    else {
        return 0;
    };
    i32::from(snapshot::write(Path::new(path), name, data, legacy_stamp).is_ok())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_bytes_destroy(data: *mut u8, len: usize) {
    if !data.is_null() {
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(data, len)) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_create(
    create: Option<telegram::Create>,
    send: Option<telegram::Send>,
    receive: Option<telegram::Receive>,
    destroy: Option<telegram::Destroy>,
) -> *mut telegram::Transport {
    let (Some(create), Some(send), Some(receive), Some(destroy)) = (create, send, receive, destroy)
    else {
        return ptr::null_mut();
    };
    unsafe { telegram::Transport::new(create, send, receive, destroy) }
        .map_or(ptr::null_mut(), |transport| {
            Box::into_raw(Box::new(transport))
        })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_open_library(path: *const c_char) -> *mut telegram::Transport {
    let Some(path) = (unsafe { string(path) }).filter(|path| path.len() <= 32_768) else {
        return ptr::null_mut();
    };
    unsafe { telegram::Transport::open_library(Path::new(path)) }
        .map_or(ptr::null_mut(), |transport| {
            Box::into_raw(Box::new(transport))
        })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_send(
    transport: *const telegram::Transport,
    request: *const c_char,
) {
    if let (Some(transport), false) = (unsafe { transport.as_ref() }, request.is_null()) {
        transport.send(unsafe { CStr::from_ptr(request) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_poll(
    transport: *mut telegram::Transport,
    len: *mut usize,
) -> *const c_void {
    let (Some(transport), Some(len)) = (unsafe { transport.as_mut() }, unsafe { len.as_mut() })
    else {
        return ptr::null();
    };
    let data = transport.poll();
    *len = data.len();
    if data.is_empty() {
        ptr::null()
    } else {
        data.as_ptr().cast()
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_poll_media(
    transport: *mut telegram::Transport,
    len: *mut usize,
) -> *const c_void {
    let (Some(transport), Some(len)) = (unsafe { transport.as_mut() }, unsafe { len.as_mut() })
    else {
        return ptr::null();
    };
    let data = transport.poll_media();
    *len = data.len();
    if data.is_empty() {
        ptr::null()
    } else {
        data.as_ptr().cast()
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_destroy(transport: *mut telegram::Transport) {
    if !transport.is_null() {
        drop(unsafe { Box::from_raw(transport) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_request(
    transport: *mut telegram::Transport,
    data: *const u8,
    length: usize,
    timeout_ms: u32,
) -> i32 {
    if data.is_null() || length == 0 || length > 8 * 1024 * 1024 {
        return 0;
    }
    let (Some(transport), Ok(request)) = (
        unsafe { transport.as_mut() },
        std::ffi::CString::new(unsafe { std::slice::from_raw_parts(data, length) }),
    ) else {
        return 0;
    };
    i32::from(transport.submit(&request, timeout_ms))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_cancel_request(
    transport: *mut telegram::Transport,
    key: *const c_char,
) -> i32 {
    let Some(transport) = (unsafe { transport.as_mut() }) else {
        return 0;
    };
    if key.is_null() {
        transport.close_requests();
        return 1;
    }
    let Ok(key) = (unsafe { CStr::from_ptr(key) }).to_str() else {
        return 0;
    };
    i32::from(transport.cancel(key))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_auth_state(transport: *const telegram::Transport) -> i32 {
    unsafe { transport.as_ref() }.map_or(-1, telegram::Transport::auth_state)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_auth_command(
    transport: *mut telegram::Transport,
    data: *const u8,
    length: usize,
    timeout_ms: u32,
) -> i32 {
    if data.is_null() || !(1..=64 * 1024).contains(&length) {
        return crate::telegram_auth::INVALID_INPUT;
    }
    let Some(transport) = (unsafe { transport.as_mut() }) else {
        return crate::telegram_auth::INVALID_INPUT;
    };
    transport.authorize(
        unsafe { std::slice::from_raw_parts(data, length) },
        timeout_ms,
    )
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_music_scan(
    transport: *mut telegram::Transport,
    data: *const u8,
    length: usize,
    timeout_ms: u32,
) -> i32 {
    if data.is_null() || !(1..=64 * 1024).contains(&length) {
        return -1;
    }
    let Some(transport) = (unsafe { transport.as_mut() }) else {
        return -1;
    };
    transport.scan_command(
        unsafe { std::slice::from_raw_parts(data, length) },
        timeout_ms,
    )
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_offline_index(
    root: *const c_char,
    request: *const u8,
    request_length: usize,
    length: *mut usize,
) -> *mut u8 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let Some(root) = (unsafe { string(root) }) else {
        return ptr::null_mut();
    };
    if request.is_null() || !(1..=64 * 1024).contains(&request_length) {
        return ptr::null_mut();
    }
    let payload = unsafe { std::slice::from_raw_parts(request, request_length) };
    match crate::offline_index::request(Path::new(root), payload) {
        Ok(result) => own_bytes(result, length),
        Err(_) => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_music_query(
    path: *const c_char,
    request: *const u8,
    request_length: usize,
    length: *mut usize,
) -> *mut u8 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let Some(path) = (unsafe { string(path) }) else {
        return ptr::null_mut();
    };
    if request.is_null() || !(1..=16 * 1024 * 1024).contains(&request_length) {
        return ptr::null_mut();
    }
    let input = unsafe { std::slice::from_raw_parts(request, request_length) };
    let Ok(Some(page)) = crate::music_repository::request(Path::new(path), input) else {
        return ptr::null_mut();
    };
    serde_json::to_vec(&page)
        .map(|value| own_bytes(value, length))
        .unwrap_or(ptr::null_mut())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_music_reader_open(
    path: *const c_char,
    chat: i64,
) -> *mut crate::music_repository::Reader {
    let Some(path) = (unsafe { string(path) }) else {
        return ptr::null_mut();
    };
    match crate::music_repository::Reader::open(Path::new(path), chat) {
        Ok(Some(reader)) => Box::into_raw(Box::new(reader)),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_music_reader_next(
    reader: *mut crate::music_repository::Reader,
    limit: usize,
    length: *mut usize,
) -> *mut u8 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let Some(reader) = (unsafe { reader.as_mut() }) else {
        return ptr::null_mut();
    };
    match reader.next(limit) {
        Ok(Some(page)) => serde_json::to_vec(&page)
            .map(|encoded| own_bytes(encoded, length))
            .unwrap_or(ptr::null_mut()),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_music_reader_close(reader: *mut crate::music_repository::Reader) {
    if !reader.is_null() {
        drop(unsafe { Box::from_raw(reader) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_legacy_music_fingerprint(
    path: *const c_char,
    length: *mut usize,
) -> *mut u8 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let Some(path) = (unsafe { string(path) }) else {
        return ptr::null_mut();
    };
    let Ok(digest) = crate::snapshot::music_fingerprint(Path::new(path)) else {
        return ptr::null_mut();
    };
    let data = serde_json::to_vec(&digest).expect("a digest serializes as a JSON string");
    own_bytes(data, length)
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_music_scan_protocol() -> u32 {
    5
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_attach_music_repository(
    transport: *mut telegram::Transport,
    path: *const c_char,
) -> i32 {
    let (Some(transport), Some(path)) = (unsafe { transport.as_mut() }, unsafe { string(path) })
    else {
        return 0;
    };
    i32::from(transport.attach_music(Path::new(path)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_td_attach_video_repository(
    transport: *mut telegram::Transport,
    path: *const c_char,
) -> i32 {
    let (Some(transport), Some(path)) = (unsafe { transport.as_mut() }, unsafe { string(path) })
    else {
        return 0;
    };
    i32::from(transport.attach_video(Path::new(path)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_music_repository_page(
    path: *const c_char,
    chat: i64,
    revision: i64,
    after: i64,
    limit: usize,
    length: *mut usize,
) -> *mut u8 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let Some(path) = (unsafe { string(path) }) else {
        return ptr::null_mut();
    };
    let Ok(Some(page)) =
        crate::music_repository::page(Path::new(path), chat, revision, after, limit)
    else {
        return ptr::null_mut();
    };
    serde_json::to_vec(&page)
        .map(|data| own_bytes(data, length))
        .unwrap_or(ptr::null_mut())
}

#[repr(C)]
pub struct LyricCue {
    milliseconds: u32,
    start: u32,
    end: u32,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_lrc_scan(
    data: *const u16,
    len: usize,
    output: *mut LyricCue,
    capacity: usize,
) -> isize {
    use crate::lyrics::{MAX_CUES, MAX_INPUT, scan};

    if output.is_null() || capacity < MAX_CUES {
        return -1;
    }
    let Some(input) = (unsafe { input(data, len, MAX_INPUT) }) else {
        return -1;
    };
    let mut count = 0;
    if !scan(input, |cue| {
        unsafe {
            output.add(count).write(LyricCue {
                milliseconds: cue.milliseconds,
                start: cue.text.start as u32,
                end: cue.text.end as u32,
            })
        };
        count += 1;
    }) {
        return -1;
    }
    count as isize
}

/// Emit little-endian UTF-16 spans and timestamps in a single owned buffer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_lyric_timing(
    data: *const u16,
    len: usize,
    format: i32,
    length: *mut usize,
) -> *mut u8 {
    use crate::lyrics::{MAX_INPUT, TimingFormat, timing};
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let Some(input) = (unsafe { input(data, len, MAX_INPUT) }) else {
        return ptr::null_mut();
    };
    let format = match format {
        0 => TimingFormat::Lrc,
        1 => TimingFormat::Qrc,
        _ => return ptr::null_mut(),
    };
    let Some(words) = timing(input, format) else {
        return ptr::null_mut();
    };
    let bytes = words
        .into_iter()
        .flat_map(u32::to_le_bytes)
        .collect::<Vec<_>>();
    own_bytes(bytes, length)
}

use crate::library::{LibraryIndex, MAX_BATCH_BYTES};

#[unsafe(no_mangle)]
pub extern "C" fn auralis_library_create() -> *mut LibraryIndex {
    Box::into_raw(Box::new(LibraryIndex::default()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_library_apply(
    index: *mut LibraryIndex,
    data: *const u8,
    len: usize,
) -> i32 {
    let (Some(index), Some(data)) = (unsafe { index.as_mut() }, unsafe {
        input(data, len, MAX_BATCH_BYTES)
    }) else {
        return 0;
    };
    serde_json::from_slice(data)
        .is_ok_and(|update| index.apply(update))
        .into()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_library_select(
    index: *mut LibraryIndex,
    data: *const u8,
    len: usize,
    out: *mut u32,
    capacity: usize,
) -> isize {
    let (Some(index), Some(data)) = (unsafe { index.as_mut() }, unsafe {
        input(data, len, MAX_BATCH_BYTES)
    }) else {
        return -1;
    };
    if index.is_empty() {
        return 0;
    }
    if out.is_null() || capacity < index.len() {
        return -1;
    }
    let Ok(query) = serde_json::from_slice(data) else {
        return -1;
    };
    let output = unsafe { slice::from_raw_parts_mut(out, index.len()) };
    index
        .select(&query, output)
        .map_or(-1, |count| count as isize)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_library_destroy(index: *mut LibraryIndex) {
    if !index.is_null() {
        drop(unsafe { Box::from_raw(index) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_franchise_resolve(
    data: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let (Some(data), Some(out_len)) = (unsafe { input(data, len, MAX_BATCH_BYTES) }, unsafe {
        out_len.as_mut()
    }) else {
        return ptr::null_mut();
    };
    *out_len = 0;
    let Ok(graph) = serde_json::from_slice(data) else {
        return ptr::null_mut();
    };
    let Some(result) = crate::franchise::resolve(graph) else {
        return ptr::null_mut();
    };
    match serde_json::to_vec(&result) {
        Ok(buffer) => own_bytes(buffer, out_len),
        Err(_) => ptr::null_mut(),
    }
}

fn own_bytes(buffer: Vec<u8>, length: &mut usize) -> *mut u8 {
    *length = buffer.len();
    Box::into_raw(buffer.into_boxed_slice()).cast()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_write(
    path: *const c_char,
    name: *const c_char,
    stamp: i64,
    data: *const u8,
    len: usize,
) -> i32 {
    let (Some(path), Some(name), Some(bytes)) =
        (unsafe { string(path) }, unsafe { string(name) }, unsafe {
            input(data, len, snapshot::MAX_BYTES)
        })
    else {
        return 0;
    };
    crate::media_store::write(Path::new(path), name, bytes, stamp)
        .is_ok()
        .into()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_read(
    path: *const c_char,
    name: *const c_char,
    stamp: i64,
    offset: usize,
    limit: usize,
    len: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(name), Some(len)) =
        (unsafe { string(path) }, unsafe { string(name) }, unsafe {
            len.as_mut()
        })
    else {
        return ptr::null_mut();
    };
    *len = 0;
    match crate::media_store::read(Path::new(path), name, stamp, offset, limit) {
        Ok(Some(bytes)) => own_bytes(bytes, len),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_identify(
    data: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    unsafe { media_identify(data, len, out_len, false) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_identify_v2(
    data: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    unsafe { media_identify(data, len, out_len, true) }
}

unsafe fn media_identify(
    data: *const u8,
    len: usize,
    out_len: *mut usize,
    extended_rules: bool,
) -> *mut u8 {
    let (Some(data), Some(out_len)) = (unsafe { input(data, len, MAX_BATCH_BYTES) }, unsafe {
        out_len.as_mut()
    }) else {
        return ptr::null_mut();
    };
    *out_len = 0;
    let Ok(files) = serde_json::from_slice::<Vec<(String, String)>>(data) else {
        return ptr::null_mut();
    };
    if files.len() > 250_000 {
        return ptr::null_mut();
    }
    let output: Vec<_> = files
        .iter()
        .map(|(file, caption)| crate::identification::scan(file, caption, extended_rules))
        .collect();
    match serde_json::to_vec(&output) {
        Ok(bytes) => own_bytes(bytes, out_len),
        Err(_) => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_collection_destinations(
    data: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let (Some(data), Some(out_len)) = (unsafe { input(data, len, MAX_BATCH_BYTES) }, unsafe {
        out_len.as_mut()
    }) else {
        return ptr::null_mut();
    };
    *out_len = 0;
    let Ok(edges) = serde_json::from_slice(data) else {
        return ptr::null_mut();
    };
    let Some(roots) = crate::franchise::destinations(edges) else {
        return ptr::null_mut();
    };
    match serde_json::to_vec(&roots) {
        Ok(bytes) => own_bytes(bytes, out_len),
        Err(_) => ptr::null_mut(),
    }
}

use crate::media_cursor::MediaCursor;

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_cursor_open(
    path: *const c_char,
    scope: *const c_char,
    stamp: i64,
) -> *mut MediaCursor {
    let (Some(path), Some(scope)) = (unsafe { string(path) }, unsafe { string(scope) }) else {
        return ptr::null_mut();
    };
    match MediaCursor::open(Path::new(path), scope, stamp) {
        Ok(Some(cursor)) => Box::into_raw(Box::new(cursor)),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_cursor_next(
    cursor: *mut MediaCursor,
    length: *mut usize,
) -> *mut u8 {
    let (Some(cursor), Some(length)) = (unsafe { cursor.as_mut() }, unsafe { length.as_mut() })
    else {
        return ptr::null_mut();
    };
    *length = 0;
    match cursor.page() {
        Ok(bytes) => own_bytes(bytes, length),
        Err(_) => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_cursor_read_at(
    cursor: *mut MediaCursor,
    offset: usize,
    limit: usize,
    length: *mut usize,
) -> *mut u8 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let Some(cursor) = (unsafe { cursor.as_mut() }) else {
        return ptr::null_mut();
    };
    match cursor.read_at(offset, limit) {
        Ok(bytes) => own_bytes(bytes, length),
        Err(_) => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_cursor_find(
    cursor: *mut MediaCursor,
    id: *const c_char,
    length: *mut usize,
) -> *mut u8 {
    let Some(length) = (unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    let (Some(cursor), Some(id)) = (unsafe { cursor.as_mut() }, unsafe { string(id) }) else {
        return ptr::null_mut();
    };
    match cursor.find(id) {
        Ok(Some(bytes)) => own_bytes(bytes, length),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_cursor_close(cursor: *mut MediaCursor) {
    if !cursor.is_null() {
        drop(unsafe { Box::from_raw(cursor) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_cache_write(
    path: *const c_char,
    data: *const u8,
    length: usize,
) -> i32 {
    let (Some(path), Some(data)) = (unsafe { string(path) }, unsafe {
        input(data, length, crate::cache::MAX_OBJECT)
    }) else {
        return 0;
    };
    crate::cache::write(Path::new(path), data).is_ok().into()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_cache_read(
    path: *const c_char,
    limit: usize,
    length: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(length)) = (unsafe { string(path) }, unsafe { length.as_mut() }) else {
        return ptr::null_mut();
    };
    *length = 0;
    match crate::cache::read(Path::new(path), limit) {
        Ok(Some(bytes)) => own_bytes(bytes, length),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_cache_trim(
    path: *const c_char,
    kind: u32,
    budget: u64,
    data: *const u8,
    length: usize,
) -> i32 {
    let (Some(path), Some(kind), Some(data)) = (
        unsafe { string(path) },
        crate::cache::Kind::from_abi(kind),
        unsafe { input(data, length, 512 * 1024) },
    ) else {
        return -1;
    };
    let Ok(touched) = serde_json::from_slice::<Vec<String>>(data) else {
        return -1;
    };
    crate::cache::trim(Path::new(path), kind, budget, &touched).map_or(-1, |count| count as i32)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_metadata_scores(
    data: *const u8,
    length: usize,
    output: *mut f64,
    capacity: usize,
) -> isize {
    let Some(data) = (unsafe { input(data, length, 16 * 1024 * 1024) }) else {
        return -1;
    };
    let Ok(candidates) = serde_json::from_slice::<Vec<crate::metadata::Candidate<'_>>>(data) else {
        return -1;
    };
    if candidates.len() > capacity || candidates.len() > 50_000 {
        return -1;
    }
    if candidates.is_empty() {
        return 0;
    }
    if output.is_null() {
        return -1;
    }
    for (slot, candidate) in candidates.iter().enumerate() {
        unsafe { output.add(slot).write(crate::metadata::score(candidate)) };
    }
    candidates.len() as isize
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_media_write_bounded(
    path: *const c_char,
    scope: *const c_char,
    stamp: i64,
    data: *const u8,
    length: usize,
    budget: u64,
) -> i32 {
    let (Some(path), Some(scope), Some(data)) =
        (unsafe { string(path) }, unsafe { string(scope) }, unsafe {
            input(data, length, snapshot::MAX_BYTES)
        })
    else {
        return 0;
    };
    crate::media_store::write_with_budget(Path::new(path), scope, data, stamp, budget)
        .is_ok()
        .into()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_listening_summary(
    data: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let (Some(data), Some(out_len)) = (unsafe { input(data, len, MAX_BATCH_BYTES) }, unsafe {
        out_len.as_mut()
    }) else {
        return ptr::null_mut();
    };
    *out_len = 0;
    let Ok(rows) = serde_json::from_slice::<Vec<crate::listening::Track>>(data) else {
        return ptr::null_mut();
    };
    if rows.len() > 250_000 {
        return ptr::null_mut();
    }
    match serde_json::to_vec(&crate::listening::summarize(&rows)) {
        Ok(bytes) => own_bytes(bytes, out_len),
        Err(_) => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_franchise_aliases(
    data: *const u8,
    size: usize,
    length: *mut usize,
) -> *mut u8 {
    let (Some(data), Some(length)) = (unsafe { input(data, size, MAX_BATCH_BYTES) }, unsafe {
        length.as_mut()
    }) else {
        return ptr::null_mut();
    };
    *length = 0;
    crate::franchise::alias_parents(data).map_or(ptr::null_mut(), |bytes| own_bytes(bytes, length))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_save(
    path: *const c_char,
    scope: i64,
    data: *const u8,
    length: usize,
) -> i32 {
    let (Some(path), Some(data)) = (unsafe { string(path) }, unsafe {
        input(data, length, snapshot::MAX_BYTES)
    }) else {
        return 0;
    };
    i32::from(crate::catalogue_store::save(Path::new(path), scope, data).is_ok())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_save_v2(
    path: *const c_char,
    scope: i64,
    data: *const u8,
    length: usize,
    search: *const u8,
    search_length: usize,
) -> i32 {
    let (Some(path), Some(data), Some(search)) = (
        unsafe { string(path) },
        unsafe { input(data, length, snapshot::MAX_BYTES) },
        unsafe { input(search, search_length, snapshot::MAX_BYTES) },
    ) else {
        return 0;
    };
    i32::from(
        crate::catalogue_store::save_projection(Path::new(path), scope, data, Some(search)).is_ok(),
    )
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_exists(
    path: *const c_char,
    scope: i64,
    rules: *const c_char,
) -> i32 {
    let (Some(path), Some(rules)) = (unsafe { string(path) }, unsafe { string(rules) }) else {
        return 0;
    };
    i32::from(crate::catalogue_store::exists(Path::new(path), scope, rules).unwrap_or(false))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_header(
    path: *const c_char,
    scope: i64,
    rules: *const c_char,
    length: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(rules), Some(length)) =
        (unsafe { string(path) }, unsafe { string(rules) }, unsafe {
            length.as_mut()
        })
    else {
        return ptr::null_mut();
    };
    *length = 0;
    match crate::catalogue_store::header(Path::new(path), scope, rules) {
        Ok(Some(data)) => own_bytes(data, length),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_page(
    path: *const c_char,
    scope: i64,
    revision: *const c_char,
    start: usize,
    length: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(revision), Some(length)) = (
        unsafe { string(path) },
        unsafe { string(revision) },
        unsafe { length.as_mut() },
    ) else {
        return ptr::null_mut();
    };
    *length = 0;
    match crate::catalogue_store::page(Path::new(path), scope, revision, start) {
        Ok(Some(data)) => own_bytes(data, length),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_parse_range(
    header: *const u8,
    len: usize,
    size: i64,
    bounds: *mut i64,
) -> i32 {
    let (Some(header), Some(bounds)) = (
        unsafe { input(header, len, 8192) },
        (!bounds.is_null()).then_some(bounds),
    ) else {
        return 0;
    };
    if let Some((start, end)) = crate::media_bytes::byte_range(header, size) {
        unsafe {
            *bounds = start;
            *bounds.add(1) = end;
        }
        return 1;
    }
    0
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_query(
    path: *const c_char,
    scope: i64,
    revision: *const c_char,
    request: *const c_char,
    by_id: i32,
    length: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(revision), Some(request), Some(length)) = (
        unsafe { string(path) },
        unsafe { string(revision) },
        unsafe { string(request) },
        unsafe { length.as_mut() },
    ) else {
        return ptr::null_mut();
    };
    *length = 0;
    let result = if by_id != 0 {
        crate::catalogue_store::group(Path::new(path), scope, revision, request)
    } else {
        crate::catalogue_store::select(Path::new(path), scope, revision, request)
    };
    match result {
        Ok(Some(data)) if data.len() <= snapshot::MAX_BYTES => own_bytes(data, length),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_window(
    path: *const c_char,
    scope: i64,
    revision: *const c_char,
    request: *const c_char,
    _reserved: i32,
    length: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(revision), Some(request), Some(length)) = (
        unsafe { string(path) },
        unsafe { string(revision) },
        unsafe { string(request) },
        unsafe { length.as_mut() },
    ) else {
        return ptr::null_mut();
    };
    *length = 0;
    let result = crate::catalogue_store::window(Path::new(path), scope, revision, request);
    match result {
        Ok(Some(data)) if data.len() <= snapshot::MAX_BYTES => own_bytes(data, length),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_browse(
    path: *const c_char,
    scope: i64,
    revision: *const c_char,
    request: *const c_char,
    mode: i32,
    length: *mut usize,
) -> *mut u8 {
    let (Some(path), Some(revision), Some(request), Some(length)) = (
        unsafe { string(path) },
        unsafe { string(revision) },
        unsafe { string(request) },
        unsafe { length.as_mut() },
    ) else {
        return ptr::null_mut();
    };
    *length = 0;
    if revision.len() != 32 || request.len() > snapshot::MAX_BYTES {
        return ptr::null_mut();
    }
    let path = Path::new(path);
    let result = match mode {
        0 => crate::catalogue_store::posters(path, scope, revision, request),
        1 => crate::catalogue_store::members(path, scope, revision, request),
        2 => crate::catalogue_store::playback_queue(path, scope, revision, request),
        3 => crate::catalogue_store::match_evidence(path, scope, revision, request),
        4 => crate::catalogue_store::edit_collection_metadata(path, scope, revision, request),
        _ => return ptr::null_mut(),
    };
    match result {
        Ok(Some(data)) if data.len() <= snapshot::MAX_BYTES => own_bytes(data, length),
        _ => ptr::null_mut(),
    }
}

use crate::catalogue_store::CatalogueReader;

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_reader_open(
    path: *const c_char,
    scope: i64,
    revision: *const c_char,
) -> *mut CatalogueReader {
    let (Some(path), Some(revision)) = (unsafe { string(path) }, unsafe { string(revision) })
    else {
        return ptr::null_mut();
    };
    if revision.len() != 32 {
        return ptr::null_mut();
    }
    match CatalogueReader::open(Path::new(path), scope, revision) {
        Ok(Some(reader)) => Box::into_raw(Box::new(reader)),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_reader_page(
    reader: *mut CatalogueReader,
    request: *const c_char,
    length: *mut usize,
) -> *mut u8 {
    let (Some(reader), Some(request), Some(length)) = (
        unsafe { reader.as_mut() },
        unsafe { string(request) },
        unsafe { length.as_mut() },
    ) else {
        return ptr::null_mut();
    };
    *length = 0;
    if request.len() > snapshot::MAX_BYTES {
        return ptr::null_mut();
    }
    match reader.page(request) {
        Ok(Some(data)) if data.len() <= snapshot::MAX_BYTES => own_bytes(data, length),
        _ => ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_catalogue_reader_close(reader: *mut CatalogueReader) {
    if !reader.is_null() {
        drop(unsafe { Box::from_raw(reader) });
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_artist_summary(
    input_data: *const u8,
    input_length: usize,
    output_length: *mut usize,
) -> *mut u8 {
    let (Some(data), Some(length)) = (
        unsafe { input(input_data, input_length, MAX_BATCH_BYTES) },
        unsafe { output_length.as_mut() },
    ) else {
        return ptr::null_mut();
    };
    *length = 0;
    crate::artists::summarize(data).map_or(ptr::null_mut(), |bytes| own_bytes(bytes, length))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_spectrum_power(
    data: *const u8,
    length: usize,
    format: u8,
    rate: u32,
    output_rate: u32,
    gain: f64,
    power: *mut f32,
) -> i32 {
    let (Some(bytes), Some(output)) = (unsafe { input(data, length, 4096 * 4) }, unsafe {
        power.cast::<[f32; crate::spectrum::SIZE / 2]>().as_mut()
    }) else {
        return 0;
    };
    i32::from(crate::spectrum::powers(
        bytes,
        format,
        rate,
        output_rate,
        gain,
        output,
    ))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn auralis_queue_restore(
    current: *const u32,
    count: usize,
    saved: *const u32,
    saved_count: usize,
    output: *mut u32,
) -> i32 {
    use crate::application::{MAX_QUEUE, restore_queue};
    let (Some(current), Some(saved)) = (unsafe { input(current, count, MAX_QUEUE) }, unsafe {
        input(saved, saved_count, MAX_QUEUE)
    }) else {
        return 0;
    };
    if count == 0 {
        return 1;
    }
    if output.is_null() {
        return 0;
    }
    restore_queue(current, saved, unsafe {
        slice::from_raw_parts_mut(output, count)
    })
    .into()
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_room_position(
    position: i64,
    updated: i64,
    now: i64,
    duration: i64,
    playing: u32,
) -> i64 {
    crate::application::room_position(position, updated, now, duration, playing != 0)
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_room_correction(
    position: i64,
    target: i64,
    remaining: i64,
    since: i64,
    flags: u32,
) -> u32 {
    crate::application::room_correction(position, target, remaining, since, flags)
}

#[unsafe(no_mangle)]
pub extern "C" fn auralis_sync_keep_local(local_time: i64, incoming_time: i64, flags: u32) -> u32 {
    crate::application::keep_local(local_time, incoming_time, flags).into()
}
