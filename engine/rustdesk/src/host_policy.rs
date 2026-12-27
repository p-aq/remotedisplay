//! remotedisplay: the host's policy and the owner's settings (decision 0042).
//!
//! The server app changes settings only through `rdmcd --set-host-option`, which accepts the
//! keys and values below and nothing else, and shows what is in effect through
//! `rdmcd --host-options`. Powers this fork's controller never offers are off unless the
//! owner turns them on. The keys that keep the host serverless and password-only are put
//! back at every start of `--server` when the file says otherwise, and held for the life of
//! that process, whatever the file or an IPC client says.
//!
//! The running engine also decides what its IPC socket hands out and accepts (decision 0044):
//! only this binary's own code can connect (src/ipc/auth.rs), and even then no stored secret
//! leaves it, and nothing that weakens the host is applied without the Mac's owner: the current
//! password, or macOS's own owner check (Touch ID or the login password), which the engine runs
//! itself. While the service is off, this command applies a setting to the file with the same
//! owner check.

use base::config::keys;
use hbb_common::{
    config::{
        compute_permanent_password_h1, decode_permanent_password_h1_from_storage, option2bool,
        Config, DEFAULT_SETTINGS, OVERWRITE_SETTINGS,
    },
    log, tokio,
};
use std::{
    collections::{BTreeMap, HashMap},
    net::IpAddr,
    sync::Mutex,
    time::{Duration, Instant},
};

/// Held whatever the configuration says: no rendezvous, relay or API server (a host with one
/// registers with it within seconds), password-only logins with the permanent password, and
/// no self-update from RustDesk's servers.
const ENFORCED: [(&str, &str); 8] = [
    (keys::OPTION_CUSTOM_RENDEZVOUS_SERVER, "127.0.0.1"),
    (keys::OPTION_RELAY_SERVER, ""),
    (keys::OPTION_API_SERVER, ""),
    (keys::OPTION_KEY, ""),
    (keys::OPTION_DIRECT_SERVER, "Y"),
    (keys::OPTION_APPROVE_MODE, "password"),
    (keys::OPTION_VERIFICATION_METHOD, "use-permanent-password"),
    (keys::OPTION_ALLOW_AUTO_UPDATE, ""),
];

/// Off unless the owner turns them on: this fork's controller never offers them. The first
/// four have a switch in the server app; the others do nothing on a Mac host (block input,
/// the remote printer) or only ask the controller (recording). Viewing the host's camera
/// works on a Mac host since RustDesk 1.5.5 (its `support_view_camera`): off here, with no
/// switch, and the login is refused while it is off (decision 0043).
const OFF_BY_DEFAULT: [&str; 8] = [
    keys::OPTION_ENABLE_TERMINAL,
    keys::OPTION_ENABLE_FILE_TRANSFER,
    keys::OPTION_ENABLE_TUNNEL,
    keys::OPTION_ENABLE_REMOTE_RESTART,
    keys::OPTION_ENABLE_BLOCK_INPUT,
    keys::OPTION_ENABLE_REMOTE_PRINTER,
    keys::OPTION_ENABLE_RECORD_SESSION,
    keys::OPTION_ENABLE_CAMERA,
];

/// The server app's on/off switches.
const SWITCHES: [&str; 10] = [
    keys::OPTION_ENABLE_TERMINAL,
    keys::OPTION_ENABLE_FILE_TRANSFER,
    keys::OPTION_ENABLE_TUNNEL,
    keys::OPTION_ENABLE_REMOTE_RESTART,
    keys::OPTION_ENABLE_PRIVACY_MODE,
    keys::OPTION_ENABLE_LAN_DISCOVERY,
    keys::OPTION_KEEP_AWAKE_DURING_INCOMING_SESSIONS,
    keys::OPTION_ALLOW_AUTO_DISCONNECT,
    LOCK_AFTER_LAST_SESSION,
    // With two-factor login on, "Trust this device" in a controller's code prompt; on unless
    // set to "N" (upstream's default; decision 0048).
    keys::OPTION_ENABLE_TRUSTED_DEVICES,
];

/// The host's own "lock this Mac when the last session ends", whatever the controller asks;
/// on unless set to "N".
pub const LOCK_AFTER_LAST_SESSION: &str = "rd-lock-after-last-session";
/// What the "Tailscale only" switch writes into the IP whitelist.
pub const TAILSCALE_ONLY: &str = "100.64.0.0/10,fd7a:115c:a1e0::/48";
pub const PASSWORD_MIN_CHARS: usize = 12;
const DISCOVERY_REPLIES_PER_SECOND: u32 = 10;
const OWNER_CHECK_TIMEOUT_SECS: i32 = 120;

/// The defaults and the held keys, in this process. The CLI calls that read or write options
/// take them too, so they see and store what the running `--server` does.
pub fn apply() {
    let mut defaults = DEFAULT_SETTINGS.write().unwrap();
    for key in OFF_BY_DEFAULT {
        defaults.insert(key.to_owned(), "N".to_owned());
    }
    drop(defaults);
    let mut overwrite = OVERWRITE_SETTINGS.write().unwrap();
    for (key, value) in ENFORCED {
        overwrite.insert(key.to_owned(), value.to_owned());
    }
}

/// At `--server`'s start: a held key the file sets to something else is put back and logged,
/// then all of them are held. A missing key is left missing: the engine holds it anyway, and
/// any settings change made through the running engine drops held keys from the file again.
pub fn enforce_at_start() {
    let stored = Config::get_options();
    for (key, value) in ENFORCED {
        if let Some(old) = stored.get(key).filter(|old| old.as_str() != value) {
            log::warn!("host policy: {key} was {old:?}, set back to {value:?}");
            Config::set_option(key.to_owned(), value.to_owned());
        }
    }
    apply();
    // The two-factor key, from the login Keychain (decision 0048).
    crate::host_2fa::load_at_start();
}

/// The value `--set-host-option` stores for `value`, or None when the server app has no such
/// setting. An empty value removes the key, so its default applies.
fn host_option_value(key: &str, value: &str) -> Option<String> {
    if SWITCHES.contains(&key) {
        return matches!(value, "Y" | "N").then(|| value.to_owned());
    }
    match (key, value) {
        (keys::OPTION_AUTO_DISCONNECT_TIMEOUT, minutes) => minutes
            .parse::<u32>()
            .ok()
            .filter(|m| (1..=1440).contains(m))
            .map(|m| m.to_string()),
        (keys::OPTION_ACCESS_MODE, "view" | "") => Some(value.to_owned()),
        (keys::OPTION_WHITELIST, "tailscale") => Some(TAILSCALE_ONLY.to_owned()),
        (keys::OPTION_WHITELIST, "") => Some(String::new()),
        _ => None,
    }
}

