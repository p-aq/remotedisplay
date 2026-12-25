# 0042. The host holds its own policy, and the owner sets its powers in the server app

- **Status:** Proposed, 2026-12-24, for 1.0.16-paq.2 (security review, package A: findings
  local-privilege-1, -8, transport-auth-3, -5, -7, -11, -14, session-powers-1, -2, -4, -6,
  -7, -8, -9, -10, discovery-egress-2, -5, -7, -9; issue #110).
- **Original design:** Outside the spec, which leaves the host's settings to the engine's
  defaults. Departs from upstream RustDesk's defaults (terminal, file transfer, tunnels and
  remote restart on) and from the original Remote Display's server app (six-character password,
  fixed settings text).

## Context

The review of 1.0.16-paq.2's candidate (ab21b0c) found that the host trusted whatever its
configuration file said and offered more than this fork's controller ever uses:

- `rdmcd --set-lan-password` replaced the password with no check, so any program running as
  the owner could set a password it knew and log in; the server app's minimum was six
  characters;
- the engine listened on every interface with no allowlist, and whitelist entries with a space
  after the comma never matched;
- terminal (with persistent terminals that outlive the session), file transfer, TCP tunnels and
  remote restart were on, since an absent key means on, though the controller offers none of
  them; `access-mode = 'view'` was ignored in the non-flutter build `rdmcd` is;
- every TCP connect, before any login, ran `caffeinate` and logged *direct access from* at
  info;
