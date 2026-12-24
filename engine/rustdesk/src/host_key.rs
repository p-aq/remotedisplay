//! remotedisplay: encrypted, host-authenticated direct sessions (decision 0041).
//!
//! A direct connection (an IP or domain:port, no rendezvous server) runs the engine's secure
//! handshake: the host signs a fresh box key with its long-term ed25519 key and sends that
//! key along (`SignedId.direct_pk`); the controller checks the signature, seals a session key
//! to the box key, and both sides encrypt from then on. Nobody vouches for the host key, so
//! the controller pins it per address at first use, once the owner has compared its
//! fingerprint with the one the server app shows, and stops at a changed one before any login
//! proof is sent. The proof itself is bound to the host key, so a proof given to an impostor
//! at first use does not log in to the real host. Neither side falls back to plaintext.

use crate::client::{Data, Interface};
use base::message_proto::*;
use bytes::Bytes;
use hbb_common::{
    anyhow::anyhow,
    bail,
    config::{Config, LanPeers, PeerConfig, CONNECT_TIMEOUT, READ_TIMEOUT},
    log,
    protobuf::Message as _,
    rendezvous_proto::IdPk,
    sha2::{Digest, Sha256},
    sodiumoxide::{
        base64,
        crypto::{box_, sign},
    },
    tcp, timeout,
    tokio::{self, sync::mpsc::UnboundedReceiver},
    ResultType, Stream,
};

/// What a controller that predates the encrypted handshake is told: it waits for a plaintext
/// login and never answers ours, and it shows a login error as it is.
pub const OLD_CONTROLLER_ERROR: &str = "This Mac only accepts encrypted connections. Update Remote Display MC on this device to 1.0.16-paq.2 or later.";

/// What the controller says when the host starts with a plaintext login instead.
pub const OLD_HOST_ERROR: &str = "This computer's server doesn't encrypt connections, so Remote Display MC won't connect to it. Update Remote Display MC Server on it to 1.0.16-paq.2 or later.";

/// What the controller says when the host's first message is not a signed key, or its key or
/// signature is not valid.
const NOT_ENCRYPTED_ERROR: &str = "The computer didn't start an encrypted session.";
const INVALID_KEY_ERROR: &str = "The computer sent an invalid key.";
const BAD_SIGNATURE_ERROR: &str = "The computer's key signature doesn't verify.";

/// What a port-forward window says instead of asking about a key: its mappings share one
/// answer, so a key is checked in a desktop session first.
const PORT_FORWARD_NEEDS_PIN_ERROR: &str = "Port forwarding works only with a computer whose key this device already knows. Connect to it once from Remote Display MC and check its key first.";

/// Whether a connection error is one of the handshake's refusals, which trying again would
/// only repeat: the session shows it without counting down to a retry.
pub fn is_final_error(text: &str) -> bool {
    [
        OLD_HOST_ERROR,
        OLD_CONTROLLER_ERROR,
        NOT_ENCRYPTED_ERROR,
        INVALID_KEY_ERROR,
        BAD_SIGNATURE_ERROR,
        PORT_FORWARD_NEEDS_PIN_ERROR,
    ]
    .iter()
    .any(|m| text.contains(m))
}

/// Mixed into the login proof of a direct session, with the host key.
const LOGIN_CONTEXT: &[u8] = b"rdmc-direct-login-v1";

/// The answer `session_set_common` carries for the host key prompts.
#[cfg(feature = "flutter")]
pub const ANSWER_KEY: &str = "rdmc-host-key";

/// The fingerprint both apps show for a host key: the first 16 bytes of its SHA-256, in hex,
/// in groups of four.
pub fn fingerprint(pk: &[u8]) -> String {
    let digest = Sha256::digest(pk);
    digest[..16]
        .chunks(2)
        .map(|c| format!("{:02x}{:02x}", c[0], c[1]))
        .collect::<Vec<_>>()
        .join(" ")
}

/// This host's fingerprint, read from its config; empty while it has no key yet (the service
/// makes one when it starts). Never makes one itself: a second process writing a key would
/// race the running service and change the host's identity.
pub fn own_fingerprint() -> String {
    match Config::get_existing_key_pair() {
        Some((_, pk)) if pk.len() == sign::PUBLICKEYBYTES => fingerprint(&pk),
        _ => String::new(),
    }
}

