# 0045. Host awareness and tooling: the owner sees who is in, an uninstaller, bounded logs, scripts without secrets on the command line

- **Status:** Proposed, 2026-12-25, for 1.0.16-paq.2 (security review, package E: findings
  session-powers-3, session-powers-5, local-privilege-3, -6, -7, -10, -11, -12, supply-chain-9,
  supply-chain-13 / discovery-egress-3, the caffeinate and log churn added during checking, and
  GitHub issue #111).
- **Original design:** Outside the spec. Departs from upstream on the host's log level and
  retention on macOS, on host sound without the `screencapturekit` feature, and adds the
  `--close-session` command and a richer `rdmc-sessions.json` (decision 0009's status files).

## Context

The review found that the Mac's owner could easily miss a session: the fork's headless
connection manager shows nothing, the menu bar icon didn't change for a session, the window
listed `ip:port` peers with no kind of session, and the only way out was *Disconnect all*. The
LaunchAgent starts the engine at every login even when the app doesn't open, so the engine
could listen with no icon at all. There was no uninstaller: quitting or trashing the app left
the agent, settings, the password hash's Keychain item, logs and privacy grants. The engine
logged at debug and kept 90 files per folder; launchd's `engine.log` never rotated, and every
run of a command the app polls started a new log file. The tooling had loose ends (#111): the
headless installer took the password as `$1`, signed without the hardened runtime and
overwrote the owner's configuration; the app wrote its LaunchAgent plist as text with paths
pasted in, killed processes with `pkill -f` patterns that matched any user's and any copy's
engine, accepted the show-window notification from anyone, wrote the status files with the
umask's mode, and Info.plist had `NSBonjourServices` twice. The Makefile bundled
`~/dev/rustdesk/target/release/rustdesk` by default, the signing helper put the keychain
password on a command line, and the README's engine build had no `screencapturekit`, which
made *host sound* the microphone. An ad hoc build's driver check pinned only an identifier
anyone can put on a bundle. The update check had no off switch, and the README said nothing
left the network.

Each claim was checked in the code first (security-E notes). Two were already fixed:
`pgrep` had `-U` (enginePids), and decision 0042 had moved `caffeinate` after login and
throttled the *direct access from* line.

## Decision

1. **Sessions** (session-powers-3). The engine's `rdmc-sessions.json` becomes
   `{"sessions": [...], "ended": [...]}`: each logged-in session as `{"id", "address", "name",
   "kind", "since"}`, and the last 20 that ended with their `ended` time too; *kind* is
   `control`, `view` (a screen session without the keyboard), `file-transfer`, `terminal`,
   `port-forward` or `view-camera`. The status loop writes it every 2 s and also at once when a
   session logs in or ends (a condition variable instead of its sleep), so a session shorter
   than the app's 2 s poll still reaches the app. Each live entry holds the connection's channel
   from the connection manager, so `rdmcd --close-session <id> <since>` (the main IPC socket,
   with decision 0044's peer check; fork message `rdmc-close-session`) sends it `Data::Close`,
   exactly what RustDesk's own Disconnect sends: the controller is told and doesn't retry. The
   login time must match too: ids start over with each engine, so an id read before a restart
   could name a newer session (`<id>` alone, by hand, still works). Ending a session takes
   access away, so it needs no owner check. The app:
   - posts a notification for each new logged-in session (who, from which address, what kind),
     asking macOS for permission once, the first time the service is wanted (at launch with
     the service on, or when it is turned on): the owner is setting it up then, rather than
     when someone connects. When the session ends, the same notification (same identifier, no
     sound) becomes "<name> was connected" with its times, and stays in Notification Center for
     an owner who was away. A session that started and ended between two reads gets one with a
     sound; more than three such at once (a tunnel opens a session per connection) get one
     for all. The app reads macOS's setting every 10 s, so the window's "notifications are off"
     line follows System Settings; until macOS has answered, nothing is marked as told. It
     reads and notifies while its menu is open too (only the window's state waits). If the
     owner says no, nothing else changes: the window and the icon still show every session,
     and the window says notifications are off, with a button to their settings;
   - adds a person to the menu bar icon while any session is logged in;
   - lists each session with name, address, kind, since when and *End*; peers that are
     connected but not logged in show as *at the password*. The footer says that *End* doesn't
     change the password, and that a TCP tunnel reconnects by itself at its next connection
     (End is for one session, not for keeping someone out); *Recent sessions* lists the last 20
     that ended while the app ran;
   - turns *Open at Login* on the first time the service is turned on, once (`openAtLoginOffered`),
     and says in the window, while the service is on and the app doesn't open at login, that
     after a restart nothing shows that the Mac accepts connections. An owner who turns it off
     keeps it off. The engine doesn't open the app itself: a test engine on a scratch home
     would then start an app that loads a LaunchAgent into the real login session.
2. **Uninstaller** (local-privilege-10). `tools/mac/uninstall.sh` (`--server`, `--controller`,
   both by default; `--dry-run`; `--yes`; `--app`/`--controller-app`; `--no-sudo`;
   `--from-app`), bundled in the app's Resources. Only this user's things: processes matched by
   the bundle's exact `rdmcd` path and `-U`, a LaunchAgent unloaded only when the loaded job's
   plist is this home's, the Keychain items deleted from `$HOME/Library/Keychains/login.keychain-db`
   by name (no prompt), settings removed through `defaults` only for the real home, and the
   server app's caches, URL storage and saved state. It refuses while an app it removes is
   running from any path (a running server app would set its service up again). The
   `RemoteDisplayMC` settings and logs folders and the IPC folders, which both apps' engines
   share (the host's key and the controller's pinned host keys among them), go only when the
   other app isn't on this Mac: not at its path, nowhere Spotlight knows of outside a Trash, not
   running, without its own defaults, LaunchAgent or headless engine in this home; and not
   while another copy's engine runs. When in doubt they stay, and the list says why. The audio driver goes only if its bundle identifier is ours, with `sudo` (the
   owner types the password). The camera extension, the login item and the privacy entries
   can't be removed by a script: it says so, and how. The app's *Uninstall…* (menu bar and
   About) shows the dry run, removes camera and microphone first (macOS's administrator prompt),
   turns the service off, removes the login item, runs the script with `--from-app`, removes its
   own defaults, then stops writing anything (`uninstalled`), lists what is left with a button
   to Privacy & Security, and moves itself to the Trash if the owner leaves that ticked (which
   also lets macOS remove the camera extension). The controller has no in-app uninstall; that
   app is package F's.
3. **Logs** (local-privilege-11, caffeinate/log churn). On macOS the engine logs at info, a new
   file each day or at 4 MB, at most 10 per folder (`RUST_LOG` still overrides). The reports the
   app polls (`--host-options`, `--host-key-fingerprint`, `--check-perms`, `--version`) write no
   log file. A connection that never logs in logs its end at debug, not info: anyone who can
   reach the port can make one. The running engine looks at its stderr every 30 minutes (and
   at start): when it is a `.log` file past 2 MiB, it is kept as `<name>.1` and a new 0600 file
   goes on in its place (`F_GETPATH`, `dup2`), for stdout too when it is the same file; the app
   does the same for its `app.log` past 1 MiB, at launch and before each line. Checked for secrets: D's refusal lines name the message kind
   only, B's handshake logs no key material, the password and its hash are never logged.
   Pre-login connections: `caffeinate` runs only after login (0042); measured below.
4. **#111 and local-privilege-12, -7.** `install-host.sh` asks for the password on the terminal
   without echo, or reads it from stdin, with the current one when one is set (decision 0044),
   checks 12 characters, signs the engine with the hardened runtime and an identifier of its
   own, writes the configuration only when there is none, and sets the plist's paths with
   `plutil`. The app writes its plist with `PropertyListSerialization`, kills only this user's
   processes running this bundle's `rdmcd` (`pkill -U <uid> -f ^<escaped path>…`), finds its
   engine the same way, and shows its window only for a show-window notification whose object
   is its own bundle path, which the engine now sends. Each status file is written to a temp
   file made anew (whatever was at its path removed first, `O_NOFOLLOW`, 0600) and renamed into
   place. After the app's *Uninstall* its timers read and write nothing. The duplicate `NSBonjourServices` is gone. The rdmc:// password item is
   package F's; `cargo audit` ran in package C (decision 0043), CI is package H.
5. **Build tooling** (supply-chain-9, session-powers-5). `ENGINE_BIN` defaults to this
   repository's `engine/rustdesk/target/release/rustdesk`. `unlock-signing-keychain.sh` pipes the
   password from bash's builtin `printf` to `SecKeychainUnlock` through Python's `ctypes`, so it
   is on no command line; without a password it accepts an unlocked keychain or lets
   `security` ask. The README builds the engine with `hwcodec,screencapturekit`. Without the
   feature, a Mac engine sends no host sound: the same `host_sound::source` rule as with the
   feature, with no system audio, so only a voice call or an input the owner named can be
   captured, never the default input; the login response's `rd_host_sound` says *unavailable*.
6. **Ad hoc builds** (local-privilege-3, -6). Ad hoc signing uses identifiers no release uses:
   `io.github.p-aq.rdmc.server.adhoc` for the app and `rdmcd`, `io.github.p-aq.rdmc.server.mic.adhoc`
   for the driver, each signed on its own with the hardened runtime (no `--deep`). The Makefile
   writes the driver's code directory hash for each architecture into the app's Info.plist
   (`RDMicrophoneDriverCDHashes`). At launch the app believes them only if its bundle on disk
   validates against the cdhash of the code that is running (the seal covers Info.plist), and
   root's install check then requires the identifier and one of those hashes; without them an
   ad hoc build installs no driver. `CFBundleIdentifier` stays the release's: the LaunchAgent
   label, the defaults domain, the notification name and decision 0034's reopen all key on it,
   and macOS keeps privacy grants by it, so an ad hoc build and a release on one Mac still
   replace each other's grants. The README's *Ad hoc builds* says what this does and doesn't
   protect.
7. **Update check** (supply-chain-13, discovery-egress-3). *Check for updates* in the window,
   on by default as before: the request is one GET of public release data with only the
   version in the User-Agent, nothing is downloaded, and turning it off by default would leave
   most owners on old versions. Off, the app asks GitHub nothing. The README says what is sent
   and to whom, and no longer says nothing leaves the network. The controller's switch is F's.

## Consequences

- The owner sees every login as it happens, and what came and went while away, and can end one
  session without restarting the engine. A session that only reaches the password page is
  visible too, but not announced.
- The status file's format changed; the app and the engine ship together, so no version reads
  the other's.
- Logs keep less history: at most about 40 MB per folder instead of 1.4 GB, and no debug
  detail. A bug report may need `RUST_LOG=debug`.
- An ad hoc build no longer installs the microphone driver when it was changed after it was
  built, or when it was built without the Makefile.
- Known limits:
  - A program running as the owner can still post the show-window notification with the
    bundle's path (it only shows the window), delete the Keychain item or the status files,
    or replace a whole ad hoc bundle before it is opened (it then has none of the old grants).
  - The notification depends on macOS's permission and Focus; with them off, only the window
    and the icon tell.
  - Ending a session doesn't change the password; a controller that has it can come back, and
    a TCP tunnel does so by itself at its next connection. The window says so.
  - The engine keeps 20 ended sessions; more than 20 ending within one read of the app (2 s)
    show as the 20 latest.
  - The uninstaller can't remove privacy entries, the login item of an app that is gone, or the
    camera extension without the app; it says what is left.
  - The headless `install-host.sh` copies the engine to `~/.local/share/rdmc`, a folder the
    user can write, like the app's bundle in /Applications.

## Tests

Run on a development Mac, every home folder a scratch one (2026-12-25):

- Engine unit tests (`cargo test --lib`, hwcodec and screencapturekit): all pass, the new
  `session_names` (the file's two lists, the 20-entry cap, a login waking the status loop,
  *End* by id and login time) and `log_files` tests among them. `cargo check` passes without
  screencapturekit too. `swift build -c release` passes, and both apps build ad hoc with
  `release-mac.sh`, their build-path checks clean.
- The built app's `rdmcd --server` with a scratch keychain, against a temporary live test
  (a real handshake and login, removed afterwards): a file transfer and a TCP tunnel, listed in
  `rdmc-sessions.json` (mode 0600) as `file-transfer` and `port-forward` with their names;
  `--close-session <id> <since>` ended the file transfer only (the tunnel stayed listed), and
  refused the same id with another login time; an unknown id, a non-number, no id and an engine
  that is off each give their own message. A file-transfer session closed right after its login
  was in the file 0.2 ms after the login and among the ended ones 23 ms after the close. A link
  put at the temp path was replaced by a plain 0600 file, its target untouched. The other status
  files are 0600. An `engine.log` over 2 MiB became `engine.log.1` at start. Forty connections
  that never reached the handshake started no `caffeinate` and wrote no line; five that
  completed the host handshake and stopped at the password wrote none either (only the
  once-a-minute *direct access from*). The polled reports (`--host-options`, `--version`,
  `--check-perms`, `--host-key-fingerprint`) made no log folder; the server log has no debug
  lines and no password.
- The server app's session logic in a scratch harness compiled from its sources: the file's
  parsing (partial entries dropped, an old-format file read as no read), and `SessionTracker`
  read by read (a session that came and went, an end with the engine's time, an engine restart
  that reuses an id, the service turned off, a burst of tunnel sessions, sessions that ended
  before the app started), besides the escaped engine pattern, the plist and `app.log` rotation.
- `make install-test` (docs/tests/virtual-mic/harness): every install pinned by its
  per-architecture hashes as the Makefile pins them; a driver signed again after the build and
  another build's pin are refused, a pin among others passes, and no pin gives no requirement.
  The pin also reads, and is dropped after Info.plist changes, when the app runs under Rosetta.
- `uninstall.sh` on a scratch home with seeded files, a scratch keychain and stand-in processes,
  its real runs inside a `sandbox-exec` profile that denies writes to the real home's Library,
  `/Library` and `/tmp/RemoteDisplayMC-<uid>`: the dry run changes nothing; a running app is
  refused; the real run removes what it lists, stops only the matching processes (not a
  near-miss path), keeps another app's Keychain item and files, and reports the denied folder
  as "NOT removed" with exit status 1; `--server` alone keeps the shared folders while the
  controller stays; the IPC folders stay while another copy's engine runs; "no" at the prompt
  removes nothing. After the review, with Spotlight stubbed: the shared folders stay while the
  other app is found outside its default path (but not only in a Trash), runs from elsewhere,
  or has its own settings or headless engine in the home, and go when nothing of it is left; a
  server app or controller running from another path is refused; the server app's caches, URL
  storage and saved state are removed.
- `install-host.sh` on a scratch home with `launchctl` replaced by a stub that starts the engine
  as a plain process: the LaunchAgent's arguments (this found a `plutil -replace` on an array
  index that inserts instead of replacing, fixed and checked by the script now), mode 700, the
  hardened runtime and the `.adhoc` identifier, an existing configuration kept, a password
  argument refused, and the password steps (Return keeps it, wrong current, too short, right
  current, and back), with no test password on any command line or in any file.
- `unlock-signing-keychain.sh` on a scratch keychain: a random password never on a command
  line; a wrong one fails with the Keychain's status.
- The ad hoc pin: the built app's Info.plist holds both slices' hashes, its driver passes the
  requirement copied as the install script copies it, a re-signed driver fails; a scratch app
  whose Info.plist was edited after signing reads no pin.

Not run on this Mac, because each would show on the owner's screen or load into the owner's
login session: the server app's window, notifications and menu bar icon, End from the window,
the app's Uninstall, the first password set (Touch ID), `install-host.sh` with launchd, and the
ad hoc driver install. They are the PR's checks at the Macs.
