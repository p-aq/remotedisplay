# Remote Display MC Server (macOS)

Native menu-bar app that runs the Remote Display MC engine (host) in the background
on the Mac. Replaces the full Flutter `RustDesk.app`: just the headless
Rust engine + a minimal control UI. No client interface, no Flutter.

## What the UI does

Two layers (August 2026), the whole UI in English:

**Menu bar** (`StatusMenu`, native menu style) — only what's needed in the
background: status line (`Ready · 192.168.1.117:21118` / `Running · N permission(s)
missing` / `Stopped`), addresses, active sessions, **Open Remote Display MC Server…** (⌘O),
*Service Active* and *Open at Login* toggles, *Quit* (⌘Q). The icon carries an alert
badge if setup is incomplete, and a camera or mic badge plus a *Camera from …* or
*Microphone from …* line while a controller sends its camera or microphone
(`rdmc-forwarding.json`).

**Main window** (`MainWindowView`, grouped `Form` styled like Settings, 560×700) —
all the configuration and status:
- Status + service switch. With the service off and Screen Recording or Accessibility granted,
  a note says that turning the service off doesn't take them back (another program running as
  the owner could start the engine again), with buttons that open both lists in System
  Settings (decision 0044).
- **Setup** (what's done and what's missing, with a button on each pending item): Service running,
  Screen Recording, Accessibility, Permanent password. "N to do / All set" counter. Camera and
  Microphone rows follow, optional and not counted. Camera shows where Remote Display Camera
  stands, from macOS: *Install…*, an admin's approval in System Settings (*Open Settings…*),
  *Installed*; or *Not available in this build* when the build has no provisioning profiles
  (decision 0019). Microphone shows Remote Display Microphone, the virtual mic's driver, which
  every build bundles: *Install…* copies it to `/Library/Audio/Plug-Ins/HAL` and restarts
  coreaudiod after one admin prompt, *Update…* when another version is installed, then
  *Installed* (decision 0027). While *Let controllers share their camera and microphone* is off,
  an installed Camera or Microphone says to turn sharing on, with *Turn On*, and isn't ticked.
- **Connect from another device**: LAN and Tailscale `ip:port` with copy.
- **Active sessions**: connected peers (lsof on the engine, port 21118), each shown by its
  controller's name with the address under it once it has logged in
  (`rdmc-sessions.json`; a peer still at the password shows only its address) +
  *Disconnect all* (restarts the engine).
