//! remotedisplay: secrets kept outside the configuration files (decision 0044).
//!
//! An app installs a store once, before it reads any configuration: the host engine keeps its
//! permanent password (the stored hash, which works like the password) there, the controller
//! the passwords it remembers. Without one (tests, other platforms, other builds) everything
//! stays in the files, as upstream keeps it. On macOS the store is the login Keychain, where
//! another program reading an item brings up a macOS prompt instead of a silent file read.

use super::{base64, log};
use std::{
    collections::BTreeMap,
    sync::{Mutex, OnceLock},
};

pub struct SecretStore {
    /// This process owns the host's permanent password: it reads and writes it here.
    pub host_password: bool,
    /// This process keeps the passwords it remembers for other machines here.
    pub saved_passwords: bool,
    /// The value of an item, None when there is none.
    pub get: fn(account: &str) -> Result<Option<Vec<u8>>, String>,
    /// Creates or replaces an item.
    pub set: fn(account: &str, value: &[u8]) -> Result<(), String>,
    /// Removes an item; no item is no error.
    pub delete: fn(account: &str) -> Result<(), String>,
}

static STORE: OnceLock<SecretStore> = OnceLock::new();

/// Installs the store; false when one was installed already (the first one stays).
pub fn install(store: SecretStore) -> bool {
    STORE.set(store).is_ok()
}

/// The host password's account in the store (the Keychain item's account on macOS).
pub const HOST_PASSWORD_ACCOUNT: &str = "permanent-password";
const SAVED_PASSWORDS: &str = "saved-passwords";

fn host_store() -> Option<&'static SecretStore> {
    STORE.get().filter(|s| s.host_password)
}

fn saved_store() -> Option<&'static SecretStore> {
    STORE.get().filter(|s| s.saved_passwords)
}

pub(super) fn owns_host_password() -> bool {
    host_store().is_some()
}

pub(super) fn keeps_saved_passwords() -> bool {
    saved_store().is_some()
}

/// What the store holds for the host's password, as this process last read or wrote it; None
/// before the first read, and after a read or write failed (the file keeps it then).
static HOST_KNOWN: Mutex<Option<String>> = Mutex::new(None);

/// At load: the store's password replaces the file's. Returns whether the file must be written
/// again without it. A password found only in the file (from before paq.2) moves to the store.
pub(super) fn load_host_password(file_value: &mut String, file_name: &str) -> bool {
    let Some(store) = host_store() else {
        return false;
    };
    load_host_password_with(store, &mut HOST_KNOWN.lock().unwrap(), file_value, file_name)
}

fn load_host_password_with(
    store: &SecretStore,
    known: &mut Option<String>,
    file_value: &mut String,
    file_name: &str,
) -> bool {
    match (store.get)(HOST_PASSWORD_ACCOUNT) {
        Ok(Some(bytes)) => {
            let kept = String::from_utf8(bytes).unwrap_or_default();
            let file_had = !file_value.is_empty();
            if file_had && *file_value != kept {
                log::warn!(
                    "A permanent password in {file_name} was ignored and removed: the login \
                     Keychain holds this Mac's password"
                );
            }
            *file_value = kept.clone();
            *known = Some(kept);
            file_had
        }
        Ok(None) => {
            if file_value.is_empty() {
                *known = Some(String::new());
                return false;
            }
            match (store.set)(HOST_PASSWORD_ACCOUNT, file_value.as_bytes()) {
                Ok(()) => {
                    log::info!("Moved the permanent password from {file_name} into the login Keychain");
                    *known = Some(file_value.clone());
                    true
                }
                Err(err) => {
                    log::error!("Couldn't move the permanent password into the login Keychain: {err}; it stays in {file_name}");
                    *known = None;
                    false
                }
            }
        }
        Err(err) => {
            log::error!("The login Keychain didn't give the permanent password: {err}");
            *known = None;
            false
        }
    }
}

/// At store: puts `value` in the store when it changed, then clears it for the file. When the
/// store can't be read or written, the file keeps the value, as without a store.
pub(super) fn store_host_password(value: &mut String) {
    let Some(store) = host_store() else {
        return;
    };
    store_host_password_with(store, &mut HOST_KNOWN.lock().unwrap(), value)
}

