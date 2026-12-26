// remotedisplay: who is connected, by name, for the server app (decisions 0009, 0045).
//
// The server app lists the engine's connections with lsof, as `ip:port`. A connection
// whose controller logs in adds an entry here: the connection's id, its address, the
// controller's name, the kind of session and when it logged in. When it ends, the entry
// moves to a short list of ended sessions, so the app can tell the owner about a session
// that came and went between two of its reads. The `--server` writes both to
// rdmc-sessions.json on the status files' loop, at once when a session starts or ends
// (`wait_for_change`) and every 2 s otherwise, so the app can say who is in and what they can
// do, notify the owner, and end one session with `rdmcd --close-session <id> <since>`
// (`close`).

use super::device_forward::MAX_NAME;
use crate::ipc::Data;
use hbb_common::tokio::sync::mpsc::UnboundedSender;
use std::{
    collections::{HashMap, VecDeque},
    net::SocketAddr,
    sync::{Arc, Condvar, Mutex},
    time::Duration,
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

struct Ended {
    id: i32,
    addr: String,
    name: String,
    kind: Kind,
    since: u64,
    /// Seconds since 1970 when the connection ended.
    ended: u64,
}

/// The ended sessions the file keeps, newest last: enough for the app, which reads the file
/// every 2 s and at each change, to see a burst of short sessions (a tunnel opens one per
/// stream).
const ENDED_KEPT: usize = 20;

#[derive(Default)]
struct Sessions {
    /// Each logged-in connection, by connection id.
    live: HashMap<i32, Entry>,
    ended: VecDeque<Ended>,
}

type Names = Arc<Mutex<Sessions>>;

lazy_static::lazy_static! {
    static ref NAMES: Names = Default::default();
    /// Bumped at each login and each end of a logged-in session.
    static ref CHANGED: (Mutex<u64>, Condvar) = Default::default();
}

fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or_default()
}

fn changed() {
    let (count, cvar) = &*CHANGED;
    *count.lock().unwrap() += 1;
    cvar.notify_all();
}

/// Returns when a session starts or ends, or after `timeout`: the status loop's sleep, so the
/// file changes as soon as the sessions do.
pub fn wait_for_change(timeout: Duration) {
    let (count, cvar) = &*CHANGED;
    let guard = count.lock().unwrap();
    let seen = *guard;
    let _ = cvar.wait_timeout_while(guard, timeout, |now| *now == seen);
}

/// What the server app reads:
/// `{"sessions": [{"id": 3, "address": "192.168.1.245:37911", "name": "<controller>",
/// "kind": "control", "since": 1766650000}], "ended": [{…, "ended": 1766650100}]}`: each
/// logged-in connection, oldest first, then the last sessions that ended, oldest first.
pub fn sessions_json() -> String {
    json_of(&NAMES)
}

fn json_of(names: &Names) -> String {
    let sessions = names.lock().unwrap();
    let mut live: Vec<_> = sessions.live.iter().collect();
    live.sort_by_key(|(id, entry)| (entry.since, **id));
    let live: Vec<_> = live
        .into_iter()
        .map(|(id, entry)| {
            serde_json::json!({
                "id": id,
                "address": entry.addr,
                "name": entry.name,
                "kind": entry.kind.as_str(),
                "since": entry.since,
            })
        })
        .collect();
    let ended: Vec<_> = sessions
        .ended
        .iter()
        .map(|e| {
            serde_json::json!({
                "id": e.id,
                "address": e.addr,
                "name": e.name,
                "kind": e.kind.as_str(),
                "since": e.since,
                "ended": e.ended,
            })
        })
        .collect();
    serde_json::json!({ "sessions": live, "ended": ended }).to_string()
}

/// Ends the logged-in session `id`, as the connection manager's Disconnect would: the
/// controller is told the host closed it and doesn't reconnect by itself. With `since`, only
/// if that session logged in then: ids start over when the engine does, so an id the app read
/// before a restart may name a newer session. False when no such session is logged in.
pub fn close(id: i32, since: Option<u64>) -> bool {
    close_in(&NAMES, id, since)
}

fn close_in(names: &Names, id: i32, since: Option<u64>) -> bool {
    let sender = names
        .lock()
        .unwrap()
        .live
        .get(&id)
        .filter(|entry| since.map_or(true, |since| entry.since == since))
        .map(|entry| entry.close.clone());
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

/// A connection's entry: none until its controller logs in, and ended when the connection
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
        self.names.lock().unwrap().live.insert(
            self.conn_id,
            Entry {
                addr: address(self.addr),
                name,
                kind,
                since: now(),
                close: self.close.clone(),
            },
        );
        changed();
    }
}

