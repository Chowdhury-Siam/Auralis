//! Windows saved-session vault compatible with the packaged application's DPAPI file.
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::{borrow::Cow, path::Path};

pub(super) struct Credentials {
    pub api_id: u32,
    pub api_hash: String,
    pub database_key: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Vault<'a> {
    api_id: u32,
    // Android JSONObject escapes '/' in base64 keys. Borrow unescaped
    // strings, but accept the equivalent JSON-escaped representation too.
    #[serde(borrow)]
    api_hash: Cow<'a, str>,
    #[serde(borrow)]
    database_key: Cow<'a, str>,
    #[serde(borrow)]
    library_index_scope: Option<Cow<'a, str>>,
}

fn parse(bytes: &[u8]) -> Option<Vault<'_>> {
    if bytes.len() > 64 * 1024 {
        return None;
    }
    let saved: Vault<'_> = serde_json::from_slice(bytes).ok()?;
    let scope = saved.library_index_scope.as_deref();
    (saved.api_id > 0
        && saved.api_hash.len() == 32
        && saved.api_hash.bytes().all(|byte| byte.is_ascii_hexdigit())
        && !saved.database_key.is_empty()
        && !scope.is_some_and(str::is_empty))
    .then_some(saved)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SignIn {
    existing: Map<String, Value>,
    api_id: Option<u32>,
    api_hash: Option<String>,
    default_api_id: Option<u32>,
    default_api_hash: Option<String>,
    database_key: Option<String>,
    #[serde(default)]
    prefer_saved_identity: bool,
    #[serde(default)]
    restore_only: bool,
}

impl SignIn {
    /// Pure planning. The caller writes the result through its OS vault before
    /// binding repositories or opening TDLib. Never store this result in events.
    pub(crate) fn prepare(self) -> Option<Value> {
        let Self {
            mut existing,
            mut api_id,
            mut api_hash,
            default_api_id,
            default_api_hash,
            database_key,
            prefer_saved_identity,
            restore_only,
        } = self;
        let has_identity = existing.get("apiId").and_then(Value::as_i64).is_some()
            && existing.get("apiHash").and_then(Value::as_str).is_some();
        let resume = has_identity
            && existing
                .get("databaseKey")
                .and_then(Value::as_str)
                .is_some_and(|key| !key.is_empty());
        if restore_only && !resume {
            return Some(json!({"configure": false}));
        }
        if prefer_saved_identity && has_identity {
            api_id = None;
            api_hash = None;
        }
        if api_id.is_none()
            && api_hash.is_none()
            && !existing.contains_key("apiId")
            && !existing.contains_key("apiHash")
        {
            match (default_api_id, default_api_hash) {
                (Some(id), Some(hash)) => {
                    api_id = Some(id);
                    api_hash = Some(hash);
                }
                (None, None) => return Some(json!({"configure": false})),
                _ => return None,
            }
        }
        if let Some(id) = api_id {
            existing.insert("apiId".to_owned(), json!(id));
        }
        if let Some(hash) = api_hash {
            existing.insert("apiHash".to_owned(), json!(hash));
        }
        if !existing.contains_key("databaseKey") {
            let key = database_key?;
            use base64::{Engine, engine::general_purpose::STANDARD};
            if key.len() != 44 || STANDARD.decode(&key).ok()?.len() != 32 {
                return None;
            }
            existing.insert("databaseKey".to_owned(), json!(key));
        }
        let bytes = serde_json::to_vec(&existing).ok()?;
        parse(&bytes)?;
        Some(json!({"configure": true, "resume": resume, "credentials": existing}))
    }
}

fn digest(value: &str) -> String {
    use sha2::{Digest, Sha256};
    format!("{:x}", Sha256::digest(value))
}

pub(crate) fn identity(bytes: &[u8]) -> Option<(String, String)> {
    let saved = parse(bytes)?;
    let media = digest(&saved.database_key);
    let account = saved
        .library_index_scope
        .as_deref()
        .map_or_else(|| media.clone(), digest);
    Some((account, media))
}

pub(super) fn decode(bytes: &[u8], expected_scope: &str) -> Option<Credentials> {
    let saved = parse(bytes)?;
    let scope = saved.library_index_scope.as_deref();
    if digest(scope.unwrap_or(&saved.database_key)) != expected_scope {
        return None;
    }
    Some(Credentials {
        api_id: saved.api_id,
        api_hash: saved.api_hash.into_owned(),
        database_key: saved.database_key.into_owned(),
    })
}

