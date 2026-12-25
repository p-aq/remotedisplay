// remotedisplay: who is connected, by name, for the server app (decisions 0009, 0045).
//
// The server app lists the engine's connections with lsof, as `ip:port`. A connection
// whose controller logs in adds an entry under its address here: the connection's id, the
// controller's name, the kind of session and when it logged in. The `--server` writes them
// all to rdmc-sessions.json on the same 2 s loop as rdmc-perms.json, so the app can say who
// is in and what they can do, notify the owner, and end one session with
// `rdmcd --close-session <id>` (`close`).

use super::device_forward::MAX_NAME;
use crate::ipc::Data;
use hbb_common::tokio::sync::mpsc::UnboundedSender;
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{Arc, Mutex},
};

/// What a logged-in controller can do, as the server app shows it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// The screen, with keyboard and mouse.
    Control,
    /// The screen only: the keyboard is off (access-mode 'view' or the keyboard switch).
    View,
    FileTransfer,
    Terminal,
    PortForward,
    ViewCamera,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Control => "control",
            Kind::View => "view",
            Kind::FileTransfer => "file-transfer",
            Kind::Terminal => "terminal",
            Kind::PortForward => "port-forward",
            Kind::ViewCamera => "view-camera",
        }
    }
}

struct Entry {
    addr: String,
    name: String,
    kind: Kind,
    /// Seconds since 1970 when the controller logged in.
    since: u64,
    /// The connection's channel from the connection manager: `Data::Close` ends it the way
    /// the manager's own Disconnect does.
    close: UnboundedSender<Data>,
}

/// Each logged-in connection, by connection id.
type Names = Arc<Mutex<HashMap<i32, Entry>>>;

lazy_static::lazy_static! {
    static ref NAMES: Names = Default::default();
}

/// What the server app reads: `{"192.168.1.245:37911": {"id": 3, "name": "<controller>",
/// "kind": "control", "since": 1766650000}}`, one entry for each logged-in connection, `{}`
/// when no one is connected.
pub fn sessions_json() -> String {
    json_of(&NAMES)
}

fn json_of(names: &Names) -> String {
    let out: serde_json::Map<String, serde_json::Value> = names
        .lock()
        .unwrap()
        .iter()
        .map(|(id, entry)| {
            (
                entry.addr.clone(),
                serde_json::json!({
                    "id": id,
                    "name": entry.name,
                    "kind": entry.kind.as_str(),
                    "since": entry.since,
                }),
            )
        })
        .collect();
    serde_json::Value::Object(out).to_string()
}

/// Ends the logged-in session `id`, as the connection manager's Disconnect would: the
/// controller is told the host closed it and doesn't reconnect by itself. False when no
/// logged-in session has that id.
pub fn close(id: i32) -> bool {
    close_in(&NAMES, id)
}

fn close_in(names: &Names, id: i32) -> bool {
    let sender = names.lock().unwrap().get(&id).map(|entry| entry.close.clone());
    match sender {
        Some(sender) => sender.send(Data::Close).is_ok(),
        None => false,
    }
}

/// `addr` as the server app writes a peer it found with lsof: IPv4-mapped IPv6 as IPv4,
/// as the connection's own address (`try_into_v4`), other IPv6 in brackets without a zone.
fn address(addr: SocketAddr) -> String {
    match hbb_common::try_into_v4(addr) {
        SocketAddr::V6(v6) => format!("[{}]:{}", v6.ip(), v6.port()),
        v4 => v4.to_string(),
    }
}

/// A connection's entry: none until its controller logs in, and gone when the connection
/// drops it, however the connection ends.
pub struct SessionName {
    conn_id: i32,
    addr: SocketAddr,
    close: UnboundedSender<Data>,
    names: Names,
}

impl SessionName {
    pub fn new(conn_id: i32, addr: SocketAddr, close: UnboundedSender<Data>) -> Self {
        Self::with(conn_id, addr, close, NAMES.clone())
    }

    fn with(conn_id: i32, addr: SocketAddr, close: UnboundedSender<Data>, names: Names) -> Self {
        Self {
            conn_id,
            addr,
            close,
            names,
        }
    }