/// The login proof: SHA256(h1 || challenge), and on a direct session also the host key, so a
/// proof made for one host key is worth nothing to a host with another.
pub fn login_proof(h1: &[u8], challenge: &[u8], host_key: Option<&[u8]>) -> Vec<u8> {
    let mut hasher = Sha256::new();
    hasher.update(h1);
    hasher.update(challenge);
    if let Some(key) = host_key {
        hasher.update(LOGIN_CONTEXT);
        hasher.update(key);
    }
    hasher.finalize()[..].to_vec()
}

// ── host ────────────────────────────────────────────────────────────────────

/// The login challenge: 32 random bytes, as base64 (the field is a string, and every
/// controller hashes it as the bytes of that string).
pub fn new_challenge() -> String {
    use hbb_common::rand::RngCore;
    let mut bytes = [0u8; 32];
    hbb_common::rand::rngs::OsRng.fill_bytes(&mut bytes);
    base64::encode(bytes, base64::Variant::Original)
}

/// Failed logins across every address, in fixed minute and hour windows. The per-address
/// limits stop one address; this stops many. While it holds, every login is refused, the
/// owner's too: that is the price of bounding guesses, and it lasts at most until the hour
/// turns.
const GLOBAL_FAILURES_PER_MINUTE: u32 = 20;
const GLOBAL_FAILURES_PER_HOUR: u32 = 100;

#[derive(Default)]
struct GlobalFailures {
    minute: i64,
    in_minute: u32,
    hour: i64,
    in_hour: u32,
}

impl GlobalFailures {
    fn roll(&mut self, now_ms: i64) {
        let (minute, hour) = (now_ms / 60_000, now_ms / 3_600_000);
        if minute != self.minute {
            self.minute = minute;
            self.in_minute = 0;
        }
        if hour != self.hour {
            self.hour = hour;
            self.in_hour = 0;
        }
    }

    fn blocked(&mut self, now_ms: i64) -> bool {
        self.roll(now_ms);
        self.in_minute >= GLOBAL_FAILURES_PER_MINUTE || self.in_hour >= GLOBAL_FAILURES_PER_HOUR
    }

    fn record(&mut self, now_ms: i64) {
        self.roll(now_ms);
        self.in_minute += 1;
        self.in_hour += 1;
    }
}

lazy_static::lazy_static! {
    static ref GLOBAL_FAILURES: std::sync::Mutex<GlobalFailures> = Default::default();
}

pub fn global_login_blocked() -> bool {
    GLOBAL_FAILURES
        .lock()
        .unwrap()
        .blocked(hbb_common::get_time())
}

/// Whether failures from `ip` count toward, and are refused by, the host-wide cap. Tailscale
/// addresses (100.64.0.0/10, fd7a:115c:a1e0::/48) can't be taken from the LAN, so a flood
/// from there can't lock the owner's own devices out; their per-address limits still apply.
pub fn under_global_cap(ip: &str) -> bool {
    match ip.parse::<std::net::IpAddr>() {
        Ok(std::net::IpAddr::V4(v4)) => u32::from(v4) & 0xFFC0_0000 != 0x6440_0000,
        Ok(std::net::IpAddr::V6(v6)) => match v6.to_ipv4_mapped() {
            Some(v4) => u32::from(v4) & 0xFFC0_0000 != 0x6440_0000,
            None => v6.segments()[..3] != [0xfd7a, 0x115c, 0xa1e0],
        },
        Err(_) => true,
    }
}

/// Whether the IP whitelist lets `ip` in, read as the login's own check reads it. A direct
/// connection asks before the handshake, so an address left out gets nothing, not even the
/// host key or engine id.
pub fn whitelisted(ip: std::net::IpAddr) -> bool {
    whitelist_admits(&Config::get_option("whitelist"), ip)
}