pub(crate) fn windows_identity(path: &Path) -> Option<(String, String)> {
    with_dpapi(path, identity)
}

#[cfg(target_os = "windows")]
fn dpapi<T>(bytes: &mut [u8], encrypt: bool, read: impl FnOnce(&[u8]) -> Option<T>) -> Option<T> {
    use std::ptr::null_mut;

    #[repr(C)]
    struct Blob {
        length: u32,
        data: *mut u8,
    }

    #[link(name = "crypt32")]
    unsafe extern "system" {
        fn CryptProtectData(
            input: *mut Blob,
            description: *const u16,
            entropy: *mut Blob,
            reserved: *mut core::ffi::c_void,
            prompt: *mut core::ffi::c_void,
            flags: u32,
            output: *mut Blob,
        ) -> i32;
        fn CryptUnprotectData(
            input: *mut Blob,
            description: *mut *mut u16,
            entropy: *mut Blob,
            reserved: *mut core::ffi::c_void,
            prompt: *mut core::ffi::c_void,
            flags: u32,
            output: *mut Blob,
        ) -> i32;
    }

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LocalFree(memory: *mut core::ffi::c_void) -> *mut core::ffi::c_void;
    }

    struct Plaintext(Blob);

    impl Drop for Plaintext {
        fn drop(&mut self) {
            if self.0.data.is_null() {
                return;
            }
            // DPAPI owns the allocation. Wipe its contents before LocalFree.
            for index in 0..self.0.length as usize {
                unsafe { self.0.data.add(index).write_volatile(0) };
            }
            unsafe { LocalFree(self.0.data.cast()) };
        }
    }

    const MAX: usize = 128 * 1024;
    if bytes.is_empty() || bytes.len() > 64 * 1024 {
        return None;
    }
    let mut input = Blob {
        length: bytes.len() as u32,
        data: bytes.as_mut_ptr(),
    };
    let mut output = Plaintext(Blob {
        length: 0,
        data: null_mut(),
    });
    const UI_FORBIDDEN: u32 = 1;
    let available = unsafe {
        if encrypt {
            CryptProtectData(
                &mut input,
                std::ptr::null(),
                null_mut(),
                null_mut(),
                null_mut(),
                UI_FORBIDDEN,
                &mut output.0,
            )
        } else {
            CryptUnprotectData(
                &mut input,
                null_mut(),
                null_mut(),
                null_mut(),
                null_mut(),
                UI_FORBIDDEN,
                &mut output.0,
            )
        }
    };
    if available == 0 || output.0.data.is_null() || output.0.length as usize > MAX {
        return None;
    }
    let bytes = unsafe { std::slice::from_raw_parts(output.0.data, output.0.length as usize) };
    read(bytes)
}

#[cfg(target_os = "windows")]
pub(super) fn with_dpapi<T>(path: &Path, decode: impl FnOnce(&[u8]) -> Option<T>) -> Option<T> {
    if !path.is_absolute() {
        return None;
    }
    let mut protected = crate::cache::read(path, 64 * 1024).ok()??;
    dpapi(&mut protected, false, decode)
}

#[cfg(target_os = "windows")]
pub(crate) fn write_windows(path: &Path, plaintext: &mut [u8]) -> Option<()> {
    let saved = parse(plaintext)?;
    if !path.is_absolute() {
        return None;
    }
    if path.try_exists().ok()?
        && !with_dpapi(path, |previous| {
            let previous: serde_json::Value = serde_json::from_slice(previous).ok()?;
            Some(previous["databaseKey"].as_str() == Some(saved.database_key.as_ref()))
        })?
    {
        return None;
    }
    drop(saved);
    let protected = dpapi(plaintext, true, |bytes| Some(bytes.to_vec()))?;
    if protected.len() > 64 * 1024 {
        return None;
    }
    crate::cache::write(path, &protected).ok()
}

#[cfg(not(target_os = "windows"))]
pub(crate) fn write_windows(_path: &Path, _plaintext: &mut [u8]) -> Option<()> {
    None
}

#[cfg(target_os = "windows")]
pub(crate) fn retire_windows(path: &Path, account: &str, scope: &str) -> Option<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    if scope.len() != 44 || STANDARD.decode(scope).ok()?.len() != 32 {
        return None;
    }
    let mut plaintext = with_dpapi(path, |bytes| {
        let saved = parse(bytes)?;
        let previous_scope = saved.library_index_scope.as_deref();
        if digest(previous_scope.unwrap_or(&saved.database_key)) != account {
            return None;
        }
        let mut settings = serde_json::from_slice::<serde_json::Value>(bytes).ok()?;
        let settings = settings.as_object_mut()?;
        settings.remove("apiId");
        settings.remove("apiHash");
        settings.insert("libraryIndexScope".to_owned(), serde_json::json!(scope));
        serde_json::to_vec(settings).ok()
    })?;
    let protected = dpapi(&mut plaintext, true, |bytes| Some(bytes.to_vec()));
    for byte in &mut plaintext {
        unsafe { std::ptr::write_volatile(byte, 0) };
    }
    crate::cache::write(path, &protected?).ok()
}

