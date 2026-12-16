//! Loads the packaged TDLib module and keeps it available for the client.
use std::{
    ffi::{CStr, c_char, c_void},
    path::Path,
    ptr::NonNull,
};

pub(super) struct Module(NonNull<c_void>);

impl Module {
    pub(super) fn open(path: &Path) -> Option<Self> {
        let bundled_android = cfg!(target_os = "android") && path.as_os_str() == "libtdjson.so";
        if !(path.is_absolute() || bundled_android) {
            return None;
        }
        NonNull::new(platform::open(path)?).map(Self)
    }

    pub(super) fn symbol(&self, name: &CStr) -> Option<NonNull<c_void>> {
        NonNull::new(unsafe { platform::symbol(self.0.as_ptr(), name.as_ptr()) })
    }
}

impl Drop for Module {
    fn drop(&mut self) {
        unsafe { platform::close(self.0.as_ptr()) }
    }
}

#[cfg(unix)]
mod platform {
    use super::*;
    use std::{ffi::CString, os::unix::ffi::OsStrExt};

    #[cfg_attr(not(target_vendor = "apple"), link(name = "dl"))]
    unsafe extern "C" {
        fn dlopen(path: *const c_char, flags: i32) -> *mut c_void;
        fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
        fn dlclose(handle: *mut c_void) -> i32;
    }

    pub(super) fn open(path: &Path) -> Option<*mut c_void> {
        let name = CString::new(path.as_os_str().as_bytes()).ok()?;
        // RTLD_NOW validates dependencies before any TDLib function is called.
        Some(unsafe { dlopen(name.as_ptr(), 2) })
    }

    pub(super) unsafe fn symbol(handle: *mut c_void, name: *const c_char) -> *mut c_void {
        unsafe { dlsym(handle, name) }
    }

    pub(super) unsafe fn close(handle: *mut c_void) {
        unsafe { dlclose(handle) };
    }
}

#[cfg(windows)]
mod platform {
    use super::*;
    use std::os::windows::ffi::OsStrExt;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LoadLibraryExW(name: *const u16, file: *mut c_void, flags: u32) -> *mut c_void;
        fn GetProcAddress(handle: *mut c_void, name: *const c_char) -> *mut c_void;
        fn FreeLibrary(handle: *mut c_void) -> i32;
    }

    pub(super) fn open(path: &Path) -> Option<*mut c_void> {
        let mut name: Vec<u16> = path
            .as_os_str()
            .encode_wide()
            .map(|unit| {
                if unit == b'/' as u16 {
                    b'\\' as u16
                } else {
                    unit
                }
            })
            .collect();
        if name.contains(&0) {
            return None;
        }
        name.push(0);
        // Use the same DLL directory and trusted default folders as Flutter.
        Some(unsafe { LoadLibraryExW(name.as_ptr(), std::ptr::null_mut(), 0x100 | 0x1000) })
    }

    pub(super) unsafe fn symbol(handle: *mut c_void, name: *const c_char) -> *mut c_void {
        unsafe { GetProcAddress(handle, name) }
    }

    pub(super) unsafe fn close(handle: *mut c_void) {
        unsafe { FreeLibrary(handle) };
    }
}
