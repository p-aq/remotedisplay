# 0018. The Devices menu hears the forward's state as a session event

- **Status:** Accepted, 2026-10-27 (issue #2)
- **Original design:** Departs from the spec's FFI list, which had a
  `session_get_device_forward_state` getter and device-list events. Follows the engine's
  voice-call pattern for session state and the client's pattern of owning its toolbar,
  with one more listed hook in the engine's Dart code.

## Context

The spec lists these FFI calls for the menu: `session_set_device_forward`,
`session_get_device_forward_state` (including the host's latest status),
`list_cameras` / `list_microphones` with a hot-plug event, and
`get_capture_permission` / `request_capture_permission`.

The forward's state lives in the session's io loop (`DeviceForward`, decision 0006),
and it changes there: on the host's answer, `CameraControl`, `DeviceStatus`, a
10-second timeout, the end of the connection. The engine already reports io-loop state
to the UI one way: an `InvokeUiSession` method that Flutter's handler turns into a
session event (`on_voice_call_started`, `on_voice_call_closed`, …). A getter would need
a second copy of the state shared between the io loop and the FFI thread, plus polling
or an event anyway to update an open menu and the toolbar button.

Session events reach Dart only through the fixed `if … else if` chain in
`FfiModel.startEventListener`; unknown names are dropped. The client can't add a branch
from outside.

## Decision

- **State as an event.** `DeviceForward` builds its state as JSON,
  `{"camera": {"forward", "device", "reason", "host"}}`: off, asking or on; the camera
  being sent; why it stopped by itself (the host's reason, `no-answer`,
  `camera-failed`); and the host's status from its latest `DeviceStatus`. On every
  change, and when the io loop ends (off, host status cleared), it calls the new
  `InvokeUiSession::on_device_forward`. Its default body does nothing, like
  `update_empty_dirs`, so the Sciter UI is untouched; Flutter's handler pushes it as the
  `rd_device_forward` session event.
- **One Dart hook** (`HOOKS.md` #3): `FfiModel.deviceForward`, an observable string,
  and a branch that stores the event in it. The client parses it.
- **No getter.** The menu reads `FfiModel.deviceForward`; before the first event the
  forward is off and the host's status comes from `rd_camera_sink` / `rd_mic_sink` in
  the login response, which Dart already has in `pi.platformAdditions`.
- **Calls.** `session_set_device_forward(session_id, kind, on, device)`,
  `main_list_cameras()` (JSON, synchronous), `main_get_capture_permission(kind)`
  (synchronous) and `main_request_capture_permission(kind)` (waits for macOS's
  prompt). Their logic is in `device_forward::ui`; `flutter_ffi.rs` only calls it.
  `main_` follows the engine's naming for calls not tied to a session.
- **The camera list is read each time the menu opens.** No hot-plug event yet.
- **The microphone** reports `unsupported` until Phase 2; its row shows the host's
  reason, or that it isn't available yet.

## Consequences

- One engine Dart hook more (`model.dart`), small and backward-compatible: the engine's
  own app never receives the event.
- Mid-session changes reach the menu and the toolbar button without polling, including a
  connection that drops: the forward shows off and the host's status falls back to the
  new login response.
  **Since 2026-11-21** a short status line over the session shows them too, since the
  menu closes when tapped (`ForwardNotices` in `devices.dart`): on, the first time in a
  session with the device to choose in the call on the host; refused or stopped, with
  the menu's reason; the host's status changing under a forward. A dropped connection
  arrives like a switch-off, off without a reason. The toolbar tells the two apart by
  its own switch-offs and, once a picture comes from a newer connection
  (`FfiModel.peerInfoEpoch`), says *"The connection dropped, so the camera turned off"*
  (issue #70). A switch-off from another window of the same session reads as a drop
  there.
  **Since 2026-12-04** the same failure to start twice in a row is said both times
  (issue #85). The engine reports only changes, and a camera or microphone that
  doesn't start on the controller never asks the host, so the second
  `camera-failed` left the state as it was and the line said nothing. Before turning
  on a forward that stopped with a reason, the toolbar switches it off, which in the
  engine only clears the reason and reports it; the try's result is then a change.
  Each tap from the toolbar counts as a new try for the line's memory, as asking does.
- **Since 2026-11-22** the session also shows what a Mac host's login response says
  about its screen and control, `rd_host_screen` and `rd_host_control` (PR #77,
  decision 0012). Without Screen Recording, the toolbar takes the engine's *Connected,
  waiting for image...* box off as soon as it shows and puts its own in its place,
  through the same dialog manager: *"Mac-mini can't share its screen"*, *"Turn on
  Screen Recording for Remote Display Server on Mac-mini"* and Disconnect. It watches
  the engine's dialog count (`visibleDialogCount`) and acts after the engine's show,
  which counts the box before putting it on screen. A picture, a reconnection or
  another box dismisses it as it would the waiting box. Its Disconnect is the
  toolbar's. (The waiting box's only button, Cancel, calls `closeConnection()`, which
  needed a tab controller the desktop session window doesn't register; since #82 it
  closes the window too, HOOKS.md #5.) The keys come from the `peer_info` event the engine keeps
  (`cachedPeerData.peerInfo`): `pi.platformAdditions` can still hold the last
  connection's when the box shows. Without Accessibility, the status line says once a
  session, when the picture shows, *"Clicks and keys won't reach Mac-mini · turn on
  Accessibility for Remote Display Server there"*, under its own key beside the
  forward lines. A host without the keys changes nothing (UX audit of 2026-11-21,
  item 1).
- **Since 2026-11-22** a small badge beside the pill shows while the camera or the
  microphone goes to the host, asking included: a green camera, an orange microphone,
  macOS's own colours for them. The Devices button's fill was the only sign, and on a
  Mac the pill dims to 35% while the pointer is elsewhere, and drops the button when
  collapsed. The badge sits outside the pill's fade, so it keeps full opacity in both
  cases and on touch devices. Its tooltip says what goes where, *"Sending your camera
  and microphone to Mac-mini"* (`sendingTooltip` in `devices.dart`; UX audit of
  2026-11-21, item 3).
- **#97:** the first time, macOS's camera or microphone prompt froze the session window.
  A prompt takes the app's focus without covering the window. The window's own Flutter
  engine had taken the app for hidden from the start, so it reported `hidden`, and
  Flutter stopped drawing the window from then on: the menu stayed on screen as it was
  before the tap, although the camera came on. `syncAppState` in the client's
  `MainFlutterWindow.swift` now tells each new window's engine the app's real state. A
  stand-in dialog no longer freezes a second window
  ([test](../../tests/window-lifecycle/README.md)); the real prompt in a session is
  still to try at the Macs.
- A camera plugged in while the menu is open shows up the next time it opens. Unplugging
  the camera being sent isn't handled yet: capture doesn't watch for
  `AVCaptureDeviceWasDisconnectedNotification`, so the forward isn't told, and the case
  hasn't been tested. Left for the hot-plug work, with the microphone list in Phase 2.
- The Dart side of the bridge must be generated with a libclang that matches the SDK
  (Xcode's, as `env.sh` selects Xcode's SDK); the Command Line Tools' libclang can't
  parse the newer SDK's headers and ffigen then types `int32_t` lists as `Int`, which
  doesn't compile. `tools/README.md` has the command.