/// `ip` as the whitelist sees it: an IPv4-mapped address (`::ffff:a.b.c.d`) as IPv4, any other
/// IPv6 address as it is. Not `to_ipv4`, which would also take an IPv4-compatible source
/// (`::a.b.c.d`), which anyone can send from, for a.b.c.d (decision 0042).
pub fn source_for_whitelist(addr: std::net::SocketAddr) -> std::net::IpAddr {
    match addr.ip() {
        std::net::IpAddr::V6(v6) => v6
            .to_ipv4_mapped()
            .map_or(std::net::IpAddr::V6(v6), std::net::IpAddr::V4),
        ip => ip,
    }
}

/// Whether the IP whitelist (`raw`, as stored) admits `ip`: empty or "0.0.0.0" admits every
/// address. Entries are trimmed, so "a, b" admits b too (upstream #16692; decision 0042).
pub fn whitelist_admits(raw: &str, ip: std::net::IpAddr) -> bool {
    use cidr_utils::cidr::IpCidr;
    let entries: Vec<&str> = raw
        .split(',')
        .map(str::trim)
        .filter(|x| !x.is_empty())
        .collect();
    entries.is_empty()
        || entries.contains(&"0.0.0.0")
        || entries
            .iter()
            .any(|x| IpCidr::from_str(x).map_or(false, |cidr| cidr.contains(ip)))
}

pub fn record_global_login_failure() {
    GLOBAL_FAILURES
        .lock()
        .unwrap()
        .record(hbb_common::get_time());
}

/// Host side of a direct connection: our box key, signed, and our long-term key go out; the
/// controller's sealed session key keys `stream`. Anything else ends the connection.
pub async fn host_handshake(stream: &mut Stream) -> ResultType<()> {
    let (sk, pk) = Config::get_key_pair();
    let sk = sign::SecretKey::from_slice(&sk).ok_or_else(|| anyhow!("no usable host key"))?;
    if pk.len() != sign::PUBLICKEYBYTES {
        bail!("no usable host key");
    }
    let (our_pk_b, our_sk_b) = box_::gen_keypair();
    let advertised = tcp::KX_VERSION_LATEST;
    let id_pk = IdPk {
        id: Config::get_id(),
        pk: Bytes::from(our_pk_b.0.to_vec()),
        kx_version: advertised,
        ..Default::default()
    }
    .write_to_bytes()?;
    let mut msg_out = Message::new();
    msg_out.set_signed_id(SignedId {
        id: sign::sign(&id_pk, &sk).into(),
        direct_pk: pk.into(),
        ..Default::default()
    });
    timeout(CONNECT_TIMEOUT, stream.send(&msg_out)).await??;
    // A controller from before this handshake waits for a plaintext hash and says nothing.
    let reply = match timeout(CONNECT_TIMEOUT, stream.next()).await {
        Ok(Some(res)) => Message::parse_from_bytes(&res?).ok(),
        Ok(None) => bail!("closed during the encrypted handshake"),
        Err(_) => None,
    };
    let pk_in = match reply.and_then(|m| m.union) {
        Some(message::Union::PublicKey(pk_in))
            if pk_in.asymmetric_value.len() == box_::PUBLICKEYBYTES
                && pk_in.kx_version >= 1
                && pk_in.kx_version <= advertised =>
        {
            pk_in
        }
        _ => {
            let mut msg = Message::new();
            msg.set_login_response(LoginResponse {
                union: Some(login_response::Union::Error(
                    OLD_CONTROLLER_ERROR.to_owned(),
                )),
                ..Default::default()
            });
            timeout(1_000, stream.send(&msg)).await.ok();
            bail!("the controller did not complete the encrypted handshake");
        }
    };
    let key = tcp::Encrypt::decode(&pk_in.symmetric_value, &pk_in.asymmetric_value, &our_sk_b)?;
    stream.set_negotiated_key(
        key,
        false,
        &tcp::KxTranscript {
            initiator_pk: &pk_in.asymmetric_value,
            responder_pk: &our_pk_b.0,
            advertised,
            picked: pk_in.kx_version,
        },
    )?;
    Ok(())
}

// ── controller ──────────────────────────────────────────────────────────────