- the discovery reply carried the macOS user name, the MAC address and the Tailscale
  addresses (#110), to anyone, with no rate limit, and ran `ls -l /dev/console` per ping;
- serverless mode rested on one value, `custom-rendezvous-server = 127.0.0.1`, which the app
  wrote only when the file lacked `direct-server = 'Y'` as exact text; the Telegram 2FA path
  wasn't gated by it;
- the Settings window showed fixed text, not the values in effect.

## Decision

**Every setting the app changes goes through the engine, which checks it.** `rdmcd
--set-host-option KEY VALUE` accepts only the server app's settings, each with its own values
(the switches `Y`/`N`, the idle timeout 1–1440 minutes, `access-mode` `view` or empty,
`whitelist` `tailscale` or empty), and refuses anything else, the held keys below included.
`rdmcd --host-options` prints, as JSON, the values in effect (defaults included). The app shows
those, read every 30 s and whenever the options file changes, and writes the configuration
template only when the file is missing or empty, so it never overwrites what the owner set
there; the old `direct-server = 'Y'` text match is gone.

**The host holds the keys that keep it serverless and password-only** (`host_policy.rs`):
`custom-rendezvous-server = 127.0.0.1`, empty `relay-server`, `api-server`, `key` and
`allow-auto-update`, `direct-server = Y`, `approve-mode = password`, `verification-method =
use-permanent-password`. At each start of `--server` a held key the file sets to something else
is put back and logged; then all of them go into the engine's overwrite settings for the life of
the process, so neither the file nor an IPC client changes them while it runs. This happens in
`start_server`, so it covers a server however it is started, not only `--server`. A missing key is
left missing: the engine holds it anyway (and an absent rendezvous server means the built-in
127.0.0.1). Telegram 2FA refuses to send in serverless mode.

**Powers the controller never offers are off unless the owner turns them on.** Terminal, file
transfer, TCP tunnels and remote restart have switches under *What a controller can do*. Block
input, the remote printer, session recording and viewing the host's camera are off with no
switch: the first three do nothing on a Mac host or only ask the controller, and the fork's
camera path is device forward, which keeps its own switch (decision 0009). Existing
configurations get the new defaults from the engine itself, through its default settings: an
absent key is now off, a key the owner set to `Y` stays on, and the app writes nothing to
migrate. A persistent terminal needs the terminal switch to start or to be reattached; one
already running keeps its shell until the engine stops.

**Switches apply to sessions that start afterwards.** The engine reads the powers when a
connection logs in (keyboard, clipboard and sound when it starts), so a session already open
keeps what it had. The window says so: *Disconnect all* applies a change now. Pushing changes
into open sessions would need new plumbing to every connection; not now.

**Privacy mode keeps its default, on**, with a switch: the controller offers it in its
session menu. **View only** (`access-mode = view`) works in `rdmcd`: it turns off keyboard,
mouse, clipboard, sound, file transfer and the rest; any other `access-mode` value is ignored as
before.

**Session end.** *Lock this Mac when the last session ends*, default **on**: the host locks the
Mac as the last logged-in screen session that could control it closes, whatever the controller
asked (a host-side option, `rd-lock-after-last-session`); also when the session drops on a
network error, not when the engine is killed. *Keep this Mac awake during a session*: on, as
before. *Disconnect an idle session*: off by default (Never, 10, 30, 60, 120 minutes), because
the engine's idle timer counts only keyboard and mouse, so it would cut a long call that
forwards a camera without typing.

**Passwords.** The minimum is 12 characters for a new password: with the login proof bound to
the host key (decision 0041), an impostor the owner lets through gets one proof to crack
offline, and 12 random characters put that out of reach where 6 did not. The sheet's *Generate*
makes 20 characters from 32 unambiguous letters and digits (100 bits), in four groups. A
shorter password set before keeps working; the app shows *Use a longer password* until it is
changed (it remembers a digest of the stored value for passwords it set itself).
`--set-lan-password` reads the current password and then the new one from stdin, never argv,
refuses a wrong current one, and refuses lines left over (a caller that counted a current
password the engine doesn't have would otherwise set that text). A forgotten password:
`--set-lan-password --forgot` reads only the new one and asks macOS to confirm the owner (Touch
ID or the login password, LocalAuthentication's device-owner policy, 2 minutes), and changes
nothing without it. These checks guard the command and the app, not the engine: the engine's
IPC still takes a new password from any program of the owner's (see Consequences).

**Who can connect.** *Tailscale only* writes the IP whitelist as 100.64.0.0/10 and
fd7a:115c:a1e0::/48, so a connection from any other address is closed before the handshake
(decision 0041); it is off by default and greyed out while the owner has a whitelist of their
own. Before the handshake the whitelist sees the source as it came: an IPv4-mapped address
(`::ffff:a.b.c.d`) counts as IPv4, an IPv4-compatible one (`::a.b.c.d`) does not.
Whitelist entries are trimmed when parsed (upstream #16692). *Let devices on this network
find this Mac* switches the discovery responder; its reply carries only the engine id, host name
and platform, only to addresses the whitelist admits, at most 10 a second, without the
`/dev/console` lookup. The controller groups addresses by key since 0041, so it needs nothing
more there.

**Logins first.** `caffeinate -u` runs once a screen session has logged in, not per TCP
connect, and *direct access from* is logged at most once a minute with a count.

**The app reads without writing.** `--host-options` asks the running engine for its options and
stores nothing (`ipc::get_options` would write the engine's copy over the file), so a hand edit
isn't undone by the window's reads. The engine itself still writes its own copy at its next
settings change, so the window says to turn the service off before editing the file.

## Options not taken

- **Writing the new defaults into existing configurations.** It would have to tell an absent
  key from one the owner set, and a later upstream default would need another migration; the
  engine's default settings do it in one place.
- **A switch for every engine permission.** Block input, the printer and recording have no
  effect on a Mac host or only ask the controller; a switch would suggest otherwise.
- **Lock after session end off by default, as upstream.** Without it a Mac stays unlocked for
  whoever sits at it once a session ends; the owner can still turn it off.
- **Idle disconnect on by default.** It cuts camera-forward calls.
- **No way back from a forgotten password but deleting the configuration.** Deleting
  `RemoteDisplayMC.toml` also makes a new host key, which every controller then shows as
  changed.

## Consequences

- Code running as the owner can still set a new password without the current one through the
  engine's IPC (`permanent-password`), read the stored hash, send options, edit the
  configuration between starts or import one. The current-password check guards only
  `--set-lan-password` and the app's sheet; the held keys survive all of these. The rest waits
  for the IPC peer check in another package; the READMEs describe the sheet, not the engine.
- `tools/mac/install-host.sh` sets a password over stdin; run again on a Mac that has one, it
  now fails (package E updates the script).
- A settings change made through the running engine drops the held keys from the file (the
  engine's overwrite settings are never saved); nothing changes, since the engine holds them.
- Turning *Tailscale only* on doesn't end sessions already running.
- *Tailscale only* is a source-address test: a source in 100.64.0.0/10 that isn't Tailscale
  (another overlay, a carrier-grade NAT) passes it, and the password is still needed.
- Known limits of the host's lock: *Disconnect all*, turning the service off and engine
  restarts stop the engine, so it doesn't lock (the window says so); two screen sessions that
  close at the same moment can each see the other and both skip the lock.
- Values equal to the new defaults (an explicit `enable-terminal = 'N'`) are dropped from the
  file at the engine's next settings change; only a build without these defaults would turn
  them back on.
- The discovery limit is one budget for every sender, so one sender can use it up. Release
  builds still log each connection at debug level (`Connection opened from`).
- Session recording stays advisory: a controller that ignores the setting can record, and
  anyone who sees the screen can film it. Said once, under *What a controller can do*.
- Whether the lock comes before privacy mode ends is the engine's order (another package
  syncs upstream's fix, #16729).
- Tested: engine unit tests (`host_policy::tests`: the app's settings only, the report's
  defaults, Tailscale only, trimmed entries, an IPv4-compatible source, the discovery limit, the
  12-character minimum); the
  server app's build; the built engine on loopback with scratch homes (fresh, paq.1-style and
  hand-edited configurations, the password CLI, logins refused and allowed per switch, view
  only, Tailscale only, discovery replies and limit, an IPC write of the held keys). Results in
  the PR.
