# Decision records

One record per architectural decision for camera & audio forwarding. See
[../README.md](../README.md) for how they fit together.

Each record says:

- **Status**: Proposed, Accepted, or Superseded by NNNN.
- **Original design**: whether it *follows*, *extends* or *departs from* the spec as
  first written (`4df72ed`), and which repo convention it follows.
- **Context, Decision, Consequences**, kept short.

To add one, copy the newest record, take the next number, and link it from the
architecture README's change log (and its departures table, if it departs).

| # | Decision | Status | Original design |
|---|---|---|---|
| [0001](0001-spec-first-gated-phases.md) | Spec first, delivered in gated phases | Accepted | Follows |
| [0002](0002-reserved-message-range.md) | Reserve `Message.union` 100–119 for Remote Display | Superseded by 0017 | Follows |
| [0003](0003-cameraframe-message.md) | Camera rides the session as its own `CameraFrame` message | Accepted | Follows |
| [0004](0004-camera-encode-videotoolbox.md) | Encode the controller's camera with `VTCompressionSession` | Accepted | Departs |
| [0005](0005-annex-b-wire-format.md) | H.264 Annex B on the wire | Accepted | Extends |
| [0006](0006-camera-channel-drop-before-encode.md) | Own bounded channel for camera frames; drop before encoding | Accepted | Departs |
| [0007](0007-host-audio-gate.md) | Host accepts controller audio only during an accepted forward | Accepted | Extends |
| [0008](0008-mic-path.md) | Mic and sound paths: fixed voice-call capture, low-latency buffer, no mic fallback | Accepted | Departs |
| [0009](0009-owner-switch-cli-and-status-file.md) | Owner's switch via user-level CLI; status via the perms file | Accepted | Departs |
| [0010](0010-entitlements-per-binary.md) | One entitlements file per binary; extension signed first | Accepted | Departs |
| [0011](0011-extension-owns-placeholder.md) | The camera extension owns the placeholder and drains the sink | Accepted | Extends |
| [0012](0012-devices-menu-and-device-status.md) | Devices menu always shown; status strings and `DeviceStatus` | Accepted | Departs |
| [0013](0013-virtual-mic-input-only-driver.md) | Virtual mic as an input-only driver fed by a hidden device (Option A) | Accepted; amended by 0031 | Extends |
| [0014](0014-phase0-camera-harness.md) | The camera harness follows the repo's harness, engine and server-app patterns | Accepted (Phase 0) | Departs (build only) |
| [0015](0015-virtual-mic-harness.md) | Virtual-mic harness: BlackHole configured, not modified; one engine-side module for both options | Accepted (Phase 0) | Extends; departs from vendoring for Phase 0 |
| [0016](0016-camera-encoder-and-decoder-contract.md) | Camera encoder settings (low-latency, hardware required) and decoder contract (limits, outcomes, sanitizer fuzz) | Accepted | Extends |
| [0017](0017-reserved-message-range-200.md) | Reserve `Message.union` 200–219 for Remote Display | Accepted | Departs |
| [0018](0018-devices-menu-state-and-ffi.md) | The Devices menu hears the forward's state as a session event | Accepted | Departs |
| [0019](0019-camera-extension-in-the-server-app.md) | Remote Display Camera ships in the server app, built by its Makefile; only rdmcd feeds it | Accepted | Departs (build); extends |
| [0020](0020-camera-lost-mid-forward.md) | A camera that goes away mid-forward ends the forward, and the host is told | Accepted | Extends |
| [0021](0021-microphone-forward-on-the-host.md) | The host plays a microphone forward into Remote Display Microphone through its own jitter buffer | Accepted | Departs (not through `AudioHandler`); extends |
| [0022](0022-vendored-cpal-excludes-own-audio.md) | cpal is vendored into the engine, and host sound leaves out rdmcd's own audio | Accepted | Extends; departs from upstream (cpal from git) |
| [0023](0023-controller-microphone-capture.md) | The controller captures its microphone per forward, not through the voice call's audio service | Accepted | Departs (not `start_voice_call()`); voice processing still to measure |
| [0024](0024-devices-menu-microphone-row.md) | The Devices menu's Microphone row: no hot-plug event, a headphones hint, and none during a voice call | Accepted | Departs (no hot-plug event); extends |
| [0025](0025-cpal-buffer-range-from-the-device.md) | The vendored cpal reads a device's buffer sizes from the device, as upstream cpal does | Accepted | Extends |
| [0026](0026-echo-headphones-not-voice-processing.md) | Echo on the controller: the headphones hint, not Apple's voice processing | Accepted | Departs (no voice processing, measured) |
| [0027](0027-microphone-driver-in-the-server-app.md) | Remote Display Microphone ships in the server app, BlackHole vendored, installed by an admin AppleScript | Accepted | Follows; extends |
| [0028](0028-host-sound-status.md) | The host says whether it can share its sound, and the Devices menu shows it | Accepted | Extends (a login key the spec doesn't have) |
| [0029](0029-speaker-path-jitter-buffer.md) | The client plays received audio through the spec's jitter buffer, shared with the host's microphone path | Accepted; on 1.5.1 its AudioHandler part is 0030's | Follows; departs from upstream (`AudioHandler`'s buffer) |
| [0030](0030-engine-rustdesk-1-5-1.md) | The engine moves to RustDesk 1.5.1, and the speaker path keeps upstream's new playback | Accepted | Follows (SYNC.md's update flow); 1.5.1 rather than 1.5.0 |
| [0031](0031-virtual-mic-can-be-the-default-input.md) | Remote Display Microphone can be the Mac's default input | Accepted | Departs ("can't become a default device"); keeps its goal |
| [0032](0032-app-update-replaces-the-camera-extension.md) | A new app version asks macOS to replace the installed camera extension | Accepted | Follows (Packaging › Updates); says how |
| [0033](0033-who-may-feed-the-camera.md) | Who may feed Remote Display Camera, now that the extension can't ask macOS | Accepted | Changes 0019's feeder rule; keeps its goal |
| [0034](0034-engine-opens-the-app.md) | The engine stays in Contents/MacOS and opens the app when macOS asks it to | Accepted | The engine handles open and reopen; keeps the shared code identity |
| [0035](0035-fork-version-numbers.md) | The fork's versions are X.Y.Z-paq.N, and X.Y.Z.N where only numbers fit | Accepted | Outside the spec; departs from the plain X.Y.Z versions |
| [0036](0036-remote-display-mc.md) | The fork is Remote Display MC, with identifiers of its own | Accepted | Outside the spec; departs from the original's name and identifiers |
| [0037](0037-source-offer-for-remote-users.md) | Remote users get the source offer from this fork's controller, the README and NOTICE | Accepted; §13 for other controllers open (#92) | Outside the spec |
| [0038](0038-macos-15-minimum.md) | Remote Display MC needs macOS 15, on the host and on the controller | Accepted | Departs ("macOS 14+ hosts"); the engine links only from 15.0 |
| [0039](0039-engine-below-macos-15.md) | The engine runs below macOS 15 again: controller from 12.0, host from 14.0 | Accepted | Follows ("macOS 14+ hosts"); changes 0038 after 1.0.16-paq.1 |
| [0040](0040-no-build-paths-in-release-binaries.md) | The Mac release binaries carry no path of the build Mac and no rpath into its Rust toolchain; the Dart registrant's path stays for now | Proposed | Outside the spec; leaves out upstream's release `rpath` in `release-mac.sh` |
| [0041](0041-encrypted-direct-sessions.md) | Direct sessions are encrypted, and the controller pins each host's key at first use | Proposed | Departs (upstream and the original run direct sessions in plaintext); connects only to 1.0.16-paq.2 or later |
| [0042](0042-host-policy-and-settings.md) | The host holds its serverless, password-only keys itself; powers the controller never offers are off by default, with switches in the server app; password changes need the current one | Proposed | Outside the spec; departs from upstream's defaults (terminal, file transfer, tunnels, restart on) |
| [0043](0043-engine-rustdesk-1-5-5.md) | The engine moves to RustDesk 1.5.5, pinned by commit, and the host checks who opens its IPC socket | Proposed | Follows `engine/SYNC.md`'s flow; departs from upstream's IPC check on the host (its `is_installed()` condition) |
| [0044](0044-same-user-hardening.md) | Same-user hardening on macOS: every IPC socket checks its peer's code signature by audit token, the IPC folder is in the per-user temporary folder, the host's IPC hands out no secrets, the engine asks for the owner before a change that weakens the host, the host's password hash and the controller's saved passwords are in the login Keychain | Proposed | Outside the spec; departs from upstream's IPC, IPC folder and secret storage on macOS |
| [0045](0045-host-awareness-and-tooling.md) | The owner sees who is in: a notification at each login that stays after the session, with its times, a person in the menu bar icon, each session listed with its kind and *End* (`rdmcd --close-session`), and the recent ones; an uninstaller (`tools/mac/uninstall.sh`, the app's *Uninstall…*); the host logs at info with a 4 MB / 10-file cap and rotates `engine.log`; the scripts keep passwords off command lines; ad hoc builds pin the driver by cdhash; an off switch for the update check | Proposed | Outside the spec; departs from upstream's macOS log level and retention and from its host sound without `screencapturekit` (the microphone) |
| [0046](0046-controller-links-scan-clipboard.md) | The controller asks in the app before a link or a command line opens anything, and only for a screen session with an address it connects to directly, never with a link's password; its Settings turn off finding computers on the network (lighter by default: own /24 on a /22 or /23, 32 connections, a rescan on return only after a minute), clipboard sharing (every session starts with the setting; *Share clipboard* in the Input menu for the session), links and the update check | Proposed | Outside the spec; departs from upstream's links (any kind, the link's and the saved password, no question) and its per-peer *Disable clipboard* |
| [0047](0047-device-forwarding-robustness.md) | Remote Display Camera takes only `rdmcd` signed by the same team where the kernel can say, by pid, how a feeder was signed, and otherwise one feeder at a time as in 0033; a late stop no longer frees the camera from its new feeder; the server app names a program other than the engine playing into Remote Display Microphone; the host refuses camera frames over 4 MiB before copying them and Opus packets over 16 KiB, bounds its refresh limiter, checks the forward switch on every microphone frame and no longer waits for a camera's decoder when a forward ends; forward names go through the sessions list's filter; BlackHole v0.7.3 | Proposed | Keeps the spec's goal for the camera, which 0033 met only in part; the rest is outside the spec |
| [0048](0048-two-factor-login-and-repository-checks.md) | Two-factor login on the Mac host: the key in the login Keychain only, failing closed where it was on, set up from the server app with a QR code and on only after a code from it, each code taken once, the owner's check to replace or turn it off; trusted devices fixed to work with 0041 and 0044; CI on every pull request (engine tests, bridge, client analysis and tests, server build, shellcheck) with pinned actions and no secrets, weekly advisories, Dependabot for actions and security updates; the branch ruleset and signing written down for the owner, not applied | Proposed | Outside the spec; departs from upstream's two-factor login in where the key lives, failing closed and taking a code once |
