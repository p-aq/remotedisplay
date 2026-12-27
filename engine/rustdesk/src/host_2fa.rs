//! remotedisplay: two-factor login on the Mac host (decision 0048).
//!
//! Upstream's engine asks for a code from an authenticator app (TOTP, RFC 6238) when its `2fa`
//! option holds a key, but only its own settings pages could set one, and this build shows
//! none of them. The server app sets it up through `rdmcd --two-factor`, which asks the running
//! `--server`: the engine makes the key, shows it once for the owner's phone, and turns it on
//! only after a code made from it. Turning it off, or a new key while one is on, needs macOS's
//! owner check (Touch ID or the login password), as the powers do (decision 0044).
//!
//! In `--server` the key lives in the login Keychain, beside the permanent password (decision
//! 0044), and in this process's memory: never in RemoteDisplayMC2.toml, whose encryption key is
//! the Mac's hardware UUID. It crosses IPC once, new, for the set-up to show it; nothing reads it
//! back afterwards. Every other process (the commands, the controller, tests) has no store and
//! goes on with upstream's option.
//!
//! An accepted code isn't accepted again (RFC 6238 §5.2): a code someone saw over the owner's
//! shoulder, or one typed at enrolment, opens nothing afterwards.

// The controller's build has no host to keep a key for.
#![cfg_attr(feature = "flutter", allow(dead_code))]

