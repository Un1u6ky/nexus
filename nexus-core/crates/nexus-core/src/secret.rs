use crate::error::NexusError;

pub enum Seal {
    #[cfg(windows)]
    Protected(Vec<u8>),
    #[cfg(target_os = "macos")]
    Keychain,
    #[cfg(not(any(windows, target_os = "macos")))]
    Clear(Vec<u8>),
}

pub fn protects() -> bool {
    cfg!(any(windows, target_os = "macos"))
}

pub fn seal(account: &str, key: &[u8]) -> Result<Seal, NexusError> {
    #[cfg(windows)]
    {
        let _ = account;
        return protect(key).map(Seal::Protected);
    }
    #[cfg(target_os = "macos")]
    {
        store_keychain(account, key)?;
        return Ok(Seal::Keychain);
    }
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        let _ = account;
        Ok(Seal::Clear(key.to_vec()))
    }
}

pub fn open_protected(blob: &[u8]) -> Result<Vec<u8>, NexusError> {
    #[cfg(windows)]
    {
        return unprotect(blob);
    }
    #[cfg(not(windows))]
    {
        let _ = blob;
        Err(NexusError::Io("the device key belongs to another computer".into()))
    }
}

pub fn open_keychain(account: &str) -> Result<Vec<u8>, NexusError> {
    #[cfg(target_os = "macos")]
    {
        return read_keychain(account);
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = account;
        Err(NexusError::Io("the device key belongs to another computer".into()))
    }
}

#[cfg(test)]
pub fn discard(account: &str) {
    #[cfg(target_os = "macos")]
    {
        let _ = delete_keychain(account);
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = account;
    }
}

#[cfg(windows)]
fn protect(bytes: &[u8]) -> Result<Vec<u8>, NexusError> {
    use std::ptr;

    let input = DataBlob { cb_data: bytes.len() as u32, pb_data: bytes.as_ptr() as *mut u8 };
    let mut output = DataBlob { cb_data: 0, pb_data: ptr::null_mut() };
    let description: Vec<u16> = "Nexus device key\0".encode_utf16().collect();
    let ok = unsafe {
        CryptProtectData(
            &input,
            description.as_ptr(),
            ptr::null(),
            ptr::null_mut(),
            ptr::null_mut(),
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut output,
        )
    };
    if ok == 0 || output.pb_data.is_null() || output.cb_data == 0 {
        return Err(NexusError::Io(format!("the device key could not be protected ({})", unsafe { GetLastError() })));
    }
    let protected = unsafe { std::slice::from_raw_parts(output.pb_data, output.cb_data as usize).to_vec() };
    unsafe {
        LocalFree(output.pb_data as *mut _);
    }
    Ok(protected)
}

#[cfg(windows)]
fn unprotect(bytes: &[u8]) -> Result<Vec<u8>, NexusError> {
    use std::ptr;

    let input = DataBlob { cb_data: bytes.len() as u32, pb_data: bytes.as_ptr() as *mut u8 };
    let mut output = DataBlob { cb_data: 0, pb_data: ptr::null_mut() };
    let ok = unsafe {
        CryptUnprotectData(
            &input,
            ptr::null_mut(),
            ptr::null(),
            ptr::null_mut(),
            ptr::null_mut(),
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut output,
        )
    };
    if ok == 0 || output.pb_data.is_null() || output.cb_data == 0 {
        return Err(NexusError::Io(format!("the device key could not be read ({})", unsafe { GetLastError() })));
    }
    let key = unsafe { std::slice::from_raw_parts(output.pb_data, output.cb_data as usize).to_vec() };
    unsafe {
        LocalFree(output.pb_data as *mut _);
    }
    Ok(key)
}

#[cfg(windows)]
const CRYPTPROTECT_UI_FORBIDDEN: u32 = 0x1;

#[cfg(windows)]
#[repr(C)]
struct DataBlob {
    cb_data: u32,
    pb_data: *mut u8,
}

#[cfg(windows)]
#[link(name = "crypt32")]
extern "system" {
    fn CryptProtectData(
        data_in: *const DataBlob,
        description: *const u16,
        entropy: *const DataBlob,
        reserved: *mut std::ffi::c_void,
        prompt: *mut std::ffi::c_void,
        flags: u32,
        data_out: *mut DataBlob,
    ) -> i32;
    fn CryptUnprotectData(
        data_in: *const DataBlob,
        description: *mut *mut u16,
        entropy: *const DataBlob,
        reserved: *mut std::ffi::c_void,
        prompt: *mut std::ffi::c_void,
        flags: u32,
        data_out: *mut DataBlob,
    ) -> i32;
}

#[cfg(windows)]
#[link(name = "kernel32")]
extern "system" {
    fn LocalFree(memory: *mut std::ffi::c_void) -> *mut std::ffi::c_void;
    fn GetLastError() -> u32;
}

