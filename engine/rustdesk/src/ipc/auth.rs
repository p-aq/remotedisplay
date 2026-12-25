use crate::ipc::{Connection, ConnectionTmpl};
#[cfg(all(windows, not(feature = "flutter")))]
use hbb_common::sha2::{Digest, Sha256};
#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
use hbb_common::{anyhow, bail, log, ResultType};
#[cfg(any(target_os = "linux", target_os = "macos"))]
use hbb_common::{
    libc,
    tokio::io::{AsyncRead, AsyncWrite},
};
#[cfg(windows)]
use parity_tokio_ipc::SecurityAttributes;
#[cfg(windows)]
use std::io;
#[cfg(all(windows, not(feature = "flutter")))]
use std::io::Read;
#[cfg(target_os = "macos")]
use std::os::unix::fs::MetadataExt;
#[cfg(any(target_os = "linux", target_os = "macos"))]
use std::os::unix::io::RawFd;
#[cfg(windows)]
use std::os::windows::io::AsRawHandle;
#[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
use std::{
    fs,
    path::{Path, PathBuf},
};
#[cfg(windows)]
use windows::Win32::{Foundation::HANDLE, System::Pipes::GetNamedPipeClientProcessId};

#[cfg(windows)]
#[inline]
pub(crate) fn is_windows_main_or_service_ipc(postfix: &str) -> bool {
    postfix.is_empty() || hbb_common::config::is_service_ipc_postfix(postfix)
}

#[cfg(windows)]
#[inline]
pub(crate) fn portable_service_listener_security_attributes() -> io::Result<SecurityAttributes> {
    let user_sid = crate::platform::windows::current_process_user_sid_string().map_err(|err| {
        io::Error::new(
            io::ErrorKind::Other,
            format!("failed to resolve current process SID: {}", err),
        )
    })?;
    // SDDL:
    // - `D:P`                => protected DACL (no inherited ACEs)
    // - `(A;;GA;;;SY)`       => allow GENERIC_ALL to LocalSystem
    // - `(A;;GA;;;{user_sid})` => allow GENERIC_ALL to current process user SID
    // References:
    // - Security Descriptor String Format: https://learn.microsoft.com/en-us/windows/win32/secauthz/security-descriptor-string-format
    // - ACE strings in SDDL: https://learn.microsoft.com/en-us/windows/win32/secauthz/ace-strings
    let sddl = format!("D:P(A;;GA;;;SY)(A;;GA;;;{user_sid})");
    SecurityAttributes::from_sddl(&sddl).map_err(|err| {
        io::Error::new(
            io::ErrorKind::Other,
            format!(
                "failed to build portable service listener security attributes from SDDL '{}': {}",
                sddl, err
            ),
        )
    })
}

#[cfg(target_os = "macos")]
#[inline]
fn macos_service_ipc_allows_gui_and_service_binaries(
    peer_exe: &Path,
    current_exe: &Path,
    postfix: &str,
) -> bool {
    if postfix != crate::POSTFIX_SERVICE {
        return false;
    }
    let Some(peer_dir) = peer_exe.parent() else {
        return false;
    };
    let Some(current_dir) = current_exe.parent() else {
        return false;
    };
    if !executable_paths_match(peer_dir, current_dir) {
        return false;
    }

    // On installed macOS builds, `_service` is listened by the `service` binary while the GUI
    // process connects from the app executable within the same app bundle.
    let gui_exe_name = std::ffi::OsString::from(crate::get_app_name());
    let gui_exe = gui_exe_name.as_os_str();
    let service_exe = std::ffi::OsStr::new("service");
    let allowed_exe = [Some(gui_exe), Some(service_exe)];
    let peer_name = peer_exe.file_name();
    let current_name = current_exe.file_name();
    allowed_exe
        .iter()
        .any(|name| os_str_eq_ignore_ascii_case(peer_name, *name))
        && allowed_exe
            .iter()
            .any(|name| os_str_eq_ignore_ascii_case(current_name, *name))
}

#[cfg(target_os = "windows")]
#[inline]
fn windows_portable_service_ipc_allows_logon_helper_executable(
    _peer_exe: &Path,
    postfix: &str,
) -> bool {
    if postfix != "_portable_service" {
        return false;
    }
    #[cfg(feature = "flutter")]
    {
        false
    }
    #[cfg(not(feature = "flutter"))]
    {
        let Some((_, expected)) = crate::platform::windows::portable_service_logon_helper_paths()
        else {
            return false;
        };
        let Ok(expected) = fs::canonicalize(expected) else {
            return false;
        };
        let Ok(current_exe) = current_exe_canonical_path() else {
            return false;
        };
        portable_service_helper_is_trusted(_peer_exe, &expected, &current_exe)
    }
}

#[cfg(windows)]
#[inline]
pub(crate) fn is_allowed_windows_session_scoped_peer(
    client_is_system: bool,
    client_session_id: Option<u32>,
    expected_session_id: Option<u32>,
) -> bool {
    client_is_system
        || matches!(
            (client_session_id, expected_session_id),
            (Some(client), Some(expected)) if client == expected
        )
}