impl Drop for SessionName {
    fn drop(&mut self) {
        let mut sessions = self.names.lock().unwrap();
        let Some(entry) = sessions.live.remove(&self.conn_id) else {
            return;
        };
        if sessions.ended.len() >= ENDED_KEPT {
            sessions.ended.pop_front();
        }
        sessions.ended.push_back(Ended {
            id: self.conn_id,
            addr: entry.addr,
            name: entry.name,
            kind: entry.kind,
            since: entry.since,
            ended: now(),
        });
        drop(sessions);
        changed();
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

    fn live(names: &Names) -> Vec<serde_json::Value> {
        json(names)["sessions"].as_array().unwrap().clone()
    }

    fn ended(names: &Names) -> Vec<serde_json::Value> {
        json(names)["ended"].as_array().unwrap().clone()
    }

    fn by_address(list: &[serde_json::Value], addr: &str) -> serde_json::Value {
        list.iter().find(|e| e["address"] == addr).cloned().unwrap_or_default()
    }

    #[test]
    fn names_each_logged_in_controller_under_the_address_the_app_reads() {
        let names = Names::default();
        assert_eq!(json_of(&names), r#"{"ended":[],"sessions":[]}"#);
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
        let read = live(&names);
        assert_eq!(read.len(), 3, "no entry before a login");
        let one = by_address(&read, "192.168.1.245:37911");
        assert_eq!(one["name"], "Alex");
        assert_eq!(one["kind"], "control");
        assert_eq!(one["id"], 1);
        assert_eq!(by_address(&read, "[fd7a:115c:a1e0::5]:41000")["kind"], "file-transfer");
        let three = by_address(&read, "[fe80::1]:50419");
        assert_eq!(three["kind"], "terminal");
        assert!(three["since"].as_u64().unwrap() > 1_700_000_000);
        drop(mapped);
        drop(tailscale);
        drop(link_local);
        assert!(live(&names).is_empty(), "each entry goes with its connection");
        drop(at_the_password);
        let gone = ended(&names);
        assert_eq!(gone.len(), 3, "a connection that never logged in didn't end a session");
        assert_eq!(gone[0]["name"], "Alex");
        assert_eq!(gone[0]["kind"], "control");
        assert!(gone[0]["ended"].as_u64().unwrap() >= gone[0]["since"].as_u64().unwrap());
    }

    #[test]
    fn keeps_the_last_ended_sessions_only() {
        let names = Names::default();
        let (tx, _rx) = unbounded_channel();
        for id in 0..(ENDED_KEPT as i32 + 5) {
            let s = SessionName::with(id, "10.0.0.1:1".parse().unwrap(), tx.clone(), names.clone());
            s.logged_in("Tunnel", Kind::PortForward);
        }
        let gone = ended(&names);
        assert_eq!(gone.len(), ENDED_KEPT);
        assert_eq!(gone[0]["id"], 5, "the oldest went first");
        assert_eq!(gone[ENDED_KEPT - 1]["id"], ENDED_KEPT as i32 + 4);
    }

    #[test]
    fn a_login_and_an_end_wake_the_status_loop() {
        let (tx, _rx) = unbounded_channel();
        let s = SessionName::with(1, "10.0.0.1:1".parse().unwrap(), tx, Names::default());
        let waiter = std::thread::spawn(|| {
            let start = std::time::Instant::now();
            wait_for_change(Duration::from_secs(10));
            start.elapsed()
        });
        std::thread::sleep(Duration::from_millis(100));
        s.logged_in("Alex", Kind::Control);
        assert!(waiter.join().unwrap() < Duration::from_secs(5));
    }

    #[test]
    fn cuts_the_name_to_the_menus_length() {
        let names = Names::default();
        let (tx, _rx) = unbounded_channel();
        let session =
            SessionName::with(1, "192.168.1.245:37911".parse().unwrap(), tx, names.clone());
        session.logged_in(&format!("\"{}", "é".repeat(100)), Kind::View);
        let name = live(&names)[0]["name"].clone();
        assert_eq!(name, format!("\"{}", "é".repeat(MAX_NAME - 1)));
    }

    #[test]
    fn close_reaches_only_that_logged_in_connection() {
        let names = Names::default();
        let (tx1, mut rx1) = unbounded_channel();
        let (tx2, mut rx2) = unbounded_channel();
        let one = SessionName::with(1, "192.168.1.2:1000".parse().unwrap(), tx1, names.clone());
        let two = SessionName::with(2, "192.168.1.3:1000".parse().unwrap(), tx2, names.clone());
        assert!(!close_in(&names, 1, None), "not logged in yet: nothing to end");
        one.logged_in("Alex", Kind::Control);
        two.logged_in("Sam", Kind::Control);
        let since = live(&names)[0]["since"].as_u64().unwrap();
        assert!(!close_in(&names, 2, Some(since + 1)), "another session that had id 2");
        assert!(rx2.try_recv().is_err());
        assert!(close_in(&names, 2, Some(since)));
        assert!(matches!(rx2.try_recv(), Ok(Data::Close)));
        assert!(rx1.try_recv().is_err(), "the other session goes on");
        assert!(!close_in(&names, 7, None), "no such session");
        drop(two);
        assert!(!close_in(&names, 2, None), "gone with its connection");
        assert!(close_in(&names, 1, None), "without a time, by id alone");
        drop(one);
    }
}
