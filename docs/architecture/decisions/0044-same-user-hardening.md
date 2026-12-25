# 0044. Same-user hardening: IPC peers checked by code signature, the owner's check in the engine, secrets in the Keychain

- **Status:** Proposed, 2026-12-25, for 1.0.16-paq.2 (security review, package D: findings
  local-privilege-1, -2 (the rest), -4, controller-app-5, -6, and "service off does not
  neutralise the grants", added during checking).
- **Original design:** Outside the spec. Departs from upstream on its IPC (every listener
  and client checks the other side's code signature on macOS; the host refuses some messages),
  on where its IPC folder is and on where the host's password hash and the controller's saved
  passwords are kept on macOS.

## Context

The threat is a program already running as the Mac's owner: a malicious package, a
compromised app. Code running as the owner can always do a great deal; the aim here is that
it can no longer use Remote Display MC Server to get screen recording and input control
without a macOS prompt, or read secrets to log in elsewhere, silently or with a single IPC
call. Before this decision:

- **The host's IPC admitted its peer by pid** (decision 0043): the peer's executable, looked up
  when the host accepted the connection. A process can connect and then execute `rdmcd`
  before the host looks. Only the main socket checked; `_cm` (the headless connection
  manager, which `--server` talks to), `_whiteboard` and the controller's `_url` admitted
  any process of the user. And a client never checked who it talked to.
- **The IPC folder was `/tmp/RemoteDisplayMC-<uid>`**: a predictable path in a world-writable
  folder. Another user could create it first, and the client didn't check its owner.
- **The IPC handed out secrets**: `permanent-password-storage-and-salt` (the stored hash and
  salt, enough to log in, since the login proof is computed from the hash),
  `temporary-password`, `unlock-pin`, and `SyncConfig` the whole configuration. It also took
  any write: a new permanent password, salt or id, a whole configuration, any option.
- **The owner's check was in the commands, not the engine** (decision 0042):
  `--set-lan-password` asked for the current password or Touch ID, but the engine took a
  password from any IPC client that got in, and `--set-host-option` turned a power on
  without asking anyone. `ipc::set_options` reported success when the running engine
  refused (`--set-device-forward` printed "Done!").
- **Secrets at rest were in files any program of the user reads**: the host's password hash in
  `RemoteDisplayMC.toml`, the controller's saved passwords in `peers/*.toml`, each encrypted
  with a key derived from the machine id, which every program can compute.
- **The controller's team-signed build disabled library validation**, because an ad hoc
  build had crashed without it.
- **Turning the service off doesn't take back Screen Recording and Accessibility**: the
  grants belong to the engine, and any program of the user can start it.

## Decision

### IPC peers are identified by audit token and checked by code signature (macOS)

- New `src/platform/macos_code_identity.mm`: `MacOwnCodeRequirement` builds a code requirement
  from the running binary's own signature (`SecCodeCopySelf`), read at run time, so no team is
  written anywhere: signed by a team, `anchor apple generic and identifier "<own identifier>"
  and certificate leaf[subject.OU] = "<own team>"`; signed ad hoc or by the linker,
  `cdhash H"<own cdhash>"`. `MacPeerSatisfies` takes the peer's audit token
  (`LOCAL_PEERTOKEN`) and checks it with `SecCodeCopyGuestWithAttributes` and
  `SecCodeCheckValidityWithErrors`, off the IPC thread (`spawn_blocking`). An unsigned binary
  (an Intel development build) keeps decision 0043's executable check, with a warning in the log.
- **The token alone isn't enough.** `LOCAL_PEERTOKEN` names the process that last used the
  peer's socket, as that process is at the call. A program can listen (or connect), exec a
  suspended copy of rdmcd, which passes, and go on using the socket from another process; a
  probe showed it here (a stand-in listener got the request of the bundle's own command). So
  after the check both sides run a handshake: the listener sends 16 random bytes starting with
  a NUL, the client echoes them, the listener answers one byte, and each side reads the token
  again after the other's write, wanting the very same token (pid and pid version). A
  suspended stand-in can't write, and no program's text output can echo a NUL. The client
  waits for the last byte, so a sender that exits right after its message (the controller's
  link hand-off) has been checked by then.
- Every listener checks its peer this way, `admit_macos_ipc_peer` in `src/ipc/auth.rs`, in the
  connection's own task, not in the accept loop:
  the main socket (`rdmcd --server`), `_cm` (`rdmcd --cm-no-ui`), `_whiteboard`
  (`rdmcd --whiteboard`) and `_url` (the controller's link hand-off to its running instance).
  The peer must also be the same user or root. Refusals are logged, at most once every few
  seconds.
- Every client checks the listener the same way before it sends anything
  (`verify_macos_ipc_listener`, from `ipc::connect`, with its half of the handshake), and that
  the socket's folder is a real folder (not a link), the user's own, and writable by nobody
  else. A listener that fails is reported ("the running engine didn't answer…"), not taken for
  an engine that is off; so is a socket that is gone while an engine (`--server` of this
  binary's name) of this user runs (`host_policy::engine_process_running`), since the engine
  goes on with its settings in memory and wouldn't see a write to the file.
- The legitimate peers are all the same code: the server app runs `rdmcd`'s own subcommands
  (`--set-lan-password`, `--set-host-option`, `--host-options`, `--set-device-forward`,
  `--host-key-fingerprint`), `--server` talks to `--cm-no-ui`, and a second controller
  instance to the first. The controller's engine no longer reaches the host's sockets on a Mac
  that runs both (same app name, same folder): it was refused there since decision 0043; now it
  also refuses the listener itself, and falls back to its own configuration as when no server
  runs.

### The IPC folder is in the per-user temporary folder (macOS)

`ipc_parent_dir_for_uid` uses `confstr(_CS_DARWIN_USER_TEMP_DIR)` for the current user:
`/var/folders/…/T/RemoteDisplayMC`, a folder only the user can enter, not guessable by
another user. Other platforms, and root's sockets, keep `/tmp`. The test harness
(`docs/tests/live-session/harness`) knows both folders.

### The host's IPC hands out no secrets and takes no weakening write (`host_policy::guard_ipc`)

`ipc::handle` asks `host_policy::guard_ipc` first, in the host build (macOS, without
`flutter`):

- Reads of `permanent-password-storage-and-salt`, `temporary-password` and `unlock-pin` get no
  value. `SyncConfig(None)` (the whole configuration, the host key included) and
  `ConfirmedKey` are refused. The server app reads whether a password is set and whether it is
  strong from `--host-options` (`rd-password-set`, `rd-password-strong`), and no longer reads
  the configuration file itself.
- Writes of `permanent-password`, `salt`, `id`, `unlock-pin`, `temporary-password`, a whole
  configuration (`SyncConfig(Some)`) and `Socks` are refused. `Options(Some)` may change only
  the camera and microphone switch (`--set-device-forward`); any other changed key is
  refused, and `ipc::set_options` now fails when the host refuses, so the command says so.
- Two messages of the fork carry the changes that go through the owner:
  `rdmc-set-permanent-password` (the new password and the current one, or none) and
  `rdmc-set-host-option` (key and value). The running engine applies them, after its own
  checks, and answers `Y` or `N:<why>`.

### Changes that weaken the host need the owner, in the engine

- **The password**: a change needs the current password, or Touch ID / the login password
  (`MacConfirmOwner`, decision 0042) shown by the engine that applies it. Setting the first
  password needs the owner too, since it is what lets another Mac in. New passwords keep the
  12-character minimum. A wrong current password is answered after a second, one check at a
  time, and logged; after five in a row, a change with the right one needs the owner as well,
  until one succeeds (the count starts again when the engine restarts).
- **Settings** (`host_policy::weakens`): turning on a power that is off by default (terminal,
  file transfer, TCP tunnels, remote restart), changing a whitelist the owner set (an empty
  one is the default), leaving *View only*, and turning off *Lock this Mac when the last
  session ends*. Turning things off, and every other setting the server app has, asks nobody.
- **Who checks**: the running engine (`--server`), whichever program asked. With the service
  off, `rdmcd --set-host-option` checks before it writes the file, and `--set-lan-password`
  refuses ("the service is off; the running engine stores the password"), because the hash is
  stored only by the engine that owns the Keychain item. One owner check at a time, and 5 s
  before another after a refusal, so a program can't stack dialogs. The server app waits up to
  140 s for an answer that needs the owner, keeps the new value on screen until the command
  returns, and runs each setting's commands in its own queue, so a restriction made meanwhile
  doesn't wait behind a change waiting for the owner. A change confirmed after the wait
  applies to the settings as they are then, not as they were before it.

### The host's password hash and the controller's saved passwords are in the login Keychain (macOS)

- `hbb_common` gets a small hook, `config::secret_store`: a process may install a store
  (get, set, delete) for the host's password and for saved passwords. `rdmcd --server`
  installs a login-Keychain store first thing (`macos_identity::install_secret_store`),
  service *Remote Display MC Server*, account `permanent-password`; the controller installs
  one for saved passwords, service *Remote Display MC*, account `saved-passwords` (one item
  holding every saved password, so the Keychain asks at most once). rdmcd's other commands
  never read the item, since the server app runs them every 30 s: they ask the running
  engine, or with the service off check only that the item exists (`keychain_has`, a query
  for its attributes, which macOS answers without asking).
- `Config::load` takes the hash from the Keychain. A hash in the file while the Keychain has
  none is moved there and removed from the file (the first start after the upgrade); a hash in
  the file while the Keychain has one is ignored and removed, with a warning. `Config::store`
  writes a changed hash to the Keychain and keeps the file's field empty; if the Keychain
  refuses, the hash stays in the file, as before, and the log says so. The controller never
  writes the host's password field back.
- `PeerConfig::load` takes a saved password from the Keychain when the file's is empty, and
  moves a file's password there; `PeerConfig::store` writes it there and keeps the file's
  field empty; forgetting a peer removes it. *Remember password* stays on by default.
- The items are legacy login-keychain items, whose access list trusts the program that
  created them: another program reading one makes macOS ask the owner. Team-signed builds
  read their items across updates without asking (the access list holds the designated
  requirement); an ad hoc build is new code to the Keychain, and macOS asks once after each
  build. The engine waits for that answer when it starts, so its IPC doesn't answer until
  then; *Deny* leaves the host without a password (it falls back to the file, empty since
  the move) until the owner sets one again, which replaces the item.
- Windows, Android, iOS and Linux keep today's storage until that platform's own work.

### The controller drops library validation's exception when team-signed

`client/build-sign.sh` signs a team build with `Release-team.entitlements`, which has no
`disable-library-validation`; an ad hoc build keeps `Release.entitlements`. With `--deep`,
every framework and library in the bundle carries the app's own team, which is what library
validation asks for; the old crash was an ad hoc build, whose libraries share no team.

### The server app says what turning the service off doesn't do

While the service is off and Screen Recording or Accessibility is granted, the main window
says, by the service switch, that turning it off doesn't take them back and that another
program running as the owner could start the engine again, with buttons that open both lists
in System Settings.

## Options not taken

- **A MAC over the settings, keyed in the Keychain.** A legacy keychain item has no
  integrity against the same user: a program can delete it, and create its own with any access
  list, without a prompt (checked: `security delete-generic-password` removed a probe item
  another program had created, silently). A program that edits the settings can replace the
  key and the MAC with them, so the MAC would stop only a program that doesn't know to. The
  settings matter only to someone who can log in, which needs the password.
- **The data-protection keychain with an access group.** It would give the items to rdmcd
  alone, but needs the `keychain-access-groups` entitlement, which a team-signed binary gets
  only through a provisioning profile, and `rdmcd` is a helper executable inside the server's
  bundle, not an app with its own; ad hoc builds can't have it at all.
- **The host key in the Keychain.** The host's signing key (decision 0041) is `Config`'s key
  pair in `RemoteDisplayMC.toml`, and on a Mac that is also a controller the controller's
  engine reads the same file (same app name). Moving it under rdmcd's item would make the
  controller prompt for it; it stays in the file (see Consequences).
- **Refusing logins when the Keychain can't be read.** Since a program running as the owner
  can replace the item anyway, falling back to the file adds nothing an attacker lacks, and
  keeps a Mac whose keychain is unavailable working.

## Consequences

- A program running as the owner no longer gets the host's password hash, temporary password,
  unlock PIN or whole configuration over IPC, can no longer set a password or turn a power on
  with a single IPC call or command without the owner's Touch ID or login password, and
  can't talk to any of the engine's sockets unless it is the engine's own code. Nor can another
  user pre-create the IPC folder.
- What stays possible for a program running as the owner, and how silently:
  - **It can start `rdmcd` itself with settings of its own**: Screen Recording and
    Accessibility follow rdmcd's code signature, not its settings, so `rdmcd --server` with a
    home folder of the program's choosing (and a keychain of its own there, or none: the file
    is then used) runs with the program's password and the owner's grants. Only one engine
    runs per user only while the socket is there (a second `--server` exits when the first's
    socket answers): deleting the socket, which is the user's file, is enough to start one next
    to the owner's. Nothing in rdmcd can tell that start from the owner's own; revoking the two
    grants is the only stop. The server app says so while the service is off, and says when
    more than one engine of this user runs ("another copy of the engine runs as this user").
  - **It can ask for the owner check first.** The engine can't tell who sent a request: any
    program can run rdmcd's own commands, and one that watches for the server app's command can
    send its own just before it (a password replacement, say) or keep a dialog up most of the
    time. A check of the requester's parent would fall to the same exec trick as the token.
    The dialog names the change it is for ("…is trying to replace the Remote Display MC
    password without the current one"); a dialog that doesn't match what the owner just did is
    one to cancel. Review finding M4, not fixed.
  - **The Keychain item can be deleted or replaced silently**, and a deleted item lets a
    password written into the file be taken at the next start. So the password can still be
    set behind the owner's back while the engine is stopped, and the owner's own password then
    stops working. What it can no longer do is read the stored hash silently (to log in from
    elsewhere or guess the password offline).
  - **The settings files can still be edited while the engine is stopped**: a power turned on
    in the file takes effect at the next start (no MAC, above). The keys that keep the host
    serverless and password-only are put back at every start (decision 0042).
  - **The host key is readable in `RemoteDisplayMC.toml`**: a program that reads it can
    impersonate the host to controllers that pinned it, given a place on the network between
    them.
  - **An older team-signed rdmcd** (an earlier release of the same team) passes the signature
    check, and shares the grants; its IPC messages meet this engine's checks, but its own
    `--server` has none of them.
  - **Screen Recording and Accessibility stay granted while the service is off**: the window
    now says so and opens both lists.
- Ad hoc builds make macOS ask for the Keychain once after each build, on the host and on the
  controller; the host waits for the answer at its start (above). A dialog stays up even if
  the process that asked has gone, until someone answers it.
- A Mac upgraded from 1.0.16-paq.1 moves its hash and saved passwords into the Keychain at the
  first start, and its engine's IPC moves to the new folder; an old engine still running at
  the upgrade can't be reached by the new commands until it restarts.
- The owner check runs in `rdmcd --server`, the LaunchAgent's process: Touch ID from it is
  checked at the Macs. `install-host.sh` and other scripts that set a password need the
  current one, or someone at the Mac.
- The host's IPC refusals are logged (`ipc refused`, `guard_ipc`), throttled.
- `engine/SYNC.md` and `HOOKS.md` (E25) list the files.

## Tests

- Engine: `cargo test --lib --features hwcodec,screencapturekit` 381 passed and 18 ignored,
  among them the peer check (this test's own peer admitted, `/usr/bin/nc`'s refused), the
  private folder (0700 admitted; 0777 and `/tmp` refused), the guard on a real IPC pair (no
  secret read, no password, salt, id, PIN or temporary-password write, no whole configuration,
  no power through an options write, a wrong current password refused, the rest passed on),
  and `weakens`. `libs/hbb_common`: the secret store's 6 tests (migration, a file value
  ignored while the store has one, a failing store, saved passwords). `cargo test --test
  device_forward_messages` 3 passed.
- Controller: `flutter analyze` 20 infos, no warnings or errors; `flutter test` 92 passed.
- Both apps built with `release/release-mac.sh` (ad hoc, no notarization): the controller
  needs macOS 12.0, `rdmcd` 14.0, and `check-build-paths.sh` passes.
- Loopback on one Mac, the built server's `rdmcd --server` and `--cm-no-ui` on a scratch home
  with a login keychain of its own (discovery off, whitelist `127.0.0.1`); the Mac's own
  keychain had none of these items before or after:
  - The sockets were in the per-user temporary folder, mode 0700. Python and `nc`
    (Apple-signed) connecting to `ipc`, `ipc_cm` and the controller's `ipc_url` were closed at
    once, and the refusal logged.
  - A hash written into the file the old way moved to the keychain at the first start, and the
    file's field was emptied. With the service off, `--host-options` still said a password is
    set, without a prompt.
  - The bundle's `rdmcd`: `--host-options`, `--set-host-option` (turning a power off),
    `--set-device-forward on`/`off` and `--host-key-fingerprint` worked; `--set-lan-password`
    with a wrong current password was refused, and with the right one changed the item (the
    file's field stayed empty; *strong* reported).
  - A debug build of the same source (another cdhash): `--set-host-option`,
    `--set-device-forward` and `--set-lan-password` said the running engine didn't answer,
    and the file didn't change.
  - `--set-host-option enable-terminal Y` through the running engine: the engine showed macOS's
    owner dialog; left unanswered, it was refused after 120 s, the dialog went away and
    terminal stayed off. A second request while the first waited was refused at once.
  - The built controller (`--connect 127.0.0.1`, its own scratch home and keychain): a saved
    password in the file moved to the keychain and the file's field was emptied; the host
    refused the controller's engine on its main socket and took the session's connection.
  - The controller re-signed with a Developer ID and `Release-team.entitlements`: every
    framework and the engine's library carried the same team; it launched, started the session
    and reached the host. No crash report.
  - Temporary tests, never committed: the Keychain functions round trip on the scratch
    keychain, and a saved password through `PeerConfig` store, load and remove.
- Found while testing, and fixed: a refused listener had looked like an engine that is off, so
  another build's command wrote the settings file and printed "Done!"; upstream's recent-list
  loader removed a peer's file and left its saved password in the Keychain; every `rdmcd`
  command read the Keychain item, which after an ad hoc build would have asked the owner on
  each of the server app's polls; the refusal log printed the whole code requirement, a team
  build's naming the team; upstream's status loop asking for the temporary password every
  second filled the log with refusals.
- After the blind review (finding by finding in `remotedisplay-reviews/2026-12-25/VERDICTS.md`):
  - A stand-in listener (a probe that listens, then turns into a suspended copy of the engine
    with `posix_spawn(POSIX_SPAWN_SETEXEC | POSIX_SPAWN_START_SUSPENDED)` and goes on with the
    socket itself): before the handshake, the token named the suspended copy, the requirement
    passed and the command sent its 80-byte request to the probe. With it, the bundle's
    `--set-lan-password`, with the real current password on stdin, sent nothing, whether the
    probe answered with a well-formed nonce or not.
  - Engine `cargo test --lib`: 382 passed, 18 ignored, with a test of the handshake (both ends
    in this process pass and frames flow; an echo written by another live process holding the
    socket, a wrong echo and a listener that doesn't start with a NUL are refused).
    `libs/hbb_common`: the secret store's 8 tests (a new password after a refused read replaces
    the item; saved passwords of machines with no file are dropped).
  - A debug engine on a fresh scratch home: three wrong current passwords answered after
    1.0–1.1 s each, with a warning each; with its socket deleted under it, `--set-host-option`
    and `--set-device-forward` said the engine didn't answer and wrote nothing, and with the
    engine stopped the command wrote the file.
  - Both apps built again (ad hoc); the server app also with `swift build -c release`. On the
    loopback: Python refused on `ipc`, `ipc_cm`, `ipc_url`; the hash moved; the bundle's
    commands, a password change with the current password included, worked through the
    handshake; a debug build was refused; the controller started a session to the host.
    `flutter analyze` and `flutter test` weren't run again: no Dart changed.
- Not run here, to check at the Macs: the `_whiteboard` socket (`--whiteboard` opens an overlay
  window; the same check as the others), a link handed to a running controller (`_url` with
  the handshake), `--server` talking to `--cm-no-ui` during a login, Touch ID accepted in the owner's dialog and from the
  LaunchAgent's engine, a whole session with the team-signed controller (picture, input,
  sound, camera and microphone), and an upgrade from 1.0.16-paq.1's own files.
