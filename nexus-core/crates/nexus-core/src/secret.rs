use std::sync::{Arc, RwLock};

use crate::error::NexusError;

#[allow(dead_code)]
pub enum Seal {
    #[cfg(windows)]
    Protected(Vec<u8>),
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    Keychain,
    /// Sealed by the key store the app registered (Android Keystore, the Linux Secret Service).
    Store { name: String, blob: Vec<u8> },
    Clear(Vec<u8>),
}

/// A key store the app owns, for systems where Rust has no store of its own (Android, Linux).
/// `seal` returns a blob that only this store can open again; `open` returns the key. `None` is a failure.
pub trait KeyStore: Send + Sync {
    fn name(&self) -> &str;
    fn seal(&self, account: &str, key: &[u8]) -> Option<Vec<u8>>;
    fn open(&self, account: &str, blob: &[u8]) -> Option<Vec<u8>>;
}

static STORE: RwLock<Option<Arc<dyn KeyStore>>> = RwLock::new(None);

/// Registers the app's key store. Windows, Mac, and iPhone keep their own store and ignore it.
pub fn set_key_store(store: Option<Arc<dyn KeyStore>>) {
    *STORE.write().expect("key store") = store;
}

fn key_store() -> Option<Arc<dyn KeyStore>> {
    STORE.read().expect("key store").clone()
}

/// Seals with the app's store, or keeps the key in the file when there is none or it fails.
/// The blob is opened once before it is kept: a store that does not give the same key back would
/// otherwise lock the device out of its own identity at the next start.
#[allow(dead_code)]
fn seal_with(store: Option<&dyn KeyStore>, account: &str, key: &[u8]) -> Seal {
    if let Some(store) = store {
        if let Some(blob) = store.seal(account, key).filter(|blob| !blob.is_empty()) {
            if store.open(account, &blob).as_deref() == Some(key) {
                return Seal::Store { name: store.name().to_string(), blob };
            }
        }
    }
    Seal::Clear(key.to_vec())
}

fn open_with(store: Option<&dyn KeyStore>, name: &str, account: &str, blob: &[u8]) -> Result<Vec<u8>, NexusError> {
    match store {
        Some(store) if store.name() == name => store
            .open(account, blob)
            .filter(|key| !key.is_empty())
            .ok_or_else(|| NexusError::Io(format!("the device key could not be read from {name}"))),
        _ => Err(NexusError::Io(format!("the device key is kept in {name}, which is not open here"))),
    }
}

/// Opens a key sealed by the app's store under `name`.
pub fn open_store(name: &str, account: &str, blob: &[u8]) -> Result<Vec<u8>, NexusError> {
    open_with(key_store().as_deref(), name, account, blob)
}

/// The keychain access group the device key goes into on iPhone: the app group the app shares with its
/// extensions, so the broadcast extension that sends the phone's sound signs with the same device key.
/// Empty or unset keeps the app's own group. Elsewhere it does nothing.
static KEYCHAIN_GROUP: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

pub fn set_keychain_group(group: Option<String>) {
    *KEYCHAIN_GROUP.lock().expect("keychain group") = group.filter(|value| !value.trim().is_empty());
}

#[allow(dead_code)]
fn keychain_group() -> Option<String> {
    KEYCHAIN_GROUP.lock().expect("keychain group").clone()
}

pub fn protects() -> bool {
    cfg!(any(windows, target_os = "macos", target_os = "ios")) || key_store().is_some()
}

pub fn seal(account: &str, key: &[u8]) -> Result<Seal, NexusError> {
    #[cfg(windows)]
    {
        let _ = account;
        return protect(key).map(Seal::Protected);
    }
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        store_keychain(account, key)?;
        return Ok(Seal::Keychain);
    }
    #[cfg(not(any(windows, target_os = "macos", target_os = "ios")))]
    {
        Ok(seal_with(key_store().as_deref(), account, key))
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
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        return read_keychain(account);
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    {
        let _ = account;
        Err(NexusError::Io("the device key belongs to another computer".into()))
    }
}

