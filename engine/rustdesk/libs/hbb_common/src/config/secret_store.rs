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
/// The host's two-factor login key (decision 0048): only ever in the store.
pub const HOST_TWO_FACTOR_ACCOUNT: &str = "two-factor";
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

/// Whether this process keeps the host's secrets in the store (`rdmcd --server`).
pub fn keeps_host_secrets() -> bool {
    owns_host_password()
}

/// One of the host's other items (decision 0048), read directly: None when there is none.
pub fn host_secret(account: &str) -> Result<Option<Vec<u8>>, String> {
    (host_store().ok_or_else(|| "no store".to_owned())?.get)(account)
}

pub fn set_host_secret(account: &str, value: &[u8]) -> Result<(), String> {
    (host_store().ok_or_else(|| "no store".to_owned())?.set)(account, value)
}

pub fn delete_host_secret(account: &str) -> Result<(), String> {
    (host_store().ok_or_else(|| "no store".to_owned())?.delete)(account)
}

/// What this process knows of the store's host password.
#[derive(Default)]
struct HostKnown {
    /// What the store holds, as this process last read or wrote it; None before the first
    /// read, and after a read or write failed (the file keeps the password then).
    value: Option<String>,
    /// After such a failure: the password in use then, so a change made later in this run
    /// (through the engine's owner-checked route) is told apart from it.
    unsaved: Option<String>,
}

static HOST_KNOWN: Mutex<HostKnown> = Mutex::new(HostKnown {
    value: None,
    unsaved: None,
});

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
    known: &mut HostKnown,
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
            known.value = Some(kept);
            file_had
        }
        Ok(None) => {
            if file_value.is_empty() {
                known.value = Some(String::new());
                return false;
            }
            match (store.set)(HOST_PASSWORD_ACCOUNT, file_value.as_bytes()) {
                Ok(()) => {
                    log::info!("Moved the permanent password from {file_name} into the login Keychain");
                    known.value = Some(file_value.clone());
                    true
                }
                Err(err) => {
                    log::error!("Couldn't move the permanent password into the login Keychain: {err}; it stays in {file_name}");
                    known.value = None;
                    known.unsaved = Some(file_value.clone());
                    false
                }
            }
        }
        Err(err) => {
            log::error!("The login Keychain didn't give the permanent password: {err}");
            known.value = None;
            known.unsaved = Some(file_value.clone());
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

fn store_host_password_with(store: &SecretStore, known: &mut HostKnown, value: &mut String) {
    let Some(current) = known.value.as_ref() else {
        replace_unread_host_password(store, known, value);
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
            known.value = None;
            known.unsaved = Some(value.clone());
            return;
        }
        known.value = Some(value.clone());
    }
    value.clear();
}

/// The store couldn't be read or written earlier in this run (the owner denied macOS's
/// question after an ad hoc build, or the keychain was locked), so the file holds the password.
/// A password changed since then replaces whatever the store holds, or an older one there would
/// come back at the next start. Removing an item needs no access to it, and the new item is
/// this build's own. Unchanged, nothing is written.
fn replace_unread_host_password(store: &SecretStore, known: &mut HostKnown, value: &mut String) {
    if known.unsaved.as_deref().map_or(true, |in_use| in_use == value.as_str()) {
        return;
    }
    if let Err(err) = (store.delete)(HOST_PASSWORD_ACCOUNT) {
        log::error!(
            "Couldn't remove the old permanent password from the login Keychain: {err}; the new \
             one goes in the file, and the old one would come back at the next start"
        );
        known.unsaved = Some(value.clone());
        return;
    }
    if !value.is_empty() {
        if let Err(err) = (store.set)(HOST_PASSWORD_ACCOUNT, value.as_bytes()) {
            log::error!("Couldn't keep the permanent password in the login Keychain: {err}; it goes in the file");
            known.unsaved = Some(value.clone());
            return;
        }
    }
    log::info!("The new permanent password replaced the one in the login Keychain");
    known.value = Some(value.clone());
    known.unsaved = None;
    value.clear();
}

/// The controller's remembered passwords: one item holding every one of them, as JSON
/// {id: base64}, read once per process (one macOS prompt at most when the app isn't on the
/// item's access list, not one per machine). None until read, and after a failed read.
static SAVED: Mutex<Option<BTreeMap<String, String>>> = Mutex::new(None);

/// Set once the item couldn't be read: this process doesn't ask again, or macOS would ask once
/// per machine in the list, at every refresh.
static SAVED_REFUSED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

fn with_saved<R>(f: impl FnOnce(&mut BTreeMap<String, String>) -> R) -> Result<(R, bool), String> {
    use std::sync::atomic::Ordering;
    let store = saved_store().ok_or_else(|| "no store".to_owned())?;
    if SAVED_REFUSED.load(Ordering::Relaxed) {
        return Err("the login Keychain didn't give them earlier in this run".to_owned());
    }
    // A machine whose file is gone (forgotten while the item couldn't be written) keeps no
    // password there.
    let has_file = |id: &str| super::PeerConfig::path(id).exists();
    let result = with_saved_in(store, &mut SAVED.lock().unwrap(), &has_file, f);
    if result.is_err() && SAVED.lock().unwrap().is_none() {
        SAVED_REFUSED.store(true, Ordering::Relaxed);
    }
    result
}

