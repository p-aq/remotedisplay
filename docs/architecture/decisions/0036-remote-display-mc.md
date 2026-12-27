# 0036. The fork is Remote Display MC, with identifiers of its own

- **Status:** Accepted, 2026-11-28 (Paolo): the name Remote Display MC, identifiers that don't
  overlap with the original's, and the protocol unchanged. Built 2026-11-30 (PR #96), after the
  open PRs merged; see *As built*.
- **Original design:** Outside the spec. Departs from what the fork inherited: the original
  project's name, its `app.remotedisplay.*` identifiers (its domain, `remotedisplay.app`,
  reversed) and its links.

## Context

The fork kept the original's name and identifiers. Nothing requires it to change them. The
AGPL here adds no terms about names, and its modification notice (§5(a)) is in `NOTICE.md`
and both About boxes. Apple's notarization keeps no list of app names. But on a device that
has both the original and the fork:

- **Mac:** the two apps would share a bundle identifier. macOS files Screen Recording and
  Accessibility under it but checks them against each team's signature, so one app's grant
  can break the other's. They would also share:
  - the LaunchAgent label;
  - the files in Application Support, and the engine's settings and temporary files;
  - the camera extension's and the microphone driver's identifiers.
- **Windows:** the installer has the original's `AppId`, so the fork's installer would
  upgrade over the original's install. It also names the original's author as publisher.
- **Android:** the same `applicationId`, so the two can't be installed side by side.
- **The controller's `remotedisplay://` link scheme**, which both would claim.

The identifiers also come from a domain the fork doesn't own. Nothing is published yet, so
changing them now costs only the fork's own test installs.

## Decision

- **The name is Remote Display MC**, "MC" for mic and camera, and RDMC for short. The Mac
  host is *Remote Display MC Server* and the controller *Remote Display MC*. About says it's
  an independent fork of Remote Display, built on RustDesk.
- **The identifiers come under `io.github.p-aq`**, the fork's GitHub namespace. Android allows
  no hyphens there, so it uses `io.github.p_aq`.

| What | Original | Remote Display MC |
|---|---|---|
| Server app and its LaunchAgent label | `app.remotedisplay.server` | `io.github.p-aq.rdmc.server` |
| Camera extension | `app.remotedisplay.server.camera` | `io.github.p-aq.rdmc.server.camera` |
| Microphone driver | `app.remotedisplay.server.mic` | `io.github.p-aq.rdmc.server.mic` |
| The engine's show-window notification | `app.remotedisplay.server.showWindow` | `io.github.p-aq.rdmc.server.showWindow` |
| Engine binary in the server app | `remotedisplayd` | `rdmcd` |
| Engine's name (settings, logs, temporary files) | `RemoteDisplay` | `RemoteDisplayMC` |
| Server's files in Application Support | `remotedisplay-*.json` | `rdmc-*.json` |
| Controller, macOS and iOS | `app.remotedisplay.client` | `io.github.p-aq.rdmc.client` |
| Controller, Android | `app.remotedisplay.client` | `io.github.p_aq.rdmc.client` |
| Controller's link scheme | `remotedisplay://` | `rdmc://` |
| Windows installer | the original's `AppId` and publisher | a new `AppId`; publisher p-aq |
| App and release file names | `Remote Display Server.app`, `RemoteDisplay-…` | `Remote Display MC Server.app`, `RDMC-…` |

- **The protocol stays as it is:** the discovery probes and the `_rdprobe._udp` service, the
  ports and the messages. Two things follow from the spec's "older peers" case, which hasn't
  been tried live yet:
  - The original's controller should still connect to a Remote Display MC host for the
    screen, keyboard, mouse and sound, without camera or microphone.
  - Remote Display MC's controller should still connect to the original's hosts.

  Paolo doesn't need either to work. The protocol stays because changing it is extra work,
  and it would also break compatibility with RustDesk's own discovery.
- **These stay as they are too:**
  - *Remote Display Camera* and *Remote Display Microphone*: the original has neither.
  - The version, 1.0.16-paq.1 (0035).
  - The repository, `p-aq/remotedisplay`, so the source links and the update checks keep
    working.

## Consequences

- **New App IDs and provisioning profiles**, Developer ID and development, for the server, the
  camera extension and the controller. The private `signing.env` points at them.