/// What `--host-options` prints: the settings the server app shows, as in effect. Switches
/// and powers come as "Y" or "N", the timeout in minutes, the rest as stored.
fn report(options: &HashMap<String, String>) -> String {
    let get = |key: &str| options.get(key).cloned().unwrap_or_default();
    let mut out = BTreeMap::new();
    for key in SWITCHES.iter().chain(OFF_BY_DEFAULT.iter()).chain(
        [
            keys::OPTION_ENABLE_KEYBOARD,
            keys::OPTION_ENABLE_CLIPBOARD,
            keys::OPTION_ENABLE_AUDIO,
        ]
        .iter(),
    ) {
        let on = option2bool(key, &get(key));
        out.insert(key.to_string(), if on { "Y" } else { "N" }.to_owned());
    }
    let minutes = get(keys::OPTION_AUTO_DISCONNECT_TIMEOUT)
        .parse::<u64>()
        .ok()
        .filter(|m| *m > 0)
        .unwrap_or(10);
    out.insert(
        keys::OPTION_AUTO_DISCONNECT_TIMEOUT.to_owned(),
        minutes.to_string(),
    );
    for key in [keys::OPTION_WHITELIST, keys::OPTION_ACCESS_MODE]
        .into_iter()
        .chain(ENFORCED.iter().map(|(key, _)| *key))
    {
        out.insert(key.to_owned(), get(key));
    }
    // Whether a password is set, and whether the engine's own check set it (12 characters or
    // more): what the server app shows, instead of reading the stored hash (decision 0044).
    for key in [PASSWORD_SET, STRONG_PASSWORD] {
        out.insert(key.to_owned(), if get(key) == "Y" { "Y" } else { "N" }.to_owned());
    }
    // Two-factor login (decision 0048): "Y", "N" or "unreadable"; the trusted controllers'
    // names, one per line, when the running engine said.
    for key in [TWO_FACTOR, TWO_FACTOR_TRUSTED] {
        if let Some(value) = options.get(key) {
            out.insert(key.to_owned(), value.clone());
        }
    }
    serde_json::to_string(&out).unwrap_or_default()
}

/// `rdmcd --set-host-option <key> <value>`: one of the server app's settings, applied by the
/// running `--server` (which asks for the owner when the change weakens the host), or in the
/// file while the service is off, after the same check here.
pub fn cli_set_host_option(args: &[String]) {
    let [_, key, value] = args else {
        println!("set-host-option failed: use --set-host-option <key> <value>");
        return;
    };
    if host_option_value(key, value).is_none() {
        println!("set-host-option failed: {key} = {value:?} is not a setting this app changes");
        return;
    }
    apply();
    let payload = serde_json::to_string(&[key, value]).unwrap_or_default();
    match ask_running_to(IPC_SET_HOST_OPTION, payload) {
        Asked::Answer(Ok(_)) => println!("Done!"),
        Asked::Answer(Err(err)) => println!("set-host-option failed: {err}"),
        Asked::Refused => println!("set-host-option failed: {REFUSED}"),
        Asked::Off => match set_host_option_in_file(key, value) {
            Ok(()) => println!("Done!"),
            Err(err) => println!("set-host-option failed: {err}"),
        },
    }
}

/// `rdmcd --close-session <id>`: the server app's End for one session (decision 0045). The
/// running `--server` ends it as the connection manager's Disconnect would.
pub fn cli_close_session(args: &[String]) {
    // `<id> <since>` from the server app; `<id>` alone by hand.
    let payload = match args {
        [_, id] => id.to_owned(),
        [_, id, since] => format!("{id} {since}"),
        _ => {
            println!("close-session failed: use --close-session <id> [<since>]");
            return;
        }
    };
    match ask_running_to(IPC_CLOSE_SESSION, payload) {
        Asked::Answer(Ok(_)) => println!("Done!"),
        Asked::Answer(Err(err)) => println!("close-session failed: {err}"),
        Asked::Refused => println!("close-session failed: {REFUSED}"),
        Asked::Off => println!("close-session failed: the service is off, so no one is connected"),
    }
}

/// In the running `--server`: ends the logged-in session `payload` names, `<id>` or
/// `<id> <since>` (the session's login time, which an id reused after a restart lacks).
fn close_session(payload: &str) -> Result<(), String> {
    let mut words = payload.split_whitespace();
    let id: i32 = words
        .next()
        .and_then(|id| id.parse().ok())
        .ok_or_else(|| format!("{payload:?} is not a session id"))?;
    let since = match words.next() {
        Some(since) => Some(
            since
                .parse::<u64>()
                .map_err(|_| format!("{since:?} is not a login time"))?,
        ),
        None => None,
    };
    if words.next().is_some() {
        return Err(format!("{payload:?} is not a session id"));
    }
    if crate::server::session_names::close(id, since) {
        log::info!("host policy: session {id} ended from the server app (decision 0045)");
        Ok(())
    } else {
        Err(format!("no logged-in session has id {id}; it may have ended already"))
    }
}

/// While the service is off: the owner check here, then the file.
fn set_host_option_in_file(key: &str, value: &str) -> Result<(), String> {
    let mut options = Config::get_options();
    let stored = change_host_option(&mut options, key, value)?;
    if let Some(reason) = weakens(key, &stored) {
        if !confirm_owner(&reason) {
            return Err(NOT_CONFIRMED.to_owned());
        }
        // As in set_host_option_running: to the options as they are after the wait.
        options = Config::get_options();
        change_host_option(&mut options, key, value)?;
    }
    // The running engine ends the trusted devices' grants when this switch changes (upstream's
    // change_options); here too, first, or turning it off and on again would bring them back.
    if key == keys::OPTION_ENABLE_TRUSTED_DEVICES
        && Config::get_options().get(key) != options.get(key)
    {
        crate::trusted_devices::clear()
            .map_err(|err| format!("couldn't end the trusted devices' grants: {err}"))?;
    }
    Config::set_options(options);
    Ok(())
}

/// Puts the setting into `options` and returns the value stored ("" when the key is removed).
fn change_host_option(
    options: &mut HashMap<String, String>,
    key: &str,
    value: &str,
) -> Result<String, String> {
    let stored = host_option_value(key, value)
        .ok_or_else(|| format!("{key} = {value:?} is not a setting this app changes"))?;
    if stored.is_empty() {
        options.remove(key);
    } else {
        options.insert(key.to_owned(), stored.clone());
    }
    Ok(stored)
}