#[cfg(test)]
pub fn discard(account: &str) {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        let _ = delete_keychain(account);
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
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
    #[cfg(test)]
    fn SecKeychainItemDelete(item: *mut std::ffi::c_void) -> i32;
}

#[cfg(target_os = "macos")]
#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(value: *mut std::ffi::c_void);
}

#[cfg(target_os = "ios")]
const SERVICE: &str = "Nexus.device-key";

#[cfg(target_os = "ios")]
fn store_keychain(account: &str, key: &[u8]) -> Result<(), NexusError> {
    let _ = delete_keychain(account);
    let owned = ios_dictionary(account, Some(key), false, keychain_group().as_deref())?;
    let status = unsafe { SecItemAdd(owned.dict, std::ptr::null_mut()) };
    owned.release();
    if status != 0 {
        return Err(NexusError::Io(format!("the device key could not be protected ({status})")));
    }
    Ok(())
}

#[cfg(target_os = "ios")]
fn read_keychain(account: &str) -> Result<Vec<u8>, NexusError> {
    let owned = ios_item(account, None)?;
    let mut result: *const std::ffi::c_void = std::ptr::null();
    let status = unsafe { SecItemCopyMatching(owned.dict, &mut result) };
    owned.release();
    if status != 0 || result.is_null() {
        return Err(NexusError::Io(format!("the device key could not be read ({status})")));
    }
    let length = unsafe { CFDataGetLength(result) };
    let pointer = unsafe { CFDataGetBytePtr(result) };
    if pointer.is_null() || length <= 0 {
        unsafe { CFRelease(result) };
        return Err(NexusError::Io("the device key could not be read".into()));
    }
    let key = unsafe { std::slice::from_raw_parts(pointer, length as usize).to_vec() };
    unsafe { CFRelease(result) };
    // A key from before the app group existed lives in the app's own group. Move it into the shared one.
    if let Some(group) = keychain_group() {
        if !ios_present_in(account, &group) {
            let _ = store_keychain(account, &key);
        }
    }
    Ok(key)
}

#[cfg(target_os = "ios")]
fn ios_present_in(account: &str, group: &str) -> bool {
    let Ok(owned) = ios_dictionary(account, None, false, Some(group)) else { return false };
    let status = unsafe { SecItemCopyMatching(owned.dict, std::ptr::null_mut()) };
    owned.release();
    status == 0
}

#[cfg(target_os = "ios")]
fn delete_keychain(account: &str) -> Result<(), NexusError> {
    let owned = ios_query(account)?;
    let status = unsafe { SecItemDelete(owned.dict) };
    owned.release();
    if status != 0 && status != ERR_SEC_ITEM_NOT_FOUND {
        return Err(NexusError::Io(format!("the device key could not be removed ({status})")));
    }
    Ok(())
}

#[cfg(target_os = "ios")]
struct IosItem {
    dict: *const std::ffi::c_void,
    owned: Vec<*const std::ffi::c_void>,
}

#[cfg(target_os = "ios")]
impl IosItem {
    fn release(&self) {
        unsafe {
            if !self.dict.is_null() {
                CFRelease(self.dict);
            }
            for item in &self.owned {
                if !item.is_null() {
                    CFRelease(*item);
                }
            }
        }
    }
}

#[cfg(target_os = "ios")]
fn ios_query(account: &str) -> Result<IosItem, NexusError> {
    ios_dictionary(account, None, false, None)
}

#[cfg(target_os = "ios")]
fn ios_item(account: &str, key: Option<&[u8]>) -> Result<IosItem, NexusError> {
    ios_dictionary(account, key, key.is_none(), None)
}

