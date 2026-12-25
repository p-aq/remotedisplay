//! remotedisplay: the host's policy and the owner's settings (decision 0042).
//!
//! The server app changes settings only through `rdmcd --set-host-option`, which accepts the
//! keys and values below and nothing else, and shows what is in effect through
//! `rdmcd --host-options`. Powers this fork's controller never offers are off unless the
//! owner turns them on. The keys that keep the host serverless and password-only are put
//! back at every start of `--server` when the file says otherwise, and held for the life of
//! that process, whatever the file or an IPC client says. None of this stops code that runs
//! as the same user, which can edit the configuration and reach the engine's IPC (package D).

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
const SWITCHES: [&str; 9] = [
    keys::OPTION_ENABLE_TERMINAL,
    keys::OPTION_ENABLE_FILE_TRANSFER,
    keys::OPTION_ENABLE_TUNNEL,
    keys::OPTION_ENABLE_REMOTE_RESTART,
    keys::OPTION_ENABLE_PRIVACY_MODE,
    keys::OPTION_ENABLE_LAN_DISCOVERY,
    keys::OPTION_KEEP_AWAKE_DURING_INCOMING_SESSIONS,
    keys::OPTION_ALLOW_AUTO_DISCONNECT,
    LOCK_AFTER_LAST_SESSION,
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
    serde_json::to_string(&out).unwrap_or_default()
}

/// `rdmcd --set-host-option <key> <value>`: one of the server app's settings, on the running
/// `--server` over IPC, or in the file while the service is off.
pub fn cli_set_host_option(args: &[String]) {
    let [_, key, value] = args else {
        println!("set-host-option failed: use --set-host-option <key> <value>");
        return;
    };
    let Some(value) = host_option_value(key, value) else {
        println!("set-host-option failed: {key} = {value:?} is not a setting this app changes");
        return;
    };
    apply();
    let mut options = match ask_running() {
        Running::Options(options) => options,
        Running::Off => Config::get_options(),
        Running::Refused => {
            println!("set-host-option failed: {REFUSED}");
            return;
        }
    };
    if value.is_empty() {
        options.remove(key.as_str());
    } else {
        options.insert(key.to_owned(), value);
    }
    match crate::ipc::set_options(options) {
        Ok(()) => println!("Done!"),
        Err(err) => println!("set-host-option failed: {err}"),
    }
}

/// `rdmcd --host-options`: the settings in effect, as JSON.
pub fn cli_host_options() {
    apply();
    println!("{}", report(&running_options()));
}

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

#[tokio::main(flavor = "current_thread")]
async fn ask_running() -> Running {
    use crate::ipc::{connect, Data};
    let Ok(mut conn) = connect(1000, "").await else {
        return Running::Off;
    };
    if conn.send(&Data::Options(None)).await.is_ok() {
        if let Ok(Some(Data::Options(Some(options)))) = conn.next_timeout(1000).await {
            return Running::Options(options);
        }
    }
    Running::Refused
}

/// Why a setting can't reach a `--server` that refuses it. The host's main IPC socket answers
/// only its own executable (decision 0043), so this is most likely the rdmcd of another copy of
/// the server app; the change would otherwise look done and not be.
pub(crate) fn refused_by_running_engine() -> Option<&'static str> {
    matches!(ask_running(), Running::Refused).then_some(REFUSED)
}

const REFUSED: &str = "the running engine didn't answer: it answers only its own rdmcd, so \
    another copy of Remote Display MC Server may have started it. Turn the service off and on \
    in this app";

/// `rdmcd --set-lan-password [--forgot]`, everything on stdin (an argument shows in `ps` for
/// every user): while a password is set, the current one on the first line and the new one on
/// the second; with no password yet, or with `--forgot`, only the new one. `--forgot` asks
/// macOS to confirm the Mac's owner (Touch ID or the login password) instead.
pub fn cli_set_lan_password(args: &[String]) {
    let forgot = match args {
        [_] => false,
        [_, flag] if flag == "--forgot" => true,
        _ => {
            println!("set-lan-password failed: the passwords go on stdin");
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
    if !forgot && Config::has_permanent_password() {
        let current = next_line().unwrap_or_default();
        if !current_password_matches(&current) {
            println!("set-lan-password failed: the current password is wrong");
            return;
        }
    }
    let Some(password) = next_line().filter(|p| !p.is_empty()) else {
        println!("set-lan-password failed: no password on stdin");
        return;
    };
    // A line left over means the caller counted a current password this Mac doesn't have
    // (or no usable one): storing the first line would set the "current" text instead.
    if next_line().is_some_and(|line| !line.is_empty()) {
        if forgot || Config::has_permanent_password() {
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
    if let Some(problem) = refused_by_running_engine() {
        println!("set-lan-password failed: {problem}");
        return;
    }
    if forgot && !confirm_owner() {
        println!("set-lan-password failed: macOS didn't confirm this Mac's owner");
        return;
    }
    match crate::ipc::set_permanent_password(password) {
        Ok(_) => println!("Done!"),
        Err(err) => println!("set-lan-password failed: {err}"),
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

#[cfg(target_os = "macos")]
fn confirm_owner() -> bool {
    extern "C" {
        fn MacConfirmOwner(reason: *const std::os::raw::c_char, timeout_secs: i32) -> i32;
    }
    // A byte string, not a c"" literal: flutter_rust_bridge_codegen 1.80.1 parses the whole
    // crate with syn 1, which panics on C string literals, so the bridge couldn't be generated.
    let reason = b"replace the Remote Display MC password without the current one\0";
    unsafe { MacConfirmOwner(reason.as_ptr().cast(), OWNER_CHECK_TIMEOUT_SECS) == 1 }
}

#[cfg(not(target_os = "macos"))]
fn confirm_owner() -> bool {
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

    #[test]
    fn a_new_password_needs_twelve_characters() {
        assert!(new_password_problem("short-pass1").is_some());
        assert!(new_password_problem("twelve-chars").is_none());
        // Characters, not bytes.
        assert!(new_password_problem("ééééééééééé").is_some());
    }
}
