//! Update from Settings › About: the signed `latest.json`, the version, and the downloaded file's hash.
//! The platform downloads; see `nexus-update`.

use std::os::raw::c_char;
use std::path::Path;

use nexus_update::UpdateError;

use super::{c_str, cstring, guard, ok, NexusResult, NEXUS_INVALID_ARGUMENT, NEXUS_IO, NEXUS_PROTOCOL};

/// The message is the sentence from `nexus-update`, without a prefix, so the apps can translate it as a key.
fn update_fail(err: UpdateError) -> NexusResult {
    let status = match err {
        UpdateError::Io => NEXUS_IO,
        _ => NEXUS_PROTOCOL,
    };
    NexusResult {
        status,
        message: cstring(&err.to_string()).into_raw(),
    }
}

fn invalid(what: &str) -> NexusResult {
    NexusResult {
        status: NEXUS_INVALID_ARGUMENT,
        message: cstring(what).into_raw(),
    }
}

unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> Option<&'a [u8]> {
    if ptr.is_null() || len > nexus_update::MANIFEST_LIMIT {
        return None;
    }
    Some(std::slice::from_raw_parts(ptr, len))
}

/// `https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json`. Static, never freed.
#[no_mangle]
pub extern "C" fn nexus_update_manifest_url() -> *const c_char {
    c"https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json".as_ptr()
}

/// The signature next to the list. Static, never freed.
#[no_mangle]
pub extern "C" fn nexus_update_signature_url() -> *const c_char {
    c"https://github.com/Un1u6ky/nexus/releases/latest/download/latest.json.sig".as_ptr()
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_update_check(
    manifest: *const u8,
    manifest_len: usize,
    signature: *const u8,
    signature_len: usize,
    current_version: *const c_char,
    kind: *const c_char,
    out_json: *mut *mut c_char,
) -> NexusResult {
    guard(|| {
        let (Some(json), Some(sig)) = (bytes(manifest, manifest_len), bytes(signature, signature_len)) else {
            return update_fail(UpdateError::BadManifest);
        };
        let (Ok(current), Ok(kind)) = (c_str(current_version), c_str(kind)) else {
            return invalid("null argument");
        };
        if out_json.is_null() {
            return invalid("null argument");
        }
        match nexus_update::check(json, sig, current, kind) {
            Ok(offer) => {
                let text = serde_json::to_string(&offer).unwrap_or_default();
                *out_json = cstring(&text).into_raw();
                ok()
            }
            Err(err) => update_fail(err),
        }
    })
}

/// # Safety
///
/// Every pointer argument is NULL or valid for this call, as the crate documentation describes.
#[no_mangle]
pub unsafe extern "C" fn nexus_update_verify_file(
    manifest: *const u8,
    manifest_len: usize,
    signature: *const u8,
    signature_len: usize,
    name: *const c_char,
    path: *const c_char,
) -> NexusResult {
    guard(|| {
        let (Some(json), Some(sig)) = (bytes(manifest, manifest_len), bytes(signature, signature_len)) else {
            return update_fail(UpdateError::BadManifest);
        };
        let (Ok(name), Ok(path)) = (c_str(name), c_str(path)) else {
            return invalid("null argument");
        };
        match nexus_update::verify_file(json, sig, name, Path::new(path)) {
            Ok(()) => ok(),
            Err(err) => update_fail(err),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::{CStr, CString};

    #[test]
    fn unsigned_list_is_refused_with_a_plain_sentence() {
        let json = br#"{"format":1,"version":"9.9","files":[]}"#;
        let sig = [0u8; 64];
        let current = CString::new("1.0").unwrap();
        let kind = CString::new("macos-dmg").unwrap();
        let mut out = std::ptr::null_mut();
        let result = unsafe { nexus_update_check(json.as_ptr(), json.len(), sig.as_ptr(), sig.len(), current.as_ptr(), kind.as_ptr(), &mut out) };
        assert_eq!(result.status, NEXUS_PROTOCOL);
        let message = unsafe { CStr::from_ptr(result.message) }.to_str().unwrap().to_string();
        assert_eq!(message, "The update list is not signed by the Nexus release key.");
        unsafe { super::super::nexus_string_free(result.message) };
        assert!(out.is_null());
    }

    #[test]
    fn urls_point_at_the_latest_release() {
        let url = unsafe { CStr::from_ptr(nexus_update_manifest_url()) }.to_str().unwrap();
        assert_eq!(url, nexus_update::MANIFEST_URL);
        let sig = unsafe { CStr::from_ptr(nexus_update_signature_url()) }.to_str().unwrap();
        assert_eq!(sig, nexus_update::SIGNATURE_URL);
    }
}