/// Controller side of a direct connection: checks that the host signed its box key with the
/// long-term key it sent, and keys `conn`. Returns that key, which the caller checks against
/// the pin ([`confirm`]) before it sends any login proof.
pub async fn controller_handshake(conn: &mut Stream) -> ResultType<Vec<u8>> {
    let bytes = match timeout(READ_TIMEOUT, conn.next()).await? {
        Some(res) => res?,
        None => bail!("Reset by the peer"),
    };
    let si = match Message::parse_from_bytes(&bytes)?.union {
        Some(message::Union::SignedId(si)) if si.direct_pk.len() == sign::PUBLICKEYBYTES => si,
        Some(message::Union::Hash(_)) => bail!(OLD_HOST_ERROR),
        Some(message::Union::LoginResponse(LoginResponse {
            union: Some(login_response::Union::Error(err)),
            ..
        })) => bail!(err),
        _ => bail!(NOT_ENCRYPTED_ERROR),
    };
    let host_pk =
        sign::PublicKey::from_slice(&si.direct_pk).ok_or_else(|| anyhow!(INVALID_KEY_ERROR))?;
    let (_, their_pk_b, _, kx_version) = crate::common::decode_id_pk_dtls(&si.id, &host_pk)
        .map_err(|_| anyhow!(BAD_SIGNATURE_ERROR))?;
    let picked = tcp::kx_version_for(kx_version);
    if picked < 1 {
        bail!(OLD_HOST_ERROR);
    }
    let (asymmetric_value, symmetric_value, key) =
        crate::common::create_symmetric_key_msg(their_pk_b);
    let mut msg_out = Message::new();
    msg_out.set_public_key(PublicKey {
        asymmetric_value: asymmetric_value.clone(),
        symmetric_value,
        kx_version: picked,
        ..Default::default()
    });
    timeout(CONNECT_TIMEOUT, conn.send(&msg_out)).await??;
    conn.set_negotiated_key(
        key,
        true,
        &tcp::KxTranscript {
            initiator_pk: &asymmetric_value,
            responder_pk: &their_pk_b,
            advertised: kx_version,
            picked,
        },
    )?;
    Ok(si.direct_pk.to_vec())
}

/// What the pins say about the key a host just proved it holds.
#[derive(Debug, PartialEq)]
pub enum Pin {
    /// Pinned for this address.
    Known,
    /// Not pinned here, but for another address: the same computer.
    KnownElsewhere,
    /// Pinned nowhere: a first connection.
    New,
    /// This address has another key pinned (base64).
    Changed(String),
}

pub fn encode(key: &[u8]) -> String {
    base64::encode(key, base64::Variant::Original)
}

/// The fingerprint of a pinned key (base64); empty when none is pinned.
pub fn pinned_fingerprint(pinned: &str) -> String {
    match base64::decode(pinned, base64::Variant::Original) {
        Ok(key) if !key.is_empty() => fingerprint(&key),
        _ => String::new(),
    }
}

/// Every other saved address with `key` (base64) pinned. Reads the files without
/// `PeerConfig::peers`, which deletes those not yet holding a login's peer info.
fn others_with_key(id: &str, key: &str) -> Vec<(String, PeerConfig)> {
    PeerConfig::get_vec_id_modified_time_path(&None)
        .into_iter()
        .filter(|(other, _, _)| other != id)
        .map(|(other, _, _)| {
            let c = PeerConfig::load(&other);
            (other, c)
        })
        .filter(|(_, c)| !c.host_key.is_empty() && c.host_key == key)
        .collect()
}

/// The key pinned for the computer this address says it is: its engine id from a discovery
/// reply or an earlier login, matched against the engine ids of pinned addresses. Another key
/// here is then a changed key, not a first connection.
fn claimed_pin(id: &str) -> Option<String> {
    let mut claimed: Vec<String> = LanPeers::load()
        .peers
        .into_iter()
        .filter(|p| p.id == id && !p.machine_id.is_empty())
        .map(|p| p.machine_id)
        .collect();
    let here = PeerConfig::load(id).info.machine_id;
    if !here.is_empty() {
        claimed.push(here);
    }
    if claimed.is_empty() {
        return None;
    }
    PeerConfig::get_vec_id_modified_time_path(&None)
        .into_iter()
        .filter(|(other, _, _)| other != id)
        .map(|(other, _, _)| PeerConfig::load(&other))
        .find(|c| !c.host_key.is_empty() && claimed.contains(&c.info.machine_id))
        .map(|c| c.host_key)
}