    /// Names the controller from now on, cut to the length the app's menu shows.
    pub fn logged_in(&self, name: &str, kind: Kind) {
        let name = name.chars().take(MAX_NAME).collect();
        let since = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or_default();
        self.names.lock().unwrap().insert(
            self.conn_id,
            Entry {
                addr: address(self.addr),
                name,
                kind,
                since,
                close: self.close.clone(),
            },
        );
    }
}

impl Drop for SessionName {
    fn drop(&mut self) {
        self.names.lock().unwrap().remove(&self.conn_id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::tokio::sync::mpsc::unbounded_channel;
    use std::net::{Ipv6Addr, SocketAddrV6};

    fn json(names: &Names) -> serde_json::Value {
        serde_json::from_str(&json_of(names)).unwrap()
    }

    #[test]
    fn names_each_logged_in_controller_under_the_address_the_app_reads() {
        let names = Names::default();
        assert_eq!(json_of(&names), "{}");
        let (tx, _rx) = unbounded_channel();
        let session = |id, addr: SocketAddr| SessionName::with(id, addr, tx.clone(), names.clone());
        let mapped = session(1, "[::ffff:192.168.1.245]:37911".parse().unwrap());
        let tailscale = session(2, "[fd7a:115c:a1e0::5]:41000".parse().unwrap());
        let fe80 = Ipv6Addr::new(0xfe80, 0, 0, 0, 0, 0, 0, 1);
        let link_local = session(3, SocketAddrV6::new(fe80, 50419, 0, 4).into());
        let at_the_password = session(4, "192.168.1.9:50000".parse().unwrap());
        mapped.logged_in("Alex", Kind::Control);
        tailscale.logged_in("Sam", Kind::FileTransfer);
        link_local.logged_in("Sam", Kind::Terminal);
        let read = json(&names);
        let field = |addr: &str, key: &str| read[addr][key].clone();
        assert_eq!(read.as_object().unwrap().len(), 3, "no entry before a login");
        assert_eq!(field("192.168.1.245:37911", "name"), "Alex");
        assert_eq!(field("192.168.1.245:37911", "kind"), "control");
        assert_eq!(field("192.168.1.245:37911", "id"), 1);
        assert_eq!(field("[fd7a:115c:a1e0::5]:41000", "kind"), "file-transfer");
        assert_eq!(field("[fe80::1]:50419", "kind"), "terminal");
        assert!(field("[fe80::1]:50419", "since").as_u64().unwrap() > 1_700_000_000);
        drop(mapped);
        drop(tailscale);
        drop(link_local);
        assert_eq!(json_of(&names), "{}", "each entry goes with its connection");
        drop(at_the_password);
    }

    #[test]
    fn cuts_the_name_to_the_menus_length() {
        let names = Names::default();
        let (tx, _rx) = unbounded_channel();
        let session =
            SessionName::with(1, "192.168.1.245:37911".parse().unwrap(), tx, names.clone());
        session.logged_in(&format!("\"{}", "é".repeat(100)), Kind::View);
        let name = json(&names)["192.168.1.245:37911"]["name"].clone();
        assert_eq!(name, format!("\"{}", "é".repeat(MAX_NAME - 1)));
    }

    #[test]
    fn close_reaches_only_that_logged_in_connection() {
        let names = Names::default();
        let (tx1, mut rx1) = unbounded_channel();
        let (tx2, mut rx2) = unbounded_channel();
        let one = SessionName::with(1, "192.168.1.2:1000".parse().unwrap(), tx1, names.clone());
        let two = SessionName::with(2, "192.168.1.3:1000".parse().unwrap(), tx2, names.clone());
        assert!(!close_in(&names, 1), "not logged in yet: nothing to end");
        one.logged_in("Alex", Kind::Control);
        two.logged_in("Sam", Kind::Control);
        assert!(close_in(&names, 2));
        assert!(matches!(rx2.try_recv(), Ok(Data::Close)));
        assert!(rx1.try_recv().is_err(), "the other session goes on");
        assert!(!close_in(&names, 7), "no such session");
        drop(two);
        assert!(!close_in(&names, 2), "gone with its connection");
        drop(one);
    }
}