fn store_host_password_with(store: &SecretStore, known: &mut Option<String>, value: &mut String) {
    let Some(current) = known.as_ref() else {
        return;
    };
    if current != value {
        let result = if value.is_empty() {
            (store.delete)(HOST_PASSWORD_ACCOUNT)
        } else {
            (store.set)(HOST_PASSWORD_ACCOUNT, value.as_bytes())
        };
        if let Err(err) = result {
            log::error!("Couldn't keep the permanent password in the login Keychain: {err}; it goes in the file");
            // So the next load doesn't prefer an older value there over the file's.
            if let Err(err) = (store.delete)(HOST_PASSWORD_ACCOUNT) {
                log::error!("Couldn't remove the old permanent password from the login Keychain: {err}");
            }
            *known = None;
            return;
        }
        *known = Some(value.clone());
    }
    value.clear();
}

/// The controller's remembered passwords: one item holding every one of them, as JSON
/// {id: base64}, read once per process (one macOS prompt at most when the app isn't on the
/// item's access list, not one per machine). None until read, and after a failed read.
static SAVED: Mutex<Option<BTreeMap<String, String>>> = Mutex::new(None);

fn with_saved<R>(f: impl FnOnce(&mut BTreeMap<String, String>) -> R) -> Result<(R, bool), String> {
    let store = saved_store().ok_or_else(|| "no store".to_owned())?;
    with_saved_in(store, &mut SAVED.lock().unwrap(), f)
}

fn with_saved_in<R>(
    store: &SecretStore,
    saved: &mut Option<BTreeMap<String, String>>,
    f: impl FnOnce(&mut BTreeMap<String, String>) -> R,
) -> Result<(R, bool), String> {
    if saved.is_none() {
        let map = match (store.get)(SAVED_PASSWORDS)? {
            Some(bytes) => serde_json::from_slice::<BTreeMap<String, String>>(&bytes)
                .map_err(|err| format!("unreadable saved passwords: {err}"))?,
            None => BTreeMap::new(),
        };
        *saved = Some(map);
    }
    let map = saved.as_mut().unwrap();
    let before = map.clone();
    let result = f(map);
    let changed = *map != before;
    if changed {
        let json = serde_json::to_vec(&*map).map_err(|err| err.to_string())?;
        if let Err(err) = (store.set)(SAVED_PASSWORDS, &json) {
            *map = before;
            return Err(err);
        }
    }
    Ok((result, changed))
}

/// The password remembered for `id`, empty when there is none or the store can't be read.
pub(super) fn saved_password(id: &str) -> Vec<u8> {
    match with_saved(|map| map.get(id).cloned()) {
        Ok((Some(b64), _)) => base64::decode(&b64, base64::Variant::Original).unwrap_or_default(),
        Ok((None, _)) => Vec::new(),
        Err(err) => {
            crate::throttled_log!(
                std::time::Duration::from_secs(60),
                error,
                "The login Keychain didn't give the saved passwords: {err}"
            );
            Vec::new()
        }
    }
}