/// What the owner is asked to confirm when storing `stored` for `key` weakens the host, in the
/// words macOS shows after "rdmcd is trying to"; None when it doesn't: turning a power on that
/// is off by default, letting more addresses in, giving back full control after view only, or
/// no longer locking the Mac after a session. Turning things off never asks.
fn weakens(key: &str, stored: &str) -> Option<String> {
    let current = Config::get_options();
    let raw = |k: &str| current.get(k).cloned().unwrap_or_default();
    let on = |k: &str| option2bool(k, &Config::get_option(k));
    match key {
        k if OFF_BY_DEFAULT.contains(&k) => (stored == "Y" && !on(k)).then(|| {
            let what = match k {
                keys::OPTION_ENABLE_TERMINAL => "terminal sessions",
                keys::OPTION_ENABLE_FILE_TRANSFER => "file transfer",
                keys::OPTION_ENABLE_TUNNEL => "TCP tunnels",
                keys::OPTION_ENABLE_REMOTE_RESTART => "remote restart",
                _ => k,
            };
            format!("turn on {what} for Remote Display MC Server")
        }),
        keys::OPTION_WHITELIST => {
            let old = raw(keys::OPTION_WHITELIST);
            (!old.trim().is_empty() && old != stored)
                .then(|| "let more addresses reach Remote Display MC Server".to_owned())
        }
        keys::OPTION_ACCESS_MODE => (raw(keys::OPTION_ACCESS_MODE) == "view" && stored != "view")
            .then(|| "give remote sessions full control of this Mac again".to_owned()),
        LOCK_AFTER_LAST_SESSION => (stored == "N" && on(LOCK_AFTER_LAST_SESSION))
            .then(|| "stop locking this Mac when a remote session ends".to_owned()),
        keys::OPTION_ENABLE_TRUSTED_DEVICES => (stored == "Y"
            && !on(keys::OPTION_ENABLE_TRUSTED_DEVICES))
        .then(|| "let trusted controllers log in without a two-factor code".to_owned()),
        _ => None,
    }
}

/// `rdmcd --host-options`: the settings in effect, as JSON.
pub fn cli_host_options() {
    apply();
    let mut options = running_options();
    let set = match crate::ipc::get_config("permanent-password-set") {
        Ok(Some(set)) => set == "Y",
        _ => password_saved(),
    };
    options.insert(PASSWORD_SET.to_owned(), if set { "Y" } else { "N" }.to_owned());
    match crate::host_2fa::running_state() {
        Some(state) => {
            let on = state["on"].as_str().unwrap_or("N").to_owned();
            let trusted: Vec<&str> = state["trusted"]
                .as_array()
                .map(|names| names.iter().filter_map(|n| n.as_str()).collect())
                .unwrap_or_default();
            options.insert(TWO_FACTOR.to_owned(), on);
            options.insert(TWO_FACTOR_TRUSTED.to_owned(), trusted.join("\n"));
        }
        // With the service off: whether the Keychain has a key, from the item's attributes
        // (no macOS prompt). The trusted controllers aren't known then.
        None => {
            #[cfg(target_os = "macos")]
            if let Ok(has) = crate::platform::macos_identity::keychain_has(crate::host_2fa::ACCOUNT)
            {
                let marked = Config::get_option(crate::host_2fa::ON_MARKER) == "Y";
                let state = match (has, marked) {
                    (true, _) => "Y",
                    (false, true) => "unreadable",
                    (false, false) => "N",
                };
                options.insert(TWO_FACTOR.to_owned(), state.to_owned());
            }
        }
    }
    println!("{}", report(&options));
}

/// Only in `--host-options`'s report: two-factor login, and the controllers it trusts.
const TWO_FACTOR: &str = "rd-2fa";
const TWO_FACTOR_TRUSTED: &str = "rd-2fa-trusted";

/// With the service off: a password in the Keychain, where `--server` keeps it, or one the
/// file still holds from before (decision 0044). This process doesn't read the item.
fn password_saved() -> bool {
    if Config::has_permanent_password() {
        return true;
    }
    #[cfg(target_os = "macos")]
    {
        crate::platform::macos_identity::keychain_has(
            hbb_common::config::secret_store::HOST_PASSWORD_ACCOUNT,
        )
        .unwrap_or(false)
    }
    #[cfg(not(target_os = "macos"))]
    false
}

/// Only in `--host-options`'s report: whether a permanent password is set.
const PASSWORD_SET: &str = "rd-password-set";

/// The running `--server`'s options, or this user's file while the service is off or doesn't
/// answer. Unlike `ipc::get_options` it stores nothing: the app reads it every 30 s, and a store
/// would write the engine's copy over the file, a hand edit included.
fn running_options() -> HashMap<String, String> {
    match ask_running() {
        Running::Options(options) => options,
        Running::Off | Running::Refused => Config::get_options(),
    }
}

/// What the main IPC socket says.
enum Running {
    /// The running `--server`'s options.
    Options(HashMap<String, String>),
    /// No `--server` listens.
    Off,
    /// One listens but closed the connection, or didn't answer within a second.
    Refused,
}

/// Whether an engine (`--server`) of this user runs, whatever its socket says. A program can
/// take the socket away from a running engine, which goes on with its settings in memory; a
/// command that took that for "off" would write the file the engine doesn't read and report it
/// done (decision 0044). Any `--server` of this binary's name counts, the owner's or not.
pub(crate) fn engine_process_running() -> bool {
    let own_name = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.file_name().map(|name| name.to_owned()));
    let Some(own_name) = own_name else {
        return true;
    };
    let uid = unsafe { hbb_common::libc::getuid() };
    let me = std::process::id() as usize;
    let mut sys = hbb_common::sysinfo::System::new();
    sys.refresh_processes();
    sys.processes().iter().any(|(pid, process)| {
        usize::from(*pid) != me
            && process.user_id().is_some_and(|owner| **owner == uid)
            && process.exe().file_name() == Some(own_name.as_os_str())
            && process.cmd().iter().skip(1).any(|arg| arg == "--server")
    })
}

#[tokio::main(flavor = "current_thread")]
async fn ask_running() -> Running {
    use crate::ipc::{connect, Data};
    let mut conn = match connect(1000, "").await {
        Ok(conn) => conn,
        Err(err) if crate::ipc::is_listener_refused(&err) => return Running::Refused,
        Err(_) if engine_process_running() => return Running::Refused,
        Err(_) => return Running::Off,
    };
    if conn.send(&Data::Options(None)).await.is_ok() {
        if let Ok(Some(Data::Options(Some(options)))) = conn.next_timeout(1000).await {
            return Running::Options(options);
        }
    }
    Running::Refused
}