- **macOS asks for every permission again**, and the camera extension and the microphone
  driver install as new ones. The old test installs are removed with `host.sh` and
  `controller.sh`. They don't update into Remote Display MC, because they're different apps.
- **Text about the original's hosts changes.** For example, the Devices menu's "Update Remote
  Display Server on <host>" becomes "Install Remote Display MC Server on <host>".
- **The rename lands after the open PRs merge** (#74, #75, #79, #91, #94, #95), because it
  touches the files they change.
- **A test round at the Macs follows:** fresh installs on both Macs, and the original's 1.0.16
  installed next to the fork, to show the two no longer clash. The same round can try the
  older-peers case.

## As built (2026-11-30)

The table above is built as it stands. Where it left a choice open:

- **The link scheme needs an engine hook.** The engine makes its scheme from its name, which
  would give `remotedisplaymc://`. `get_uri_prefix` in `src/common.rs` returns `rdmc://`
  instead (`HOOKS.md` E17), and the controllers register `rdmc` on macOS, iOS, Android and in
  the Windows installer.
- **What the engine's name `RemoteDisplayMC` moves:** its settings
  (`~/Library/Preferences/RemoteDisplayMC/RemoteDisplayMC.toml` and `RemoteDisplayMC2.toml`,
  `%APPDATA%\RemoteDisplayMC` on Windows), its log (`~/Library/Logs/RemoteDisplayMC`) and its
  IPC sockets (`/tmp/RemoteDisplayMC-<uid>`; in the per-user temporary folder since decision 0044). The server app's own log moves to
  `~/Library/Logs/RemoteDisplayMCServer`, and the template configurations in `tools/` are
  `RemoteDisplayMC2.toml`.
- **The controller's files:** `RemoteDisplayMC.app` on macOS, as the original's is
  `RemoteDisplay.app`; on Windows `rdmc.exe` in *Remote Display MC*, installed with a new
  `AppId` and publisher p-aq.
- **No team in the repository.** `server-mac/team-id.sh` no longer falls back to the original's
  team: without `RD_TEAM_ID` (the environment or the private `signing.env`) the Mac builds are
  signed ad hoc. The iOS project includes `client/ios/Flutter/Signing.xcconfig`, which git
  ignores and `tools/build-ios.sh` writes from the same team.
- **About** in both apps says *An independent fork of Remote Display (p-aq)*, links this
  version's source and this fork's issues, and links the original project as such. The
  original's contact address is gone from the apps, the README, `SECURITY.md` and the website
  (#90): questions and reports go to this fork. The website's repository and download links
  name this fork and its `RDMC-…` files, and it no longer claims the original's domain as
  its address.
- **The Devices menu** offers *Install Remote Display MC Server on <host>* for a Mac host
  without forwarding, which is now the original's server or an old build.

Left as they are, beyond the ones above:

- The driver's file, `RemoteDisplayMicrophone.driver`, and its manufacturer *Remote Display*,
  with its device names: the original has no driver, and the engine and the server app find
  their devices by those names.
- Names that never leave the apps: the `remotedisplay/*` method channels, the
  `remotedisplay-*` local options, `REMOTEDISPLAY_NO_SERVER`, and the Swift target and
  executable `RemoteDisplayServer` (processes are told apart by path, and the engine is now
  `rdmcd`). The private `~/.config/remotedisplay/signing.env` keeps its place.
- The `remotedisplay:` marker for hooks in the code. It names the repository, which stays, and
  it marks the original's hooks as well as the fork's; `HOOKS.md` and `engine/SYNC.md` rely
  on it.
- Earlier decisions and test records keep the names they had then, and so do the Phase 0
  harnesses under `docs/tests/`, which are records too. The harnesses for the next rounds,
  `docs/tests/live-session/harness/` and the VM's `redeploy-server.sh`, use the new ones.

Both servers listen on the same ports, so only one of them serves at a time on a Mac. Before,
they shared the LaunchAgent label, so starting one service stopped the other's; now nothing
does. The engine lets a second listener share its port (`SO_REUSEPORT`), and the one that bound
last takes the connections, so the server app looks for another listener on port 21118 and,
while there is one, shows *Running · Remote Display Server also listens on port 21118: turn its
service off* instead of *Ready*. (Since decision 0041 the engine no longer shares the port: the
other server holds it until its service is off, and the text reads *… holds port 21118 …*.) It leaves the other app's service alone. `host.sh before`
stops while port 21118 is taken.