#[cfg(target_os = "ios")]
fn ios_dictionary(account: &str, key: Option<&[u8]>, returning: bool, group: Option<&str>) -> Result<IosItem, NexusError> {
    let service = cf_string(SERVICE)?;
    let account = cf_string(account)?;
    let mut keys = vec![
        unsafe { kSecClass as *const std::ffi::c_void },
        unsafe { kSecAttrService as *const std::ffi::c_void },
        unsafe { kSecAttrAccount as *const std::ffi::c_void },
    ];
    let mut values = vec![
        unsafe { kSecClassGenericPassword as *const std::ffi::c_void },
        service,
        account,
    ];
    let mut owned = vec![service, account];
    if let Some(group) = group {
        let group = match cf_string(group) {
            Ok(group) => group,
            Err(err) => {
                IosItem { dict: std::ptr::null(), owned }.release();
                return Err(err);
            }
        };
        keys.push(unsafe { kSecAttrAccessGroup as *const std::ffi::c_void });
        values.push(group);
        owned.push(group);
    }
    if let Some(key) = key {
        let data = unsafe { CFDataCreate(std::ptr::null(), key.as_ptr(), key.len() as isize) };
        if data.is_null() {
            IosItem { dict: std::ptr::null(), owned }.release();
            return Err(NexusError::Io("the device key could not be protected".into()));
        }
        keys.push(unsafe { kSecValueData as *const std::ffi::c_void });
        values.push(data);
        owned.push(data);
    }
    if returning {
        keys.push(unsafe { kSecReturnData as *const std::ffi::c_void });
        values.push(unsafe { kCFBooleanTrue });
        keys.push(unsafe { kSecMatchLimit as *const std::ffi::c_void });
        values.push(unsafe { kSecMatchLimitOne as *const std::ffi::c_void });
    }
    let dict = unsafe {
        CFDictionaryCreate(
            std::ptr::null(),
            keys.as_ptr(),
            values.as_ptr(),
            keys.len() as isize,
            &kCFTypeDictionaryKeyCallBacks,
            &kCFTypeDictionaryValueCallBacks,
        )
    };
    if dict.is_null() {
        IosItem { dict: std::ptr::null(), owned }.release();
        return Err(NexusError::Io("the device key could not be protected".into()));
    }
    Ok(IosItem { dict, owned })
}

#[cfg(target_os = "ios")]
fn cf_string(text: &str) -> Result<*const std::ffi::c_void, NexusError> {
    let string = unsafe { CFStringCreateWithBytes(std::ptr::null(), text.as_ptr(), text.len() as isize, 0x0800_0100, 0) };
    if string.is_null() {
        return Err(NexusError::Io("the device key could not be protected".into()));
    }
    Ok(string)
}

#[cfg(target_os = "ios")]
const ERR_SEC_ITEM_NOT_FOUND: i32 = -25300;

#[cfg(target_os = "ios")]
#[repr(C)]
struct CFDictionaryKeyCallBacks {
    version: isize,
    retain: *const std::ffi::c_void,
    release: *const std::ffi::c_void,
    copy_description: *const std::ffi::c_void,
    equal: *const std::ffi::c_void,
    hash: *const std::ffi::c_void,
}

#[cfg(target_os = "ios")]
#[repr(C)]
struct CFDictionaryValueCallBacks {
    version: isize,
    retain: *const std::ffi::c_void,
    release: *const std::ffi::c_void,
    copy_description: *const std::ffi::c_void,
    equal: *const std::ffi::c_void,
}

#[cfg(target_os = "ios")]
#[link(name = "Security", kind = "framework")]
extern "C" {
    static kSecClass: *const std::ffi::c_void;
    static kSecClassGenericPassword: *const std::ffi::c_void;
    static kSecAttrService: *const std::ffi::c_void;
    static kSecAttrAccount: *const std::ffi::c_void;
    static kSecAttrAccessGroup: *const std::ffi::c_void;
    static kSecValueData: *const std::ffi::c_void;
    static kSecReturnData: *const std::ffi::c_void;
    static kSecMatchLimit: *const std::ffi::c_void;
    static kSecMatchLimitOne: *const std::ffi::c_void;
    fn SecItemAdd(attributes: *const std::ffi::c_void, result: *mut *const std::ffi::c_void) -> i32;
    fn SecItemCopyMatching(query: *const std::ffi::c_void, result: *mut *const std::ffi::c_void) -> i32;
    fn SecItemDelete(query: *const std::ffi::c_void) -> i32;
}

