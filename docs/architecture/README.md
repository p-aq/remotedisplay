# Architecture: camera & audio forwarding

Where the architecture started, where the [spec](../specs/camera-audio-forwarding.md)
takes it, and where it is now. Read this before changing the design; update it in the
same PR as the change.

- **Decisions** live in [`decisions/`](decisions/README.md), one short record each.
  Records are numbered, never renumbered or deleted; a replaced decision is marked
  *Superseded by* and stays.
- **Every PR that changes the design** adds or updates a record, the
  [current state](#current-state) table and the [change log](#change-log).
- **Every departure** from the original spec (at `4df72ed`) or from a repo convention
  below needs a record that says so and why, and a row in
  [departures](#departures-from-the-original-spec).

## Guardrails: patterns we follow

New code follows what the repo already does. Inventing a new pattern needs a decision
record first.

| Area | Existing pattern | Source |
|---|---|---|
| Engine changes | The engine is vendored RustDesk 1.5.1 (1.4.9 until [decision 0030](decisions/0030-engine-rustdesk-1-5-1.md)). Keep changes minimal, put new code in new files so `engine/update.sh` re-applies cleanly, mark hooks with a `remotedisplay:` comment, and list them in `HOOKS.md` and the "What is ours" table in `engine/SYNC.md`. | CONTRIBUTING.md, HOOKS.md, engine/SYNC.md |
| macOS platform code in the engine | Objective-C++ `.mm` files exposing `extern "C"` functions named `Mac…`, compiled by `build.rs` with `cc`, called from Rust `extern "C"` blocks. | `src/platform/macos.mm`, `src/platform/macos.rs` |
| Server app ↔ engine, commands | A user-level CLI flag on `remotedisplayd` that skips the install/root gate and talks IPC to the running `--server` as the same user. | `--set-lan-password` in `src/core_main.rs` |
| Server app ↔ engine, status | The engine's `--server` writes small JSON files to `~/Library/Application Support/` every 2 s, each through a temp file and a rename: `remotedisplay-perms.json` (booleans only), `remotedisplay-forwarding.json` and `remotedisplay-sessions.json`. The app polls them, `pgrep` and `lsof` every 2 s, reads the last two only while the service runs, and doesn't change observed state while its menu is open. | `src/core_main.rs`, `ServerController.swift` ([decision 0009](decisions/0009-owner-switch-cli-and-status-file.md)) |
| Server app | Swift/SwiftUI on SwiftPM, bundled and signed by `server-mac/Makefile` with a stable identity and an explicit designated requirement. | `server-mac/` |
| Client UI | `client/` owns its toolbar and consumes the engine's Flutter code as a package, with hooks only where listed in HOOKS.md. | `client/lib/session/session_toolbar.dart` |
| macOS behaviour | Measured, not assumed: a `docs/tests/<topic>/` folder with a README (what was tested and the result, runtime findings, how to re-run) and a `harness/`. | CONTRIBUTING.md, `docs/tests/vdisplay-vm/` |
| Protocol | Additive protobuf changes only, so older peers ignore what they don't know. | spec, Protocol changes |
| Commits | Short imperative summary; the body explains why. | CONTRIBUTING.md |

## Baseline: Remote Display 1.0.x

The code at `86f1b23`, before any of this work.

```mermaid
flowchart LR
  subgraph C["Controller Mac"]
    ui["client/ (Flutter)<br/>session_toolbar.dart"]
    lib["engine library<br/>flutter_hbb + librustdesk"]
    ui --- lib
  end
  subgraph S["Encrypted session"]
    vf["VideoFrame<br/>screen, host → controller"]
    inp["Input<br/>controller → host"]
    au["AudioFrame<br/>host → controller"]
    vc["Voice call<br/>never accepted on a Mac host"]
  end
  subgraph H["Host Mac"]
    app["Remote Display Server<br/>SwiftUI menu-bar app"]
    eng["remotedisplayd<br/>engine --server, headless CM"]
    perms[("remotedisplay-perms.json")]
    app -- "spawns, polls pgrep / lsof" --> eng
    eng -- writes --> perms
    app -- "polls every 2 s" --> perms
  end
  eng --> vf --> lib
  lib --> inp --> eng
  eng -- "default input device<br/>(screencapturekit off)" --> au --> lib
  lib -.-> vc -.-> eng
```

- There is no camera path in either direction on macOS.
- Host sound is really the host's microphone, because the release build leaves
  `screencapturekit` off.
- The host plays any controller's incoming audio while that controller's
  `disable_audio` is off, whether or not anyone accepted a call.

## Target: v1

Phases 0–3 of the spec as revised after the review in PR #16. Thick borders are new.

```mermaid
flowchart LR
  subgraph C["Controller Mac"]
    dev["Devices menu<br/>session_toolbar.dart"]:::new
    cap["macos_camera_capture.mm<br/>AVFoundation → VTCompressionSession"]:::new
    fwd["device_forward.rs<br/>key frames, drop before encode"]:::new
    mic["device_forward/mic.rs<br/>chosen input, Opus 48 kHz mono"]:::new
    spk["speakers"]
    dev --> cap --> fwd
  end
  subgraph S["Encrypted session"]
    cf["CameraFrame · CameraControl<br/>Annex B H.264"]:::new
    ctl["DeviceForwardRequest / Response<br/>DeviceStatus"]:::new
    af1["AudioFrame, controller → host"]
    af2["AudioFrame, host → controller"]
  end
  subgraph H["Host Mac"]
    gate["connection.rs<br/>owner switch, one sender, audio gate"]:::new
    sink["device_forward.rs +<br/>macos_camera_sink.mm<br/>Annex B → AVCC, decode, feed"]:::new
    ext["Camera extension<br/>Remote Display Camera,<br/>owns the placeholder"]:::new
    vmic["Virtual mic (driver, Option A)<br/>input-only, low-latency buffer"]:::new
    sck["ScreenCaptureKit loopback<br/>no mic fallback"]:::new
    app["Server app<br/>Setup rows, switch, badge"]:::new
    cli["--set-device-forward<br/>+ status in perms.json"]:::new
    app --> cli --> gate
  end
  fwd --> cf --> gate --> sink --> ext
  dev --> ctl <--> gate
  mic --> af1 --> gate --> vmic
  sck --> af2 --> spk
  classDef new stroke-width:3px
```

## Current state

What exists today, by component. *Planned* means only the spec describes it; *harness*
means a Phase 0 measurement exists; *built* means merged into the feature branch;
*shipped* means released.

| Component | Phase | Status | Where |
|---|---|---|---|
| Spec | — | Revised after review | `docs/specs/camera-audio-forwarding.md` |
| Camera extension | 0 → 1 | Built into the server app: bundled only with both provisioning profiles, signed first on its own, universal; only `remotedisplayd` from the same team may feed it, and each frame reaches apps with its own colour tags (`make format-test`). Activation and the gate tests need a signed build | `server-mac/CameraExtension/`, `server-mac/Makefile`; harness in `docs/tests/camera-extension/` |
| Camera extension container (activate, update, remove) | 0 → 1 | Built: Setup's Camera row (Install…, approval, installed) and Settings' *Remove Camera and Microphone*, from macOS's own state; rendered offscreen in every state. Another version than the app's is replaced on request, once per launch (decision 0032, `make update-test`). A signed build exists since 2026-11-14; activation not yet run | `server-mac/Sources/RemoteDisplayServer/CameraExtension.swift`, `MainWindowView.swift` |
| Camera sink feeder | 1 | Built: in the engine with the decoder and a letterbox; feeding a real sink waits for a signed extension. With none installed the camera reports `not-installed` | `src/platform/macos_camera_sink.mm` + `.rs`, `src/server/device_forward.rs`; tests in `docs/tests/camera-sink/` |
| Virtual mic, Option A (driver), **chosen** | 0 → 2 | Harness tested: installs, carries the signal bit-exact, input-only, uninstalls cleanly. Built into the server app: BlackHole vendored unmodified, the harness's constants, bundled in every build and signed on its own; Setup's Microphone row installs, updates and shows it, *Remove Camera and Microphone* deletes it, each with an admin prompt (rendered offscreen; the scripts run unprivileged on scratch paths). Installed and removed from the app on a second Mac in a live session. It wasn't listed in Sound › Input; now it can be the default input (decision 0031, checked in a test process; the install check needs an admin). Not yet: Zoom, Teams, Dictation, reboot | `server-mac/AudioDriver/`, `server-mac/Makefile`, `server-mac/Sources/RemoteDisplayServer/MicrophoneDriver.swift`; harness in `docs/tests/virtual-mic/` |
| Virtual mic, Option B (tap), fallback | 0 | Harness tested: works with `CATapMuted`, no prompts; device lives only with its process | `docs/tests/virtual-mic/harness/mic_sink.mm` |
| Virtual-mic feeding | 0 → 2 | Built in the engine (Option A): an accepted microphone forward decodes on its own thread into a lock-free 40–100 ms jitter buffer that plays into the driver's hidden feeder. On the real driver: 49–55 ms from a frame reaching the host to the device, no glitches. Host sound leaves out `remotedisplayd`'s own audio, so it doesn't go back to the controller. In a live session a controller's USB microphone reached it (QuickTime's level on the host), none dropped | `src/platform/macos_mic_sink.mm` + `.rs`, `src/server/device_forward/mic.rs`; tests in `docs/tests/virtual-mic/` and `docs/tests/system-sound/` |
| Messages 200–204 | 1 | Built and tested (wire numbers, round trip, older peers ignore them); nothing sends or handles them yet | `libs/hbb_common/protos/message.proto`, tests in `tests/device_forward_messages.rs` |
| Controller capture and encode | 1 | Built and tested with a USB camera: 720p30 H.264 from the low-latency hardware encoder; every unit decodes with the host's decoder. `--camera-test-pattern` adds a generated test card that needs no camera, tested the same way with every `cargo test` | `src/platform/macos_camera_capture.mm` + `.rs`; tests in `docs/tests/camera-capture/` |
| Host decode (Annex B → frames) | 1 | In the engine, on its own thread; decodes 720p, 4:3, 1080p and portrait into 1280×720; fuzz under the sanitizers passes against the engine's copy | `src/platform/macos_camera_sink.mm`; tests in `docs/tests/camera-sink/` |
| Camera sender and channel | 1 | Built: unit-tested with a fake camera; with the real camera, CameraFrames at 30 fps only between the host's accept and stop (`docs/tests/camera-capture/`); the Devices menu turns it on and hears every change. A camera that goes away ends the forward and the host is told; not yet tried with a real camera | `src/client/device_forward.rs`, `io_loop.rs` and `client.rs` hooks |
| Controller microphone and sender | 2 | Built: each forward captures its chosen input (cpal, its own thread), 48 kHz mono Opus in 10 ms frames; asks the host, sends the format then frames once accepted, stops as the camera does. On real devices (`docs/tests/mic-capture/`): a USB microphone sends 100 frames a second and a tone is heard; the sender passes; three bugs found and fixed (16 kHz resampling, cpal's buffer-size read, a default input going away). A Bluetooth headset's 16 kHz input carries a voice, and turning it off ends the forward with the host told. Echo: Apple's voice processing didn't start here, so the headphones hint stays. In a live session three forwards sent 45,507 frames, none dropped, and the controller didn't hear itself back | `src/client/device_forward/mic.rs`, `src/client/device_forward.rs`, `src/platform/macos_mic_capture.mm` + `.rs` |
| Host request handling | 1–2 | Built for the camera and the microphone (unit-tested): capabilities, answers, one sender per device, frames to the sink, the microphone's audio to the virtual mic, `DeviceStatus`, the owner's switch or a missing sink ends forwards | `src/server/connection.rs`, `src/server/device_forward.rs` |
| Host audio gate | 2 | Built (unit-tested): voice calls and accepted microphone forwards; a forward's audio goes to the virtual mic, not the speakers | `src/server/connection.rs` + `connection/audio_gate.rs` |
| Owner's switch and status | 1 | Built: the switch (CLI, perms field, Settings toggle) ends live forwards; `remotedisplay-forwarding.json` names who sends; the app shows a camera or mic badge, a *Camera from …* or *Microphone from …* line, and Camera and Microphone rows in Setup. In the running app on a second Mac, the Settings toggle turned on mid-session reached the controller without reconnecting | `src/core_main.rs`, `src/server/device_forward.rs`, both JSON files, server app |
| Devices menu | 1 | Built: Camera (switch, picker, camera access), Microphone (switch, picker, microphone access, the headphones hint, none during a voice call), Play the Mac's sound here (the engine's Mute, moved out of Input); state from the engine's `rd_device_forward` event; the menu's logic unit-tested and the macOS client builds. Used in a live session: the Microphone row and picker, and the sound switch; the Camera row said Remote Display Camera isn't installed | `client/lib/session/session_toolbar.dart` + `devices.dart`; `src/client/device_forward.rs`, `src/flutter_ffi.rs`, `flutter/lib/models/model.dart` |
| System sound | 3 | Engine guard and release flag done; leaves out `remotedisplayd`'s own audio (cpal vendored); gate tests pass (the frames carry the tone, nothing is sent without Screen Recording); the Devices menu's switch, which is off and says why when the host can't capture its sound (`rd_host_sound`, unit-tested on both sides; live, the host sends it, but without Screen Recording the client waits for a picture and the menu can't be opened); the controller plays it with 40–100 ms buffered instead of upstream's 600 ms+ (decisions 0029, 0030). The gate passes again on 1.5.1, and in a live session on a LAN the host's sound played cleanly | `release/release-mac.sh`, `src/server/audio_service.rs` + `audio_service/host_sound.rs`; tests in `docs/tests/system-sound/` |

## Departures from the original spec

Changes against the spec as first written (`4df72ed`). Each has a record.

| The original spec said | Now | Why | Record |
|---|---|---|---|
| Hand camera buffers to the VideoToolbox encoder that hwcodec wraps | Encode with `VTCompressionSession` in a new `.mm` | hwcodec takes one CPU buffer and can't force key frames or change bitrate live | [0004](decisions/0004-camera-encode-videotoolbox.md) |
| `CameraFrame` reuses `EncodedVideoFrames` (format unstated) | H.264 Annex B with SPS/PPS on key frames | VideoToolbox needs AVCC; Annex B matches hwcodec for Phase 4 | [0005](decisions/0005-annex-b-wire-format.md) |
| Drop frames once 150 ms is queued | Drop before encoding; own bounded channel | Encoded P-frames can't be dropped; the session sender is shared with input | [0006](decisions/0006-camera-channel-drop-before-encode.md) |
| Mic reuses the voice-call path | Reuse it with fixes, gate incoming audio on an accepted forward, separate low-latency buffer | The host plays unrequested audio today; the voice-call code spins and buffers 600 ms+ | [0007](decisions/0007-host-audio-gate.md), [0008](decisions/0008-mic-path.md) |
| Report state to the app "over the existing IPC" | User-level `--set-device-forward` plus status in `remotedisplay-perms.json` | No such IPC exists; this reuses the two patterns that do | [0009](decisions/0009-owner-switch-cli-and-status-file.md) |
| Add the install entitlement to the app's entitlements | One entitlements file per binary; extension signed first | The Makefile signs every binary with one file | [0010](decisions/0010-entitlements-per-binary.md) |
| The extension shows the card while the sink is idle | The extension owns the placeholder on a 500 ms timer, always drains the sink, shares no storage | A crashed feeder would leave a frozen frame; the extension runs as another user | [0011](decisions/0011-extension-owns-placeholder.md) |
| Show each switch only when its capability flag is present | Devices menu always shown; status strings; `DeviceStatus` (204) | Flags are sent once and can't say why | [0012](decisions/0012-devices-menu-and-device-status.md) |
| Turn on `screencapturekit` | Turn it on and remove its fallback to the host's mic | The feature still falls back to the default input device | [0008](decisions/0008-mic-path.md) |
| Build the extension with `xcodebuild` from its own target | `swiftc` and `server-mac/Makefile`, in Phase 0 and Phase 1 | No Xcode project to maintain; matches how the server app is already built | [0014](decisions/0014-phase0-camera-harness.md), [0019](decisions/0019-camera-extension-in-the-server-app.md) |
| Reserve `Message.union` 100–119, pending upstream's maintainer | 200–219, decided in this fork; forwarding takes 200–204 | The fork owns its protocol; 100 is the obvious block for anyone else's additions, upstream Remote Display's included | [0017](decisions/0017-reserved-message-range-200.md) |
| `session_get_device_forward_state`, and a hot-plug event with the camera list | The state comes as a session event on every change; the camera list is read when the menu opens | The state changes in the io loop, and the engine reports io-loop state to the UI as events (voice call); a getter would need a shared copy plus polling | [0018](decisions/0018-devices-menu-state-and-ffi.md) |
| Option A: a driver "adapted from BlackHole" | BlackHole configured by its build constants, unmodified; fetched at a pinned commit for Phase 0 | Its constants already give the input-only layout; Phase 2 decides between vendoring and a pinned fetch | [0015](decisions/0015-virtual-mic-harness.md) |
| Capture the controller mic with Apple's voice processing; headphones if that isn't enough | The headphones hint; no voice processing | Measured: it didn't start in any of four ways, the system's defaults included, and blocked for minutes each time; it follows the system's defaults, not the menu's pick | [0026](decisions/0026-echo-headphones-not-voice-processing.md) |
| Remote Display Microphone "can't become a default device", so it never appears under Sound › Output | It can be the default input; it still never appears under Output | The flag also hid it from Sound › Input, so apps that use the default input couldn't have it; having no output streams and a hidden feeder already keep it off Output | [0031](decisions/0031-virtual-mic-can-be-the-default-input.md) |

## Change log

| Date | Change | Records |
|---|---|---|
| 2026-10-23 | Spec added (`4df72ed`) | [0001](decisions/0001-spec-first-gated-phases.md)–[0003](decisions/0003-cameraframe-message.md) |
| 2026-10-24 | Spec revised after the review in PR #16 (`6731a75`…`8d0fc62`); this folder added | [0004](decisions/0004-camera-encode-videotoolbox.md)–[0013](decisions/0013-virtual-mic-input-only-driver.md) |
| 2026-10-24 | Phase 0 camera harness in `docs/tests/camera-extension/` (issue #1): builds; gate tests wait for a signed build | [0014](decisions/0014-phase0-camera-harness.md) |
| 2026-10-24 | Phase 0 virtual-mic harness in `docs/tests/virtual-mic/` (issue #1) | [0015](decisions/0015-virtual-mic-harness.md) |
| 2026-10-24 | Mic gate tests run: both options carry the signal; Option A chosen; the coreaudiod restart is `killall`, since `launchctl kickstart` is refused under SIP | [0013](decisions/0013-virtual-mic-input-only-driver.md) accepted |
| 2026-10-24 | Camera codec path measured in `docs/tests/camera-extension/` (issue #2): encode, Annex B, decode, limits and fuzz all pass; low-latency hardware encoder chosen | [0016](decisions/0016-camera-encoder-and-decoder-contract.md); notes in [0004](decisions/0004-camera-encode-videotoolbox.md), [0005](decisions/0005-annex-b-wire-format.md) |
| 2026-10-26 | Phase 3 engine side (issue #4): host sound never falls back to an input device; `screencapturekit` on for the server binary only, which needs full Xcode to build; gate tests in `docs/tests/system-sound/` pass | [0008](decisions/0008-mic-path.md) Phase 3 results |
| 2026-10-26 | Host audio gate (issue #3): a controller's audio plays on the host only during an accepted call, independent of `disable_audio`; a Remote Display host drops it all until the mic forward exists | [0007](decisions/0007-host-audio-gate.md) implementation |
| 2026-10-26 | Owner's switch (issue #2): `--set-device-forward on\|off`, `device_forward` in the perms file, the Settings toggle; the perms file stays booleans-only, so forwarding status will need its own file | [0009](decisions/0009-owner-switch-cli-and-status-file.md) implementation |
| 2026-10-27 | Message range decided in the fork: Remote Display reserves `Message.union` 200–219, not 100–119 (issue #14 closed); the five forwarding messages added at 200–204 with tests (issue #2) | [0017](decisions/0017-reserved-message-range-200.md) supersedes [0002](decisions/0002-reserved-message-range.md) |
| 2026-10-27 | Controller camera capture and encode (issue #2): AVFoundation → the measured VideoToolbox encoder → Annex B; key frames on request, live bitrate, frames dropped only before encoding; Remote Display Camera never listed; the client gains the camera keys, including Continuity Camera's | [0004](decisions/0004-camera-encode-videotoolbox.md) implementation |
| 2026-10-27 | Controller camera sender (issue #2): request, frames only once accepted, `CameraControl`, stop on switch-off, refusal, 10 s without an answer or session end; a 3-frame queue served after queued input instead of a biased `select!` | [0006](decisions/0006-camera-channel-drop-before-encode.md) implementation |
| 2026-10-27 | Host request handling (issue #2): capabilities in the login response, answers with the owner's switch, sink status and format limits (`bad-format`), one sender per device, the accepted controller's frames to the sink, `DeviceStatus` on change, forwards end when the switch goes off | [0012](decisions/0012-devices-menu-and-device-status.md) host side, [0009](decisions/0009-owner-switch-cli-and-status-file.md) |
| 2026-10-27 | Host camera path (issue #2): the measured decoder and the sink code move into the engine, plus a letterbox to 1280×720; decoding runs on its own thread; the size limit applies in either orientation, so portrait cameras work; the camera's status comes from Remote Display Camera's sink | [0016](decisions/0016-camera-encoder-and-decoder-contract.md) in the engine |
| 2026-10-27 | Forwarding status (issue #2): the `--server` writes `remotedisplay-forwarding.json` (`{"camera": "<controller>"}`) every 2 s; the app badges its icon, names the sender in the menu and adds Camera and Microphone rows to Setup | [0009](decisions/0009-owner-switch-cli-and-status-file.md) status file |
| 2026-10-27 | Devices menu (issue #2): Camera, Microphone and Play the Mac's sound here in the client's toolbar; the forward's state reaches it as a session event; four FFI calls and a regenerated bridge; the Flutter toolchain added to `tools/README.md` | [0018](decisions/0018-devices-menu-state-and-ffi.md) |
| 2026-10-27 | Camera test pattern (issue #2): `--camera-test-pattern` lists a generated test card (bars, sweeping box, clock with milliseconds) as a camera; same encoder, no camera access; the Devices menu sends it without asking for camera access | Spec, Testing without a camera |
| 2026-10-28 | Camera extension packaging (issue #2): Remote Display Camera moves into `server-mac/CameraExtension/`; the Makefile bundles it only with both provisioning profiles and signs each binary with its own entitlements; the extension feeds only `remotedisplayd` from its own team; Setup's Camera row installs it and follows its state, and Settings removes it | [0019](decisions/0019-camera-extension-in-the-server-app.md), [0010](decisions/0010-entitlements-per-binary.md) implementation |
| 2026-10-28 | Camera lost mid-forward (issue #2): capture watches for the camera being unplugged and for runtime errors; the sender stops, tells the host `on: false` and the menu `camera-lost`; no fallback to another camera | [0020](decisions/0020-camera-lost-mid-forward.md) |
| 2026-10-28 | Host microphone path (issue #3): `rd_mic_sink` from the driver's hidden feeder; an accepted forward's audio goes to Remote Display Microphone through its own thread and a lock-free 40–100 ms jitter buffer, not `AudioHandler`; it takes precedence over a voice call's speakers | [0021](decisions/0021-microphone-forward-on-the-host.md) |
| 2026-10-29 | cpal vendored (issues #3, #4): rustdesk-org/cpal at the commit upstream pins, expanded at `libs/cpal` like hbb_common and followed by the sync scripts; its ScreenCaptureKit capture leaves out `remotedisplayd`'s own audio, so a forwarded microphone doesn't go back to its controller | [0022](decisions/0022-vendored-cpal-excludes-own-audio.md) |
| 2026-10-29 | Controller microphone (issue #3): each forward captures its own chosen input, not the voice call's process-wide one; Opus 48 kHz mono, 10 ms; ask, format then frames once accepted, the camera's stop rules; macOS microphone access for the menu; voice processing still to measure | [0023](decisions/0023-controller-microphone-capture.md) |
| 2026-10-29 | Devices menu's Microphone row (issue #3): switch, picker of the controller's inputs (`main_list_microphones`, without Remote Display Microphone), macOS access, a headphones hint while the Mac's sound also plays, disabled during a voice call; lists read when the menu opens, no hot-plug event | [0024](decisions/0024-devices-menu-microphone-row.md) |
| 2026-10-29 | Controller microphone on real devices (issue #3): `docs/tests/mic-capture/` runs the capture and sender tests from their own bundle; a USB microphone sends 100 frames a second and a tone is heard. Fixed: a 100 Hz buzz on 16 kHz inputs (each 10 ms now resampled with the next one's first sample), the vendored cpal reads buffer sizes from the device as upstream cpal does (the list no longer waits on the microphone prompt; output-only speakers have configs), and the default input is looked up by name so its going away is reported | [0025](decisions/0025-cpal-buffer-range-from-the-device.md) |
| 2026-10-29 | Echo (issue #3): Apple's voice processing measured with `rd-voice-probe`; it didn't start in any of four ways and blocked for minutes, so the headphones hint is v1's answer | [0026](decisions/0026-echo-headphones-not-voice-processing.md) |
| 2026-10-29 | Microphone driver in the server app (issue #3): BlackHole v0.7.2 vendored unmodified in `server-mac/AudioDriver/` and built by the Makefile with the harness's constants; bundled in every build, signed on its own; Setup's Microphone row installs or updates it and *Remove Camera and Microphone* deletes it, with one admin prompt each (upstream RustDesk's AppleScript way); a mic badge and *Microphone from …* line | [0027](decisions/0027-microphone-driver-in-the-server-app.md) |
| 2026-10-29 | Host sound status (issue #4): the login response's `rd_host_sound` says "ready" or "unavailable" (ScreenCaptureKit only with Screen Recording, never the microphone); *Play the Mac's sound here* is off and says why when it's unavailable | [0028](decisions/0028-host-sound-status.md) |
| 2026-10-29 | Speaker-path jitter buffer (issue #4): the jitter buffer moves to `src/client/jitter.rs`, shared by the host's microphone path and `AudioHandler`, which now plays received audio, such as a host's sound, through it (40–100 ms, silence when dry, no sleep in the callback); upstream's 3 s `AudioBuffer` goes | [0029](decisions/0029-speaker-path-jitter-buffer.md) |
| 2026-10-30 | Engine on RustDesk 1.5.1 (issue #26): the sync scripts fetch RustDesk by URL and follow `message.proto` into the new `base` crate; 18 files merged by hand; the speaker path keeps upstream's new playback with the spec's 40–100 ms limits on top; the forwards' feeds sit in a `Mutex` so the connection is `Sync`; 304 engine tests and 45 client tests pass, the server, client library and macOS app build | [0030](decisions/0030-engine-rustdesk-1-5-1.md) |
| 2026-10-30 | Tests that need a person (issues #3, #4): the system-sound gate passes on 1.5.1; the first live session, with a second Mac as host (`docs/tests/live-session/`): the driver installed and removed from the app, the host's sound heard cleanly, a controller's microphone in Remote Display Microphone with no echo back. Found: the device isn't in Sound › Input, and without Screen Recording the sound switch can't be reached | [0027](decisions/0027-microphone-driver-in-the-server-app.md), [0028](decisions/0028-host-sound-status.md), [0030](decisions/0030-engine-rustdesk-1-5-1.md) results |
| 2026-10-30 | Remote Display Microphone can be the default input (issue #3): the driver is built with `kCanBeDefaultDevice=true`, so Sound › Input lists it; no output streams and a hidden feeder keep it off Output; driver build 2, so Setup offers *Update…*; `make default-check` checks an installed driver | [0031](decisions/0031-virtual-mic-can-be-the-default-input.md) |
| 2026-10-30 | Camera extension's source stream (issue #2): frames decoded by VideoToolbox carry colour tags, and CoreMedia refused to wrap them with the stream's advertised format, so no controller's frame would have reached an app; each frame now gets a format description made from it (`server-mac/CameraExtension/SourceFormat.swift`), checked by `make format-test` in `docs/tests/camera-extension/` | — |
| 2026-11-14 | Camera session set up (issue #2): a paid team's Apple Development certificate, two App IDs, the Mac mini as a device and two profiles; the signed build bundles Remote Display Camera and verifies. A review of the session kit (`docs/tests/live-session/harness/`) found `rd-clap` could mispair claps and take a Bluetooth reference, and the clean-up scripts trusted a stale `before.txt`; fixed, with self-tests for the pairing | — |
| 2026-11-14 | Camera extension updates (issue #2): the app never asked macOS to replace an installed extension, so an app update would have kept the old one; a state check that finds another version than the bundled one now submits the activation request, once per launch; a failed request goes back to the state before it | [0032](decisions/0032-app-update-replaces-the-camera-extension.md); notes in [0019](decisions/0019-camera-extension-in-the-server-app.md) |
| 2026-11-14 | Host camera (issue #2): a key frame request that the 500 ms limit held back was forgotten, and the decode thread skips to the next key frame without asking again, so the picture could freeze until the controller's next 2-second key frame; the request now stays owed until it's sent or a key frame arrives | [0016](decisions/0016-camera-encoder-and-decoder-contract.md) in the engine |
| 2026-11-15 | Microphone driver install (issue #3): root copied the driver from the app's bundle, which the user can write, without checking it; it now copies to a root-only folder, refuses links, verifies the signature against the driver's identifier and the app's team, and only then replaces the installed driver | [0027](decisions/0027-microphone-driver-in-the-server-app.md) |
| 2026-11-15 | Host camera, when a forward stops (issue #2): a new camera that's refused as `bad-format` ends the forward it replaced, where the feed and the sender slot stayed held; the sender slot is freed before the decode thread is waited for; units still queued aren't decoded after the stop; and no frame reaches the camera once the owner's switch is off, where up to a second's worth did | [0009](decisions/0009-owner-switch-cli-and-status-file.md), [0016](decisions/0016-camera-encoder-and-decoder-contract.md) in the engine |
| 2026-11-15 | Controller camera sender (issue #2): on a slow link the queue overflowed before the 150 ms rule could skip frames, so frames were dropped after encoding; skipping now also starts when the queue is one short of full and lasts until it drains. A camera change whose new camera fails to start now tells the host the old forward ended. Key frames 5–10× a P frame still overflow the queue in a model; to be measured live | [0006](decisions/0006-camera-channel-drop-before-encode.md) note |
| 2026-11-16 | Review fixes for the camera, the microphone and the driver install (issues #2, #3): a new microphone that fails to start tells the host the old forward ended, as the camera does; the host frees the camera only once the old feed has closed the sink, so that close can't stop another controller's new stream; a key frame stays owed until one shows, so a request the controller ignored is asked again every 500 ms; the app reads its team at launch, not when Install is first clicked; and root installs the driver under `umask 022`, owned by `root:wheel`, writable by no one else | [0027](decisions/0027-microphone-driver-in-the-server-app.md); [0016](decisions/0016-camera-encoder-and-decoder-contract.md) in the engine |
| 2026-11-16 | Review fixes for the menu-bar badge and a camera format change (issues #2, #3): a `MenuBarExtra` label shows only its first image, so the camera and microphone badges never appeared; the app now draws the icon and its badges into one template image (`server-mac/Sources/RemoteDisplayServer/MenuBarIcon.swift`), and the icon without a badge is drawn as before. Another app changing the controller's camera format mid-forward left every frame dropped as mismatched and the host's picture frozen; the first mismatched frame now ends the forward as a lost camera (`camera-lost`), reported once | [0020](decisions/0020-camera-lost-mid-forward.md) |
| 2026-11-16 | Decision 0016 corrected (review of PR #20): the encoder comparison wasn't at equal actual bitrate (438 against 268 kbit/s on the test card, both under the 2 Mbit/s target), so "better pictures at the same bitrate" wasn't shown; the choice of `h264.rtvc` stands on low-latency rate control, key frames on demand and live bitrate changes, and an equal-bitrate comparison on real content is for the live session | [0016](decisions/0016-camera-encoder-and-decoder-contract.md) |
| 2026-11-17 | Controller camera format (issue #2, review of PR #27): the frame rate range was scored by `MIN(fps, max)`, so every range that reached the requested rate tied and the first listed won; a camera listing 60 fps before 30 fps ran at 60 for the default 30, at the bitrate meant for 30. A range that contains the rate now wins, then the nearest rate below it, then the nearest above; nothing above the host's 60 fps is chosen (`MacCameraPickRate`, tested in `macos_camera_capture.rs`) | [0004](decisions/0004-camera-encode-videotoolbox.md) |
| 2026-11-20 | Host camera and microphone (issues #2, #3): a sink that's installed but doesn't start, for example because the camera extension refuses the feeder, now gets `sink-failed`, which the controller shows as *This Mac couldn't start Remote Display Camera*; it said `not-installed` (camera session, 2026-11-19) | [0012](decisions/0012-devices-menu-and-device-status.md) |
| 2026-11-20 | Who feeds the camera (issues #2, #7): in the camera session the extension refused `remotedisplayd`, because CoreMediaIO reports every sink client's signing identifier as `unknown` and the sandbox refuses the lookup by pid; the extension now checks the client's program on disk when the lookup is refused (version 20, not yet installed). The options, and why the engine missed a camera added after it started using CoreMediaIO, are in 0033 (proposed) | [0033](decisions/0033-who-may-feed-the-camera.md); notes in [0019](decisions/0019-camera-extension-in-the-server-app.md) |
| 2026-11-20 | One camera feeder at a time (issue #2; decision 0033's option 2, for testing): the extension accepts any feeder CoreMediaIO doesn't name as another program, keeps the sink for it until it stops, disconnects or exits, and publishes its pid as the device property `4cc_feed_glob_0000`; the server app's Camera row and menu name a feeder that isn't the engine; the spec's security table records the remaining risk | [0033](decisions/0033-who-may-feed-the-camera.md) |
| 2026-11-20 | The Devices menu names the host (issues #2, #3, #4): its reasons said *This Mac*, which on the controller sounded like the controller itself; they now use the first label of the hostname the host reports (*Mac-mini hasn't turned on camera sharing*), or *the computer you're controlling* when it reports none | [0012](decisions/0012-devices-menu-and-device-status.md); notes in [0028](decisions/0028-host-sound-status.md) |
| 2026-11-21 | A new camera restarts the engine (issue #2; decision 0033 accepted): after an extension update the running engine, Photo Booth and Safari didn't get the new device, even with camera access (option B, dropped), so the app restarts the engine 3 s after macOS replaces the extension or an admin allows it; after an update Setup's Camera row and the menu say to reopen apps that use Remote Display Camera until OK. Option 2 (one feeder at a time) is chosen; option 1 can't read the feeder's file | [0033](decisions/0033-who-may-feed-the-camera.md); notes in [0032](decisions/0032-app-update-replaces-the-camera-extension.md) |
| 2026-11-21 | Devices menu, from the UX audit (issues #2, #3, #70): the menu closes when tapped, so a status line over the session now says when a camera or microphone forward turns on (once a session with the device to choose in the call on the host), is refused or stops, or the host's status changes under it, gives the echo hint once a session, and after a dropped connection says the forward turned off; the host's reasons say where to fix it (*Turn on camera sharing in Remote Display Server's Settings on Mac-mini*); picking a camera or microphone while it's off keeps the menu open; macOS's microphone prompt says what it's for, and the connect sheet where the password comes from | [0018](decisions/0018-devices-menu-state-and-ffi.md), [0012](decisions/0012-devices-menu-and-device-status.md); notes in [0020](decisions/0020-camera-lost-mid-forward.md), [0023](decisions/0023-controller-microphone-capture.md), [0024](decisions/0024-devices-menu-microphone-row.md), [0026](decisions/0026-echo-headphones-not-voice-processing.md) |
| 2026-11-22 | Host screen and control status, the host's half (UX audit of 2026-11-21, item 1): without Screen Recording the controller sat on *Connected, waiting for image…* as if the network were slow, and without Accessibility its clicks and keys were dropped, with nothing to say why. A Mac host's login response now carries `rd_host_screen` and `rd_host_control`, "ready" or "unavailable", from the engine's checks that don't prompt (`connection/host_setup.rs`; the mapping is unit-tested, and which check feeds which key was seen at the Macs on 2026-11-23, with the controller's side from #78); a host without them changes nothing. The controller's side comes later | [0028](decisions/0028-host-sound-status.md) note |
| 2026-11-22 | Host screen and control status, the controller's half (UX audit of 2026-11-21, item 1): when a Mac host's login response says `rd_host_screen` is "unavailable", a box takes the place of *Connected, waiting for image…* with *Mac-mini can't share its screen*, *Turn on Screen Recording for Remote Display Server on mac-mini* and Disconnect; when `rd_host_control` is "unavailable", the status line says *Clicks and keys won't reach mac-mini · turn on Accessibility for Remote Display Server there* once a session, when the picture shows; a host without the keys (before #77) changes nothing; the texts, the keys' parsing and the once-a-session line are unit-tested in `client/test/devices_test.dart`, and the box swap was seen at the Macs on 2026-11-23 | [0018](decisions/0018-devices-menu-state-and-ffi.md), [0012](decisions/0012-devices-menu-and-device-status.md) |
| 2026-11-22 | Controller, from the UX audit of 2026-11-21 (items 3 and 5): a small badge beside the session pill shows while the camera or the microphone is sent, a green camera and an orange microphone as macOS's own indicators, at full opacity while the pill is dimmed or collapsed, with *Sending your camera and microphone to Mac-mini* as its tooltip; on macOS 15 and later the home asks the Runner whether System Settings › Privacy & Security › Local Network lets the app on the local network (the server app's Bonjour probe, over a new `remotedisplay/localnetwork` channel) and, when it doesn't, says *Remote Display isn't allowed on your local network yet, so it can't find your computers* with Open Settings, or a muted line when some computers show, and asks again every 20 s while not allowed (macOS's own prompt still waiting reads the same); coming back to the front asks only when that could change what the home shows; iOS isn't covered yet; the Manual connection card's password field gets the connect sheet's hint; unit-tested in `client/test/devices_test.dart` and `client/test/machines_test.dart` | [0018](decisions/0018-devices-menu-state-and-ffi.md); notes in [0024](decisions/0024-devices-menu-microphone-row.md) |
| 2026-11-22 | Active sessions by name (UX audit, 2026-11-21): the `--server` writes `remotedisplay-sessions.json` (`{"192.168.1.245:37911": "<controller>"}`) every 2 s, an entry per logged-in connection that goes with the connection; the app's Active sessions shows each controller's name over its address and the menu says *Alex is connected*; lsof stays the list, and the app writes plain and link-local IPv6 peers as the engine does | [0009](decisions/0009-owner-switch-cli-and-status-file.md) sessions file |
| 2026-11-23 | Where the engine lives: Launch Services counts `remotedisplayd` in `Contents/MacOS` as the app, so opening the app did nothing while the engine ran alone. Moving it to `Contents/Helpers` (accepted 2026-11-21) lost the shared Accessibility grant at the Macs: from there `tccd` keys the engine by its path. So it stays in `Contents/MacOS` and handles the reopen itself (the app opened while the engine runs): it starts the app, or asks a running app to show its window. The LaunchAgent names the app in `AssociatedBundleIdentifiers` | [0034](decisions/0034-engine-opens-the-app.md) |
| 2026-11-28 | The fork's own version (issue #93): the fork inherited the original's `v1.0.16` tag, so its first release is 1.0.16-paq.1 (build 18). Apple's bundle versions, which take only numbers, get 1.0.16.1 (Windows' file version is 1.0.16.18); both apps show 1.0.16-paq.1, and their update checks compare the fork's release number as a fourth number | [0035](decisions/0035-fork-version-numbers.md) |