/// Why a setting can't reach a `--server` that refuses it. The host's main IPC socket answers
/// only its own code, and this rdmcd talks only to its own (decisions 0043, 0044), so this is
/// most likely the rdmcd of another copy or build of the server app; the change would otherwise
/// look done and not be.
pub(crate) fn refused_by_running_engine() -> Option<&'static str> {
    matches!(ask_running(), Running::Refused).then_some(REFUSED)
}

const REFUSED: &str = "the running engine didn't answer: it answers only its own rdmcd, so \
    another copy of Remote Display MC Server may have started it. Turn the service off and on \
    in this app";

const SERVICE_OFF: &str = "the service is off; the running engine stores the password";

const NOT_CONFIRMED: &str = "macOS didn't confirm this Mac's owner";

/// The host policy's own messages on the main socket: a password change carrying the current
/// password (or none, for macOS's owner check), and one server app setting (decision 0044).
pub(crate) const IPC_SET_PASSWORD: &str = "rdmc-set-permanent-password";
pub(crate) const IPC_SET_HOST_OPTION: &str = "rdmc-set-host-option";
/// Ends one logged-in session, by the id rdmc-sessions.json gives it (decision 0045). No owner
/// check: it only takes access away.
pub(crate) const IPC_CLOSE_SESSION: &str = "rdmc-close-session";
/// "Y" once a password was set through the engine's own check, which needs PASSWORD_MIN_CHARS:
/// the server app suggests a longer password while it isn't.
const STRONG_PASSWORD: &str = "rd-password-strong";

/// What the main socket never hands out: the stored password hash (it works like the password)
/// and the other passwords.
const SECRET_READS: [&str; 3] = [
    "permanent-password-storage-and-salt",
    "temporary-password",
    "unlock-pin",
];
/// What it never takes in a plain write: the password and what a login checks it with.
const GUARDED_WRITES: [&str; 5] = [
    "permanent-password",
    "salt",
    "id",
    "unlock-pin",
    "temporary-password",
];

pub(crate) enum Asked {
    /// The running `--server`'s answer: what it sent back after "Y:" (empty after "Y"), or why
    /// not.
    Answer(Result<String, String>),
    /// No `--server` listens.
    Off,
    /// One listens but closed the connection, or didn't answer in time.
    Refused,
}

/// Sends one of the policy's messages to the running `--server` and waits for its answer,
/// which can take as long as the owner takes to answer macOS's check.
#[tokio::main(flavor = "current_thread")]
pub(crate) async fn ask_running_to(name: &str, payload: String) -> Asked {
    ask(name, payload, (OWNER_CHECK_TIMEOUT_SECS as u64 + 10) * 1000).await
}

/// The same for a question no owner check holds up: an engine from before it, which doesn't
/// answer, is Refused after two seconds rather than two minutes.
#[tokio::main(flavor = "current_thread")]
pub(crate) async fn ask_running_briefly(name: &str, payload: String) -> Asked {
    ask(name, payload, 2000).await
}

async fn ask(name: &str, payload: String, wait: u64) -> Asked {
    use crate::ipc::{connect, Data};
    let mut conn = match connect(1000, "").await {
        Ok(conn) => conn,
        Err(err) if crate::ipc::is_listener_refused(&err) => return Asked::Refused,
        Err(_) if engine_process_running() => return Asked::Refused,
        Err(_) => return Asked::Off,
    };
    if conn
        .send(&Data::Config((name.to_owned(), Some(payload))))
        .await
        .is_err()
    {
        return Asked::Refused;
    }
    match conn.next_timeout(wait).await {
        Ok(Some(Data::Config((answer, Some(value))))) if answer == name => {
            Asked::Answer(match (value.strip_prefix("N:"), value.strip_prefix("Y:")) {
                (None, None) if value == "Y" => Ok(String::new()),
                (None, Some(data)) => Ok(data.to_owned()),
                (Some(why), _) => Err(why.to_owned()),
                (None, None) => Err(value),
            })
        }
        _ => Asked::Refused,
    }
}

/// In the running `--server`, before its main socket's handler: true when this took care of
/// `data` (answered, applied or refused it), false to let the handler go on.
pub(crate) async fn guard_ipc(data: &crate::ipc::Data, stream: &mut crate::ipc::Connection) -> bool {
    use crate::ipc::Data;
    let refuse = |what: &str| {
        hbb_common::throttled_log!(
            Duration::from_secs(5),
            warn,
            "host policy: refused {what} over IPC (decision 0044)"
        );
    };
    match data {
        Data::Config((name, None)) if SECRET_READS.contains(&name.as_str()) => {
            // No warning: only this engine's own code gets this far, and upstream's status
            // loop (`ui_interface::check_connect_status_`) asks for the temporary password
            // every second. The answer is empty all the same.
            log::debug!("host policy: no {name} over IPC (decision 0044)");
            hbb_common::allow_err!(stream.send(&Data::Config((name.clone(), None))).await);
            true
        }
        Data::Config((name, Some(payload))) if name == IPC_SET_PASSWORD => {
            let result = change_password(payload).await;
            reply(stream, name, result).await;
            true
        }
        Data::Config((name, Some(payload))) if name == IPC_SET_HOST_OPTION => {
            let result = set_host_option_running(payload).await;
            reply(stream, name, result).await;
            true
        }
        Data::Config((name, Some(payload))) if name == IPC_CLOSE_SESSION => {
            let result = close_session(payload);
            reply(stream, name, result).await;
            true
        }
        // Two-factor login (decision 0048); a set-up's new key comes back after "Y:".
        Data::Config((name, Some(payload))) if name.starts_with("rdmc-2fa-") => {
            let value = match crate::host_2fa::handle_ipc(name, payload).await {
                Some(Ok(data)) if data.is_empty() => "Y".to_owned(),
                Some(Ok(data)) => format!("Y:{data}"),
                Some(Err(err)) => format!("N:{err}"),
                None => "N:unknown request".to_owned(),
            };
            hbb_common::allow_err!(
                stream
                    .send(&crate::ipc::Data::Config((name.clone(), Some(value))))
                    .await
            );
            true
        }
        Data::Config((name, Some(_))) if GUARDED_WRITES.contains(&name.as_str()) => {
            refuse(name);
            if name == "permanent-password" {
                hbb_common::allow_err!(
                    stream
                        .send(&Data::Config((name.clone(), Some("N".to_owned()))))
                        .await
                );
            }
            true
        }
        Data::SyncConfig(_) | Data::ConfirmedKey(_) | Data::Socks(Some(_)) => {
            refuse("a configuration read or write");
            hbb_common::allow_err!(
                stream
                    .send(&Data::SecurityConfigError(
                        "Remote Display MC Server doesn't hand out or take its whole configuration"
                            .to_owned()
                    ))
                    .await
            );
            true
        }
        Data::Options(Some(options)) => match guarded_option_change(options) {
            None => false,
            Some(key) => {
                refuse(&format!("a change of {key}"));
                hbb_common::allow_err!(
                    stream
                        .send(&Data::SecurityConfigError(format!(
                            "{key} changes only through rdmcd --set-host-option"
                        )))
                        .await
                );
                true
            }
        },
        _ => false,
    }
}