/// Remembers `password` for `id` (an empty one forgets it). False when the store refused: the
/// caller keeps it in the file then, as without a store.
pub(super) fn save_password(id: &str, password: &[u8]) -> bool {
    let result = with_saved(|map| {
        if password.is_empty() {
            map.remove(id);
        } else {
            map.insert(
                id.to_owned(),
                base64::encode(password, base64::Variant::Original),
            );
        }
    });
    match result {
        Ok(_) => true,
        Err(err) => {
            log::error!("Couldn't keep the saved password for {id} in the login Keychain: {err}");
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // A store in memory: one per test, so the tests can run side by side.
    thread_local! {
        static ITEMS: std::cell::RefCell<BTreeMap<String, Vec<u8>>> = Default::default();
        static BROKEN: std::cell::Cell<bool> = Default::default();
    }

    fn get(account: &str) -> Result<Option<Vec<u8>>, String> {
        if BROKEN.with(|b| b.get()) {
            return Err("locked".to_owned());
        }
        Ok(ITEMS.with(|items| items.borrow().get(account).cloned()))
    }
    fn set(account: &str, value: &[u8]) -> Result<(), String> {
        if BROKEN.with(|b| b.get()) {
            return Err("locked".to_owned());
        }
        ITEMS.with(|items| items.borrow_mut().insert(account.to_owned(), value.to_vec()));
        Ok(())
    }
    fn delete(account: &str) -> Result<(), String> {
        if BROKEN.with(|b| b.get()) {
            return Err("locked".to_owned());
        }
        ITEMS.with(|items| items.borrow_mut().remove(account));
        Ok(())
    }
    const STORE: SecretStore = SecretStore {
        host_password: true,
        saved_passwords: true,
        get,
        set,
        delete,
    };
    fn item(account: &str) -> Option<Vec<u8>> {
        ITEMS.with(|items| items.borrow().get(account).cloned())
    }

    #[test]
    fn a_password_in_the_file_moves_to_the_store_and_leaves_the_file() {
        let mut known = None;
        let mut file = "stored-hash".to_owned();
        assert!(load_host_password_with(&STORE, &mut known, &mut file, "f"));
        assert_eq!(file, "stored-hash");
        assert_eq!(item(HOST_PASSWORD_ACCOUNT).as_deref(), Some(&b"stored-hash"[..]));
        store_host_password_with(&STORE, &mut known, &mut file);
        assert!(file.is_empty(), "the file gets no password");
    }

    #[test]
    fn the_store_wins_over_a_password_written_into_the_file() {
        set(HOST_PASSWORD_ACCOUNT, b"owners-hash").unwrap();
        let mut known = None;
        let mut file = "someone-elses-hash".to_owned();
        assert!(load_host_password_with(&STORE, &mut known, &mut file, "f"));
        assert_eq!(file, "owners-hash");
        assert_eq!(item(HOST_PASSWORD_ACCOUNT).as_deref(), Some(&b"owners-hash"[..]));
    }

    #[test]
    fn a_change_goes_to_the_store_and_clearing_removes_the_item() {
        let mut known = None;
        let mut file = String::new();
        assert!(!load_host_password_with(&STORE, &mut known, &mut file, "f"));
        let mut value = "new-hash".to_owned();
        store_host_password_with(&STORE, &mut known, &mut value);
        assert!(value.is_empty());
        assert_eq!(item(HOST_PASSWORD_ACCOUNT).as_deref(), Some(&b"new-hash"[..]));
        let mut value = String::new();
        store_host_password_with(&STORE, &mut known, &mut value);
        assert_eq!(item(HOST_PASSWORD_ACCOUNT), None);
    }

    #[test]
    fn without_the_store_the_file_keeps_the_password() {
        BROKEN.with(|b| b.set(true));
        let mut known = None;
        let mut file = "stored-hash".to_owned();
        assert!(!load_host_password_with(&STORE, &mut known, &mut file, "f"));
        assert_eq!(file, "stored-hash");
        store_host_password_with(&STORE, &mut known, &mut file);
        assert_eq!(file, "stored-hash", "never written away from the file");
        BROKEN.with(|b| b.set(false));
    }

    #[test]
    fn saved_passwords_share_one_item() {
        let mut saved = None;
        with_saved_in(&STORE, &mut saved, |map| {
            map.insert("a".into(), "YQ==".into());
            map.insert("b".into(), "Yg==".into());
        })
        .unwrap();
        let json: BTreeMap<String, String> =
            serde_json::from_slice(&item(SAVED_PASSWORDS).unwrap()).unwrap();
        assert_eq!(json.len(), 2);
        let mut fresh = None;
        let (value, changed) =
            with_saved_in(&STORE, &mut fresh, |map| map.remove("a")).unwrap();
        assert_eq!(value.as_deref(), Some("YQ=="));
        assert!(changed);
        let json: BTreeMap<String, String> =
            serde_json::from_slice(&item(SAVED_PASSWORDS).unwrap()).unwrap();
        assert_eq!(json.keys().collect::<Vec<_>>(), ["b"]);
    }

    #[test]
    fn a_failed_read_writes_nothing() {
        set(SAVED_PASSWORDS, b"{\"a\":\"YQ==\"}").unwrap();
        BROKEN.with(|b| b.set(true));
        let mut saved = None;
        assert!(with_saved_in(&STORE, &mut saved, |map| map.clear()).is_err());
        BROKEN.with(|b| b.set(false));
        assert!(saved.is_none());
        assert_eq!(item(SAVED_PASSWORDS).as_deref(), Some(&b"{\"a\":\"YQ==\"}"[..]));
    }
}