#[cfg(target_os = "ios")]
#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    static kCFTypeDictionaryKeyCallBacks: CFDictionaryKeyCallBacks;
    static kCFTypeDictionaryValueCallBacks: CFDictionaryValueCallBacks;
    static kCFBooleanTrue: *const std::ffi::c_void;
    fn CFStringCreateWithBytes(
        allocator: *const std::ffi::c_void,
        bytes: *const u8,
        num_bytes: isize,
        encoding: u32,
        is_external: u8,
    ) -> *const std::ffi::c_void;
    fn CFDataCreate(allocator: *const std::ffi::c_void, bytes: *const u8, length: isize) -> *const std::ffi::c_void;
    fn CFDataGetBytePtr(data: *const std::ffi::c_void) -> *const u8;
    fn CFDataGetLength(data: *const std::ffi::c_void) -> isize;
    fn CFDictionaryCreate(
        allocator: *const std::ffi::c_void,
        keys: *const *const std::ffi::c_void,
        values: *const *const std::ffi::c_void,
        num_values: isize,
        key_callbacks: *const CFDictionaryKeyCallBacks,
        value_callbacks: *const CFDictionaryValueCallBacks,
    ) -> *const std::ffi::c_void;
    fn CFRelease(value: *const std::ffi::c_void);
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Mask(&'static str, bool);

    impl KeyStore for Mask {
        fn name(&self) -> &str {
            self.0
        }
        fn seal(&self, account: &str, key: &[u8]) -> Option<Vec<u8>> {
            self.1.then(|| key.iter().zip(account.bytes().cycle()).map(|(k, a)| k ^ a ^ 0x5a).collect())
        }
        fn open(&self, account: &str, blob: &[u8]) -> Option<Vec<u8>> {
            self.seal(account, blob)
        }
    }

    #[test]
    fn a_registered_store_seals_and_opens_the_key() {
        let store = Mask("test-store", true);
        let key = b"device key bytes".to_vec();
        let Seal::Store { name, blob } = seal_with(Some(&store), "id", &key) else { panic!("not sealed") };
        assert_eq!(name, "test-store");
        assert_ne!(blob, key);
        assert_eq!(open_with(Some(&store), &name, "id", &blob).unwrap(), key);
    }

    #[test]
    fn a_failing_or_missing_store_keeps_the_key_in_the_file() {
        let key = b"device key bytes".to_vec();
        assert!(matches!(seal_with(Some(&Mask("test-store", false)), "id", &key), Seal::Clear(bytes) if bytes == key));
        assert!(matches!(seal_with(None, "id", &key), Seal::Clear(bytes) if bytes == key));
    }

    /// The store the Android app first registered: its open sealed again instead of opening.
    struct SealsTwice;

    impl KeyStore for SealsTwice {
        fn name(&self) -> &str {
            "test-store"
        }
        fn seal(&self, account: &str, key: &[u8]) -> Option<Vec<u8>> {
            Mask("test-store", true).seal(account, key).map(|mut blob| {
                blob.push(0);
                blob
            })
        }
        fn open(&self, account: &str, blob: &[u8]) -> Option<Vec<u8>> {
            self.seal(account, blob)
        }
    }

    #[test]
    fn a_store_that_does_not_give_the_key_back_keeps_the_key_in_the_file() {
        let key = b"device key bytes".to_vec();
        assert!(matches!(seal_with(Some(&SealsTwice), "id", &key), Seal::Clear(bytes) if bytes == key));
    }

    #[test]
    fn a_key_from_another_store_is_not_opened() {
        assert!(open_with(None, "test-store", "id", b"blob").is_err());
        assert!(open_with(Some(&Mask("other", true)), "test-store", "id", b"blob").is_err());
        assert!(open_with(Some(&Mask("test-store", false)), "test-store", "id", b"blob").is_err());
    }
}