async fn reply(stream: &mut crate::ipc::Connection, name: &str, result: Result<(), String>) {
    let value = match result {
        Ok(()) => "Y".to_owned(),
        Err(err) => format!("N:{err}"),
    };
    hbb_common::allow_err!(
        stream
            .send(&crate::ipc::Data::Config((name.to_owned(), Some(value))))
            .await
    );
}

/// The first key a plain options write would change, other than the camera and microphone
/// switch (`--set-device-forward`); None when it changes nothing else.
fn guarded_option_change(new: &HashMap<String, String>) -> Option<String> {
    let current = Config::get_options();
    let value = |map: &HashMap<String, String>, key: &str| map.get(key).cloned().unwrap_or_default();
    let mut keys: Vec<&String> = current.keys().chain(new.keys()).collect();
    keys.sort();
    keys.dedup();
    keys.into_iter()
        .filter(|key| !base::config::keys::IPC_PRESERVED_KEYS.contains(&key.as_str()))
        .filter(|key| key.as_str() != crate::server::device_forward::OPTION)
        .find(|key| value(&current, key) != value(new, key))
        .cloned()
}

#[derive(serde::Serialize, serde::Deserialize)]
struct PasswordChange {
    /// The current password; None asks macOS to confirm the owner instead (no password yet,
    /// or a forgotten one).
    current: Option<String>,
    new: String,
}

/// Wrong current passwords in a row, in this run of the engine.
fn wrong_current_passwords() -> &'static hbb_common::tokio::sync::Mutex<u32> {
    static WRONG: std::sync::OnceLock<hbb_common::tokio::sync::Mutex<u32>> =
        std::sync::OnceLock::new();
    WRONG.get_or_init(|| hbb_common::tokio::sync::Mutex::new(0))
}
const WRONG_CURRENT_LIMIT: u32 = 5;

/// In the running `--server`: a password change, once the owner is confirmed.
async fn change_password(payload: &str) -> Result<(), String> {
    let change: PasswordChange =
        serde_json::from_str(payload).map_err(|_| "unreadable request".to_owned())?;
    if let Some(problem) = new_password_problem(&change.new) {
        return Err(problem);
    }
    match &change.current {
        Some(current) => {
            // One check at a time; a wrong one answers after a second, and after several in a
            // row the owner must confirm as well, so a program can't guess on and on.
            let mut wrong = wrong_current_passwords().lock().await;
            if !current_password_matches(current) {
                *wrong += 1;
                log::warn!(
                    "host policy: a password change with a wrong current password ({} in a row)",
                    *wrong
                );
                hbb_common::tokio::time::sleep(Duration::from_secs(1)).await;
                return Err("the current password is wrong".to_owned());
            }
            if *wrong >= WRONG_CURRENT_LIMIT {
                confirm_owner_async(
                    "change the Remote Display MC password after several wrong current passwords",
                )
                .await?;
            }
            *wrong = 0;
        }
        None => {
            let reason = if Config::has_permanent_password() {
                "replace the Remote Display MC password without the current one"
            } else {
                "set the password that lets other Macs control this one"
            };
            confirm_owner_async(reason).await?;
            *wrong_current_passwords().lock().await = 0;
        }
    }
    if !crate::ipc::apply_permanent_password(change.new).await {
        return Err("the engine didn't store it".to_owned());
    }
    let mut options = Config::get_options();
    options.insert(STRONG_PASSWORD.to_owned(), "Y".to_owned());
    if let Err(err) = crate::ipc::apply_options(options).await {
        log::warn!("host policy: couldn't note the password's length: {err}");
    }
    log::info!("host policy: the permanent password was changed");
    Ok(())
}

/// In the running `--server`: one server app setting, once the owner is confirmed when it
/// weakens the host.
async fn set_host_option_running(payload: &str) -> Result<(), String> {
    let [key, value]: [String; 2] =
        serde_json::from_str(payload).map_err(|_| "unreadable request".to_owned())?;
    let mut options = Config::get_options();
    let stored = change_host_option(&mut options, &key, &value)?;
    if let Some(reason) = weakens(&key, &stored) {
        confirm_owner_async(&reason).await?;
        // The owner may have taken a while, and other settings may have changed meanwhile:
        // apply this one to the options as they are now, not to the copy read before.
        options = Config::get_options();
        change_host_option(&mut options, &key, &value)?;
    }
    crate::ipc::apply_options(options).await?;
    log::info!("host policy: {key} set to {stored:?}");
    Ok(())
}

/// One owner check at a time, and none for five seconds after one was refused. A program of
/// this user can still ask first, just before the server app does, or keep a dialog up most of
/// the time: the engine can't tell who asked (decision 0044). The dialog names the change.
static OWNER_CHECK: Mutex<Option<Instant>> = Mutex::new(None);
static OWNER_CHECK_BUSY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

pub(crate) async fn confirm_owner_async(reason: &str) -> Result<(), String> {
    use std::sync::atomic::Ordering;
    if OWNER_CHECK
        .lock()
        .unwrap()
        .is_some_and(|refused| refused.elapsed() < Duration::from_secs(5))
    {
        return Err("macOS didn't confirm this Mac's owner a moment ago; try again in a few \
            seconds"
            .to_owned());
    }
    if OWNER_CHECK_BUSY.swap(true, Ordering::SeqCst) {
        return Err("another change is waiting for the owner's answer".to_owned());
    }
    let reason = reason.to_owned();
    let confirmed = tokio::task::spawn_blocking(move || confirm_owner(&reason))
        .await
        .unwrap_or(false);
    OWNER_CHECK_BUSY.store(false, Ordering::SeqCst);
    *OWNER_CHECK.lock().unwrap() = (!confirmed).then(Instant::now);
    if confirmed {
        Ok(())
    } else {
        Err(NOT_CONFIRMED.to_owned())
    }
}