fn with_saved_in<R>(
    store: &SecretStore,
    saved: &mut Option<BTreeMap<String, String>>,
    has_file: &dyn Fn(&str) -> bool,
    f: impl FnOnce(&mut BTreeMap<String, String>) -> R,
) -> Result<(R, bool), String> {
    let mut pruned = false;
    if saved.is_none() {
        let mut map = match (store.get)(SAVED_PASSWORDS)? {
            Some(bytes) => serde_json::from_slice::<BTreeMap<String, String>>(&bytes)
                .map_err(|err| format!("unreadable saved passwords: {err}"))?,
            None => BTreeMap::new(),
        };
        let count = map.len();
        map.retain(|id, _| has_file(id));
        pruned = map.len() != count;
        *saved = Some(map);
    }
    let map = saved.as_mut().unwrap();
    let before = map.clone();
    let result = f(map);
    let changed = *map != before;
    if changed || pruned {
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
        // Reads refused, as after "Deny"; removing and adding items still work.
        static UNREADABLE: std::cell::Cell<bool> = Default::default();
    }

    fn get(account: &str) -> Result<Option<Vec<u8>>, String> {
        if BROKEN.with(|b| b.get()) || UNREADABLE.with(|b| b.get()) {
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
        let mut known = HostKnown::default();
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
        let mut known = HostKnown::default();
        let mut file = "someone-elses-hash".to_owned();
        assert!(load_host_password_with(&STORE, &mut known, &mut file, "f"));
        assert_eq!(file, "owners-hash");
        assert_eq!(item(HOST_PASSWORD_ACCOUNT).as_deref(), Some(&b"owners-hash"[..]));
    }

    #[test]
    fn a_change_goes_to_the_store_and_clearing_removes_the_item() {
        let mut known = HostKnown::default();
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
        let mut known = HostKnown::default();
        let mut file = "stored-hash".to_owned();
        assert!(!load_host_password_with(&STORE, &mut known, &mut file, "f"));
        assert_eq!(file, "stored-hash");
        store_host_password_with(&STORE, &mut known, &mut file);
        assert_eq!(file, "stored-hash", "never written away from the file");
        BROKEN.with(|b| b.set(false));
    }

    #[test]
    fn a_new_password_after_a_refused_read_replaces_the_stores() {
        set(HOST_PASSWORD_ACCOUNT, b"old-hash").unwrap();
        UNREADABLE.with(|b| b.set(true));
        let mut known = HostKnown::default();
        let mut file = String::new();
        assert!(!load_host_password_with(&STORE, &mut known, &mut file, "f"));
        let mut unchanged = String::new();
        store_host_password_with(&STORE, &mut known, &mut unchanged);
        assert_eq!(item(HOST_PASSWORD_ACCOUNT).as_deref(), Some(&b"old-hash"[..]));
        let mut value = "new-hash".to_owned();
        store_host_password_with(&STORE, &mut known, &mut value);
        assert!(value.is_empty(), "the file gets no password");
        UNREADABLE.with(|b| b.set(false));
        let mut known = HostKnown::default();
        let mut file = String::new();
        assert!(!load_host_password_with(&STORE, &mut known, &mut file, "f"));
        assert_eq!(file, "new-hash", "the old password doesn't come back");
    }

    #[test]
    fn saved_passwords_share_one_item() {
        let mut saved = None;
        with_saved_in(&STORE, &mut saved, &|_| true, |map| {
            map.insert("a".into(), "YQ==".into());
            map.insert("b".into(), "Yg==".into());
        })
        .unwrap();
        let json: BTreeMap<String, String> =
            serde_json::from_slice(&item(SAVED_PASSWORDS).unwrap()).unwrap();
        assert_eq!(json.len(), 2);
        let mut fresh = None;
        let (value, changed) =
            with_saved_in(&STORE, &mut fresh, &|_| true, |map| map.remove("a")).unwrap();
        assert_eq!(value.as_deref(), Some("YQ=="));
        assert!(changed);
        let json: BTreeMap<String, String> =
            serde_json::from_slice(&item(SAVED_PASSWORDS).unwrap()).unwrap();
        assert_eq!(json.keys().collect::<Vec<_>>(), ["b"]);
    }

    #[test]
    fn a_machine_without_its_file_keeps_no_password() {
        set(SAVED_PASSWORDS, b"{\"gone\":\"YQ==\",\"kept\":\"Yg==\"}").unwrap();
        let mut saved = None;
        let (value, _) =
            with_saved_in(&STORE, &mut saved, &|id| id == "kept", |map| map.get("kept").cloned())
                .unwrap();
        assert_eq!(value.as_deref(), Some("Yg=="));
        let json: BTreeMap<String, String> =
            serde_json::from_slice(&item(SAVED_PASSWORDS).unwrap()).unwrap();
        assert_eq!(json.keys().collect::<Vec<_>>(), ["kept"]);
    }

    #[test]
    fn a_failed_read_writes_nothing() {
        set(SAVED_PASSWORDS, b"{\"a\":\"YQ==\"}").unwrap();
        BROKEN.with(|b| b.set(true));
        let mut saved = None;
        assert!(with_saved_in(&STORE, &mut saved, &|_| true, |map| map.clear()).is_err());
        BROKEN.with(|b| b.set(false));
        assert!(saved.is_none());
        assert_eq!(item(SAVED_PASSWORDS).as_deref(), Some(&b"{\"a\":\"YQ==\"}"[..]));
    }
}
