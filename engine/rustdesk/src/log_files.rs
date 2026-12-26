//! remotedisplay: the host's log files beyond hbb_common's logger (decision 0045).
//!
//! hbb_common's logger writes ~/Library/Logs/RemoteDisplayMC/<command>/ with a size and count
//! cap. Two more things grew without one: launchd's engine.log, which the LaunchAgent points
//! the engine's stdout and stderr at, and a new log file for every run of the reports the
//! server app asks for every few seconds.

use hbb_common::{libc, log};
use std::{
    os::unix::ffi::OsStringExt,
    os::unix::fs::{OpenOptionsExt, PermissionsExt},
    os::unix::io::AsRawFd,
    path::{Path, PathBuf},
    sync::Mutex,
    time::{Duration, Instant},
};

/// The commands the server app runs every few seconds (`--host-options`,
/// `--host-key-fingerprint`) or at each refresh while a permission is missing
/// (`--check-perms`), and `--version`: they print their answer, so a log file per run adds
/// only files.
pub fn is_polled_report(log_name: &str) -> bool {
    matches!(
        log_name,
        "host-options" | "host-key-fingerprint" | "check-perms" | "version"
    )
}

/// engine.log grows past this, it becomes engine.log.1 (one older copy, replaced each time).
const MAX_STDERR_FILE: u64 = 2 * 1024 * 1024;
/// How often the running engine looks.
const CHECK_EVERY: Duration = Duration::from_secs(30 * 60);

lazy_static::lazy_static! {
    static ref LAST_CHECK: Mutex<Option<Instant>> = Mutex::new(None);
}

/// At the first call and then every 30 minutes: when stderr is a log file launchd opened and
/// it has grown past 2 MiB, keeps it as `<name>.1` and goes on in a new, empty file (mode 0600),
/// for stdout as well when it is the same file.
pub fn rotate_stderr_file_if_due() {
    {
        let mut last = LAST_CHECK.lock().unwrap();
        if last.is_some_and(|at| at.elapsed() < CHECK_EVERY) {
            return;
        }
        *last = Some(Instant::now());
    }
    if let Err(err) = rotate_fd_file(libc::STDERR_FILENO, MAX_STDERR_FILE) {
        log::warn!("engine.log not rotated: {err}");
    }
}

/// The path of the file open on `fd`, when it is a regular file.
fn file_of(fd: libc::c_int) -> Option<PathBuf> {
    let mut buf = vec![0u8; libc::PATH_MAX as usize + 1];
    if unsafe { libc::fcntl(fd, libc::F_GETPATH, buf.as_mut_ptr()) } != 0 {
        return None;
    }
    let end = buf.iter().position(|b| *b == 0)?;
    buf.truncate(end);
    let path = PathBuf::from(std::ffi::OsString::from_vec(buf));
    let meta = std::fs::metadata(&path).ok()?;
    meta.is_file().then_some(path)
}

/// Rotates the `.log` file open on `fd` once it is bigger than `max`. Returns whether it did.
fn rotate_fd_file(fd: libc::c_int, max: u64) -> Result<bool, String> {
    let Some(path) = file_of(fd) else {
        return Ok(false); // a terminal, a pipe, /dev/null: nothing to rotate
    };
    if path.extension().and_then(|e| e.to_str()) != Some("log") {
        return Ok(false);
    }
    let size = std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
    if size <= max {
        return Ok(false);
    }
    let same_stdout = fd != libc::STDOUT_FILENO
        && file_of(libc::STDOUT_FILENO).as_deref() == Some(path.as_path());
    let older = older_copy(&path);
    std::fs::rename(&path, &older).map_err(|e| format!("rename: {e}"))?;
    let new = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .mode(0o600)
        .open(&path)
        .map_err(|e| format!("open: {e}"))?;
    let _ = std::fs::set_permissions(&older, std::fs::Permissions::from_mode(0o600));
    unsafe {
        if libc::dup2(new.as_raw_fd(), fd) < 0 {
            return Err("dup2 failed".to_owned());
        }
        if same_stdout {
            libc::dup2(new.as_raw_fd(), libc::STDOUT_FILENO);
        }
    }
    log::info!(
        "{} reached {} bytes: kept as {}",
        path.display(),
        size,
        older.display()
    );
    Ok(true)
}

fn older_copy(path: &Path) -> PathBuf {
    let mut name = path.file_name().unwrap_or_default().to_owned();
    name.push(".1");
    path.with_file_name(name)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn the_polled_reports_write_no_file_of_their_own() {
        assert!(is_polled_report("host-options"));
        assert!(is_polled_report("host-key-fingerprint"));
        assert!(is_polled_report("check-perms"));
        assert!(!is_polled_report("server"), "the engine keeps its log");
        assert!(!is_polled_report("set-host-option"), "a change is worth a line");
        assert!(!is_polled_report(""));
    }

    #[test]
    fn a_big_log_on_a_descriptor_becomes_dot_one_and_the_descriptor_goes_on_in_a_new_file() {
        let dir = std::env::temp_dir().join(format!("rdmc-log-files-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("engine.log");
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
            .unwrap();
        file.write_all(&vec![b'x'; 2048]).unwrap();
        // A descriptor of its own, as launchd's stderr would be.
        let fd = unsafe { libc::dup(file.as_raw_fd()) };
        assert!(fd >= 0);
        assert_eq!(rotate_fd_file(fd, 4096), Ok(false), "under the cap: left alone");
        assert_eq!(rotate_fd_file(fd, 1024), Ok(true));
        assert_eq!(std::fs::metadata(dir.join("engine.log.1")).unwrap().len(), 2048);
        assert_eq!(std::fs::metadata(&path).unwrap().len(), 0);
        let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
        let line = b"after\n";
        assert_eq!(
            unsafe { libc::write(fd, line.as_ptr() as *const _, line.len()) },
            line.len() as isize
        );
        assert_eq!(std::fs::read(&path).unwrap(), line, "writes go to the new file");
        // Not a .log file: never touched.
        let other = dir.join("notes.txt");
        let other_file = std::fs::File::create(&other).unwrap();
        std::fs::write(&other, vec![b'y'; 4096]).unwrap();
        assert_eq!(rotate_fd_file(other_file.as_raw_fd(), 10), Ok(false));
        unsafe { libc::close(fd) };
        drop(file);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