/// `rdmcd --set-lan-password [--forgot]`, everything on stdin (an argument shows in `ps` for
/// every user): while a password is set, the current one on the first line and the new one on
/// the second; with no password yet, or with `--forgot`, only the new one, and macOS confirms
/// the Mac's owner (Touch ID or the login password) instead. The running `--server` checks
/// either and stores the password (decision 0044).
pub fn cli_set_lan_password(args: &[String]) {
    let forgot = match args {
        [_] => false,
        [_, flag] if flag == "--forgot" => true,
        _ => {
            println!("set-lan-password failed: the passwords go on stdin");
            return;
        }
    };
    // The running engine knows; this process doesn't read the Keychain (decision 0044).
    let has_password = match crate::ipc::get_config("permanent-password-set") {
        Ok(set) => set.as_deref() == Some("Y"),
        Err(err) if crate::ipc::is_listener_refused(&err) => {
            println!("set-lan-password failed: {REFUSED}");
            return;
        }
        Err(_) => {
            println!("set-lan-password failed: {SERVICE_OFF}");
            return;
        }
    };
    let mut lines = std::io::stdin().lines();
    let mut next_line = || {
        lines
            .next()
            .and_then(|line| line.ok())
            .map(|line| line.trim_end_matches('\r').to_owned())
    };
    let current = if !forgot && has_password {
        Some(next_line().unwrap_or_default())
    } else {
        None
    };
    let Some(password) = next_line().filter(|p| !p.is_empty()) else {
        println!("set-lan-password failed: no password on stdin");
        return;
    };
    // A line left over means the caller counted a current password this Mac doesn't have
    // (or no usable one): storing the first line would set the "current" text instead.
    if next_line().is_some_and(|line| !line.is_empty()) {
        if forgot || has_password {
            println!("set-lan-password failed: more lines on stdin than expected");
        } else {
            println!(
                "set-lan-password failed: this Mac has no usable password; send only the new one"
            );
        }
        return;
    }
    if let Some(problem) = new_password_problem(&password) {
        println!("set-lan-password failed: {problem}");
        return;
    }
    let payload = serde_json::to_string(&PasswordChange {
        current,
        new: password,
    })
    .unwrap_or_default();
    match ask_running_to(IPC_SET_PASSWORD, payload) {
        Asked::Answer(Ok(_)) => println!("Done!"),
        Asked::Answer(Err(err)) => println!("set-lan-password failed: {err}"),
        Asked::Refused => println!("set-lan-password failed: {REFUSED}"),
        Asked::Off => println!("set-lan-password failed: {SERVICE_OFF}"),
    }
}

fn new_password_problem(password: &str) -> Option<String> {
    (password.chars().count() < PASSWORD_MIN_CHARS)
        .then(|| format!("use at least {PASSWORD_MIN_CHARS} characters"))
}

/// Against the stored permanent password, read from this user's configuration file.
fn current_password_matches(input: &str) -> bool {
    if input.is_empty() {
        return false;
    }
    let (storage, salt) = Config::get_local_permanent_password_storage_and_salt();
    match decode_permanent_password_h1_from_storage(&storage) {
        Some(stored) => {
            !salt.is_empty()
                && hbb_common::sodiumoxide::utils::memcmp(
                    &compute_permanent_password_h1(input, &salt),
                    &stored,
                )
        }
        // Storage from before hashing, which loading the configuration normally migrates.
        None => {
            let (plain, _, _) =
                hbb_common::password_security::decrypt_str_or_original(&storage, "00");
            !plain.is_empty() && plain == input
        }
    }
}

/// macOS's own check of the Mac's owner (Touch ID or the login password), in its own dialog:
/// "rdmcd is trying to <reason>". Blocks until answered, or OWNER_CHECK_TIMEOUT_SECS.
#[cfg(target_os = "macos")]
fn confirm_owner(reason: &str) -> bool {
    extern "C" {
        fn MacConfirmOwner(reason: *const std::os::raw::c_char, timeout_secs: i32) -> i32;
    }
    // A CString, not a c"" literal: flutter_rust_bridge_codegen 1.80.1 parses the whole crate
    // with syn 1, which panics on C string literals, so the bridge couldn't be generated.
    let Ok(reason) = std::ffi::CString::new(reason) else {
        return false;
    };
    let confirmed = unsafe { MacConfirmOwner(reason.as_ptr(), OWNER_CHECK_TIMEOUT_SECS) == 1 };
    log::info!(
        "host policy: owner check {}",
        if confirmed { "confirmed" } else { "not confirmed" }
    );
    confirmed
}

#[cfg(not(target_os = "macos"))]
fn confirm_owner(_reason: &str) -> bool {
    let _ = OWNER_CHECK_TIMEOUT_SECS;
    false
}

/// A fixed one-second window of replies, for the whole responder.
struct ReplyBudget {
    window: Option<Instant>,
    used: u32,
}

impl ReplyBudget {
    fn take(&mut self, now: Instant) -> bool {
        match self.window {
            Some(start) if now.duration_since(start) < Duration::from_secs(1) => {
                if self.used >= DISCOVERY_REPLIES_PER_SECOND {
                    return false;
                }
                self.used += 1;
            }
            _ => {
                self.window = Some(now);
                self.used = 1;
            }
        }
        true
    }
}

static DISCOVERY_BUDGET: Mutex<ReplyBudget> = Mutex::new(ReplyBudget {
    window: None,
    used: 0,
});

/// Whether the LAN discovery responder answers a ping from `ip`: an address the whitelist
/// leaves out gets no reply, and the responder sends at most ten a second, whoever asks.
pub fn may_answer_discovery(ip: IpAddr) -> bool {
    crate::host_key::whitelisted(ip) && DISCOVERY_BUDGET.lock().unwrap().take(Instant::now())
}

/// Whether the host locks the Mac as connection `conn_id` closes: the owner's switch is on,
/// `conn_id` is a logged-in remote-desktop session, and no other one is left.
pub fn lock_after_last_session(conn_id: i32) -> bool {
    use crate::server::{AuthConnType, AUTHED_CONNS};
    if !Config::get_bool_option(LOCK_AFTER_LAST_SESSION) {
        return false;
    }
    let conns = AUTHED_CONNS.lock().unwrap();
    let remote = |c: &&crate::server::AuthedConn| c.conn_type == AuthConnType::Remote;
    conns.iter().filter(remote).any(|c| c.conn_id == conn_id)
        && !conns.iter().filter(remote).any(|c| c.conn_id != conn_id)
}