- **Who can connect** (decision 0042): *Permanent password* (Set…/Change…, see the password
  sheet below); *Tailscale only* (off by default: writes the IP whitelist as Tailscale's
  address ranges, 100.64.0.0/10 and fd7a:115c:a1e0::/48, so connections from any other address
  are closed before the handshake; greyed out while the configuration has a whitelist of the
  owner's own, shown on the next row, unless it admits everyone);
  *Let devices on this network find this Mac* (on: discovery replies carry only the engine id,
  host name and platform, to addresses the whitelist admits, at most 10 a second); *Logins*, the
  login rules the engine has in effect (permanent password, no server, which addresses).
- **What a controller can do**: *View only* (off), *Privacy mode* (on: the controller offers
  it), *Let controllers share their camera and microphone* (off by default;
  `rdmcd --set-device-forward on|off` over IPC, state read back from `rdmc-perms.json`'s
  `device_forward`), *Terminal*, *File transfer*, *TCP tunnels*, *Restart this Mac* (all off:
  the controller never offers them, and they reach the Mac with no window on its screen). Block
  input, the remote printer, session recording and viewing the Mac's camera are off with no
  switch. Session recording is only advisory: the host asks the controller not to record, and a
  controller that ignores it, or anyone filming the screen, still can. A change applies to
  sessions that start afterwards; *Disconnect all* applies it now.
- **Sessions**: *Lock this Mac when the last session ends* (on: the host locks the Mac when the
  last session that could control it closes, whatever the controller asked), *Keep this Mac
  awake during a session* (on), *Disconnect an idle session* (Never by default; 10, 30, 60 or
  120 minutes without keyboard or mouse from the controller, so a camera call without typing
  counts as idle). *Disconnect all* and turning the service off stop the engine, which ends
  sessions without locking.
- **Settings**: Open at Login. Forwarding itself comes with
  the camera & audio forwarding spec's Phases 1 and 2. *Remove Camera and Microphone* shows while
  Remote Display Camera is installed or waiting for approval, or Remote Display Microphone is
  installed, and, once confirmed, removes whichever is there; the microphone with an admin prompt.
- **About**: engine version, open logs, reveal configuration.

Opens by itself on startup if setup or password is missing; also on double-click on the app
or a Dock click. While the window is open the app shows up in the Dock
(`.regular`); closing it goes back to being just a menu-bar icon (`.accessory`). Closing the
window doesn't close the app or the engine. **Quitting** the app (⌘Q or the menu bar item)
also stops the engine (the bundle would otherwise stay "in use" and could not be replaced
in /Applications, and a connected client would leave the Mac on a virtual monitor); the
engine restores the displays on SIGTERM. The service stays enabled: the LaunchAgent starts it
again at the next login, and the app starts it when reopened.

## Permissions flow (verified on a clean VM, macOS 26.4, 2026-08-25)

1. First launch → the window opens: *Running · 2 permissions missing*, Setup "3 to do".
2. **Grant… Screen Recording**: `CGRequestScreenCaptureAccess()` adds the app to the list and
   macOS shows its own dialog with *Open System Settings* → *Screen & System Audio Recording*;
   the toggle asks for the admin password; macOS offers "Quit & Reopen / Later" → *Later* is
   enough: the app detects the permission with a probe in a fresh process
   (`rdmcd --check-perms`; TCC caches Screen Recording per process) and restarts the
   engine on its own. The app does NOT open Settings itself on the first tap (it used to, on top
   of the dialog, which was redundant); macOS shows the dialog at most once per launch and never
   again after a Deny, so a second *Grant…* tap opens the Settings panel directly.
3. **Grant… Accessibility**: same two-step behaviour; the dialog's *Open System Settings* lands
   on *Accessibility*; toggle + admin password. No restart needed.
4. **Set… Permanent password** (12 characters or more; *Generate* makes a random 20-character
   one, *Copy* puts it on the clipboard) → `rdmcd --set-lan-password` over IPC; the passwords
   travel on the engine's stdin, never as arguments (arguments are visible in `ps`). *Change…*
   asks for the current password first, and `--set-lan-password` checks it. *Forgot it?* sends
   only the new one with `--forgot`, and macOS asks for Touch ID or the login password before
   the command changes it. The running engine checks this itself, whichever program asks: its
   IPC takes a new password only with the current one or after the owner's check, and keeps
   the password's hash in the login keychain (*Remote Display MC Server*), out of the
   configuration; a program running as the owner can still delete or replace that keychain
   item (decision 0044). A password shorter than 12 characters set before keeps
   working; the window says to change it.
5. First client connection: macOS 26 shows *"rdmcd is requesting to bypass the
   system private window picker and directly access your screen and audio"* → **Allow**. This is
   Apple's periodic screen-capture reminder for apps without a picker; it can come back
   from time to time.
6. If the app is launched from ssh (testing), the local network/TCC prompts appear under
   `sshd-session`; launched normally they appear under Remote Display MC Server
   (`NSLocalNetworkUsageDescription` in Info.plist).

Codec: in serverless/LAN mode the engine (patch 06, `scrap/codec.rs`) picks **VP9** when the
client is on *Auto*; AV1 only if the client asks for it explicitly. (`av1-test` doesn't help
here: it's a capability probe that the engine rewrites to `'Y'`.) Verified on a VM: with AV1 at 4K the
4-vCPU client never received the first frame (endless "Connecting…").

Settings and the engine (decision 0042): the app changes settings only through
`rdmcd --set-host-option KEY VALUE`, which accepts the window's settings and refuses any other
key, and asks for Touch ID or the login password before a change that weakens the host
(turning on a power that is off by default, changing a whitelist the owner set, leaving *View
only*, stopping the lock after a session); the running engine makes that check itself, and its
IPC takes no other settings change (decision 0044). It reads what is in effect with
`rdmcd --host-options` (JSON, defaults included, read from the running engine without writing
the file) every 30 s and whenever the options file changes. It writes the configuration template only when the file is missing or empty, so keys
the owner set by hand stay. Edit the file with the service off: the running engine keeps its
own copy and writes it back at its next settings change. At each start the engine puts back,
and then holds, the keys that keep it serverless and password-only (no rendezvous, relay or API
server, password approval, permanent password only), logging any it had to change.

Robustness: the app remembers whether the user wants the service active (`serviceDesired`) and, if the
engine isn't running (it died, or never started), relaunches it every ≥10 s; the engine without a root
`--service` no longer retries the `ipc_service` 30 times nor tests NAT against 127.0.0.1 in serverless mode.

## Architecture

A single bundle, two executables:

```
Remote Display MC Server.app/Contents/
├── MacOS/
│   ├── RemoteDisplayServer   ← SwiftUI UI (MenuBarExtra)
│   └── rdmcd        ← Rust engine (cargo, no flutter) = the `rustdesk` binary
│                               here, so the app's Accessibility grant covers it; it opens the
│                               app when macOS sends the app's open to it (decision 0034)
└── Library/
    ├── SystemExtensions/
    │   └── io.github.p-aq.rdmc.server.camera.systemextension
    │                         ← Remote Display Camera (CameraExtension/), only in builds
    │                           signed with its provisioning profiles
    └── Audio/Plug-Ins/HAL/
        └── RemoteDisplayMicrophone.driver
                              ← Remote Display Microphone (AudioDriver/), copied to
                                /Library/Audio/Plug-Ins/HAL by Setup's Install…
```

The engine runs via a LaunchAgent (`~/Library/LaunchAgents/io.github.p-aq.rdmc.server.plist`,
`RunAtLoad`, **no KeepAlive** — the engine forks and KeepAlive causes a double port
bind). Since the engine lives inside the bundle and is signed with the same identity
as the UI, they share TCC permission attribution.

## Building

1. **Engine** (in the fork's checkout, on the Mac):
   ```sh
   cd engine/rustdesk   # the fork's snapshot
   export PATH="$HOME/.cargo/bin:/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin"
   export LIBCLANG_PATH=/opt/homebrew/opt/llvm@17/lib VCPKG_ROOT=$HOME/vcpkg
   export SDKROOT=$(xcrun --show-sdk-path)
   export BINDGEN_EXTRA_CLANG_ARGS="-isysroot $SDKROOT"
   cargo build --release --bin rustdesk       # → target/release/rustdesk
   ```

2. **App**:
   ```sh
   cd server-mac
   make sign ENGINE_BIN=/path/to/target/release/rustdesk
   # → .build/Remote Display MC Server.app
   ```

`make sign` signs with the team's identity chosen by `sign-identity.sh` (see
*Signing* below), so TCC permissions survive rebuilds; without one it signs ad-hoc and the
permissions have to be granted again after every rebuild.

To bundle Remote Display Camera, give the two provisioning profiles that match that
identity's certificate, one for the app (`io.github.p-aq.rdmc.server`, with the System
Extension capability and the app group) and one for the extension
(`io.github.p-aq.rdmc.server.camera`, with the app group):

```sh
make sign ENGINE_BIN=… APP_PROFILE=server.provisionprofile EXT_PROFILE=camera.provisionprofile
```

Without both, or without an identity, the build leaves the extension out and says so.

Remote Display Microphone needs no profile, so every build bundles it. `make driver` builds
it on its own: BlackHole's unmodified source in `AudioDriver/BlackHole/` (v0.7.2, GPL-3.0),
compiled universal with the Makefile's constants, the ones the Phase 0 harness measured
(decisions 0013, 0027). Its version is its own, in `AudioDriver/Info.plist`: bump
`CFBundleVersion` only when the driver changes, since Setup offers *Update…*, and an admin
prompt, whenever the installed one differs.

## Installing

```sh
cp -R ".build/Remote Display MC Server.app" /Applications/
open "/Applications/Remote Display MC Server.app"
```

First time: enable "Service Active", grant Screen Recording +
Accessibility (the UI's buttons open the panel), set the password.
The Windows client connects via direct IP on port 21118.

## Screenshots (clean VM, macOS 26.4, 2026-08-25)

Full setup and usage flow, as seen on the Tart test bench (resized; originals in `tools/out/`).

**01. first launch, setup window 3 to do**  
![first launch setup window 3 to do](docs/screenshots/01-first-launch-setup-window-3-to-do.jpg)

**02. grant screen recording opens settings**  
![grant screen recording opens settings](docs/screenshots/02-grant-screen-recording-opens-settings.jpg)

**03. toggle asks for admin password**  
![toggle asks for admin password](docs/screenshots/03-toggle-asks-admin-password.jpg)

**04. quit and reopen or later**  
![quit and reopen or later](docs/screenshots/04-quit-and-reopen-or-later.jpg)

**05. screen recording granted**  
![screen recording granted](docs/screenshots/05-screen-recording-granted.jpg)

**06. grant accessibility opens settings**  
![grant accessibility opens settings](docs/screenshots/06-grant-accessibility-opens-settings.jpg)

**07. accessibility granted**  
![accessibility granted](docs/screenshots/07-accessibility-granted.jpg)

**08. permissions ok, engine restarted**  
![permissions ok engine restarted](docs/screenshots/08-permissions-ok-engine-restarted.jpg)

**09. set password sheet**  
![set password sheet](docs/screenshots/09-set-password-sheet.jpg)

**10. all set ready**  
![all set ready](docs/screenshots/10-all-set-ready.jpg)

**11. client connected and bypass window picker prompt**  
![client connected and bypass window picker prompt](docs/screenshots/11-client-connected-and-bypass-window-picker-prompt.jpg)

**12. active sessions disconnect all**  
![active sessions disconnect all](docs/screenshots/12-active-sessions-disconnect-all.jpg)

**13. menu bar**  
![menu bar](docs/screenshots/13-menu-bar-menu.jpg)

**14. client vm home**  
![client vm home](docs/screenshots/14-client-vm-home.jpg)

**15. client vm video vp9**  
![client vm video vp9](docs/screenshots/15-client-vm-video-vp9.jpg)

## Update notice

At launch and every 6 hours the app asks the GitHub API for the latest release
(`releases/latest`, one small request, User-Agent `RemoteDisplayMCServer/<version>`) and, if
the tag is newer than `CFBundleShortVersionString` (four numbers, the fourth being the fork's
release: decision 0035), shows *Version X is available* with a
*Download* link in the header. Updating stays manual. The clients do the same once per launch
on their home screen.

## Signing

`make sign` picks the identity through `sign-identity.sh`: only the team `team-id.sh`
names (`RD_TEAM_ID`, else `~/.config/remotedisplay/signing.env`; see `release/README.md`),
preferring a *Developer ID Application* certificate and falling back to *Apple Development*.
With no team set, the build is signed ad hoc: no other project's team is assumed, and the
team is never written into the repository (decision 0036). Never the first "Apple Development" match in the keychain — on the
build Mac that one belongs to another organisation.

The engine, the app binary and the bundle are signed with the hardened runtime, a secure
timestamp and an explicit designated requirement made of the identifier
`io.github.p-aq.rdmc.server` plus the team. codesign's default requirement would also pin
the certificate *kind*, and TCC stores the requirement when a permission is granted; with
the explicit one a development build and a notarized Developer ID build satisfy the same
Screen Recording and Accessibility grants. Releases up to 1.0.3 carried the default
requirement, so the first Developer ID build asks for both permissions once more.

Each binary has its own entitlements (decision 0010): `rdmcd` always gets
`Entitlements.plist`. In a build with the camera, the extension is signed first, on its own,
with `CameraExtension/Extension.entitlements` (sandbox, app group), and the app gets
`App.entitlements`: `Entitlements.plist` plus the restricted system-extension install
entitlement and the app group. Nothing is signed with `--deep`. Without the profiles the app
keeps `Entitlements.plist`, as before. Only `rdmcd` from the same team may feed the
camera; the extension checks every sink client (decision 0019). The microphone's driver is
signed on its own too, with its identifier `io.github.p-aq.rdmc.server.mic` and no
entitlements, before `rdmcd`: coreaudiod loads it, and codesign doesn't count
`Library/Audio` as nested code, so `--deep` wouldn't sign it.

Release builds (`release/release-mac.sh`) are notarized with Apple and stapled; the
Developer ID identity lives in a dedicated keychain on the build Mac, see
`release/README.md`.
