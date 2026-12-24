# 0041. Direct sessions are encrypted, and the controller pins each host's key at first use

- **Status:** Proposed, 2026-12-24, for 1.0.16-paq.2 (security review, package B: findings
  transport-auth-1, -3, -8, -9, -13, local-privilege-5, discovery-egress-1, -6,
  controller-app-3, and two found while checking).
- **Original design:** Departs from upstream RustDesk and from the original Remote Display,
  whose direct IP sessions run in plaintext. Breaks compatibility on purpose: 1.0.16-paq.2
  connects only to 1.0.16-paq.2 or later.

## Context

A source-only security review of 1.0.16-paq.2's candidate (ab21b0c) found that a direct
session on TCP 21118, the only kind this fork has, was plaintext protobuf from the first byte,
and that neither side proved who it was. The host accepted direct connections with
`secure = false` (`rendezvous_mediator.rs`), and the controller took the same path for an IP or
`domain:port` without ever calling `secure_connection` (`client.rs`, `io_loop.rs`). So:

- anyone on the path (shared Wi-Fi, ARP spoofing, a router) could read the whole session:
  video, keystrokes (the Mac's own login password typed at its lock screen), clipboard, files,
  camera and microphone;
- the login, `SHA256(SHA256(password + salt) + challenge)`, could be cracked offline with two
  SHA-256 per guess;
- an active attacker could relay the host's salt and challenge to the controller, let it log
  in, and keep the session;
- the controller grouped a host's addresses by the engine id in an unauthenticated UDP reply or
  in the login response, and lent a saved password to any address claiming that id, so a forged
  discovery reply was enough to be offered the password;
- the challenge had 32^6 values, failed logins were limited per address only, the direct
  listener let another program share its port (`SO_REUSEPORT`), the controller's home showed a
  padlock beside *Direct connection*, and the website and docs said the connection was
  encrypted.

Tailscale's WireGuard tunnel already protected sessions to a host's Tailscale address. LAN
addresses had nothing.

## Decision

**Every direct session runs the engine's own secure handshake, and there is no plaintext
fallback.** The host's direct listener (`ConnectionMeta.direct`) runs
`host_key::host_handshake`: it signs a fresh box key with its long-term ed25519 key (the
config's `key_pair`, the key a rendezvous server would vouch for) and sends that key along in a
new field, `SignedId.direct_pk`. The controller (`host_key::controller_handshake`) checks the
signature with that key, seals a fresh session key to the box key, and both sides switch to
the engine's stream encryption with per-direction keys (key exchange version 1). Upstream's
two fallbacks to plaintext (the controller sending an empty `PublicKey`, or anything else
unexpected) end the connection on the host instead. A controller from before this handshake
gets, after the 18 s wait, a login error it shows as it is: *This Mac only accepts encrypted
connections. Update Remote Display MC on this device to 1.0.16-paq.2 or later.* A host from
before it sends its plaintext `Hash` first; the controller then stops with *This computer's
server doesn't encrypt connections, so Remote Display MC won't connect to it. Update Remote
Display MC Server on it to 1.0.16-paq.2 or later.*

**The controller pins the host key per address at first use, and checks it before any login
proof leaves.** Nobody vouches for the key, so `host_key::confirm` runs where upstream's
"insecure connection" prompt sits, after the handshake and before the host's `Hash` is read
(`io_loop.rs`, both paths in `port_forward.rs`):

- the key pinned for this address: go on;
- no key pinned here, but this key is pinned for another address: the same computer; pin it
  here too and go on;
- pinned nowhere: *Check this computer's key*, with its fingerprint, to compare with
  *This Mac's key* in Remote Display MC Server's window (`rdmcd --host-key-fingerprint`, which
  reads the key and never makes one; the service makes it when it starts). *Keys match,
  continue* pins it, *Disconnect* ends the session;
- another key pinned here: *This computer's key has changed*, both fingerprints, and the
  connection stops. *Trust the new key* stays off until the box *Remote Display MC Server on my
  Mac shows the new key* is ticked.

The pin is a typed field, `PeerConfig.host_key` (base64), not a peer option, so the UI's
option calls can't write it, and `handle_peer_info` writes it again with the login's peer info.
A recent-peers load (`PeerConfig::batch_peers`) deletes peer files that have no peer info yet;
it keeps one with a pin, so a key accepted before a first successful login (a wrong password, a
closed password box) is still pinned next time and a different key shows *changed*, not *new*.
The fingerprint is the first 16
bytes of SHA-256 of the key, in eight groups of four hex digits, in both apps. While the user
reads the prompt the controller sends an empty message every 10 s, so the host does not close
the connection at its 30 s idle timeout. The handshake's refusals (a plaintext host, a key or
signature that doesn't verify) are shown without upstream's retry countdown
(`host_key::is_final_error` in `check_if_retry`): trying again would only repeat them.

**The login proof is bound to the host key.** On a direct session both sides compute
`SHA256(h1 + challenge + "rdmc-direct-login-v1" + host key)` (`host_key::login_proof`, used by
the host's `verify_h1` and the controller's `handle_hash` and `handle_login_from_ui`). A proof
given to an impostor at a first connection names the impostor's key, so the real host refuses
it: no relay.

**Identity is the key, nothing else.** Two addresses are one computer, and a saved password is
lent between them, only when the same key is pinned for both, or when a session through the
second has just proved the host holds the key pinned for the first: `handle_hash` borrows the
password of another address with the session's verified key pinned
(`host_key::borrowed_password`), and `rd-copy-password-from` copies only between addresses
with the same key pinned (`host_key::may_lend`). The engine ids from discovery replies and
login responses, the salts and the probes' first frames (now the host key, read unchecked) and
names are hints: they still put an address on a card, but never two keys on one card, and a
card's route without a key of its own is offered a password only for the engine to check
(`machines.dart`'s `donorFor`).

**Tailscale first.** A card lists its Tailscale routes before its LAN ones, so a plain tap and
the connect sheet pick Tailscale when both answer: there WireGuard also authenticates both
machines. The sheet says when a route's key has not been checked yet, and marks the ones that
have.

**The host side's smaller fixes.** The login challenge is 32 random bytes from the OS (as
base64: the field is a string, and every controller hashes the string's bytes). Beside the
per-address limits, failed logins across every address are capped at 20 a minute and 100 an
hour (fixed windows); while the cap holds, every login from outside Tailscale is refused, the
owner's too, until the window turns. Tailscale addresses (100.64.0.0/10, fd7a:115c:a1e0::/48)
can't be taken from the LAN, so their failures count only against their own per-address limits
and the cap never refuses them: a LAN flood can't lock the owner's Tailscale route out. A
direct connection from an address the IP whitelist leaves out is closed before the handshake,
so it learns neither the host key nor the engine id. The direct listener binds without
`SO_REUSEPORT` (SO_REUSEADDR stays, for restarts), so another user's program can no longer bind
21118 beside it and take its connections (a program of the same user can still bind one
specific address, but it can read the host's key file anyway);
while another program holds the port, the engine retries every 5 s (it used to wait for a port
change), and the server app says *… holds port 21118: turn its service off*. The port sharing
was never needed by this fork: decision 0036 only described its effect.

**The controller shows the session's real state.** The session pill shows a closed padlock
and *Encrypted · host key verified* from the connection itself (`connection_ready`'s `secure`),
or an open red one with *Not encrypted*; the home's padlock line is gone. A direct session sends
`connection_ready` only once its host key is accepted, so the padlock never shows while the key
question is open, and the session model tells the toolbar when it arrives (upstream's model
updated only its own connection-type state, so the padlock waited for an unrelated redraw). The website (en, es,
de), the README, the camera and audio spec and decision 0003 now say what is true.

## Options not taken

- **A PAKE (SPAKE2, CPace) over `h1`, or a slow KDF.** Either would leave a first-use impostor
  one online guess instead of an offline-crackable proof. Not now: the host checks a login
  against several candidates in turn (temporary password, the stored permanent one, a preset,
  a recent session's random password), which a PAKE's single committed secret doesn't fit
  without reshaping `validate_password`; the stored `h1` would still be password-equivalent;
  and it would add a new dependency to both apps. What a first-use impostor gets now is one
  proof to crack offline, and only if the owner continues past a fingerprint that doesn't match
  the server app's. Package A's longer password minimum makes that crack expensive; a PAKE
  stays the next step if needed.
- **A key vouched for by something other than the owner** (a rendezvous server, a certificate):
  this fork has no server by design.
- **Keeping a plaintext fallback for the original Remote Display and paq.1.** paq.1 is
  withdrawn, and any fallback is what an attacker would ask for.
- **Pinning by engine id instead of by address.** The id is what the host says; the key is what
  it proves.

## Consequences

- 1.0.16-paq.2 connects only to 1.0.16-paq.2 or later, both ways; release notes must say so,
  and that both apps are updated together.
- The first connection through each address of a Mac (or the first after its key changes)
  asks the owner to compare the key, unless another address of that Mac already has it pinned.
- Reinstalling the server keeps the key while `~/Library/Preferences/RemoteDisplayMC/
  RemoteDisplayMC.toml` stays; deleting that file makes a new key, and every controller then
  shows *This computer's key has changed*.
- A first-use impostor that the owner lets through gets one login proof bound to its own key:
  no session on the real Mac, but an offline guess at the password, as before (see the PAKE
  option).
- An attacker with many LAN addresses can hold every login from outside Tailscale off with 100
  wrong ones an hour, and renew it every hour; this bounds online guessing at 100 an hour
  instead of ~31 per address. Logins through Tailscale still work, and restarting the server
  (the counters live in memory) or an IP whitelist ends it.
- A new address that says it is a computer with a pinned key (its engine id in a discovery
  reply or an earlier login) and answers with another key gets *This computer's key has
  changed*, not the first-connection prompt.
- A port-forward window doesn't ask about keys (its mappings share one answer): it needs a key
  already pinned, from a desktop session.
- Port forwards and file transfers from the controller take the same handshake, pin check and
  bound proof.
- Known limits: removing an address in the home deletes its pin with it, so a key that changed
  there shows as new afterwards; a pin made before a first successful login is kept but not
  listed in the home until a login fills in its peer info.
- Tested: engine unit tests (`host_key::tests`: handshake round trip, a plaintext host and a
  plaintext controller refused, a key that did not sign refused, pins known/new/changed/known
  elsewhere, password borrowing only by key, bound proof, 32-byte challenge, the global cap);
  the controller's `machines_test.dart` (lending and grouping by key, Tailscale first) and
  `first_frame_test.dart` (the key in the first frame); a real session between the two apps on
  loopback, with the bytes on the wire checked. Results in the PR.