/// Declares user activity for five seconds, so a sleeping display wakes for a session that
/// has just logged in (upstream did this for every TCP connection, before any login).
pub fn wake_display() {
    #[cfg(target_os = "macos")]
    if let Ok(task) = std::process::Command::new("/usr/bin/caffeinate")
        .arg("-u")
        .arg("-t 5")
        .spawn()
    {
        crate::server::CHILD_PROCESS.lock().unwrap().push(task);
        log::info!("wake up macos");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_server_app_sets_only_its_own_settings() {
        assert_eq!(
            host_option_value("enable-terminal", "Y").as_deref(),
            Some("Y")
        );
        assert_eq!(
            host_option_value("rd-lock-after-last-session", "N").as_deref(),
            Some("N")
        );
        assert_eq!(host_option_value("enable-terminal", "yes"), None);
        assert_eq!(
            host_option_value("whitelist", "tailscale").as_deref(),
            Some(TAILSCALE_ONLY)
        );
        assert_eq!(host_option_value("whitelist", "").as_deref(), Some(""));
        assert_eq!(host_option_value("whitelist", "0.0.0.0"), None);
        assert_eq!(
            host_option_value("access-mode", "view").as_deref(),
            Some("view")
        );
        assert_eq!(host_option_value("access-mode", "full"), None);
        assert_eq!(
            host_option_value("auto-disconnect-timeout", "30").as_deref(),
            Some("30")
        );
        assert_eq!(host_option_value("auto-disconnect-timeout", "0"), None);
        for (key, value) in [
            ("custom-rendezvous-server", "example.com"),
            ("approve-mode", "click"),
            ("verification-method", "use-both-passwords"),
            ("enable-camera", "Y"),
        ] {
            assert_eq!(host_option_value(key, value), None, "{key}");
        }
    }

    #[test]
    fn a_report_shows_the_defaults_in_effect() {
        let options: HashMap<String, String> = [
            ("enable-terminal", "N"),
            ("enable-tunnel", "Y"),
            ("whitelist", TAILSCALE_ONLY),
            ("approve-mode", "password"),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), v.to_owned()))
        .collect();
        let report: HashMap<String, String> = serde_json::from_str(&report(&options)).unwrap();
        assert_eq!(report["enable-terminal"], "N");
        assert_eq!(report["enable-tunnel"], "Y");
        // Absent: an enable- key is on, an allow- key off, the fork's lock on.
        assert_eq!(report["enable-privacy-mode"], "Y");
        assert_eq!(report["allow-auto-disconnect"], "N");
        assert_eq!(report["keep-awake-during-incoming-sessions"], "Y");
        assert_eq!(report["rd-lock-after-last-session"], "Y");
        assert_eq!(report["auto-disconnect-timeout"], "10");
        assert_eq!(report["whitelist"], TAILSCALE_ONLY);
        assert_eq!(report["approve-mode"], "password");
        assert_eq!(report["custom-rendezvous-server"], "");
    }

    #[test]
    fn tailscale_only_admits_tailscale_addresses_only() {
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();
        for admitted in [
            "100.64.0.1",
            "100.101.102.103",
            "100.127.255.254",
            "fd7a:115c:a1e0::5",
        ] {
            assert!(
                crate::host_key::whitelist_admits(TAILSCALE_ONLY, ip(admitted)),
                "{admitted}"
            );
        }
        for refused in [
            "127.0.0.1",
            "192.168.1.5",
            "100.128.0.1",
            "::1",
            "fd7a:115c:a1e1::5",
        ] {
            assert!(
                !crate::host_key::whitelist_admits(TAILSCALE_ONLY, ip(refused)),
                "{refused}"
            );
        }
        assert!(crate::host_key::whitelist_admits("", ip("192.168.1.5")));
        assert!(crate::host_key::whitelist_admits(
            "0.0.0.0",
            ip("192.168.1.5")
        ));
    }

    #[test]
    fn whitelist_entries_are_trimmed() {
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();
        let raw = "192.168.1.10, 100.64.0.0/10 ,";
        assert!(crate::host_key::whitelist_admits(raw, ip("192.168.1.10")));
        assert!(crate::host_key::whitelist_admits(raw, ip("100.100.1.1")));
        assert!(!crate::host_key::whitelist_admits(raw, ip("192.168.1.11")));
    }

    #[test]
    fn an_ipv4_compatible_source_is_not_taken_for_a_tailscale_address() {
        use crate::host_key::{source_for_whitelist, whitelist_admits};
        let source = |s: &str| source_for_whitelist(s.parse().unwrap());
        assert!(!whitelist_admits(
            TAILSCALE_ONLY,
            source("[::100.64.0.1]:40000")
        ));
        assert!(whitelist_admits(
            TAILSCALE_ONLY,
            source("[::ffff:100.64.0.1]:40000")
        ));
        assert!(whitelist_admits(TAILSCALE_ONLY, source("100.64.0.1:40000")));
    }

    #[test]
    fn discovery_replies_are_limited_per_second() {
        let mut budget = ReplyBudget {
            window: None,
            used: 0,
        };
        let start = Instant::now();
        for _ in 0..DISCOVERY_REPLIES_PER_SECOND {
            assert!(budget.take(start));
        }
        assert!(!budget.take(start + Duration::from_millis(900)));
        assert!(budget.take(start + Duration::from_millis(1000)));
    }

    // remotedisplay: what needs the owner (decision 0044). With this test's own configuration:
    // nothing stored, so every power is at its default.
    #[test]
    fn turning_things_on_asks_for_the_owner_and_turning_them_off_does_not() {
        apply();
        for power in [
            "enable-terminal",
            "enable-file-transfer",
            "enable-tunnel",
            "enable-remote-restart",
        ] {
            assert!(weakens(power, "Y").is_some(), "{power}");
            assert!(weakens(power, "N").is_none(), "{power}");
        }
        assert!(weakens(LOCK_AFTER_LAST_SESSION, "N").is_some());
        assert!(weakens(LOCK_AFTER_LAST_SESSION, "Y").is_none());
        // No whitelist yet: setting one narrows, clearing one changes nothing.
        assert!(weakens("whitelist", TAILSCALE_ONLY).is_none());
        assert!(weakens("whitelist", "").is_none());
        assert!(weakens("access-mode", "view").is_none());
        for (key, value) in [
            ("enable-privacy-mode", "Y"),
            ("enable-lan-discovery", "Y"),
            ("keep-awake-during-incoming-sessions", "N"),
            ("allow-auto-disconnect", "Y"),
        ] {
            assert!(weakens(key, value).is_none(), "{key}");
        }
    }

    #[test]
    fn a_plain_options_write_may_change_only_the_device_forward_switch() {
        // As in the running engine: the held keys are in place before anything is compared.
        apply();
        let current = Config::get_options();
        let mut forward = current.clone();
        forward.insert(
            crate::server::device_forward::OPTION.to_owned(),
            "Y".to_owned(),
        );
        assert_eq!(guarded_option_change(&forward), None);
        let mut terminal = current.clone();
        terminal.insert("enable-terminal".to_owned(), "Y".to_owned());
        assert_eq!(
            guarded_option_change(&terminal).as_deref(),
            Some("enable-terminal")
        );
        let mut whitelist = current;
        whitelist.insert("whitelist".to_owned(), "0.0.0.0".to_owned());
        assert_eq!(guarded_option_change(&whitelist).as_deref(), Some("whitelist"));
    }

    #[test]
    fn a_password_request_carries_the_current_password_or_none() {
        let with: PasswordChange =
            serde_json::from_str(r#"{"current":"old-one-here","new":"twelve-chars"}"#).unwrap();
        assert_eq!(with.current.as_deref(), Some("old-one-here"));
        let without: PasswordChange =
            serde_json::from_str(r#"{"current":null,"new":"twelve-chars"}"#).unwrap();
        assert!(without.current.is_none());
    }

    // The guard on a real IPC connection, from both ends (decision 0044). No request here
    // reaches the owner's check: it would put a dialog on the screen.
    #[tokio::test(flavor = "multi_thread")]
    async fn the_host_ipc_hands_out_no_secrets_and_takes_no_weakening_write() {
        use crate::ipc::{ConnectionTmpl, Data};
        use parity_tokio_ipc::Endpoint;
        let path = std::env::temp_dir()
            .join(format!("rdmc-guard-{}", std::process::id()))
            .to_string_lossy()
            .to_string();
        std::fs::remove_file(&path).ok();
        let mut incoming = Endpoint::new(path.clone()).incoming().unwrap();
        let mut peer = ConnectionTmpl::new(Endpoint::connect(&path).await.unwrap());
        let mut host = ConnectionTmpl::new(incoming.next().await.unwrap().unwrap());
        std::fs::remove_file(&path).ok();

        async fn answer<T>(
            host: &mut crate::ipc::Connection,
            peer: &mut ConnectionTmpl<T>,
            data: Data,
        ) -> (bool, Option<Data>)
        where
            T: tokio::io::AsyncRead + tokio::io::AsyncWrite + std::marker::Unpin,
        {
            let handled = guard_ipc(&data, host).await;
            let reply = if handled {
                peer.next_timeout(2000).await.ok().flatten()
            } else {
                None
            };
            (handled, reply)
        }
        for name in SECRET_READS {
            let (handled, reply) =
                answer(&mut host, &mut peer, Data::Config((name.to_string(), None))).await;
            assert!(handled, "{name}");
            assert!(
                matches!(&reply, Some(Data::Config((n, None))) if n == name),
                "{name}: {reply:?}"
            );
        }
        let (handled, reply) = answer(
            &mut host,
            &mut peer,
            Data::Config(("permanent-password".to_owned(), Some("new-one-of-twelve".to_owned()))),
        )
        .await;
        assert!(handled);
        assert!(matches!(&reply, Some(Data::Config((_, Some(v)))) if v == "N"), "{reply:?}");
        for name in ["salt", "id", "unlock-pin", "temporary-password"] {
            // Refused without an answer, as upstream's handler gives none.
            let data = Data::Config((name.to_owned(), Some("x".to_owned())));
            assert!(guard_ipc(&data, &mut host).await, "{name}");
        }
        let (handled, reply) = answer(&mut host, &mut peer, Data::SyncConfig(None)).await;
        assert!(handled);
        assert!(matches!(reply, Some(Data::SecurityConfigError(_))), "{reply:?}");
        let mut options = Config::get_options();
        options.insert(keys::OPTION_ENABLE_TERMINAL.to_owned(), "Y".to_owned());
        let (handled, reply) = answer(&mut host, &mut peer, Data::Options(Some(options))).await;
        assert!(handled);
        assert!(matches!(reply, Some(Data::SecurityConfigError(_))), "{reply:?}");
        // A wrong current password is refused before anything asks the owner.
        let request = r#"{"current":"not-the-password","new":"a-new-one-of-twelve"}"#;
        let (handled, reply) = answer(
            &mut host,
            &mut peer,
            Data::Config((IPC_SET_PASSWORD.to_owned(), Some(request.to_owned()))),
        )
        .await;
        assert!(handled);
        assert!(
            matches!(&reply, Some(Data::Config((_, Some(v)))) if v.starts_with("N:")),
            "{reply:?}"
        );
        // Everything else goes on to the engine's own handler.
        let (handled, _) = answer(&mut host, &mut peer, Data::Options(None)).await;
        assert!(!handled);
        let (handled, _) = answer(
            &mut host,
            &mut peer,
            Data::Config(("permanent-password-set".to_owned(), None)),
        )
        .await;
        assert!(!handled);
    }

    #[test]
    fn a_new_password_needs_twelve_characters() {
        assert!(new_password_problem("short-pass1").is_some());
        assert!(new_password_problem("twelve-chars").is_none());
        // Characters, not bytes.
        assert!(new_password_problem("ééééééééééé").is_some());
    }

    #[test]
    fn close_session_takes_an_id_and_maybe_its_login_time() {
        // No session is logged in in a test: each well-formed request finds none.
        let none = "no logged-in session has id 7; it may have ended already";
        assert_eq!(close_session("7").unwrap_err(), none);
        assert_eq!(close_session(" 7 1798227725 ").unwrap_err(), none);
        assert_eq!(close_session("abc").unwrap_err(), "\"abc\" is not a session id");
        assert_eq!(close_session("").unwrap_err(), "\"\" is not a session id");
        assert_eq!(close_session("7 soon").unwrap_err(), "\"soon\" is not a login time");
        assert_eq!(close_session("7 -1").unwrap_err(), "\"-1\" is not a login time");
        assert_eq!(close_session("7 1 2").unwrap_err(), "\"7 1 2\" is not a session id");
    }
}