use crate::auth_2fa::TOTPInfo;
use hbb_common::{
    config::{secret_store, Config},
    get_time, log,
};
use std::{
    collections::BTreeMap,
    sync::Mutex,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use totp_rs::{Algorithm, Secret, TOTP};

/// What authenticator apps show above the code.
pub const ISSUER: &str = "Remote Display MC";
const DIGITS: usize = 6;
/// One step before and after the current one: a phone's clock may be up to a minute off.
const SKEW: u8 = 1;
const STEP: u64 = 30;
/// How long a set-up waits for its first code.
const PENDING_FOR: Duration = Duration::from_secs(10 * 60);
/// Wrong first codes before a set-up is dropped.
const PENDING_TRIES: u32 = 5;

/// The key's item in the store (the login Keychain's account on macOS).
pub const ACCOUNT: &str = secret_store::HOST_TWO_FACTOR_ACCOUNT;
/// In the settings file, no secret: "Y" while two-factor login is on. A missing or unreadable
/// item then means no login, rather than logins with the password alone; without it, a
/// Keychain that doesn't answer leaves a Mac that never used two-factor login as it was.
pub const ON_MARKER: &str = "rd-two-factor";

fn marked() -> bool {
    Config::get_option(ON_MARKER) == "Y"
}

fn mark(on: bool) {
    Config::set_option(ON_MARKER.to_owned(), if on { "Y" } else { "" }.to_owned());
}

enum Key {
    Off,
    On {
        stored: String,
        totp: TOTP,
    },
    /// The store has an item this process couldn't read or understand: logins need a code no
    /// one has, until the owner turns two-factor login off or sets it up again.
    Unreadable,
}

struct Pending {
    info: TOTPInfo,
    totp: TOTP,
    started: Instant,
    /// The owner confirmed when this set-up began (a key was on then).
    owner_confirmed: bool,
    wrong: u32,
}

#[derive(Default)]
struct State {
    /// None: this process doesn't keep the key (no store); upstream's option applies.
    key: Option<Key>,
    pending: Option<Pending>,
}

static STATE: Mutex<State> = Mutex::new(State {
    key: None,
    pending: None,
});

/// The time step of the last code accepted, by the digest of its key. An entry goes once its
/// step has left the window, when it can refuse nothing any more. (No type alias for it: the
/// Flutter bridge's generator, cbindgen 0.24, can't mangle an array type parameter.)
static LAST_USED: Mutex<BTreeMap<[u8; 32], u64>> = Mutex::new(BTreeMap::new());

fn new_totp(info: &TOTPInfo) -> Result<TOTP, String> {
    TOTP::new(
        Algorithm::SHA1,
        info.digits,
        SKEW,
        STEP,
        info.secret.clone(),
        Some(ISSUER.to_owned()),
        info.name.clone(),
    )
    .map_err(|err| err.to_string())
}

/// A key nobody has: what an unreadable item asks for.
fn unguessable() -> TOTP {
    let secret = Secret::generate_secret()
        .to_bytes()
        .unwrap_or_else(|_| vec![0x5a; 20]);
    TOTP::new_unchecked(
        Algorithm::SHA1,
        DIGITS,
        0,
        STEP,
        secret,
        None,
        String::new(),
    )
}

/// What the owner's authenticator app lists the key as: this Mac's name.
fn account_name() -> String {
    let name = crate::common::hostname().replace(':', "-");
    if name.trim().is_empty() {
        "this Mac".to_owned()
    } else {
        name
    }
}

fn parse(stored: &str) -> Result<TOTP, String> {
    let info: TOTPInfo = serde_json::from_str(stored).map_err(|err| err.to_string())?;
    new_totp(&info)
}

/// In `--server`, before the first connection: the key from the store. A key upstream's option
/// holds from before (set by hand) moves into the store, and leaves the file.
pub fn load_at_start() {
    if !secret_store::keeps_host_secrets() {
        return;
    }
    let from_file = Config::get_option("2fa");
    let key = match secret_store::host_secret(ACCOUNT) {
        Ok(Some(bytes)) => match String::from_utf8(bytes)
            .map_err(|e| e.to_string())
            .and_then(|s| {
                let totp = parse(&s)?;
                Ok((s, totp))
            }) {
            Ok((stored, totp)) => {
                log::info!("two-factor login is on (decision 0048)");
                if !marked() {
                    mark(true);
                }
                Key::On { stored, totp }
            }
            Err(err) => {
                log::error!(
                    "two-factor: the key in the login Keychain is unreadable ({err}); logins need a \
                     code no one has until it is turned off or set up again in the server app"
                );
                Key::Unreadable
            }
        },
        // The marker first: whatever upstream's option holds, a key that was on and is gone
        // means no login.
        Ok(None) if marked() => {
            log::error!(
                "two-factor: the key is gone from the login Keychain; logins need a code no one \
                 has until it is turned off or set up again in the server app"
            );
            Key::Unreadable
        }
        Ok(None) if !from_file.is_empty() => migrate(&from_file),
        Ok(None) => Key::Off,
        Err(err) if marked() || !from_file.is_empty() => {
            log::error!(
                "two-factor: the login Keychain didn't answer ({err}); logins need a code no one \
                 has until the service starts with it answering"
            );
            Key::Unreadable
        }
        Err(err) => {
            log::warn!(
                "two-factor: the login Keychain didn't answer ({err}); two-factor login was never \
                 on here, so it stays off"
            );
            Key::Off
        }
    };
    if !from_file.is_empty() && matches!(key, Key::On { .. }) {
        // The store holds the key in use now; upstream's copy never counts here. Until then
        // the option stays, for the next start to move it.
        Config::set_option("2fa".to_owned(), String::new());
        log::warn!("two-factor: removed upstream's 2fa option from the settings file");
    }
    let mut state = STATE.lock().unwrap();
    state.key = Some(key);
    state.pending = None;
}

/// A key in upstream's option (its secret encrypted with the hardware UUID), into the store.
fn migrate(option: &str) -> Key {
    let Some(totp) = crate::auth_2fa::get_2fa(Some(option.to_owned())) else {
        log::warn!("two-factor: upstream's 2fa option in the settings file is unreadable; ignored");
        return Key::Off;
    };
    let info = TOTPInfo {
        name: totp.account_name.clone(),
        secret: totp.secret.clone(),
        digits: totp.digits,
        created_at: get_time(),
    };
    let (Ok(stored), Ok(totp)) = (serde_json::to_string(&info), new_totp(&info)) else {
        return Key::Unreadable;
    };
    match secret_store::set_host_secret(ACCOUNT, stored.as_bytes()) {
        Ok(()) => {
            log::info!("two-factor: moved the key from the settings file into the login Keychain");
            mark(true);
            Key::On { stored, totp }
        }
        Err(err) => {
            log::error!("two-factor: couldn't move the key into the login Keychain ({err})");
            Key::Unreadable
        }
    }
}

/// The key logins need, for `auth_2fa::get_2fa`: None when this process doesn't keep it
/// (upstream's option applies then), Some(None) when two-factor login is off.
pub fn in_use() -> Option<Option<TOTP>> {
    match STATE.lock().unwrap().key.as_ref()? {
        Key::Off => Some(None),
        Key::On { totp, .. } => Some(Some(totp.clone())),
        Key::Unreadable => Some(Some(unguessable())),
    }
}

/// What the trusted devices' settings hash in place of upstream's option (their grants end
/// when it changes); None when this process doesn't keep the key.
pub fn scope_value() -> Option<String> {
    match STATE.lock().unwrap().key.as_ref()? {
        Key::Off => Some(String::new()),
        Key::On { stored, .. } => Some(stored.clone()),
        Key::Unreadable => Some("unreadable".to_owned()),
    }
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn digest(totp: &TOTP) -> [u8; 32] {
    hbb_common::sodiumoxide::crypto::hash::sha256::hash(&totp.secret).0
}

/// The time step `code` belongs to, within the skew, if it is right at `time`.
fn matching_step(totp: &TOTP, code: &str, time: u64) -> Option<u64> {
    let current = time / totp.step;
    let skew = totp.skew as u64;
    (current.saturating_sub(skew)..=current + skew).find(|step| {
        hbb_common::sodiumoxide::utils::memcmp(
            totp.generate(step * totp.step).as_bytes(),
            code.as_bytes(),
        )
    })
}

/// A login's code: from the key in use now, right now, and not the code (or an older one)
/// accepted last for that key. The connection's own limits on wrong codes apply around it.
pub fn check_code(totp: &TOTP, code: &str) -> Result<bool, std::time::SystemTimeError> {
    let time = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    if !still_in_use(STATE.lock().unwrap().key.as_ref(), totp) {
        log::warn!("two-factor: a code for a key no longer in use was refused");
        return Ok(false);
    }
    Ok(accept(totp, code, time, &mut LAST_USED.lock().unwrap()))
}

/// A connection keeps the key that was in use when its login began. Where this process keeps
/// the key, that must still be the one: after the key is replaced or turned off, a login that
/// began before starts again.
fn still_in_use(kept: Option<&Key>, totp: &TOTP) -> bool {
    match kept {
        None => true,
        Some(Key::On { totp: current, .. }) => {
            hbb_common::sodiumoxide::utils::memcmp(&digest(current), &digest(totp))
        }
        Some(Key::Off) | Some(Key::Unreadable) => false,
    }
}

fn accept(totp: &TOTP, code: &str, time: u64, used: &mut BTreeMap<[u8; 32], u64>) -> bool {
    let Some(step) = matching_step(totp, code, time) else {
        return false;
    };
    let oldest = (time / totp.step).saturating_sub(totp.skew as u64);
    used.retain(|_, last| *last >= oldest);
    let key = digest(totp);
    if used.get(&key).is_some_and(|last| step <= *last) {
        log::warn!("two-factor: a code that was used already was refused");
        return false;
    }
    used.insert(key, step);
    true
}

/// For `--host-options`: "Y" when on, "N" when off, "unreadable"; with the trusted devices.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn state_report() -> String {
    let (on, pending) = {
        let state = STATE.lock().unwrap();
        let on = match state.key.as_ref() {
            Some(Key::On { .. }) => "Y",
            Some(Key::Unreadable) => "unreadable",
            _ => "N",
        };
        let pending = state
            .pending
            .as_ref()
            .is_some_and(|p| p.started.elapsed() < PENDING_FOR);
        (on, pending)
    };
    let devices = trusted_device_names();
    serde_json::json!({
        "on": on,
        "pending": if pending { "Y" } else { "N" },
        "trusted": devices,
    })
    .to_string()
}

/// The controllers that may skip the code, by name.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn trusted_device_names() -> Vec<String> {
    let Ok(list) = crate::trusted_devices::devices() else {
        return Vec::new();
    };
    let value: serde_json::Value = serde_json::from_str(&list).unwrap_or_default();
    value["devices"]
        .as_array()
        .map(|devices| {
            devices
                .iter()
                .map(|d| {
                    let name = d["name"].as_str().unwrap_or_default();
                    let id = d["id"].as_str().unwrap_or_default();
                    if name.is_empty() { id } else { name }.to_owned()
                })
                .collect()
        })
        .unwrap_or_default()
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub(crate) use running::*;

#[cfg(not(any(target_os = "android", target_os = "ios")))]
mod running {
    use super::*;
    use crate::host_policy::{ask_running_briefly, ask_running_to, confirm_owner_async, Asked};

    /// The main socket's messages: start a set-up, its first code, off, forget the trusted
    /// devices, and the state.
    pub(crate) const IPC_BEGIN: &str = "rdmc-2fa-begin";
    pub(crate) const IPC_CONFIRM: &str = "rdmc-2fa-confirm";
    pub(crate) const IPC_OFF: &str = "rdmc-2fa-off";
    pub(crate) const IPC_FORGET: &str = "rdmc-2fa-forget-devices";
    pub(crate) const IPC_STATE: &str = "rdmc-2fa-state";

    /// One change at a time: each can wait on the owner.
    fn changes() -> &'static hbb_common::tokio::sync::Mutex<()> {
        static CHANGES: std::sync::OnceLock<hbb_common::tokio::sync::Mutex<()>> =
            std::sync::OnceLock::new();
        CHANGES.get_or_init(|| hbb_common::tokio::sync::Mutex::new(()))
    }

    /// In the running `--server`, from the host policy's IPC guard: the answer to one of the
    /// messages above, or None when `name` isn't one of them.
    pub(crate) async fn handle_ipc(name: &str, payload: &str) -> Option<Result<String, String>> {
        let result = match name {
            IPC_STATE => Ok(state_report()),
            IPC_BEGIN => begin().await,
            IPC_CONFIRM => confirm(payload.trim()).await.map(|()| String::new()),
            IPC_OFF => off().await.map(|()| String::new()),
            IPC_FORGET => forget_devices().await.map(|()| String::new()),
            _ => return None,
        };
        Some(result)
    }

    fn keeps_key() -> Result<(), String> {
        if STATE.lock().unwrap().key.is_some() {
            Ok(())
        } else {
            Err("this engine doesn't keep a two-factor key (no login Keychain)".to_owned())
        }
    }

    fn is_on() -> bool {
        !matches!(STATE.lock().unwrap().key, Some(Key::Off) | None)
    }

    async fn begin() -> Result<String, String> {
        let _one = changes().lock().await;
        keeps_key()?;
        let owner_confirmed = if is_on() {
            confirm_owner_async("set up two-factor login for Remote Display MC Server again")
                .await?;
            true
        } else {
            false
        };
        let secret = Secret::generate_secret()
            .to_bytes()
            .map_err(|err| format!("couldn't make a key: {err}"))?;
        let info = TOTPInfo {
            name: account_name(),
            secret,
            digits: DIGITS,
            created_at: get_time(),
        };
        let totp = new_totp(&info)?;
        let answer = serde_json::json!({
            "url": totp.get_url(),
            "secret": totp.get_secret_base32(),
            "issuer": ISSUER,
            "account": &info.name,
        })
        .to_string();
        STATE.lock().unwrap().pending = Some(Pending {
            info,
            totp,
            started: Instant::now(),
            owner_confirmed,
            wrong: 0,
        });
        log::info!("two-factor: set-up started");
        Ok(answer)
    }

    async fn confirm(code: &str) -> Result<(), String> {
        let _one = changes().lock().await;
        keeps_key()?;
        let (info, totp, owner_confirmed) = {
            let mut state = STATE.lock().unwrap();
            let Some(pending) = state.pending.as_mut() else {
                return Err("no set-up is waiting for a code; start it again".to_owned());
            };
            if pending.started.elapsed() >= PENDING_FOR {
                state.pending = None;
                return Err("the set-up waited too long; start it again".to_owned());
            }
            let mut used = BTreeMap::new();
            if !accept(&pending.totp, code, now_secs(), &mut used) {
                pending.wrong += 1;
                if pending.wrong >= PENDING_TRIES {
                    state.pending = None;
                    return Err("too many wrong codes; start the set-up again".to_owned());
                }
                return Err("that code isn't right: check that the phone's time is set \
                    automatically, and type the newest code"
                    .to_owned());
            }
            // The code that turned it on doesn't log anyone in.
            LAST_USED.lock().unwrap().extend(used);
            (
                pending.info.clone(),
                pending.totp.clone(),
                pending.owner_confirmed,
            )
        };
        if is_on() && !owner_confirmed {
            confirm_owner_async("replace the two-factor login key of Remote Display MC Server")
                .await?;
        }
        let stored = serde_json::to_string(&info).map_err(|err| err.to_string())?;
        secret_store::set_host_secret(ACCOUNT, stored.as_bytes())
            .map_err(|err| format!("the login Keychain didn't keep the key: {err}"))?;
        mark(true);
        {
            let mut state = STATE.lock().unwrap();
            state.key = Some(Key::On { stored, totp });
            state.pending = None;
        }
        forget_trusted_devices().await;
        log::info!("two-factor login turned on");
        Ok(())
    }

    async fn off() -> Result<(), String> {
        let _one = changes().lock().await;
        keeps_key()?;
        STATE.lock().unwrap().pending = None;
        if !is_on() {
            return Ok(());
        }
        confirm_owner_async("turn off two-factor login for Remote Display MC Server").await?;
        secret_store::delete_host_secret(ACCOUNT)
            .map_err(|err| format!("the login Keychain didn't remove the key: {err}"))?;
        mark(false);
        STATE.lock().unwrap().key = Some(Key::Off);
        forget_trusted_devices().await;
        log::info!("two-factor login turned off");
        Ok(())
    }

    /// Takes access away only: no owner check.
    async fn forget_devices() -> Result<(), String> {
        let _one = changes().lock().await;
        keeps_key()?;
        hbb_common::tokio::task::spawn_blocking(crate::trusted_devices::clear)
            .await
            .map_err(|err| err.to_string())?
            .map_err(|err| err.to_string())?;
        log::info!("two-factor: trusted devices forgotten");
        Ok(())
    }

    /// After the key changes: the trusted devices' grants were for the old one.
    async fn forget_trusted_devices() {
        match hbb_common::tokio::task::spawn_blocking(crate::trusted_devices::clear).await {
            Ok(Ok(())) => {}
            Ok(Err(err)) => log::warn!("two-factor: couldn't reset the trusted devices: {err}"),
            Err(err) => log::warn!("two-factor: couldn't reset the trusted devices: {err}"),
        }
    }

    /// The state for `--host-options`, from the running `--server`; None when it doesn't
    /// answer.
    pub(crate) fn running_state() -> Option<serde_json::Value> {
        match ask_running_briefly(IPC_STATE, String::new()) {
            Asked::Answer(Ok(json)) => serde_json::from_str(&json).ok(),
            _ => None,
        }
    }

    /// `rdmcd --two-factor begin|confirm|off|forget-devices`. `begin` prints the new key as JSON
    /// (`url`, `secret`, `issuer`, `account`); `confirm` reads the code on stdin. All of it goes
    /// to the running `--server`, which keeps the key.
    pub fn cli(args: &[String]) {
        let (name, payload) = match args.get(1).map(String::as_str) {
            Some("begin") if args.len() == 2 => (IPC_BEGIN, String::new()),
            Some("confirm") if args.len() == 2 => {
                let mut code = String::new();
                if std::io::stdin().read_line(&mut code).is_err() || code.trim().is_empty() {
                    println!("two-factor failed: no code on stdin");
                    return;
                }
                (IPC_CONFIRM, code.trim().to_owned())
            }
            Some("off") if args.len() == 2 => (IPC_OFF, String::new()),
            Some("forget-devices") if args.len() == 2 => (IPC_FORGET, String::new()),
            _ => {
                println!("two-factor failed: use --two-factor begin|confirm|off|forget-devices");
                return;
            }
        };
        match ask_running_to(name, payload) {
            Asked::Answer(Ok(data)) if name == IPC_BEGIN => println!("{data}"),
            Asked::Answer(Ok(_)) => println!("Done!"),
            Asked::Answer(Err(err)) => println!("two-factor failed: {err}"),
            Asked::Refused => println!(
                "two-factor failed: {}",
                crate::host_policy::refused_by_running_engine().unwrap_or(
                    "the running engine didn't answer; turn the service off and on in this app"
                )
            ),
            Asked::Off => {
                println!("two-factor failed: the service is off; the running engine keeps the key")
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key() -> TOTP {
        new_totp(&TOTPInfo {
            name: "test".to_owned(),
            secret: vec![7; 20],
            digits: DIGITS,
            created_at: 0,
        })
        .unwrap()
    }

    #[test]
    fn a_code_is_accepted_once() {
        let totp = key();
        let t = 1_800_000_000;
        let mut last = BTreeMap::new();
        let code = totp.generate(t);
        assert!(accept(&totp, &code, t, &mut last));
        assert!(!accept(&totp, &code, t, &mut last), "the same code twice");
        assert!(
            !accept(&totp, &code, t + 20, &mut last),
            "still in its step"
        );
        // The next step's code works; then the previous one no longer does.
        let next = totp.generate(t + STEP);
        assert!(accept(&totp, &next, t + STEP, &mut last));
        let previous = totp.generate(t);
        assert!(!accept(&totp, &previous, t + STEP, &mut last));
    }

    #[test]
    fn codes_within_a_step_of_the_clock() {
        let totp = key();
        let t = 1_800_000_000;
        let mut last = BTreeMap::new();
        assert!(accept(&totp, &totp.generate(t - STEP), t, &mut last));
        let mut last = BTreeMap::new();
        assert!(accept(&totp, &totp.generate(t + STEP), t, &mut last));
        let mut last = BTreeMap::new();
        assert!(!accept(&totp, &totp.generate(t + 3 * STEP), t, &mut last));
        assert!(!accept(&totp, &totp.generate(t - 3 * STEP), t, &mut last));
        assert!(!accept(&totp, "", t, &mut last));
        assert!(!accept(&totp, "12345", t, &mut last));
    }

    #[test]
    fn another_key_has_its_own_last_code() {
        let a = key();
        let b = new_totp(&TOTPInfo {
            name: "other".to_owned(),
            secret: vec![9; 20],
            digits: DIGITS,
            created_at: 0,
        })
        .unwrap();
        let t = 1_800_000_000;
        let mut last = BTreeMap::new();
        assert!(accept(&a, &a.generate(t), t, &mut last));
        assert!(accept(&b, &b.generate(t), t, &mut last));
        // One key's code doesn't clear the other's record.
        assert!(!accept(&a, &a.generate(t), t, &mut last));
        assert!(!accept(&b, &b.generate(t), t, &mut last));
        // Records go once they can refuse nothing.
        assert!(accept(
            &a,
            &a.generate(t + 3 * STEP),
            t + 3 * STEP,
            &mut last
        ));
        assert_eq!(last.len(), 1);
    }

    #[test]
    fn a_login_needs_the_key_in_use_now() {
        let old = key();
        let new = new_totp(&TOTPInfo {
            name: "test".to_owned(),
            secret: vec![8; 20],
            digits: DIGITS,
            created_at: 0,
        })
        .unwrap();
        let on = Key::On {
            stored: String::new(),
            totp: new.clone(),
        };
        assert!(still_in_use(Some(&on), &new));
        assert!(
            !still_in_use(Some(&on), &old),
            "replaced while the login waited"
        );
        assert!(
            !still_in_use(Some(&Key::Off), &old),
            "turned off while it waited"
        );
        assert!(!still_in_use(Some(&Key::Unreadable), &old));
        assert!(still_in_use(None, &old), "upstream's option, no store");
    }

    #[test]
    fn the_stored_key_round_trips_and_the_url_names_the_app() {
        let info = TOTPInfo {
            name: "Paul's Mac".to_owned(),
            secret: Secret::generate_secret().to_bytes().unwrap(),
            digits: DIGITS,
            created_at: 1,
        };
        let stored = serde_json::to_string(&info).unwrap();
        let totp = parse(&stored).unwrap();
        assert_eq!(totp.secret, info.secret);
        assert_eq!(totp.secret.len(), 20, "160 bits, as RFC 4226 recommends");
        let url = totp.get_url();
        assert!(url.starts_with("otpauth://totp/Remote%20Display%20MC:Paul%27s%20Mac?secret="));
        assert!(url.contains("&issuer=Remote%20Display%20MC"));
        assert!(parse("{").is_err());
    }

    #[test]
    fn an_unreadable_key_matches_no_code() {
        let a = unguessable();
        let b = unguessable();
        let t = 1_800_000_000;
        assert_ne!(a.secret, b.secret);
        assert_ne!(a.generate(t), b.generate(t));
    }

    #[test]
    fn a_trusted_device_proof_is_checked_as_the_login_was() {
        use crate::trusted_devices::{config::Snapshot, host::LoginProof};
        let h1 = [3u8; 32];
        let snapshot = Snapshot {
            scope: [0; 32],
            h1: Some(h1),
            salt: "salt".to_owned(),
            totp: String::new(),
            enabled: true,
            validity_days: 90,
        };
        let key = vec![5u8; 32];
        let proof = |password: Vec<u8>, host_key: Option<Vec<u8>>| LoginProof {
            password,
            challenge: "challenge".to_owned(),
            salt: "salt".to_owned(),
            host_key,
            ..Default::default()
        };
        let bound = crate::host_key::login_proof(&h1, b"challenge", Some(&key));
        let plain = crate::host_key::login_proof(&h1, b"challenge", None);
        // A direct session's proof binds this host's key (decision 0041).
        assert!(snapshot
            .verify_password(&proof(bound.clone(), Some(key.clone())))
            .is_ok());
        assert!(snapshot
            .verify_password(&proof(plain.clone(), Some(key.clone())))
            .is_err());
        assert!(snapshot
            .verify_password(&proof(bound.clone(), Some(vec![6u8; 32])))
            .is_err());
        // Without one, upstream's SHA256(h1 || challenge).
        assert!(snapshot.verify_password(&proof(plain, None)).is_ok());
        assert!(snapshot.verify_password(&proof(bound, None)).is_err());
    }

    #[test]
    fn the_trusted_device_check_takes_the_key_kept_here() {
        use crate::trusted_devices::host::settings_key;
        let kept = key();
        let stored = serde_json::to_string(&TOTPInfo {
            name: "test".to_owned(),
            secret: kept.secret.clone(),
            digits: DIGITS,
            created_at: 0,
        })
        .unwrap();
        // What the settings hold here isn't upstream's option: it doesn't parse as one.
        assert!(settings_key(&stored, None).is_err());
        let got = settings_key(&stored, Some(Some(kept.clone()))).unwrap();
        assert_eq!(got.secret, kept.secret);
        assert!(settings_key("", Some(None)).is_err());
        assert!(settings_key("unreadable", Some(Some(unguessable()))).is_ok());
    }

    #[test]
    fn without_a_store_upstream_applies() {
        // Tests install no store: this process keeps no key.
        assert!(in_use().is_none());
        assert!(scope_value().is_none());
    }
}
