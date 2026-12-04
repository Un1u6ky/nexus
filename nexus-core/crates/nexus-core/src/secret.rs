use std::sync::{Arc, PoisonError, RwLock};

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
    *STORE.write().unwrap_or_else(PoisonError::into_inner) = store;
}

fn key_store() -> Option<Arc<dyn KeyStore>> {
    STORE.read().unwrap_or_else(PoisonError::into_inner).clone()
}

/// Seals with the app's store, or keeps the key in the file when there is none or it fails.
/// The blob is opened once before it is kept: a store that does not give the same key back would
/// otherwise lock the device out of its own identity at the next start.
#[allow(dead_code)]
fn seal_with(store: Option<&dyn KeyStore>, account: &str, key: &[u8]) -> Seal {
    if let Some(store) = store {
        if let Some(blob) = store.seal(account, key).filter(|blob| !blob.is_empty()) {
            if store.open(account, &blob).map(zeroize::Zeroizing::new).as_deref().map(Vec::as_slice) == Some(key) {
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
    *KEYCHAIN_GROUP.lock().unwrap_or_else(PoisonError::into_inner) = group.filter(|value| !value.trim().is_empty());
}

#[allow(dead_code)]
fn keychain_group() -> Option<String> {
    KEYCHAIN_GROUP.lock().unwrap_or_else(PoisonError::into_inner).clone()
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

/// Removes a device key from the keychain. For tests that made a device: each one used to leave its key behind,
/// and a developer's keychain held thousands of them.
#[doc(hidden)]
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

/// Removes a device key from the keychain for good, for Settings › Uninstall Nexus. A key that is not there is fine.
pub fn forget_keychain(account: &str) -> Result<(), NexusError> {
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    {
        return delete_keychain(account);
    }
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    {
        let _ = account;
        Ok(())
    }
}

/// The core's own tests keep device keys in memory, not in the developer's keychain. A test that checks the
/// keychain itself turns the real one on for its thread.
#[cfg(all(test, target_os = "macos"))]
mod test_keychain {
    use std::cell::Cell;
    use std::collections::HashMap;
    use std::sync::{Mutex, PoisonError};

    thread_local! {
        static REAL: Cell<bool> = const { Cell::new(false) };
    }

    static KEYS: Mutex<Option<HashMap<String, Vec<u8>>>> = Mutex::new(None);

    pub fn use_real(on: bool) {
        REAL.with(|real| real.set(on));
    }

    pub fn real() -> bool {
        REAL.with(Cell::get)
    }

    pub fn put(account: &str, key: &[u8]) {
        KEYS.lock().unwrap_or_else(PoisonError::into_inner).get_or_insert_with(HashMap::new).insert(account.to_string(), key.to_vec());
    }

    pub fn get(account: &str) -> Option<Vec<u8>> {
        KEYS.lock().unwrap_or_else(PoisonError::into_inner).as_ref()?.get(account).cloned()
    }

    pub fn remove(account: &str) {
        if let Some(keys) = KEYS.lock().unwrap_or_else(PoisonError::into_inner).as_mut() {
            keys.remove(account);
        }
    }
}

#[cfg(all(test, target_os = "macos"))]
pub(crate) use test_keychain::use_real as use_real_keychain;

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
    #[cfg(test)]
    if !test_keychain::real() {
        test_keychain::put(account, key);
        return Ok(());
    }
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
    #[cfg(test)]
    if !test_keychain::real() {
        return test_keychain::get(account).ok_or_else(|| NexusError::Io("the device key could not be read".into()));
    }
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

#[cfg(target_os = "macos")]
fn delete_keychain(account: &str) -> Result<(), NexusError> {
    #[cfg(test)]
    if !test_keychain::real() {
        test_keychain::remove(account);
        return Ok(());
    }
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

#[cfg(target_os = "ios")]
const SERVICE: &str = "Nexus.device-key";

/// The keychain calls the iPhone's move into the app group makes, kept apart so the order can be tested
/// without a phone: a test hands in a keychain that refuses or garbles a write.
#[cfg(any(target_os = "ios", test))]
trait GroupKeychain {
    /// Adds the key under `account` in `group`, or in the app's own group for `None`.
    fn put(&self, account: &str, key: &[u8], group: Option<&str>) -> Result<(), NexusError>;
    /// The key in `group`, or in any group the app can read for `None`.
    fn copy(&self, account: &str, group: Option<&str>) -> Result<Vec<u8>, NexusError>;
    /// Removes the copy in `group`.
    fn remove(&self, account: &str, group: &str);
    fn remove_other_groups(&self, account: &str, keep: &str);
    fn relax(&self, account: &str, group: Option<&str>);
}

/// Stores the device key in `group`. The key goes in, and is read back, before any older copy is removed: the copy
/// used to be deleted first, and a failed add then lost the key and every pairing. A copy that reads back different
/// is taken out again, so the next start does not prefer it to the good one.
#[cfg(any(target_os = "ios", test))]
fn store_in_group(keychain: &impl GroupKeychain, account: &str, key: &[u8], group: Option<&str>) -> Result<(), NexusError> {
    keychain.put(account, key, group)?;
    match keychain.copy(account, group) {
        Ok(stored) if stored.as_slice() == key => {}
        _ => {
            if let Some(group) = group {
                keychain.remove(account, group);
            }
            return Err(NexusError::Io("the device key could not be protected".into()));
        }
    }
    if let Some(group) = group {
        keychain.remove_other_groups(account, group);
    }
    Ok(())
}

/// The device key, from `group` first. A key from before the app group existed lives in the app's own group: it is
/// copied into `group`, and the old copy goes only after the new one reads back. When the move fails, the old copy
/// stays and is used.
#[cfg(any(target_os = "ios", test))]
fn read_from_group(keychain: &impl GroupKeychain, account: &str, group: Option<&str>) -> Result<Vec<u8>, NexusError> {
    if let Some(group) = group {
        if let Ok(key) = keychain.copy(account, Some(group)) {
            keychain.relax(account, Some(group));
            return Ok(key);
        }
    }
    let key = keychain.copy(account, None)?;
    if group.is_some() {
        let _ = store_in_group(keychain, account, &key, group);
    } else {
        keychain.relax(account, None);
    }
    Ok(key)
}

#[cfg(target_os = "ios")]
struct IosKeychain;

#[cfg(target_os = "ios")]
impl GroupKeychain for IosKeychain {
    fn put(&self, account: &str, key: &[u8], group: Option<&str>) -> Result<(), NexusError> {
        put_keychain(account, key, group)
    }

    fn copy(&self, account: &str, group: Option<&str>) -> Result<Vec<u8>, NexusError> {
        copy_keychain(account, group)
    }

    fn remove(&self, account: &str, group: &str) {
        if let Ok(item) = CfQuery::item(account, Some(group)).and_then(CfQuery::build) {
            let _ = unsafe { SecItemDelete(item.dict) };
        }
    }

    fn remove_other_groups(&self, account: &str, keep: &str) {
        remove_other_groups(account, keep)
    }

    fn relax(&self, account: &str, group: Option<&str>) {
        relax_keychain(account, group)
    }
}

/// Stores the device key in the app group the extensions share.
#[cfg(target_os = "ios")]
fn store_keychain(account: &str, key: &[u8]) -> Result<(), NexusError> {
    store_in_group(&IosKeychain, account, key, keychain_group().as_deref())
}

#[cfg(target_os = "ios")]
fn read_keychain(account: &str) -> Result<Vec<u8>, NexusError> {
    read_from_group(&IosKeychain, account, keychain_group().as_deref())
}

/// Adds the key, or replaces the one already under this account in `group`.
#[cfg(target_os = "ios")]
fn put_keychain(account: &str, key: &[u8], group: Option<&str>) -> Result<(), NexusError> {
    let item = CfQuery::item(account, group)?
        .with_data(unsafe { kSecValueData }, key)?
        .with(unsafe { kSecAttrAccessible }, unsafe { kSecAttrAccessibleAfterFirstUnlock })
        .build()?;
    let status = unsafe { SecItemAdd(item.dict, std::ptr::null_mut()) };
    if status == 0 {
        return Ok(());
    }
    if status != ERR_SEC_DUPLICATE_ITEM {
        return Err(NexusError::Io(format!("the device key could not be protected ({status})")));
    }
    let query = CfQuery::item(account, group)?.build()?;
    let change = CfQuery::empty()
        .with_data(unsafe { kSecValueData }, key)?
        .with(unsafe { kSecAttrAccessible }, unsafe { kSecAttrAccessibleAfterFirstUnlock })
        .build()?;
    let status = unsafe { SecItemUpdate(query.dict, change.dict) };
    if status != 0 {
        return Err(NexusError::Io(format!("the device key could not be protected ({status})")));
    }
    Ok(())
}

/// The key under this account, in `group` or in any group the app can read.
#[cfg(target_os = "ios")]
fn copy_keychain(account: &str, group: Option<&str>) -> Result<Vec<u8>, NexusError> {
    let query = CfQuery::item(account, group)?
        .with(unsafe { kSecReturnData }, unsafe { kCFBooleanTrue })
        .with(unsafe { kSecMatchLimit }, unsafe { kSecMatchLimitOne })
        .build()?;
    let mut result: *const std::ffi::c_void = std::ptr::null();
    let status = unsafe { SecItemCopyMatching(query.dict, &mut result) };
    if status != 0 || result.is_null() {
        return Err(NexusError::Io(format!("the device key could not be read ({status})")));
    }
    let length = unsafe { CFDataGetLength(result) };
    let pointer = unsafe { CFDataGetBytePtr(result) };
    let key = if pointer.is_null() || length <= 0 {
        None
    } else {
        Some(unsafe { std::slice::from_raw_parts(pointer, length as usize).to_vec() })
    };
    unsafe { CFRelease(result) };
    key.ok_or_else(|| NexusError::Io("the device key could not be read".into()))
}

/// Lets the key be read after the first unlock since the phone started. With the default it could be read only
/// while the phone is unlocked, and an app the system starts in the background on a locked phone (Bluetooth,
/// sound) could not open its own identity. The key still stays in the keychain's encrypted backups as before.
#[cfg(target_os = "ios")]
fn relax_keychain(account: &str, group: Option<&str>) {
    let Ok(query) = CfQuery::item(account, group).and_then(CfQuery::build) else { return };
    let Ok(change) = CfQuery::empty().with(unsafe { kSecAttrAccessible }, unsafe { kSecAttrAccessibleAfterFirstUnlock }).build() else {
        return;
    };
    let _ = unsafe { SecItemUpdate(query.dict, change.dict) };
}

/// Removes the copies of this account's key that are not in `keep`, now that `keep` holds it.
#[cfg(target_os = "ios")]
fn remove_other_groups(account: &str, keep: &str) {
    let Ok(query) = CfQuery::item(account, None).map(|query| {
        query
            .with(unsafe { kSecReturnAttributes }, unsafe { kCFBooleanTrue })
            .with(unsafe { kSecMatchLimit }, unsafe { kSecMatchLimitAll })
    }) else {
        return;
    };
    let Ok(query) = query.build() else { return };
    let mut result: *const std::ffi::c_void = std::ptr::null();
    let status = unsafe { SecItemCopyMatching(query.dict, &mut result) };
    if status != 0 || result.is_null() {
        return;
    }
    let mut others = Vec::new();
    let count = unsafe { CFArrayGetCount(result) };
    for index in 0..count {
        let attributes = unsafe { CFArrayGetValueAtIndex(result, index) };
        if attributes.is_null() {
            continue;
        }
        let group = unsafe { CFDictionaryGetValue(attributes, kSecAttrAccessGroup) };
        if let Some(group) = cf_text(group) {
            if group != keep {
                others.push(group);
            }
        }
    }
    unsafe { CFRelease(result) };
    for group in others {
        if let Ok(item) = CfQuery::item(account, Some(&group)).and_then(CfQuery::build) {
            let _ = unsafe { SecItemDelete(item.dict) };
        }
    }
}

#[cfg(target_os = "ios")]
fn delete_keychain(account: &str) -> Result<(), NexusError> {
    let item = CfQuery::item(account, None)?.build()?;
    let status = unsafe { SecItemDelete(item.dict) };
    if status != 0 && status != ERR_SEC_ITEM_NOT_FOUND {
        return Err(NexusError::Io(format!("the device key could not be removed ({status})")));
    }
    Ok(())
}

/// A keychain query or attribute set being put together. The strings and data it made are released with it.
#[cfg(target_os = "ios")]
struct CfQuery {
    keys: Vec<*const std::ffi::c_void>,
    values: Vec<*const std::ffi::c_void>,
    owned: Vec<*const std::ffi::c_void>,
}

#[cfg(target_os = "ios")]
impl CfQuery {
    fn empty() -> Self {
        Self { keys: Vec::new(), values: Vec::new(), owned: Vec::new() }
    }

    /// The device key's generic password under `account`, in `group` when one is given.
    fn item(account: &str, group: Option<&str>) -> Result<Self, NexusError> {
        let mut query = Self::empty().with(unsafe { kSecClass }, unsafe { kSecClassGenericPassword });
        query = query.with_string(unsafe { kSecAttrService }, SERVICE)?.with_string(unsafe { kSecAttrAccount }, account)?;
        if let Some(group) = group {
            query = query.with_string(unsafe { kSecAttrAccessGroup }, group)?;
        }
        Ok(query)
    }

    fn with(mut self, key: *const std::ffi::c_void, value: *const std::ffi::c_void) -> Self {
        self.keys.push(key);
        self.values.push(value);
        self
    }

    fn with_string(mut self, key: *const std::ffi::c_void, text: &str) -> Result<Self, NexusError> {
        let value = cf_string(text)?;
        self.owned.push(value);
        Ok(self.with(key, value))
    }

    fn with_data(mut self, key: *const std::ffi::c_void, bytes: &[u8]) -> Result<Self, NexusError> {
        let value = unsafe { CFDataCreate(std::ptr::null(), bytes.as_ptr(), bytes.len() as isize) };
        if value.is_null() {
            return Err(NexusError::Io("the device key could not be protected".into()));
        }
        self.owned.push(value);
        Ok(self.with(key, value))
    }

    fn build(self) -> Result<CfDict, NexusError> {
        let dict = unsafe {
            CFDictionaryCreate(
                std::ptr::null(),
                self.keys.as_ptr(),
                self.values.as_ptr(),
                self.keys.len() as isize,
                &kCFTypeDictionaryKeyCallBacks,
                &kCFTypeDictionaryValueCallBacks,
            )
        };
        if dict.is_null() {
            return Err(NexusError::Io("the device key could not be protected".into()));
        }
        Ok(CfDict { dict, _parts: self })
    }
}

#[cfg(target_os = "ios")]
impl Drop for CfQuery {
    fn drop(&mut self) {
        for item in &self.owned {
            if !item.is_null() {
                unsafe { CFRelease(*item) };
            }
        }
    }
}

/// A finished dictionary. It holds its parts so they are released after it.
#[cfg(target_os = "ios")]
struct CfDict {
    dict: *const std::ffi::c_void,
    _parts: CfQuery,
}

#[cfg(target_os = "ios")]
impl Drop for CfDict {
    fn drop(&mut self) {
        if !self.dict.is_null() {
            unsafe { CFRelease(self.dict) };
        }
    }
}

#[cfg(target_os = "ios")]
fn cf_string(text: &str) -> Result<*const std::ffi::c_void, NexusError> {
    let string = unsafe { CFStringCreateWithBytes(std::ptr::null(), text.as_ptr(), text.len() as isize, 0x0800_0100, 0) };
    if string.is_null() {
        return Err(NexusError::Io("the device key could not be protected".into()));
    }
    Ok(string)
}

/// The text of a CFString that someone else owns, or `None`.
#[cfg(target_os = "ios")]
fn cf_text(value: *const std::ffi::c_void) -> Option<String> {
    if value.is_null() {
        return None;
    }
    let mut buffer = [0 as std::ffi::c_char; 512];
    let ok = unsafe { CFStringGetCString(value, buffer.as_mut_ptr(), buffer.len() as isize, 0x0800_0100) };
    if ok == 0 {
        return None;
    }
    unsafe { std::ffi::CStr::from_ptr(buffer.as_ptr()) }.to_str().ok().map(str::to_string)
}

#[cfg(target_os = "ios")]
const ERR_SEC_ITEM_NOT_FOUND: i32 = -25300;

#[cfg(target_os = "ios")]
const ERR_SEC_DUPLICATE_ITEM: i32 = -25299;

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
    static kSecAttrAccessible: *const std::ffi::c_void;
    static kSecAttrAccessibleAfterFirstUnlock: *const std::ffi::c_void;
    static kSecValueData: *const std::ffi::c_void;
    static kSecReturnData: *const std::ffi::c_void;
    static kSecReturnAttributes: *const std::ffi::c_void;
    static kSecMatchLimit: *const std::ffi::c_void;
    static kSecMatchLimitOne: *const std::ffi::c_void;
    static kSecMatchLimitAll: *const std::ffi::c_void;
    fn SecItemAdd(attributes: *const std::ffi::c_void, result: *mut *const std::ffi::c_void) -> i32;
    fn SecItemCopyMatching(query: *const std::ffi::c_void, result: *mut *const std::ffi::c_void) -> i32;
    fn SecItemUpdate(query: *const std::ffi::c_void, attributes: *const std::ffi::c_void) -> i32;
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
    fn CFStringGetCString(string: *const std::ffi::c_void, buffer: *mut std::ffi::c_char, size: isize, encoding: u32) -> u8;
    fn CFDataCreate(allocator: *const std::ffi::c_void, bytes: *const u8, length: isize) -> *const std::ffi::c_void;
    fn CFDataGetBytePtr(data: *const std::ffi::c_void) -> *const u8;
    fn CFDataGetLength(data: *const std::ffi::c_void) -> isize;
    fn CFArrayGetCount(array: *const std::ffi::c_void) -> isize;
    fn CFArrayGetValueAtIndex(array: *const std::ffi::c_void, index: isize) -> *const std::ffi::c_void;
    fn CFDictionaryGetValue(dict: *const std::ffi::c_void, key: *const std::ffi::c_void) -> *const std::ffi::c_void;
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

    /// A keychain in memory, as the iPhone's: copies by access group, `None` being the app's own group. It can
    /// refuse a write into the app group or keep different bytes than it was given.
    #[derive(Default)]
    struct Groups {
        items: std::cell::RefCell<Vec<(String, String, Vec<u8>)>>,
        refuse: bool,
        garble: bool,
    }

    const OWN: &str = "own";

    impl Groups {
        fn holds(&self, group: &str) -> Option<Vec<u8>> {
            self.items.borrow().iter().find(|(g, _, _)| g == group).map(|(_, _, key)| key.clone())
        }
    }

    impl GroupKeychain for Groups {
        fn put(&self, account: &str, key: &[u8], group: Option<&str>) -> Result<(), NexusError> {
            let group = group.unwrap_or(OWN);
            if group != OWN && self.refuse {
                return Err(NexusError::Io("missing entitlement (-34018)".into()));
            }
            let key = if group != OWN && self.garble { key.iter().map(|byte| byte ^ 1).collect() } else { key.to_vec() };
            let mut items = self.items.borrow_mut();
            items.retain(|(g, a, _)| !(g == group && a == account));
            items.push((group.to_string(), account.to_string(), key));
            Ok(())
        }

        fn copy(&self, account: &str, group: Option<&str>) -> Result<Vec<u8>, NexusError> {
            self.items
                .borrow()
                .iter()
                .find(|(g, a, _)| a == account && group.is_none_or(|group| g == group))
                .map(|(_, _, key)| key.clone())
                .ok_or_else(|| NexusError::Io("not found".into()))
        }

        fn remove(&self, account: &str, group: &str) {
            self.items.borrow_mut().retain(|(g, a, _)| !(g == group && a == account));
        }

        fn remove_other_groups(&self, account: &str, keep: &str) {
            self.items.borrow_mut().retain(|(g, a, _)| g == keep || a != account);
        }

        fn relax(&self, _account: &str, _group: Option<&str>) {}
    }

    fn old_key_only(refuse: bool, garble: bool) -> Groups {
        let keychain = Groups { refuse, garble, ..Groups::default() };
        keychain.put("device", b"old pkcs8 key", None).unwrap();
        keychain
    }

    #[test]
    fn a_key_moves_into_the_app_group_and_the_old_copy_goes_after() {
        let keychain = old_key_only(false, false);
        assert_eq!(read_from_group(&keychain, "device", Some("group.nexus")).unwrap(), b"old pkcs8 key");
        assert_eq!(keychain.holds("group.nexus").as_deref(), Some(&b"old pkcs8 key"[..]));
        assert_eq!(keychain.holds(OWN), None, "the old copy goes once the new one reads back");
        assert_eq!(read_from_group(&keychain, "device", Some("group.nexus")).unwrap(), b"old pkcs8 key");
    }

    #[test]
    fn a_refused_move_into_the_app_group_keeps_the_key() {
        // A build without the App Group entitlement (a free Apple ID, a sideloaded .ipa) cannot write there.
        let keychain = old_key_only(true, false);
        for _ in 0..3 {
            assert_eq!(read_from_group(&keychain, "device", Some("group.nexus")).unwrap(), b"old pkcs8 key");
        }
        assert_eq!(keychain.holds(OWN).as_deref(), Some(&b"old pkcs8 key"[..]));
        assert_eq!(keychain.holds("group.nexus"), None);
    }

    #[test]
    fn a_move_that_reads_back_different_keeps_the_good_key() {
        let keychain = old_key_only(false, true);
        assert_eq!(read_from_group(&keychain, "device", Some("group.nexus")).unwrap(), b"old pkcs8 key");
        assert_eq!(keychain.holds(OWN).as_deref(), Some(&b"old pkcs8 key"[..]), "the good copy stays");
        assert_eq!(keychain.holds("group.nexus"), None, "the garbled copy is taken out");
        // The next start reads the good key again, not a garbled copy left in the group.
        assert_eq!(read_from_group(&keychain, "device", Some("group.nexus")).unwrap(), b"old pkcs8 key");
    }

    #[test]
    fn a_new_key_that_cannot_be_stored_is_an_error_and_leaves_the_old_one() {
        let keychain = old_key_only(true, false);
        assert!(store_in_group(&keychain, "device", b"new key", Some("group.nexus")).is_err());
        assert_eq!(keychain.holds(OWN).as_deref(), Some(&b"old pkcs8 key"[..]));
        let keychain = Groups::default();
        store_in_group(&keychain, "device", b"new key", None).unwrap();
        assert_eq!(read_from_group(&keychain, "device", None).unwrap(), b"new key");
    }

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