#[cfg(windows)]
#[inline]
fn is_allowed_windows_portable_service_peer(
    client_is_system: Option<bool>,
    _client_session_id: Option<u32>,
    _expected_session_id: Option<u32>,
) -> bool {
    // Portable-service listener DACL includes SYSTEM and current-process SID.
    // In the portable-service path, current process is expected to run as SYSTEM,
    // and the higher-layer peer policy stays SYSTEM-only.
    matches!(client_is_system, Some(true))
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
#[inline]
pub(crate) fn is_allowed_service_peer_uid(peer_uid: u32, active_uid: Option<u32>) -> bool {
    // Root is allowed at the UID gate because the service side may run as root.
    // Callers still enforce executable matching before accepting service-scoped peers.
    peer_uid == 0 || active_uid.is_some_and(|uid| uid == peer_uid)
}

#[cfg(any(target_os = "linux", target_os = "macos", test))]
#[inline]
fn is_allowed_unix_main_peer_uid(peer_uid: Option<u32>, server_uid: u32) -> bool {
    peer_uid == Some(0) || peer_uid == Some(server_uid)
}

#[cfg(any(target_os = "linux", target_os = "macos", test))]
pub(super) fn verify_service_uid(peer_uid: Option<u32>) -> hbb_common::ResultType<()> {
    hbb_common::anyhow::ensure!(peer_uid == Some(0), "Unix IPC service peer is not root");
    Ok(())
}

#[cfg(target_os = "macos")]
#[inline]
fn console_owner_uid() -> Option<u32> {
    fs::metadata("/dev/console")
        .ok()
        .map(|metadata| metadata.uid())
}

#[cfg(target_os = "macos")]
#[inline]
fn active_uid_strict() -> Option<u32> {
    // Prefer the filesystem metadata over parsing external command output.
    console_owner_uid()
}

#[cfg(target_os = "linux")]
#[inline]
fn active_uid_strict() -> Option<u32> {
    let reported_uid_raw = crate::platform::linux::get_active_userid();
    let trimmed = reported_uid_raw.trim();
    if let Ok(uid) = trimmed.parse::<u32>() {
        return Some(uid);
    }
    if trimmed.is_empty() {
        log::debug!("Failed to resolve active user uid on linux: active uid is empty");
    } else {
        log::warn!("Failed to parse active user uid on linux: '{}'", trimmed);
    }
    None
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[inline]
pub(crate) fn active_uid() -> Option<u32> {
    active_uid_strict()
}

/// The active session uid read ONLY from the service-loop cache, never from a fresh (blocking) seat0
/// lookup. `None` on a cache miss. For hot, latency-sensitive, fail-closed re-auth on an async runtime
/// thread (the `_drm` per-frame re-auth), where a blocking `loginctl` per frame would stall the stream.
// Gated with the feature, not just the OS: the `_drm` per-frame re-auth is its only caller, so a
// drm-off Linux build would carry it as dead code and warn about it.
#[cfg(all(target_os = "linux", feature = "drm"))]
#[inline]
pub(crate) fn active_uid_cached() -> Option<u32> {
    crate::platform::linux::get_active_userid_cached()
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[inline]
pub(crate) fn peer_uid_from_fd(fd: RawFd) -> Option<u32> {
    #[cfg(target_os = "linux")]
    {
        return peer_cred_from_fd(fd).map(|cred| cred.uid as u32);
    }
    #[cfg(target_os = "macos")]
    {
        let mut uid = 0;
        let mut gid = 0;
        if unsafe { libc::getpeereid(fd, &mut uid, &mut gid) } == 0 {
            Some(uid as u32)
        } else {
            None
        }
    }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[inline]
fn peer_pid_from_fd(fd: RawFd) -> Option<u32> {
    #[cfg(target_os = "linux")]
    {
        return peer_cred_from_fd(fd).and_then(|cred| (cred.pid > 0).then_some(cred.pid as u32));
    }
    #[cfg(target_os = "macos")]
    {
        let mut pid = 0;
        let mut len = std::mem::size_of::<libc::pid_t>() as _;
        let rc = unsafe {
            libc::getsockopt(
                fd,
                libc::SOL_LOCAL,
                libc::LOCAL_PEERPID,
                &mut pid as *mut _ as *mut libc::c_void,
                &mut len,
            )
        };
        if rc == 0 && pid > 0 {
            Some(pid as _)
        } else {
            None
        }
    }
}

#[cfg(target_os = "linux")]
#[inline]
fn peer_cred_from_fd(fd: RawFd) -> Option<libc::ucred> {
    let mut cred: libc::ucred = unsafe { std::mem::zeroed() };
    let mut len = std::mem::size_of::<libc::ucred>() as _;
    let rc = unsafe {
        libc::getsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            &mut cred as *mut _ as *mut libc::c_void,
            &mut len,
        )
    };
    if rc == 0 {
        Some(cred)
    } else {
        None
    }
}

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
#[inline]
fn current_exe_canonical_path() -> ResultType<PathBuf> {
    let current = std::env::current_exe()
        .map_err(|err| anyhow::anyhow!("Failed to resolve current executable path: {}", err))?;
    fs::canonicalize(&current).map_err(|err| {
        anyhow::anyhow!(
            "Failed to canonicalize current executable path '{}': {}",
            current.display(),
            err
        )
        .into()
    })
}

#[cfg(target_os = "linux")]
#[inline]
fn peer_exe_canonical_path_by_pid(peer_pid: u32) -> ResultType<PathBuf> {
    let proc_exe = PathBuf::from(format!("/proc/{peer_pid}/exe"));
    let peer_exe = fs::read_link(&proc_exe).map_err(|err| {
        anyhow::anyhow!(
            "Failed to read peer executable link '{}': {}",
            proc_exe.display(),
            err
        )
    })?;
    fs::canonicalize(&peer_exe).map_err(|err| {
        anyhow::anyhow!(
            "Failed to canonicalize peer executable path '{}': {}",
            peer_exe.display(),
            err
        )
        .into()
    })
}

#[cfg(target_os = "macos")]
#[inline]
fn peer_exe_canonical_path_by_pid(peer_pid: u32) -> ResultType<PathBuf> {
    const PROC_PIDPATH_BUF_SIZE: usize = libc::PROC_PIDPATHINFO_MAXSIZE as _;
    let mut buffer = vec![0u8; PROC_PIDPATH_BUF_SIZE];
    let length = unsafe {
        libc::proc_pidpath(
            peer_pid as _,
            buffer.as_mut_ptr() as _,
            PROC_PIDPATH_BUF_SIZE as _,
        )
    };
    if length <= 0 {
        bail!("Failed to query peer process path from pid {}", peer_pid);
    }
    buffer.truncate(length as _);
    let path = PathBuf::from(String::from_utf8_lossy(&buffer).to_string());
    fs::canonicalize(&path).map_err(|err| {
        anyhow::anyhow!(
            "Failed to canonicalize peer executable path '{}': {}",
            path.display(),
            err
        )
        .into()
    })
}

#[cfg(target_os = "windows")]
#[inline]
fn peer_exe_canonical_path_by_pid(peer_pid: u32) -> ResultType<PathBuf> {
    let path = crate::platform::windows::get_process_executable_path(peer_pid)?;
    fs::canonicalize(&path).map_err(|err| {
        anyhow::anyhow!(
            "Failed to canonicalize peer executable path '{}': {}",
            path.display(),
            err
        )
        .into()
    })
}

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
#[inline]
pub(crate) fn executable_paths_match(left: &Path, right: &Path) -> bool {
    #[cfg(target_os = "windows")]
    {
        // Callers pass paths resolved through fs::canonicalize() first, so NT
        // namespace paths and 8.3 short names are expected to be resolved before
        // this check. Keep this normalization limited to remaining Win32 spelling
        // differences.
        fn normalize(path: &Path) -> String {
            let mut normalized = path.to_string_lossy().replace('/', "\\");
            if let Some(stripped) = normalized.strip_prefix(r"\\?\") {
                normalized = stripped.to_owned();
            }
            normalized.to_ascii_lowercase()
        }
        return normalize(left) == normalize(right);
    }
    #[cfg(target_os = "macos")]
    {
        return paths_refer_to_same_file(left, right);
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos")))]
    {
        left == right
    }
}

#[cfg(target_os = "macos")]
#[inline]
fn paths_refer_to_same_file(left: &Path, right: &Path) -> bool {
    if left == right {
        return true;
    }
    let (Ok(left), Ok(right)) = (fs::metadata(left), fs::metadata(right)) else {
        return false;
    };
    left.dev() == right.dev() && left.ino() == right.ino()
}

#[cfg(target_os = "macos")]
#[inline]
fn os_str_eq_ignore_ascii_case(
    left: Option<&std::ffi::OsStr>,
    right: Option<&std::ffi::OsStr>,
) -> bool {
    let (Some(left), Some(right)) = (left, right) else {
        return false;
    };
    left.to_string_lossy()
        .eq_ignore_ascii_case(&right.to_string_lossy())
}

#[cfg(all(windows, not(feature = "flutter")))]
#[inline]
fn file_sha256(path: &Path) -> ResultType<[u8; 32]> {
    let mut file = fs::File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = [0u8; 8 * 1024];
    loop {
        let read_bytes = file.read(&mut buffer)?;
        if read_bytes == 0 {
            break;
        }
        hasher.update(&buffer[..read_bytes]);
    }
    Ok(hasher.finalize().into())
}

#[cfg(all(windows, not(feature = "flutter")))]
#[inline]
fn portable_service_helper_is_trusted(
    peer_exe: &Path,
    expected_exe: &Path,
    current_exe: &Path,
) -> bool {
    if !executable_paths_match(peer_exe, expected_exe) {
        return false;
    }
    let peer_hash = match file_sha256(peer_exe) {
        Ok(hash) => hash,
        Err(err) => {
            log::warn!(
                "Failed to hash peer portable helper executable '{}': {}",
                peer_exe.display(),
                err
            );
            return false;
        }
    };
    let current_hash = match file_sha256(current_exe) {
        Ok(hash) => hash,
        Err(err) => {
            log::warn!(
                "Failed to hash current executable '{}' for portable helper trust check: {}",
                current_exe.display(),
                err
            );
            return false;
        }
    };
    peer_hash == current_hash
}

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
#[inline]
fn ensure_peer_executable_matches_current_by_pid(peer_pid: u32, postfix: &str) -> ResultType<()> {
    let peer_exe = peer_exe_canonical_path_by_pid(peer_pid)?;
    let current_exe = current_exe_canonical_path()?;
    if executable_paths_match(&peer_exe, &current_exe) {
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    if macos_service_ipc_allows_gui_and_service_binaries(&peer_exe, &current_exe, postfix) {
        return Ok(());
    }
    #[cfg(target_os = "windows")]
    if windows_portable_service_ipc_allows_logon_helper_executable(&peer_exe, postfix) {
        return Ok(());
    }
    bail!(
        "Peer executable path mismatch on ipc channel '{}': peer_pid={}, peer_exe='{}', current_exe='{}'",
        postfix,
        peer_pid,
        peer_exe.display(),
        current_exe.display()
    );
}

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
#[inline]
pub(crate) fn ensure_peer_executable_matches_current_by_pid_opt(
    peer_pid: Option<u32>,
    postfix: &str,
) -> ResultType<()> {
    let peer_pid = peer_pid.ok_or_else(|| {
        anyhow::anyhow!("Failed to resolve peer pid on ipc channel '{}'", postfix)
    })?;
    ensure_peer_executable_matches_current_by_pid(peer_pid, postfix)
}

#[cfg(target_os = "linux")]
#[inline]
pub(crate) fn ensure_peer_executable_matches_current_by_fd(
    fd: RawFd,
    postfix: &str,
) -> ResultType<()> {
    let peer_pid = peer_pid_from_fd(fd).ok_or_else(|| {
        anyhow::anyhow!("Failed to resolve peer pid on ipc channel '{}'", postfix)
    })?;
    ensure_peer_executable_matches_current_by_pid(peer_pid, postfix)
}

#[cfg(any(target_os = "windows", target_os = "linux", target_os = "macos"))]
const UNAUTHORIZED_IPC_LOG_INTERVAL: std::time::Duration = std::time::Duration::from_secs(5);

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(super) fn log_rejected_sync_client(error: anyhow::Error) {
    hbb_common::throttled_log!(
        UNAUTHORIZED_IPC_LOG_INTERVAL,
        warn,
        "Rejected service sync client: {error}"
    );
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
#[inline]
fn log_rejected_service_connection(postfix: &str, peer_uid: Option<u32>, active_uid: Option<u32>) {
    hbb_common::throttled_log!(
        UNAUTHORIZED_IPC_LOG_INTERVAL,
        warn,
        "Rejected unauthorized connection on protected service-scoped IPC channel: postfix={}, peer_uid={:?}, active_uid={:?}",
        postfix,
        peer_uid,
        active_uid
    );
}

#[cfg(target_os = "linux")]
#[inline]
pub(crate) fn log_rejected_uinput_connection(
    postfix: &str,
    peer_uid: Option<u32>,
    active_uid: Option<u32>,
) {
    hbb_common::throttled_log!(
        UNAUTHORIZED_IPC_LOG_INTERVAL,
        warn,
        "Rejected unauthorized connection on uinput ipc channel: postfix={}, peer_uid={:?}, active_uid={:?}",
        postfix,
        peer_uid,
        active_uid
    );
}

#[cfg(windows)]
#[inline]
pub(crate) fn log_rejected_windows_ipc_connection(
    postfix: &str,
    peer_pid: Option<u32>,
    peer_session_id: Option<u32>,
    expected_session_id: Option<u32>,
    peer_is_system: Option<bool>,
    peer_is_elevated: Option<bool>,
) {
    hbb_common::throttled_log!(
        UNAUTHORIZED_IPC_LOG_INTERVAL,
        warn,
        "Rejected unauthorized connection on ipc channel: postfix={}, peer_pid={:?}, peer_session_id={:?}, expected_session_id={:?}, peer_is_system={:?}, peer_is_elevated={:?}",
        postfix,
        peer_pid,
        peer_session_id,
        expected_session_id,
        peer_is_system,
        peer_is_elevated
    );
}

// remotedisplay: upstream checks a same-user peer's executable only when is_installed(), that is
// when running from /Applications/<app name>.app, here /Applications/RemoteDisplayMC.app. Neither
// app is installed under that name: the controller ships as "Remote Display MC.app", and the host
// engine runs as rdmcd inside "Remote Display MC Server.app" (or as a test build). So
// is_installed() is false on the host and every same-user process got in. The host build always
// checks: the server app's command-line calls run the same rdmcd. The other uses of
// is_installed() keep upstream's meaning (decision 0043), but upstream's waits that keep a
// sender alive until the host has checked it (set_data, hwcodec_process) follow this check.
#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(crate) fn main_ipc_checks_peer_executable() -> bool {
    cfg!(all(target_os = "macos", not(feature = "flutter"))) || crate::platform::is_installed()
}

#[cfg(target_os = "linux")]
pub(crate) fn authorize_unix_main_ipc_connection(stream: &Connection) -> bool {
    let peer_uid = stream.peer_uid();
    let server_uid = unsafe { libc::geteuid() };
    if is_allowed_unix_main_peer_uid(peer_uid, server_uid)
        && (peer_uid == Some(0)
            || !main_ipc_checks_peer_executable()
            || ensure_peer_executable_matches_current_by_pid_opt(stream.peer_pid(), "").is_ok())
    {
        return true;
    }
    hbb_common::throttled_log!(
        UNAUTHORIZED_IPC_LOG_INTERVAL,
        warn,
        "Rejected Unix main IPC connection: peer_uid={peer_uid:?}, server_uid={server_uid}, peer_pid={:?}",
        stream.peer_pid()
    );
    false
}

// remotedisplay: on macOS every peer of the IPC folder's sockets, root included, must run this
// process's own code, checked through its audit token: the same team and signing identifier as
// this binary's signature, or for an ad hoc build the same cdhash (decision 0044).
//
// LOCAL_PEERTOKEN names the process that last used the peer's socket, as it is at the call: a
// program can connect (or listen), exec a suspended copy of this binary, which then passes, and
// go on using the socket from another process. So both sides take part in a handshake after
// the check: the listener sends a nonce, the client echoes it, and each side reads the token
// again after the other's write, which only a running process holding the socket can make. It
// must be the very token checked (same pid and pid version). The nonce starts with a NUL, which
// no program's text output (this binary's own commands included) can echo.
#[cfg(target_os = "macos")]
const HANDSHAKE_LEN: usize = 16;
#[cfg(target_os = "macos")]
const HANDSHAKE_ACK: u8 = 0x5a;
#[cfg(target_os = "macos")]
const HANDSHAKE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(3);

/// remotedisplay: the check and the listener's half of the handshake, on every socket the
/// engine listens on in this user's IPC folder ("", "_cm", "_whiteboard", "_url"). Run it in
/// the connection's own task, not in the accept loop: it waits for the peer.
#[cfg(target_os = "macos")]
pub(crate) async fn admit_macos_ipc_peer<T>(stream: &mut ConnectionTmpl<T>, postfix: &str) -> bool
where
    T: AsyncRead + AsyncWrite + std::marker::Unpin + std::os::unix::io::AsRawFd,
{
    let peer_uid = stream.peer_uid();
    let server_uid = unsafe { libc::geteuid() };
    // Before the handshake: afterwards the last user of the peer's socket may have gone.
    let peer_pid = stream.peer_pid();
    let result = if is_allowed_unix_main_peer_uid(peer_uid, server_uid) {
        admit_handshake(stream, postfix).await
    } else {
        Err(anyhow::anyhow!("peer is another user").into())
    };
    match result {
        Ok(()) => true,
        Err(err) => {
            hbb_common::throttled_log!(
                UNAUTHORIZED_IPC_LOG_INTERVAL,
                warn,
                "Rejected IPC connection on '{postfix}': {err}, peer_uid={peer_uid:?}, server_uid={server_uid}, peer_pid={peer_pid:?}"
            );
            false
        }
    }
}

#[cfg(target_os = "macos")]
async fn admit_handshake<T>(stream: &mut ConnectionTmpl<T>, postfix: &str) -> ResultType<()>
where
    T: AsyncRead + AsyncWrite + std::marker::Unpin + std::os::unix::io::AsRawFd,
{
    use hbb_common::{
        rand::RngCore,
        tokio::io::{AsyncReadExt, AsyncWriteExt},
    };
    let fd = stream.inner.get_ref().as_raw_fd();
    let checked = check_fd_peer_code_async(fd, postfix).await?;
    let mut nonce = [0u8; HANDSHAKE_LEN];
    hbb_common::rand::thread_rng().fill_bytes(&mut nonce[1..]);
    let raw = stream.inner.get_mut();
    let mut echo = [0u8; HANDSHAKE_LEN];
    hbb_common::tokio::time::timeout(HANDSHAKE_TIMEOUT, async {
        raw.write_all(&nonce).await?;
        raw.read_exact(&mut echo).await.map(|_| ())
    })
    .await
    .map_err(|_| anyhow::anyhow!("no answer to the handshake"))?
    .map_err(|err| anyhow::anyhow!("handshake: {err}"))?;
    if echo != nonce {
        bail!("a wrong answer to the handshake");
    }
    same_peer(fd, postfix, checked)?;
    hbb_common::tokio::time::timeout(HANDSHAKE_TIMEOUT, raw.write_all(&[HANDSHAKE_ACK]))
        .await
        .map_err(|_| anyhow::anyhow!("handshake: the peer stopped reading"))?
        .map_err(|err| anyhow::anyhow!("handshake: {err}"))?;
    Ok(())
}

/// remotedisplay: the same check from the connecting side, of whoever listens on the socket:
/// an IPC folder that only this user can enter, and a listener that is this user (or root)
/// running this process's own code. Nothing is sent to anyone else, a password included.
/// Then the client's half of the handshake (above).
#[cfg(target_os = "macos")]
pub(crate) async fn verify_macos_ipc_listener<T>(
    stream: &mut ConnectionTmpl<T>,
    path: &str,
    postfix: &str,
) -> ResultType<()>
where
    T: AsyncRead + AsyncWrite + std::marker::Unpin + std::os::unix::io::AsRawFd,
{
    ensure_private_ipc_folder(path)?;
    let peer_uid = stream.peer_uid();
    let own_uid = unsafe { libc::geteuid() };
    if !is_allowed_unix_main_peer_uid(peer_uid, own_uid) {
        bail!("the listener on ipc channel '{postfix}' is another user ({peer_uid:?})");
    }
    listener_handshake(stream, postfix).await
}

#[cfg(target_os = "macos")]
async fn listener_handshake<T>(stream: &mut ConnectionTmpl<T>, postfix: &str) -> ResultType<()>
where
    T: AsyncRead + AsyncWrite + std::marker::Unpin + std::os::unix::io::AsRawFd,
{
    use hbb_common::tokio::io::{AsyncReadExt, AsyncWriteExt};
    let fd = stream.inner.get_ref().as_raw_fd();
    let checked = check_fd_peer_code_async(fd, postfix).await?;
    let raw = stream.inner.get_mut();
    let mut nonce = [0u8; HANDSHAKE_LEN];
    hbb_common::tokio::time::timeout(HANDSHAKE_TIMEOUT, raw.read_exact(&mut nonce))
        .await
        .map_err(|_| anyhow::anyhow!("the listener on '{postfix}' didn't start the handshake"))?
        .map_err(|err| {
            anyhow::anyhow!("the listener on '{postfix}' closed the connection, so it refused this program ({err})")
        })?;
    if nonce[0] != 0 {
        bail!("the listener on '{postfix}' doesn't speak this engine's handshake");
    }
    same_peer(fd, postfix, checked)?;
    let mut ack = [0u8; 1];
    hbb_common::tokio::time::timeout(HANDSHAKE_TIMEOUT, async {
        raw.write_all(&nonce).await?;
        raw.read_exact(&mut ack).await.map(|_| ())
    })
    .await
    .map_err(|_| anyhow::anyhow!("the listener on '{postfix}' didn't finish the handshake"))?
    .map_err(|err| anyhow::anyhow!("the listener on '{postfix}' refused this program ({err})"))?;
    if ack[0] != HANDSHAKE_ACK {
        bail!("the listener on '{postfix}' doesn't speak this engine's handshake");
    }
    Ok(())
}

/// remotedisplay: the folder holding `path` is this user's, not a link, and nobody else can
/// write to it.
#[cfg(target_os = "macos")]
pub(crate) fn ensure_private_ipc_folder(path: &str) -> ResultType<()> {
    let Some(parent) = Path::new(path).parent() else {
        bail!("no folder in ipc path {path}");
    };
    let meta = fs::symlink_metadata(parent)
        .map_err(|err| anyhow::anyhow!("ipc folder {}: {err}", parent.display()))?;
    let own_uid = unsafe { libc::geteuid() };
    if !meta.is_dir() || meta.uid() != own_uid || meta.mode() & 0o022 != 0 {
        bail!(
            "unsafe ipc folder {}: owner {}, mode {:o}",
            parent.display(),
            meta.uid(),
            meta.mode() & 0o7777
        );
    }
    Ok(())
}

#[cfg(target_os = "macos")]
fn peer_audit_token_from_fd(fd: RawFd) -> Option<[u8; 32]> {
    let mut token = [0u8; 32];
    let mut len = token.len() as libc::socklen_t;
    let rc = unsafe {
        libc::getsockopt(
            fd,
            libc::SOL_LOCAL,
            libc::LOCAL_PEERTOKEN,
            token.as_mut_ptr() as *mut libc::c_void,
            &mut len,
        )
    };
    (rc == 0 && len as usize == token.len()).then_some(token)
}

/// remotedisplay: who the peer on a socket of this user's folder was when its code passed.
#[cfg(target_os = "macos")]
#[derive(Clone, Copy)]
enum CheckedPeer {
    /// The audit token the check accepted.
    Token([u8; 32]),
    /// An unsigned build's peer, whose executable is compared by pid.
    Unsigned,
}

/// remotedisplay: this binary's code requirement, and what to call it in a log line (not the
/// requirement itself: a team build's names the team). None for a binary with no signature at
/// all (an unsigned Intel build).
#[cfg(target_os = "macos")]
fn own_requirement() -> ResultType<Option<(&'static str, &'static str)>> {
    use crate::platform::macos_identity::{own_code, OwnCode};
    match own_code() {
        Ok(OwnCode::Team(requirement)) => {
            Ok(Some((requirement, "this team's signature and identifier")))
        }
        Ok(OwnCode::AdHoc(requirement)) => Ok(Some((requirement, "this build's cdhash"))),
        Ok(OwnCode::Unsigned) => {
            hbb_common::throttled_log!(
                std::time::Duration::from_secs(3600),
                warn,
                "This engine has no code signature: IPC peers are checked by executable path only"
            );
            Ok(None)
        }
        Err(err) => bail!("this engine's own signature can't be read: {err}"),
    }
}

/// remotedisplay: the peer on `fd` runs this process's own code (decision 0044).
#[cfg(target_os = "macos")]
fn check_fd_peer_code(fd: RawFd, postfix: &str) -> ResultType<CheckedPeer> {
    match own_requirement()? {
        Some((requirement, kind)) => {
            let token = peer_audit_token_from_fd(fd)
                .ok_or_else(|| anyhow::anyhow!("no audit token for the peer"))?;
            crate::platform::macos_identity::peer_runs_own_code(&token, requirement)
                .map_err(|err| anyhow::anyhow!("not {kind}: {err}"))?;
            Ok(CheckedPeer::Token(token))
        }
        None => {
            ensure_peer_executable_matches_current_by_pid_opt(peer_pid_from_fd(fd), postfix)?;
            Ok(CheckedPeer::Unsigned)
        }
    }
}

/// The same, with the signature check (it reads the peer's code from disk) off the IPC
/// runtime's thread.
#[cfg(target_os = "macos")]
async fn check_fd_peer_code_async(fd: RawFd, postfix: &str) -> ResultType<CheckedPeer> {
    match own_requirement()? {
        Some((requirement, kind)) => {
            let token = peer_audit_token_from_fd(fd)
                .ok_or_else(|| anyhow::anyhow!("no audit token for the peer"))?;
            hbb_common::tokio::task::spawn_blocking(move || {
                crate::platform::macos_identity::peer_runs_own_code(&token, requirement)
            })
            .await
            .map_err(|err| anyhow::anyhow!("peer check: {err}"))?
            .map_err(|err| anyhow::anyhow!("not {kind}: {err}"))?;
            Ok(CheckedPeer::Token(token))
        }
        None => check_fd_peer_code(fd, postfix),
    }
}

/// remotedisplay: after the peer wrote, the last user of its socket is still the process that
/// passed (an unsigned build's: still runs this executable).
#[cfg(target_os = "macos")]
fn same_peer(fd: RawFd, postfix: &str, checked: CheckedPeer) -> ResultType<()> {
    match checked {
        CheckedPeer::Token(token) => {
            if peer_audit_token_from_fd(fd) != Some(token) {
                bail!("another process answered for the peer that passed the check");
            }
            Ok(())
        }
        CheckedPeer::Unsigned => {
            ensure_peer_executable_matches_current_by_pid_opt(peer_pid_from_fd(fd), postfix)
        }
    }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(crate) fn authorize_service_scoped_ipc_connection(stream: &Connection, postfix: &str) -> bool {
    let peer_pid = stream.peer_pid();
    let (authorized, peer_uid, active_uid) = stream.service_authorization_status();
    if !authorized {
        log_rejected_service_connection(postfix, peer_uid, active_uid);
        return false;
    }
    if let Err(err) = ensure_peer_executable_matches_current_by_pid_opt(peer_pid, postfix) {
        log::warn!(
            "Rejected unauthorized connection on protected service-scoped IPC channel due to executable mismatch: postfix={}, peer_pid={:?}, err={}",
            postfix,
            peer_pid,
            err
        );
        return false;
    }
    true
}

#[cfg(target_os = "macos")]
pub(crate) fn authorize_user_server_process(
    peer_uid: Option<u32>,
    peer_pid: Option<u32>,
    expected_uid: u32,
) -> bool {
    if peer_uid != Some(expected_uid) {
        return false;
    }
    let Some(peer_pid) = peer_pid else {
        return false;
    };
    let Ok(peer_exe) = peer_exe_canonical_path_by_pid(peer_pid) else {
        return false;
    };
    let expected_path = PathBuf::from(format!(
        "/Applications/{}.app/Contents/MacOS/{}",
        crate::get_app_name(),
        crate::get_app_name()
    ));
    let Ok(expected_path) = fs::canonicalize(expected_path) else {
        return false;
    };
    paths_refer_to_same_file(&peer_exe, &expected_path)
}

#[cfg(windows)]
pub(crate) fn authorize_windows_main_ipc_connection(stream: &Connection, postfix: &str) -> bool {
    let (
        authorized,
        peer_pid,
        peer_session_id,
        server_session_id,
        peer_is_system,
        peer_is_elevated,
    ) = stream.server_authorization_status();
    if !authorized {
        log_rejected_windows_ipc_connection(
            postfix,
            peer_pid,
            peer_session_id,
            server_session_id,
            peer_is_system,
            peer_is_elevated,
        );
        return false;
    }
    if let Err(err) = ensure_peer_executable_matches_current_by_pid_opt(peer_pid, postfix) {
        log::warn!(
            "Rejected unauthorized connection on ipc channel due to executable mismatch: postfix={}, peer_pid={:?}, err={}",
            postfix,
            peer_pid,
            err
        );
        return false;
    }
    true
}

#[cfg(windows)]
pub(crate) fn authorize_windows_portable_service_ipc_connection(
    stream: &Connection,
    postfix: &str,
) -> bool {
    // Portable service IPC policy:
    // - only SYSTEM peers are authorized by is_allowed_windows_portable_service_peer()
    // - expected_session_id is still collected for diagnostics and identity checks
    // - final privilege boundary is enforced by named-pipe ACL + one-time token handshake
    // - when peer identity is unavailable on some hosts, executable verification remains
    //   best-effort telemetry (not fail-closed) to avoid breaking valid SYSTEM bootstrap
    //   flows that cannot be fully introspected
    let expected_session_id = crate::platform::windows::get_current_process_session_id();
    let (authorized, peer_pid, peer_session_id, peer_is_system) =
        stream.portable_service_authorization_status_for_session(expected_session_id);
    if !authorized {
        // Session lookup may succeed while SYSTEM identity lookup fails, so only the
        // SYSTEM identity result determines whether peer identity is unavailable here.
        // Don't use `peer_pid.is_some() && peer_session_id.is_none() && peer_is_system.is_none();` here.
        let identity_unavailable = peer_pid.is_some() && peer_is_system.is_none();
        if identity_unavailable {
            // In portable-service startup, resolving SYSTEM peer identity may fail on some hosts.
            // `ProcessIdToSessionId` can still succeed while `OpenProcessToken(TOKEN_QUERY)` is
            // denied by the peer token DACL or missing privileges. Treat that partial identity
            // failure as unavailable and defer final authorization to pipe ACL + token handshake.
            if let Err(err) = ensure_peer_executable_matches_current_by_pid_opt(peer_pid, postfix) {
                log::warn!(
                    "Portable service ipc peer identity unavailable and executable verification failed; continue with ACL+token-gated flow: postfix={}, peer_pid={:?}, err={}",
                    postfix,
                    peer_pid,
                    err
                );
            } else {
                log::warn!(
                    "Portable service ipc peer identity unavailable; executable verification matched, continue with ACL+token-gated flow: postfix={}, peer_pid={:?}, expected_session_id={:?}",
                    postfix,
                    peer_pid,
                    expected_session_id
                );
            }
            return true;
        }
        log::warn!(
            "Rejected unauthorized connection on portable service ipc channel: postfix={}, peer_pid={:?}, peer_session_id={:?}, expected_session_id={:?}, peer_is_system={:?}",
            postfix,
            peer_pid,
            peer_session_id,
            expected_session_id,
            peer_is_system
        );
        return false;
    }
    true
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
impl<T> ConnectionTmpl<T>
where
    T: AsyncRead + AsyncWrite + std::marker::Unpin + std::os::unix::io::AsRawFd,
{
    pub(super) fn peer_uid(&self) -> Option<u32> {
        peer_uid_from_fd(self.inner.get_ref().as_raw_fd())
    }

    fn service_authorization_status(&self) -> (bool, Option<u32>, Option<u32>) {
        let peer_uid = self.peer_uid();
        // On Linux, `_service` can use the cached active UID from the service loop for
        // stable config sync. Uinput does a fresh active-UID lookup in its own authorizer.
        let active_uid = active_uid();
        let authorized = peer_uid.is_some_and(|uid| is_allowed_service_peer_uid(uid, active_uid));
        (authorized, peer_uid, active_uid)
    }

    pub(super) fn peer_pid(&self) -> Option<u32> {
        peer_pid_from_fd(self.inner.get_ref().as_raw_fd())
    }

}

#[cfg(windows)]
impl ConnectionTmpl<parity_tokio_ipc::Connection> {
    fn peer_pid(&self) -> Option<u32> {
        let pipe_handle = self.inner.get_ref().as_raw_handle();
        if pipe_handle.is_null() {
            return None;
        }
        let mut pid = 0u32;
        let ok = unsafe { GetNamedPipeClientProcessId(HANDLE(pipe_handle), &mut pid as *mut u32) }
            .is_ok();
        if ok && pid != 0 {
            Some(pid)
        } else {
            None
        }
    }

    fn server_authorization_status(
        &self,
    ) -> (
        bool,
        Option<u32>,
        Option<u32>,
        Option<u32>,
        Option<bool>,
        Option<bool>,
    ) {
        let peer_pid = self.peer_pid();
        let server_session_id = crate::platform::windows::get_current_process_session_id();
        let peer_session_id =
            peer_pid.and_then(crate::platform::windows::get_session_id_of_process);
        let peer_is_system_result =
            peer_pid.map(crate::platform::windows::is_process_running_as_system);
        let peer_is_system = peer_is_system_result
            .as_ref()
            .and_then(|r| r.as_ref().ok().copied());
        let session_authorized = is_allowed_windows_session_scoped_peer(
            peer_is_system.unwrap_or(false),
            peer_session_id,
            server_session_id,
        );
        let peer_is_elevated_result = if session_authorized {
            None
        } else {
            peer_pid.map(|pid| crate::platform::windows::is_elevated(Some(pid)))
        };
        let peer_is_elevated = peer_is_elevated_result
            .as_ref()
            .and_then(|r| r.as_ref().ok().copied());
        if server_session_id.is_none()
            && !peer_is_system.unwrap_or(false)
            && !peer_is_elevated.unwrap_or(false)
        {
            // When the server session id cannot be determined, the session-id allow-path is
            // disabled and only privileged peers can be authorized.
            log::debug!(
                "IPC authorization: server session id unavailable; rejecting non-privileged peer, peer_pid={:?}, peer_session_id={:?}",
                peer_pid,
                peer_session_id
            );
        }
        // Main IPC trusts same-session peers, LocalSystem, and elevated administrators.
        // Service-scoped IPC channels keep their own stricter authorization paths.
        let authorized = session_authorized || peer_is_elevated.unwrap_or(false);
        if !authorized {
            if let (Some(pid), Some(Err(err))) = (peer_pid, peer_is_system_result.as_ref()) {
                log::debug!(
                    "Failed to determine whether peer process is SYSTEM, pid={}, err={}",
                    pid,
                    err
                );
            }
            if let (Some(pid), Some(Err(err))) = (peer_pid, peer_is_elevated_result.as_ref()) {
                log::debug!(
                    "Failed to determine whether peer process is elevated, pid={}, err={}",
                    pid,
                    err
                );
            }
        }
        (
            authorized,
            peer_pid,
            peer_session_id,
            server_session_id,
            peer_is_system,
            peer_is_elevated,
        )
    }

    pub(crate) fn service_authorization_status_for_session(
        &self,
        expected_active_session_id: Option<u32>,
    ) -> (bool, Option<u32>, Option<u32>, Option<bool>) {
        let peer_pid = self.peer_pid();
        let peer_session_id =
            peer_pid.and_then(crate::platform::windows::get_session_id_of_process);
        let peer_is_system_result =
            peer_pid.map(crate::platform::windows::is_process_running_as_system);
        let peer_is_system = peer_is_system_result
            .as_ref()
            .and_then(|r| r.as_ref().ok().copied());
        let authorized = is_allowed_windows_session_scoped_peer(
            peer_is_system.unwrap_or(false),
            peer_session_id,
            expected_active_session_id,
        );
        if !authorized {
            if let (Some(pid), Some(Err(err))) = (peer_pid, peer_is_system_result.as_ref()) {
                log::debug!(
                    "Failed to determine whether peer process is SYSTEM, pid={}, err={}",
                    pid,
                    err
                );
            }
        }
        (authorized, peer_pid, peer_session_id, peer_is_system)
    }

    pub(crate) fn portable_service_authorization_status_for_session(
        &self,
        expected_active_session_id: Option<u32>,
    ) -> (bool, Option<u32>, Option<u32>, Option<bool>) {
        // Portable-service policy:
        // only SYSTEM peers are allowed.
        let (_service_authorized, peer_pid, peer_session_id, peer_is_system) =
            self.service_authorization_status_for_session(expected_active_session_id);
        (
            is_allowed_windows_portable_service_peer(
                peer_is_system,
                peer_session_id,
                expected_active_session_id,
            ),
            peer_pid,
            peer_session_id,
            peer_is_system,
        )
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn service_client_requires_a_root_server() {
        assert!(super::verify_service_uid(Some(0)).is_ok());
        assert!(super::verify_service_uid(Some(1000)).is_err());
        assert!(super::verify_service_uid(None).is_err());
    }

    #[test]
    fn test_unix_main_peer_uid_policy() {
        use super::is_allowed_unix_main_peer_uid;

        assert!(is_allowed_unix_main_peer_uid(Some(0), 0));
        assert!(!is_allowed_unix_main_peer_uid(Some(501), 0));
        assert!(!is_allowed_unix_main_peer_uid(None, 0));
        assert!(is_allowed_unix_main_peer_uid(Some(0), 501));
        assert!(is_allowed_unix_main_peer_uid(Some(501), 501));
        assert!(!is_allowed_unix_main_peer_uid(Some(502), 501));
        assert!(!is_allowed_unix_main_peer_uid(None, 501));
    }

    // remotedisplay: the host build checks a same-user peer's executable on the main socket even
    // where is_installed() is false (this test binary, rdmcd in the server app's bundle): its own
    // executable passes, another program does not (decision 0043).
    #[test]
    #[cfg(all(target_os = "macos", not(feature = "flutter")))]
    fn rdmc_host_main_ipc_checks_the_peer_executable() {
        assert!(!crate::platform::is_installed());
        assert!(super::main_ipc_checks_peer_executable());
        assert!(
            super::ensure_peer_executable_matches_current_by_pid_opt(Some(std::process::id()), "")
                .is_ok()
        );
        let mut other = std::process::Command::new("/bin/sleep")
            .arg("5")
            .spawn()
            .unwrap();
        let refused =
            super::ensure_peer_executable_matches_current_by_pid_opt(Some(other.id()), "").is_err();
        other.kill().ok();
        other.wait().ok();
        assert!(refused);
        assert!(super::ensure_peer_executable_matches_current_by_pid_opt(None, "").is_err());
    }

    // remotedisplay: a peer must run this binary's own code (here the test binary, signed by
    // the linker, so its cdhash); another program, signed by Apple, is refused (decision 0044).
    #[test]
    #[cfg(target_os = "macos")]
    fn rdmc_ipc_peers_must_run_this_binarys_code() {
        use crate::platform::macos_identity::{own_code, OwnCode};
        use std::os::unix::{
            io::AsRawFd,
            net::{UnixListener, UnixStream},
        };
        assert!(
            matches!(own_code(), Ok(OwnCode::AdHoc(r)) if r.starts_with("cdhash H\"")),
            "{:?}",
            own_code()
        );
        let (mine, _other_end) = UnixStream::pair().unwrap();
        super::check_fd_peer_code(mine.as_raw_fd(), "").unwrap();

        let dir = std::env::temp_dir().join(format!("rdmc-auth-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s");
        let listener = UnixListener::bind(&path).unwrap();
        let mut nc = std::process::Command::new("/usr/bin/nc")
            .arg("-U")
            .arg(&path)
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap();
        let (theirs, _) = listener.accept().unwrap();
        let refused = super::check_fd_peer_code(theirs.as_raw_fd(), "");
        // From nc's side, the listener (this test) runs the test's own code: the client check.
        nc.kill().ok();
        nc.wait().ok();
        drop(listener);
        std::fs::remove_dir_all(&dir).ok();
        assert!(refused.is_err());
        assert!(super::peer_audit_token_from_fd(-1).is_none());
    }

    #[tokio::test]
    #[cfg(target_os = "macos")]
    async fn rdmc_the_handshake_wants_the_checked_process_to_answer() {
        use crate::ipc::{ConnectionTmpl, Data};
        use hbb_common::tokio::{io::AsyncReadExt, io::AsyncWriteExt, net::UnixStream};
        use std::os::fd::{FromRawFd, OwnedFd};
        use std::os::unix::io::AsRawFd;

        // This test's own process at both ends: both halves pass, and frames flow afterwards.
        let (a, b) = UnixStream::pair().unwrap();
        let (mut server, mut client) = (ConnectionTmpl::new(a), ConnectionTmpl::new(b));
        let (admitted, verified) = hbb_common::tokio::join!(
            super::admit_handshake(&mut server, "test"),
            super::listener_handshake(&mut client, "test")
        );
        admitted.unwrap();
        verified.unwrap();
        server.send(&Data::Test).await.unwrap();
        assert!(matches!(client.next_timeout(1000).await, Ok(Some(Data::Test))));

        // The echo comes from another process holding the client's socket, as when a program
        // connected, then exec'd a suspended copy of this binary (review finding H1).
        let (a, mut b) = UnixStream::pair().unwrap();
        let mut server = ConnectionTmpl::new(a);
        let other = async {
            let mut nonce = [0u8; super::HANDSHAKE_LEN];
            b.read_exact(&mut nonce).await.unwrap();
            let out = unsafe { OwnedFd::from_raw_fd(hbb_common::libc::dup(b.as_raw_fd())) };
            let mut sh = std::process::Command::new("/bin/sh")
                .args(["-c", "head -c 16; sleep 5"])
                .stdin(std::process::Stdio::piped())
                .stdout(std::process::Stdio::from(out))
                .spawn()
                .unwrap();
            std::io::Write::write_all(&mut sh.stdin.take().unwrap(), &nonce).unwrap();
            sh
        };
        let (refused, mut sh) =
            hbb_common::tokio::join!(super::admit_handshake(&mut server, "test"), other);
        sh.kill().ok();
        sh.wait().ok();
        let err = refused.unwrap_err().to_string();
        assert!(err.contains("another process answered"), "{err}");

        // A wrong echo.
        let (a, mut b) = UnixStream::pair().unwrap();
        let mut server = ConnectionTmpl::new(a);
        let wrong = async {
            let mut nonce = [0u8; super::HANDSHAKE_LEN];
            b.read_exact(&mut nonce).await.unwrap();
            nonce[5] ^= 1;
            b.write_all(&nonce).await.unwrap();
            b
        };
        let (refused, _b) =
            hbb_common::tokio::join!(super::admit_handshake(&mut server, "test"), wrong);
        assert!(refused.is_err());

        // A listener that doesn't start the handshake with a NUL.
        let (mut a, b) = UnixStream::pair().unwrap();
        let mut client = ConnectionTmpl::new(b);
        a.write_all(b"Done!\nDone!\nDone!\n").await.unwrap();
        assert!(super::listener_handshake(&mut client, "test").await.is_err());
    }

    #[test]
    #[cfg(target_os = "macos")]
    fn rdmc_the_ipc_folder_must_be_private() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("rdmc-folder-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("ipc").to_string_lossy().into_owned();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).unwrap();
        assert!(super::ensure_private_ipc_folder(&path).is_ok());
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o777)).unwrap();
        assert!(super::ensure_private_ipc_folder(&path).is_err());
        std::fs::remove_dir_all(&dir).ok();
        // /tmp is everyone's.
        assert!(super::ensure_private_ipc_folder("/tmp/ipc").is_err());
    }

    #[test]
    #[cfg(any(target_os = "macos", target_os = "linux"))]
    fn test_service_peer_uid_policy() {
        assert!(super::is_allowed_service_peer_uid(0, None));
        assert!(super::is_allowed_service_peer_uid(501, Some(501)));
        assert!(!super::is_allowed_service_peer_uid(502, Some(501)));
        assert!(!super::is_allowed_service_peer_uid(501, None));
    }

    #[test]
    #[cfg(windows)]
    fn test_windows_server_peer_policy() {
        assert!(super::is_allowed_windows_session_scoped_peer(
            true, None, None
        ));
        assert!(super::is_allowed_windows_session_scoped_peer(
            false,
            Some(1),
            Some(1)
        ));
        assert!(!super::is_allowed_windows_session_scoped_peer(
            false,
            Some(1),
            Some(2)
        ));
        assert!(!super::is_allowed_windows_session_scoped_peer(
            false,
            None,
            Some(1)
        ));
    }

    #[test]
    #[cfg(windows)]
    fn test_windows_portable_service_peer_policy() {
        assert!(super::is_allowed_windows_portable_service_peer(
            Some(true),
            None,
            None
        ));
        assert!(!super::is_allowed_windows_portable_service_peer(
            Some(false),
            Some(1),
            Some(1)
        ));
        assert!(!super::is_allowed_windows_portable_service_peer(
            Some(false),
            Some(1),
            Some(2)
        ));
        assert!(!super::is_allowed_windows_portable_service_peer(
            None,
            Some(1),
            Some(1)
        ));
    }

    #[cfg(all(windows, not(feature = "flutter")))]
    struct TempDirGuard(std::path::PathBuf);

    #[cfg(all(windows, not(feature = "flutter")))]
    impl Drop for TempDirGuard {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    #[cfg(all(windows, not(feature = "flutter")))]
    fn test_portable_service_helper_trust_requires_content_match() {
        let unique = format!(
            "rustdesk-portable-helper-trust-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos()
        );
        let base = std::env::temp_dir().join(unique);
        std::fs::create_dir_all(&base).unwrap();
        let _cleanup = TempDirGuard(base.clone());

        let current_exe = base.join("current.exe");
        let helper_exe = base.join("helper.exe");
        std::fs::write(&current_exe, b"trusted-binary").unwrap();
        std::fs::write(&helper_exe, b"tampered-binary").unwrap();

        assert!(
            !super::portable_service_helper_is_trusted(&helper_exe, &helper_exe, &current_exe),
            "helper trust check must reject path-match-only binaries with mismatched content"
        );
    }
}