#[cfg(not(target_os = "windows"))]
pub(crate) fn retire_windows(_path: &Path, _account: &str, _scope: &str) -> Option<()> {
    None
}

#[cfg(not(target_os = "windows"))]
pub(super) fn with_dpapi<T>(_path: &Path, _decode: impl FnOnce(&[u8]) -> Option<T>) -> Option<T> {
    None
}

pub(super) fn open(path: &Path, expected_scope: &str) -> Option<Credentials> {
    with_dpapi(path, |bytes| decode(bytes, expected_scope))
}

#[cfg(target_os = "windows")]
pub(crate) fn write_private_document(path: &Path, bytes: &mut [u8]) -> Option<()> {
    if !path.is_absolute() || bytes.len() > 32 * 1024 {
        return None;
    }
    let protected = dpapi(bytes, true, |contents| Some(contents.to_vec()))?;
    crate::cache::write(path, &protected).ok()
}

#[cfg(not(target_os = "windows"))]
pub(crate) fn write_private_document(_path: &Path, _bytes: &mut [u8]) -> Option<()> {
    None
}

pub(crate) fn read_private_document(path: &Path) -> Option<serde_json::Value> {
    with_dpapi(path, |contents| serde_json::from_slice(contents).ok())
}

#[cfg(test)]
mod tests {
    use super::*;
    use sha2::{Digest, Sha256};

    #[test]
    fn sign_in_preserves_the_legacy_vault_and_does_not_create_one_during_restore() {
        let prepare = |request| serde_json::from_value::<SignIn>(request).unwrap().prepare();
        assert_eq!(
            prepare(json!({"existing": {}, "restore_only": true})).unwrap(),
            json!({"configure": false})
        );
        let hash = "01234567890123456789012345678901";
        let key = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
        let fresh = prepare(json!({
            "existing": {}, "default_api_id": 42, "default_api_hash": hash, "database_key": key,
        }))
        .unwrap();
        assert_eq!(fresh["resume"], false);
        assert_eq!(fresh["credentials"]["databaseKey"], key);
        let existing = json!({"apiId": 7, "apiHash": hash, "databaseKey": key,
            "libraryIndexScope": "keep", "other": {"value": true}});
        let saved = prepare(json!({"existing": existing, "prefer_saved_identity": true,
            "api_id": 8, "api_hash": "ignored"}))
        .unwrap();
        assert_eq!(saved["resume"], true);
        assert_eq!(saved["credentials"], existing);
        assert!(
            prepare(json!({"existing": {}, "api_id": 7, "api_hash": hash,
            "database_key": "invalid"}))
            .is_none()
        );
    }

    #[test]
    fn android_escaped_vault_keys_keep_the_same_account_and_database_identity() {
        let plain = br#"{"apiId":23,"apiHash":"01234567890123456789012345678901","databaseKey":"key/with/slashes","libraryIndexScope":"scope/with/slashes"}"#;
        let escaped = br#"{"apiId":23,"apiHash":"01234567890123456789012345678901","databaseKey":"key\/with\/slashes","libraryIndexScope":"scope\/with\/slashes"}"#;
        let (account, media) = identity(plain).unwrap();
        assert_eq!(identity(escaped), Some((account.clone(), media)));
        let credentials = decode(escaped, &account).unwrap();
        assert_eq!(credentials.database_key, "key/with/slashes");
        assert!(decode(escaped, &digest("key/with/slashes")).is_none());
    }

    #[test]
    fn saved_vault_identity_binds_the_credentials_to_the_expected_account() {
        let bytes = br#"{"apiId":23,"apiHash":"01234567890123456789012345678901","databaseKey":"key","libraryIndexScope":"scoped"}"#;
        let digest = |value: &str| format!("{:x}", Sha256::digest(value));
        assert!(decode(bytes, &digest("key")).is_none());
        let credentials = decode(bytes, &digest("scoped")).unwrap();
        assert_eq!(credentials.api_id, 23);
        assert_eq!(credentials.database_key, "key");
    }
}
