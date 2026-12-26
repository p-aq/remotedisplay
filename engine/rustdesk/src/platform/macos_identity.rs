//! remotedisplay: who is on the other end of an IPC socket, and the login Keychain for secrets
//! (decision 0044). The Objective-C half is macos_code_identity.mm.

use hbb_common::{config::secret_store::SecretStore, log};
use std::{
    ffi::{CStr, CString},
    os::raw::{c_char, c_int, c_uchar},
    sync::OnceLock,
};

extern "C" {
    fn MacOwnCodeRequirement(out: *mut c_char, len: usize) -> c_int;
    fn MacPeerSatisfies(
        token: *const c_uchar,
        token_len: usize,
        requirement: *const c_char,
        err: *mut c_char,
        err_len: usize,
    ) -> c_int;
    fn MacKeychainGet(
        service: *const c_char,
        account: *const c_char,
        out: *mut *mut c_uchar,
        out_len: *mut usize,
        err: *mut c_char,
        err_len: usize,
    ) -> c_int;
    fn MacKeychainFree(p: *mut c_uchar);
    fn MacKeychainHas(
        service: *const c_char,
        account: *const c_char,
        err: *mut c_char,
        err_len: usize,
    ) -> c_int;
    fn MacKeychainSet(
        service: *const c_char,
        account: *const c_char,
        value: *const c_uchar,
        value_len: usize,
        label: *const c_char,
        err: *mut c_char,
        err_len: usize,
    ) -> c_int;
    fn MacKeychainDelete(
        service: *const c_char,
        account: *const c_char,
        err: *mut c_char,
        err_len: usize,
    ) -> c_int;
}

/// This process's own signature, as a requirement its IPC peers must meet.
#[derive(Debug, Clone, PartialEq)]
pub enum OwnCode {
    /// Signed with a team identity: peers need the same team and signing identifier.
    Team(String),
    /// Signed ad hoc, or only by the linker: peers need the same code (cdhash).
    AdHoc(String),
    /// No signature at all (an unsigned Intel build): peers are checked by executable path.
    Unsigned,
}

fn message(buf: &[u8]) -> String {
    CStr::from_bytes_until_nul(buf)
        .map(|c| c.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// Read once per process from the running binary's own signature.
pub fn own_code() -> &'static Result<OwnCode, String> {
    static OWN: OnceLock<Result<OwnCode, String>> = OnceLock::new();
    OWN.get_or_init(|| {
        let mut buf = vec![0u8; 1024];
        let kind = unsafe { MacOwnCodeRequirement(buf.as_mut_ptr() as *mut c_char, buf.len()) };
        let text = message(&buf);
        match kind {
            2 => Ok(OwnCode::Team(text)),
            1 => Ok(OwnCode::AdHoc(text)),
            0 => Ok(OwnCode::Unsigned),
            _ => Err(text),
        }
    })
}

/// Whether the process named by `token` (a LOCAL_PEERTOKEN audit token) is still running and
/// runs code with this process's own signature (same team and identifier, or the same cdhash).
pub fn peer_runs_own_code(token: &[u8; 32], requirement: &str) -> Result<(), String> {
    let requirement = CString::new(requirement).map_err(|e| e.to_string())?;
    let mut err = vec![0u8; 512];
    let ok = unsafe {
        MacPeerSatisfies(
            token.as_ptr(),
            token.len(),
            requirement.as_ptr(),
            err.as_mut_ptr() as *mut c_char,
            err.len(),
        )
    };
    if ok == 1 {
        Ok(())
    } else {
        Err(message(&err))
    }
}

/// The login Keychain items' service: one per app, so each app's items list only that app.
fn service() -> CString {
    let service = if cfg!(feature = "flutter") {
        "Remote Display MC"
    } else {
        "Remote Display MC Server"
    };
    CString::new(service).unwrap()
}

fn label(account: &str) -> String {
    match account {
        "permanent-password" => "Remote Display MC Server: this Mac's remote access password".to_owned(),
        "saved-passwords" => "Remote Display MC: passwords remembered for other Macs".to_owned(),
        "two-factor" => "Remote Display MC Server: this Mac's two-factor login key".to_owned(),
        other => format!("Remote Display MC: {other}"),
    }
}

pub fn keychain_get(account: &str) -> Result<Option<Vec<u8>>, String> {
    let account = CString::new(account).map_err(|e| e.to_string())?;
    let mut out: *mut c_uchar = std::ptr::null_mut();
    let mut out_len = 0usize;
    let mut err = vec![0u8; 512];
    let rc = unsafe {
        MacKeychainGet(
            service().as_ptr(),
            account.as_ptr(),
            &mut out,
            &mut out_len,
            err.as_mut_ptr() as *mut c_char,
            err.len(),
        )
    };
    match rc {
        1 => {
            let value = unsafe { std::slice::from_raw_parts(out, out_len) }.to_vec();
            unsafe { MacKeychainFree(out) };
            Ok(Some(value))
        }
        0 => Ok(None),
        _ => Err(message(&err)),
    }
}

/// Whether the item is there, without reading it, so without asking the owner.
pub fn keychain_has(account: &str) -> Result<bool, String> {
    let account = CString::new(account).map_err(|e| e.to_string())?;
    let mut err = vec![0u8; 512];
    match unsafe {
        MacKeychainHas(
            service().as_ptr(),
            account.as_ptr(),
            err.as_mut_ptr() as *mut c_char,
            err.len(),
        )
    } {
        1 => Ok(true),
        0 => Ok(false),
        _ => Err(message(&err)),
    }
}

pub fn keychain_set(account: &str, value: &[u8]) -> Result<(), String> {
    let label = CString::new(label(account)).map_err(|e| e.to_string())?;
    let account = CString::new(account).map_err(|e| e.to_string())?;
    let mut err = vec![0u8; 512];
    let rc = unsafe {
        MacKeychainSet(
            service().as_ptr(),
            account.as_ptr(),
            value.as_ptr(),
            value.len(),
            label.as_ptr(),
            err.as_mut_ptr() as *mut c_char,
            err.len(),
        )
    };
    if rc == 0 {
        Ok(())
    } else {
        Err(message(&err))
    }
}

pub fn keychain_delete(account: &str) -> Result<(), String> {
    let account = CString::new(account).map_err(|e| e.to_string())?;
    let mut err = vec![0u8; 512];
    let rc = unsafe {
        MacKeychainDelete(
            service().as_ptr(),
            account.as_ptr(),
            err.as_mut_ptr() as *mut c_char,
            err.len(),
        )
    };
    if rc == 0 {
        Ok(())
    } else {
        Err(message(&err))
    }
}

/// Before anything reads the configuration: the host engine (`rdmcd --server`) keeps its
/// permanent password in the login Keychain, the controller the passwords it remembers
/// (decision 0044). rdmcd's other commands never read the item: the server app runs them every
/// few seconds, and after an ad hoc build each one would make macOS ask the owner again; they
/// ask the running engine, or only whether the item exists (`keychain_has`).
pub fn install_secret_store() {
    let host = cfg!(not(feature = "flutter"));
    let serving = std::env::args().nth(1).as_deref() == Some("--server");
    if host && !serving {
        return;
    }
    if !hbb_common::config::secret_store::install(SecretStore {
        host_password: host,
        saved_passwords: !host,
        get: keychain_get,
        set: keychain_set,
        delete: keychain_delete,
    }) {
        log::warn!("The secret store was installed twice");
    }
}