#[cfg(target_os = "macos")]
const SERVICE: &[u8] = b"Nexus.device-key";

#[cfg(target_os = "macos")]
fn store_keychain(account: &str, key: &[u8]) -> Result<(), NexusError> {
    let account = account.as_bytes();
    let status = unsafe {
        SecKeychainAddGenericPassword(
            std::ptr::null_mut(),
            SERVICE.len() as u32,
            SERVICE.as_ptr(),
            account.len() as u32,
            account.as_ptr(),
            key.len() as u32,
            key.as_ptr(),
            std::ptr::null_mut(),
        )
    };
    if status == 0 {
        return Ok(());
    }
    if status != ERR_SEC_DUPLICATE_ITEM {
        return Err(NexusError::Io(format!("the device key could not be protected ({status})")));
    }
    let mut item = std::ptr::null_mut();
    let found = unsafe {
        SecKeychainFindGenericPassword(
            std::ptr::null_mut(),
            SERVICE.len() as u32,
            SERVICE.as_ptr(),
            account.len() as u32,
            account.as_ptr(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut item,
        )
    };
    if found != 0 || item.is_null() {
        return Err(NexusError::Io(format!("the device key could not be protected ({found})")));
    }
    let updated = unsafe { SecKeychainItemModifyAttributesAndData(item, std::ptr::null(), key.len() as u32, key.as_ptr()) };
    unsafe {
        CFRelease(item);
    }
    if updated != 0 {
        return Err(NexusError::Io(format!("the device key could not be protected ({updated})")));
    }
    Ok(())
}

#[cfg(target_os = "macos")]
fn read_keychain(account: &str) -> Result<Vec<u8>, NexusError> {
    let account = account.as_bytes();
    let mut length = 0u32;
    let mut data = std::ptr::null_mut();
    let status = unsafe {
        SecKeychainFindGenericPassword(
            std::ptr::null_mut(),
            SERVICE.len() as u32,
            SERVICE.as_ptr(),
            account.len() as u32,
            account.as_ptr(),
            &mut length,
            &mut data,
            std::ptr::null_mut(),
        )
    };
    if status != 0 || data.is_null() {
        return Err(NexusError::Io(format!("the device key could not be read ({status})")));
    }
    let key = unsafe { std::slice::from_raw_parts(data as *const u8, length as usize).to_vec() };
    unsafe {
        SecKeychainItemFreeContent(std::ptr::null_mut(), data);
    }
    Ok(key)
}

#[cfg(all(test, target_os = "macos"))]
fn delete_keychain(account: &str) -> Result<(), NexusError> {
    let account = account.as_bytes();
    let mut item = std::ptr::null_mut();
    let status = unsafe {
        SecKeychainFindGenericPassword(
            std::ptr::null_mut(),
            SERVICE.len() as u32,
            SERVICE.as_ptr(),
            account.len() as u32,
            account.as_ptr(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut item,
        )
    };
    if status != 0 || item.is_null() {
        return Ok(());
    }
    let deleted = unsafe { SecKeychainItemDelete(item) };
    if deleted != 0 {
        unsafe {
            CFRelease(item);
        }
        return Err(NexusError::Io(format!("the device key could not be removed ({deleted})")));
    }
    Ok(())
}

#[cfg(target_os = "macos")]
const ERR_SEC_DUPLICATE_ITEM: i32 = -25299;

#[cfg(target_os = "macos")]
#[link(name = "Security", kind = "framework")]
extern "C" {
    fn SecKeychainAddGenericPassword(
        keychain: *mut std::ffi::c_void,
        service_length: u32,
        service: *const u8,
        account_length: u32,
        account: *const u8,
        password_length: u32,
        password: *const u8,
        item: *mut *mut std::ffi::c_void,
    ) -> i32;
    fn SecKeychainFindGenericPassword(
        keychain: *mut std::ffi::c_void,
        service_length: u32,
        service: *const u8,
        account_length: u32,
        account: *const u8,
        password_length: *mut u32,
        password_data: *mut *mut std::ffi::c_void,
        item: *mut *mut std::ffi::c_void,
    ) -> i32;
    fn SecKeychainItemModifyAttributesAndData(
        item: *mut std::ffi::c_void,
        attributes: *const std::ffi::c_void,
        length: u32,
        data: *const u8,
    ) -> i32;
    fn SecKeychainItemFreeContent(attributes: *mut std::ffi::c_void, data: *mut std::ffi::c_void) -> i32;
    fn SecKeychainItemDelete(item: *mut std::ffi::c_void) -> i32;
}

#[cfg(target_os = "macos")]
#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(value: *mut std::ffi::c_void);
}