pub fn pin_state(id: &str, pinned_here: &str, key: &[u8]) -> Pin {
    let key = encode(key);
    if pinned_here == key {
        Pin::Known
    } else if !pinned_here.is_empty() {
        Pin::Changed(pinned_here.to_owned())
    } else if !others_with_key(id, &key).is_empty() {
        Pin::KnownElsewhere
    } else if let Some(pinned) = claimed_pin(id) {
        Pin::Changed(pinned)
    } else {
        Pin::New
    }
}

/// A saved password of another address with the same host key pinned as the one this
/// session verified: the same computer, so the same salt and the same stored hash.
pub fn borrowed_password(id: &str, key: &[u8]) -> Option<Vec<u8>> {
    others_with_key(id, &encode(key))
        .into_iter()
        .map(|(_, c)| c.password)
        .find(|p| !p.is_empty())
}

/// Whether `id`'s pinned key lets it take `from`'s saved password before connecting.
pub fn may_lend(from: &PeerConfig, to: &PeerConfig) -> bool {
    !from.host_key.is_empty() && from.host_key == to.host_key
}

/// Checks the key a direct session's host proved it holds against the pins, asking the user
/// at a first connection and when the key has changed. True: go on, and the key is pinned
/// for this address and set for the login. False: stop before any login proof is sent.
/// `peer` gets an empty message every few seconds while the user reads, so the host does
/// not close the connection for silence. Without `ask` (a port-forward window, whose mappings
/// share one answer) a key that would need the question is refused.
pub async fn confirm(
    interface: &impl Interface,
    receiver: &mut UnboundedReceiver<Data>,
    peer: &mut Stream,
    key: &[u8],
    ask: bool,
) -> bool {
    let lc = interface.get_lch();
    let (id, pinned_here) = {
        let lc = lc.read().unwrap();
        // From the file: another session may have pinned it since this one loaded.
        (lc.get_id().to_owned(), lc.load_config().host_key)
    };
    let state = pin_state(&id, &pinned_here, key);
    let asked = match &state {
        Pin::Known | Pin::KnownElsewhere => None,
        Pin::New => Some((
            "rdmc-host-key-new",
            "Check this computer's key",
            format!(
                "This is the first connection to {id}. To be sure it is your Mac and not \
                 another device on the network, check that Remote Display MC Server on that \
                 Mac shows this key:\n\n{}\n\nContinue only if they match. This device \
                 remembers the key and warns you if it ever changes.",
                fingerprint(key)
            ),
        )),
        Pin::Changed(old) => Some((
            "rdmc-host-key-changed",
            "This computer's key has changed",
            format!(
                "{id} answered with a different key from the one this device remembers for \
                 that computer, so the connection stopped before your password was sent. It may be \
                 another computer on that address, a server set up again, or someone \
                 intercepting the connection.\n\nRemembered: {}\nNow: {}\n\nTrust the new \
                 key only if Remote Display MC Server on your Mac shows it.",
                pinned_fingerprint(old),
                fingerprint(key)
            ),
        )),
    };
    if asked.is_some() && !ask {
        interface.msgbox(
            "error",
            "Connection Error",
            PORT_FORWARD_NEEDS_PIN_ERROR,
            "",
        );
        return false;
    }
    if let Some((kind, title, text)) = asked {
        interface.msgbox(kind, title, &text, "");
        let mut keepalive = tokio::time::interval(std::time::Duration::from_secs(10));
        keepalive.tick().await;
        let accepted = loop {
            tokio::select! {
                data = receiver.recv() => match data {
                    Some(Data::ContinueInsecureConnection) => break true,
                    Some(Data::RejectInsecureConnection) | Some(Data::Close) | None => break false,
                    _ => {}
                },
                _ = keepalive.tick() => {
                    if peer.send(&Message::new()).await.is_err() {
                        break false;
                    }
                }
            }
        };
        if !accepted {
            return false;
        }
    }
    let mut lc = lc.write().unwrap();
    if state != Pin::Known {
        log::info!("{}: host key {} pinned ({:?})", id, fingerprint(key), state);
        let mut c = lc.load_config();
        c.host_key = encode(key);
        lc.save_config(c);
    }
    lc.direct_host_key = Some(key.to_vec());
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::tokio::net::{TcpListener, TcpStream};

    async fn pair() -> (Stream, Stream) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (client, server) = tokio::join!(TcpStream::connect(addr), listener.accept());
        let client = client.unwrap();
        let (server, _) = server.unwrap();
        let local = server.local_addr().unwrap();
        (Stream::from(client, addr), Stream::from(server, local))
    }

    #[test]
    fn challenge_is_32_random_bytes() {
        let a = new_challenge();
        assert_eq!(
            base64::decode(&a, base64::Variant::Original).unwrap().len(),
            32
        );
        assert_ne!(a, new_challenge());
    }

    #[test]
    fn global_cap_holds_across_addresses_and_lifts() {
        let mut g = GlobalFailures::default();
        let t = 10 * 3_600_000;
        for _ in 0..GLOBAL_FAILURES_PER_MINUTE {
            assert!(!g.blocked(t));
            g.record(t);
        }
        assert!(g.blocked(t + 1_000));
        // The next minute lifts the per-minute cap, until the hour's is reached.
        let mut now = t + 60_000;
        assert!(!g.blocked(now));
        while g.in_hour < GLOBAL_FAILURES_PER_HOUR {
            if g.blocked(now) {
                now += 60_000;
                continue;
            }
            g.record(now);
        }
        assert!(g.blocked(now + 60_000));
        assert!(!g.blocked(t + 3_600_000));
    }

    #[test]
    fn fingerprint_is_eight_groups_of_hex() {
        let fp = fingerprint(&[7u8; 32]);
        assert_eq!(fp.split(' ').count(), 8);
        assert!(fp
            .split(' ')
            .all(|g| g.len() == 4 && g.chars().all(|c| c.is_ascii_hexdigit())));
        assert_ne!(fp, fingerprint(&[8u8; 32]));
    }

    #[test]
    fn login_proof_is_bound_to_the_host_key() {
        let h1 = [1u8; 32];
        let a = login_proof(&h1, b"challenge", Some(&[2u8; 32]));
        let b = login_proof(&h1, b"challenge", Some(&[3u8; 32]));
        assert_ne!(a, b);
        assert_ne!(a, login_proof(&h1, b"challenge", None));
        // Unbound, it is the original proof.
        let mut hasher = Sha256::new();
        hasher.update(h1);
        hasher.update(b"challenge");
        assert_eq!(
            login_proof(&h1, b"challenge", None),
            hasher.finalize()[..].to_vec()
        );
    }

    #[tokio::test]
    async fn handshake_encrypts_and_returns_the_host_key() {
        let (mut client, mut server) = pair().await;
        let (host, controller) = tokio::join!(
            host_handshake(&mut server),
            controller_handshake(&mut client)
        );
        host.unwrap();
        let key = controller.unwrap();
        assert_eq!(key, Config::get_key_pair().1);
        assert!(client.is_secured() && server.is_secured());
        let mut msg = Message::new();
        msg.set_hash(Hash {
            salt: "salt".to_owned(),
            challenge: "challenge".to_owned(),
            ..Default::default()
        });
        server.send(&msg).await.unwrap();
        let got = client.next().await.unwrap().unwrap();
        assert_eq!(Message::parse_from_bytes(&got).unwrap(), msg);
    }

    #[tokio::test]
    async fn controller_refuses_a_plaintext_host() {
        let (mut client, mut server) = pair().await;
        let mut msg = Message::new();
        msg.set_hash(Hash::default());
        server.send(&msg).await.unwrap();
        let err = controller_handshake(&mut client).await.unwrap_err();
        assert_eq!(err.to_string(), OLD_HOST_ERROR);
        assert!(!client.is_secured());
        // Shown as it is: trying again would only repeat it.
        let shown = format!("{err}");
        assert!(!crate::client::check_if_retry(
            "error",
            "Connection Error",
            &shown,
            false
        ));
        assert!(crate::client::check_if_retry(
            "error",
            "Connection Error",
            "Reset by the peer",
            false
        ));
    }

    #[tokio::test]
    async fn controller_refuses_a_key_that_did_not_sign() {
        let (mut client, mut server) = pair().await;
        let (other_pk, _) = sign::gen_keypair();
        let (_, sk) = sign::gen_keypair();
        let (box_pk, _) = box_::gen_keypair();
        let id_pk = IdPk {
            id: "x".to_owned(),
            pk: Bytes::from(box_pk.0.to_vec()),
            kx_version: 1,
            ..Default::default()
        }
        .write_to_bytes()
        .unwrap();
        let mut msg = Message::new();
        msg.set_signed_id(SignedId {
            id: sign::sign(&id_pk, &sk).into(),
            direct_pk: other_pk.0.to_vec().into(),
            ..Default::default()
        });
        server.send(&msg).await.unwrap();
        assert!(controller_handshake(&mut client).await.is_err());
    }

    #[tokio::test]
    async fn host_refuses_a_plaintext_controller_and_says_why() {
        let (mut client, mut server) = pair().await;
        let host = tokio::spawn(async move { host_handshake(&mut server).await });
        // An old controller: reads the signed id, ignores it, sends nothing back. An empty
        // public key (upstream's "fall back to plaintext") is refused the same way.
        client.next().await.unwrap().unwrap();
        let mut msg = Message::new();
        msg.set_public_key(PublicKey::new());
        client.send(&msg).await.unwrap();
        assert!(host.await.unwrap().is_err());
        let got = Message::parse_from_bytes(&client.next().await.unwrap().unwrap()).unwrap();
        match got.union {
            Some(message::Union::LoginResponse(lr)) => {
                assert_eq!(lr.error(), OLD_CONTROLLER_ERROR)
            }
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn pins_decide_known_new_and_changed() {
        let key = [9u8; 32];
        let here = "rdmc-test-pin-here";
        let other = "rdmc-test-pin-other";
        PeerConfig::remove(here);
        PeerConfig::remove(other);
        assert_eq!(pin_state(here, "", &key), Pin::New);
        assert_eq!(pin_state(here, &encode(&key), &key), Pin::Known);
        assert_eq!(
            pin_state(here, &encode(&[1u8; 32]), &key),
            Pin::Changed(encode(&[1u8; 32]))
        );
        let mut c = PeerConfig::default();
        c.host_key = encode(&key);
        c.password = vec![5u8; 32];
        c.store(other);
        assert_eq!(pin_state(here, "", &key), Pin::KnownElsewhere);
        assert_eq!(borrowed_password(here, &key), Some(vec![5u8; 32]));
        assert_eq!(borrowed_password(here, &[1u8; 32]), None);
        // A changed key stays changed even when another address knows the new one.
        assert_eq!(
            pin_state(here, &encode(&[1u8; 32]), &key),
            Pin::Changed(encode(&[1u8; 32]))
        );
        let mut to = PeerConfig::default();
        assert!(!may_lend(&c, &to));
        to.host_key = encode(&[1u8; 32]);
        assert!(!may_lend(&c, &to));
        to.host_key = encode(&key);
        assert!(may_lend(&c, &to));
        // A pin saved before any login (no platform yet) survives the recent list's loader.
        let filter = Some(vec![other.to_owned()]);
        PeerConfig::batch_peers(&PeerConfig::get_vec_id_modified_time_path(&filter), 0, None);
        assert_eq!(pin_state(here, "", &key), Pin::KnownElsewhere);
        // An address that says it is that computer, with another key: changed, not new.
        c.info.machine_id = "rdmc-test-machine".to_owned();
        c.store(other);
        let mut claims = PeerConfig::default();
        claims.info.machine_id = "rdmc-test-machine".to_owned();
        claims.store(here);
        assert_eq!(pin_state(here, "", &[1u8; 32]), Pin::Changed(encode(&key)));
        PeerConfig::remove(here);
        PeerConfig::remove(other);
    }

    #[test]
    fn tailscale_addresses_stay_outside_the_global_cap() {
        assert!(!under_global_cap("100.64.0.2"));
        assert!(!under_global_cap("100.127.255.254"));
        assert!(!under_global_cap("::ffff:100.100.1.1"));
        assert!(!under_global_cap("fd7a:115c:a1e0::1"));
        assert!(under_global_cap("192.168.1.5"));
        assert!(under_global_cap("100.128.0.1"));
        assert!(under_global_cap("fe80::1"));
    }
}
