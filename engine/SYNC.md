# engine — the engine and how it syncs with upstream

`engine/rustdesk/` is a **snapshot** of [rustdesk/rustdesk](https://github.com/rustdesk/rustdesk)
(the upstream commit in [`BASELINE`](BASELINE)) plus **our changes** applied on top. There
is no fork branch and no submodule: the model is *pristine snapshot → re-apply our diff*.

`BASELINE` holds the snapshot's **full commit SHA**, then a note saying what it is (the
tag it was taken at). The scripts read only the SHA. A tag name is never the baseline:
tags move. Upstream's 1.5.1 tag moved 11 commits on after our 1.5.1 snapshot was taken
(`e1ca097` → `23e5bb4`), so a script that looked the name up would have diffed our
changes against the wrong tree and re-applied the reverse of those 11 commits as if
they were ours ([decision 0043](../docs/architecture/decisions/0043-engine-rustdesk-1-5-5.md)).
When you name a tag to `check.sh` or `update.sh`, it is resolved to the commit it points
to now **in RustDesk's repo** (`git ls-remote`, never a local tag, which can be stale),
and that SHA is what `update.sh` writes. Upstream commits are fetched by SHA and pinned
under `refs/upstream/<sha>`, as hbb_common's and cpal's are.

## Commands

```sh
bash engine/check.sh            # is there a newer upstream release than BASELINE?
bash engine/check.sh 1.5.5      # dry-run: would our diff re-apply cleanly on 1.5.5? (touches nothing)
bash engine/check.sh <full-sha> # the same for an upstream commit
bash engine/diff.sh --stat      # audit WHAT is ours (full diff vs upstream)
bash engine/diff.sh > ours.patch  # export; re-apply with git apply --directory=engine/rustdesk
bash engine/update.sh 1.5.5     # update the engine to a new tag (BASELINE gets its SHA)
```

`check.sh` with no argument lists release tags with a higher version than the
baseline's (the root `Cargo.toml`'s), and also a tag with the same version on another
commit, such as the final 1.5.1 tag after our earlier 1.5.1 snapshot.

`update.sh`: (1) extracts our complete diff against the baseline, (2) commits the
pristine snapshot of the new commit (`git read-tree`: exact blobs and modes, which matters
on Windows), (3) re-applies our diff with a 3-way merge in the index — where upstream
touched the same lines, conflicts are left marked — and (4) updates `BASELINE` and
records the run in the table below. You make the final commit after reviewing and
building. `check.sh <tag>` runs steps 1–3 in a temporary index, so you can see the
conflicts before touching anything.

When upstream moves a file our diff changes, as 1.5.0 moved `message.proto` from
`libs/hbb_common` to `libs/base`, add the move to `UPSTREAM_MOVES` in `lib.sh`:
`follow_moves` points our patch at the new place before it's applied, in `check.sh` and
`update.sh` alike ([decision 0030](../docs/architecture/decisions/0030-engine-rustdesk-1-5-1.md)).
With conflicts, `update.sh` writes what applied cleanly to the working tree as well;
materialize each conflicted file's markers with `git checkout -m -- <file>`.

Self-test of the mechanism: updating to the SAME baseline must rebuild `engine/rustdesk/`
identically (diff 0), with nothing left untracked. Run it in a clean clone without the
upstream objects (`--no-local`: a plain local clone copies every object, so nothing would be
fetched), so the fetches by SHA are tested too:
`git clone --no-local --no-tags --single-branch . /tmp/x && cd /tmp/x && bash engine/update.sh $(awk '{print $1; exit}' engine/BASELINE)`,
then `git diff --cached --quiet <original HEAD> -- engine/rustdesk` and
`git status --short engine/rustdesk` (empty). `bash engine/check.sh` there tests the tag
lookup in RustDesk's repository.

### `libs/hbb_common` (a submodule upstream, vendored here)

Upstream ships `libs/hbb_common` as a submodule of
[rustdesk/hbb_common](https://github.com/rustdesk/hbb_common). Here it is expanded into
the tree and `.gitmodules` is deliberately dropped. Its baseline is **never written by
hand**: it is the commit the baseline's gitlink points to (`git ls-tree <sha> libs/hbb_common`),
and `engine/lib.sh` fetches it by SHA from the hbb_common repo (pinned under
`refs/hbb_common/<sha>`). `diff.sh` diffs hbb_common against that commit (with the
`libs/hbb_common/` path prefix, so the patch stays a single file) and `update.sh`
expands the NEW commit's hbb_common in place of the gitlink before re-applying our changes.
Without this, an update would leave our old hbb_common underneath a new engine.

### `libs/cpal` (a git dependency upstream, vendored here)

Upstream's `Cargo.toml` takes cpal from the `osx-screencapturekit` branch of
[rustdesk-org/cpal](https://github.com/rustdesk-org/cpal), and its `Cargo.lock` pins the
commit. Here that commit is expanded at `libs/cpal` and `Cargo.toml` takes cpal from it,
so our changes to cpal can be carried
([decision 0022](../docs/architecture/decisions/0022-vendored-cpal-excludes-own-audio.md),
[decision 0025](../docs/architecture/decisions/0025-cpal-buffer-range-from-the-device.md)).
It works as hbb_common does. Its baseline is **never written by hand**: it is the commit
the baseline's `Cargo.lock` pins (`cpal_commit_of`), fetched by SHA and pinned under
`refs/cpal/<sha>`. `diff.sh` and `check.sh` diff `libs/cpal` against it, and `update.sh`
expands the new commit's cpal there before re-applying our changes. `libs/cpal` is in the
workspace's `exclude`, so its dev-dependencies stay out of `Cargo.lock`.

### Files upstream force-adds against its own `.gitignore`

Upstream's `.gitignore` ignores `*png`/`*svg` (and `.vscode`), yet upstream tracks them
anyway (the icons in `res/`, the SVGs in `flutter/assets`, Android/iOS mipmaps,
`fastlane/`). When vendoring they must be added with `git add -f`; if they are missing, a
fresh clone does not build (`src/tray.rs` does `include_bytes!` on
`res/mac-tray-dark-x2.png`) and the engine's widgets cannot find their SVGs. The
generated bridge (`src/bridge_generated*.rs`, `flutter/lib/generated_bridge*.dart`) is
NOT committed, as upstream: generate it with `flutter_rust_bridge_codegen` 1.80.1 (see
`tools/README.md`).

## What is ours (delta summary)

`bash engine/diff.sh --stat` as of 2026-12-26: **92 files (+16,786/−302) on top of upstream
1.5.5** (`c8fcee5`), plus 4 files of `libs/hbb_common` (+642/−16) on top of hbb_common@4aa4ed2
and 2 of `libs/cpal` (+35/−17) on top of cpal@3361bd6: 98 files. Deleting `.gitmodules`, one
of the 92 (and the hbb_common gitlink, which `diff.sh` doesn't show), is the vendoring
itself. Before the 1.5.5 sync the same diff against 1.5.1~11 was 85 files; the one more at
the sync was `src/ipc/auth.rs`, and decision 0043 accounts for each line that differs
between the two. Decision 0044 added `src/platform/macos_code_identity.mm`,
`src/platform/macos_identity.rs`, `src/ui_cm_interface.rs`, `src/whiteboard/server.rs` and
`libs/hbb_common/src/config/secret_store.rs`. Decision 0045 added `src/log_files.rs` and
`libs/hbb_common/src/lib.rs` (86 and 3 files before it), decision 0046
`src/controller_settings.rs`; decision 0047 added none; decision 0048 `src/host_2fa.rs`,
`src/trusted_devices/config.rs`, `src/trusted_devices/host.rs` and
`src/server/connection/trusted_devices.rs` (88 before it). The table below covers every file.

| Area | What |
|---|---|
| `src/host_key.rs`, `libs/hbb_common/src/config.rs` (`PeerConfig.host_key`), `libs/hbb_common/src/tcp.rs`, `libs/base/protos/message.proto` (`SignedId.direct_pk`), `src/client.rs`, `src/client/io_loop.rs`, `src/port_forward.rs`, `src/server.rs`, `src/server/connection.rs`, `src/rendezvous_mediator.rs`, `src/ui_interface.rs`, `src/flutter_ffi.rs`, `src/core_main.rs`, `flutter/lib/common.dart`, `flutter/lib/models/model.dart`, `flutter/lib/models/peer_model.dart` | encrypted, host-authenticated direct sessions: the handshake, the host key pinned per address, the login proof bound to the key, the 32-byte challenge, a global login-failure cap, no `SO_REUSEPORT`, and a saved password lent between addresses (`rd-copy-password-from`) only when both have the same pinned key (`HOOKS.md` E19, decision 0041) |
| `src/host_policy.rs`, `src/platform/macos_owner_auth.mm`, `build.rs`, `src/core_main.rs`, `src/server.rs`, `src/server/connection.rs`, `src/lan.rs`, `src/auth_2fa.rs`, `src/rendezvous_mediator.rs` | the host's policy: serverless and password-only keys held while it runs, powers the controller never offers off by default (terminal, file transfer, tunnel, restart, block input, printer, recording, viewing the host's camera), `access-mode = view` honoured, whitelist entries trimmed (upstream's own parser since 1.5.5), the trimmed and rate-limited discovery reply, the lock after the last session, `caffeinate` after login, Telegram refused while serverless; `--set-lan-password` needs the current password or `--forgot` with macOS's owner check, `--set-host-option`, `--host-options` (`HOOKS.md` E20, decision 0042) |
| `src/ipc/auth.rs`, `src/ipc.rs`, `src/host_policy.rs`, `src/core_main.rs` | the host build checks a same-user peer's executable on the main IPC socket, which upstream's #17235 does only when `is_installed()`, never true for this fork's apps, and upstream's waits for that check follow it; the settings commands say when the running engine refuses them (`HOOKS.md` E21, decision 0043) |
| `libs/hbb_common/src/config.rs` | serverless defaults: `RENDEZVOUS_SERVERS = ["127.0.0.1"]` and a blank `RS_PUB_KEY` (no RustDesk server, nor its key), `is_serverless_lan()` (every configured rendezvous server is loopback), which `src/common.rs`, `src/hbbs_http/sync.rs`, `libs/scrap/src/common/codec.rs` and others ask; `ORG` empty, so the settings are in `~/Library/Preferences/RemoteDisplayMC` (`HOOKS.md` E22) |
| `src/common.rs`, `src/hbbs_http/sync.rs`, `src/rendezvous_mediator.rs` | nothing goes to a server in serverless mode: no NAT test, no heartbeat or sysinfo (the lazy sender is also started by incoming connections), no software-update check, no audit; the host name is macOS's `LocalHostName`, not the network-dependent kernel host name (`HOOKS.md` E22) |
| `src/platform/macos_code_identity.mm`, `src/platform/macos_identity.rs`, `build.rs`, `src/platform/mod.rs`, `src/ipc/auth.rs`, `src/ipc.rs`, `src/ui_cm_interface.rs`, `src/whiteboard/server.rs`, `src/server.rs`, `src/host_policy.rs`, `src/core_main.rs`, `libs/hbb_common/src/config.rs`, `libs/hbb_common/src/config/secret_store.rs` | same-user hardening on macOS: IPC peers and listeners checked by audit token and code signature on every socket (`""`, `_cm`, `_whiteboard`, `_url`), the IPC folder in the per-user temporary folder and checked for its owner, no hash, salt or temporary password over IPC, password and setting changes through `host_policy` with the owner's check for anything that weakens the host, the host's password hash and the controller's saved passwords in the Keychain (`HOOKS.md` E25, decision 0044) |
| `src/core_main.rs` | the engine's own command-line additions: `--cm-no-ui`, `REMOTEDISPLAY_NO_SERVER` for clients, `--camera-test-pattern`, `--set-device-forward`, `--set-lan-password`, `--set-host-option`, `--host-options`, `--host-key-fingerprint`, the status files (`rdmc-perms.json`, `rdmc-forwarding.json`, `rdmc-sessions.json`), and two test commands: `--check-perms` (Accessibility and Screen Recording, checked in a fresh process, as JSON, for the server app) and `--test-inject` (moves the pointer to 400,400 and prints where it was; nothing else) (`HOOKS.md` E23) |
| `src/server/connection.rs`, `src/client/io_loop.rs`, `src/flutter.rs`, `src/ui_session_interface.rs` | video recovery: the host accepts one refresh per display every 1.5 s (`REFRESH_LIMITER`, which keeps only the last 1.5 s and at most 32 displays and ignores display numbers the host doesn't have, decision 0047; requests every 0.2 s kept a hardware encoder from ever sending a frame); the controller asks for a refresh when a display's queue overflows, at most every few seconds (`last_overflow_refresh`), and counts frames the renderer refused for their size, so a decoder stuck on an old size is restarted (`HOOKS.md` E24) |
| `src/server/connection.rs` (resolution changes), `src/platform/macos.rs` / `macos.mm` (`display_is_virtual`, `change_resolution_nearest`) | on a Mac host a controller can resize only a virtual display, to the mode nearest its window; physical displays are never resized from remote, and the size cached in the controller's peer config is never applied (it is keyed by display index) (`HOOKS.md` E24) |
| `libs/scrap/src/common/hwcodec.rs`, `libs/scrap/src/common/codec.rs` | FFmpeg's software HEVC decoder runs on one thread (its slice threads deadlocked on the VideoToolbox encoder's WPP entry points); in serverless mode the Auto codec is VP9, not AV1, and the codec check's result is also stored in the config folder (`src/ipc.rs`) (`HOOKS.md` E24) |
| `src/server/connection.rs` (chat), `src/ipc.rs` (virtual monitor) | chat messages from a controller are ignored; the menu-bar app can switch the host's virtual monitor over IPC |
| `res/vcpkg/libvpx/portfile.cmake` | libvpx's port passes the triplet's flags (`-ffile-prefix-map`) on macOS (decision 0040) |
| `src/lib.rs` | the fork's modules declared (`host_key`, `host_policy`, `log_files`, `controller_settings`, `host_2fa`) |
| `src/host_2fa.rs`, `src/auth_2fa.rs`, `src/server/connection.rs`, `src/trusted_devices/config.rs`, `src/trusted_devices/host.rs`, `src/server/connection/trusted_devices.rs`, `src/host_policy.rs`, `src/core_main.rs`, `libs/hbb_common/src/config/secret_store.rs`, `src/platform/macos_identity.rs` | two-factor login on the Mac host: the key in the login Keychain, the `--two-factor` set-up through the running engine, each code once, failing closed where it was on; trusted devices with the host-key-bound proof and the Keychain password (`HOOKS.md` E28, decision 0048) |
| `src/controller_settings.rs`, `src/client.rs`, `src/flutter.rs`, `src/lan.rs`, `flutter/lib/common.dart` | the controller's Settings and links: the network scan's switch and its lighter default (own /24 on a /22 or /23, 32 connections), the session's clipboard state (from the setting, kept over peer-file reloads), a command-line password that leaves the saved one alone (`rd-remember` = `K`), and rdmc:// links and launch arguments handed to `client/` to confirm, logged without their query (`HOOKS.md` #12, E27, decision 0046) |
| `src/trusted_devices/client.rs` | `PeerInfoSerde` built with `..Default::default()`, since it doesn't know our `machine_id` (decision 0030) |
| `src/` | serverless (rendezvous → 127.0.0.1), headless CM `--cm-no-ui`, active LAN + Tailscale discovery (`lan.rs`: pong keeps the host's engine id, advertises its Tailscale addresses, per-run tally for the client), host identity in the login response (`server/connection.rs`: `machine_id` + `addrs`) and its filing under every advertised address on the client (`client.rs` `spread_identity`; `trusted_devices/client.rs` leaves `machine_id` empty since 1.5), `load_lan_peers` event with the discovery tally (`flutter_ffi.rs`), no tray in non-flutter builds, no chat / update check |
| `src/platform/macos.mm`, `src/virtual_display_manager.rs`, `src/server/display_service.rs`, `src/server/video_service.rs` | dynamic virtual displays on macOS (in-process CGVirtualDisplay, dynamic main, turning physical displays off/on, mirrored-physical mode guard, display topology hash) |
| `src/platform/macos.mm` (`MacRunHeadlessAppLoop`) | the server's headless AppKit loop; it also takes the reopen that Launch Services sends to the engine, as if it were the app, when the app is opened, and starts Remote Display MC Server or asks it to show its window (decision 0034) |
| `src/core_main.rs`, `src/server.rs`, `src/server/device_forward.rs` | the owner's switch for camera and microphone forwarding: `--set-device-forward on\|off`, `device_forward` in `rdmc-perms.json`, and who sends in `rdmc-forwarding.json` (`HOOKS.md` E3) |
| `src/core_main.rs`, `src/server.rs`, `src/server/connection.rs`, `src/server/session_names.rs` | who is connected, by name, for the server app's Active sessions and menu: each logged-in connection's controller address and login name in `rdmc-sessions.json`, removed when the connection drops (`HOOKS.md` E16); since decision 0045 also the session's id, kind and login time, the last 20 ended sessions, a write at each login and end, `--close-session <id> [<since>]` through `host_policy`, and the status files written 0600 through a new temp file (`HOOKS.md` E26) |
| `src/log_files.rs`, `src/lib.rs`, `src/core_main.rs`, `libs/hbb_common/src/lib.rs`, `src/server/connection.rs` | the host's logs on macOS: info level, 4 MB / 10 files per folder, no log file for the reports the server app polls, launchd's `engine.log` kept as `engine.log.1` past 2 MiB, a connection that never logged in ends at debug (`HOOKS.md` E26, decision 0045) |
| `src/server/audio_service.rs`, `src/server/connection.rs` | a Mac engine without `screencapturekit` sends no host sound rather than the default input, and its login response says host sound is unavailable (`HOOKS.md` E26, decision 0045) |
| `src/platform/macos.mm` (`MacRunHeadlessAppLoop`) | the show-window notification names the engine's bundle path, for that bundle's app only (decision 0045) |
| `src/server/connection.rs`, `src/server/device_forward.rs` | the host side of forwarding: capabilities, answering requests, one sender per device, `CameraFrame`s to the sink, a microphone forward's audio to the virtual mic, `DeviceStatus`, stopping on the owner's switch, checked on every frame (a microphone feed ends at the first frame after it); camera units over 4 MiB refused before the copy and a camera's decode thread not waited for when its forward ends (`HOOKS.md` E7, decision 0047) |
| `src/server/connection.rs`, `src/server/connection/audio_gate.rs` | the host plays a controller's audio only during an accepted voice call or microphone forward, independent of `disable_audio` (`HOOKS.md` E2) |
| `src/server/audio_service.rs`, `src/server/audio_service/host_sound.rs` | with `screencapturekit`, host sound never falls back to an input device, and the login response says whether it can come at all (`rd_host_sound`) (`HOOKS.md` E1); the Phase 3 capture tests, `#[ignore]`d, run by `docs/tests/system-sound/` |
| `src/server/connection.rs`, `src/server/connection/host_setup.rs` | a Mac host's login response says whether it can share its screen and be controlled (`rd_host_screen`, `rd_host_control`) (`HOOKS.md` E15) |
| `Cargo.toml`, `Cargo.lock`, `libs/cpal` (vendored, diffed against its pinned commit) | cpal from `libs/cpal`, outside the workspace; its ScreenCaptureKit capture leaves out the process's own audio, so a forwarded microphone doesn't go back to its controller (`HOOKS.md` E11); its CoreAudio host reads a device's buffer sizes from the device, so every output has configs and listing inputs doesn't wait on the microphone prompt (E13) |
| `src/platform/macos_mic_sink.mm`, `src/platform/macos_mic_sink.rs`, `src/server/device_forward/mic.rs` (and `build.rs`, `src/platform/mod.rs`, `src/server/connection.rs`) | the host's microphone path: decode, jitter buffer, Remote Display Microphone's feeder, Opus packets over 16 KiB not queued (`HOOKS.md` E10, decision 0047); its device test, `#[ignore]`d, runs from `docs/tests/virtual-mic/` |
| `src/client.rs`, `src/client/audio_playback.rs`, `src/client/jitter.rs` | received audio, such as a host's sound, keeps to the spec's jitter limits on upstream's playback: trimmed above 100 ms to 40 ms, and a 40 ms refill after running dry (`HOOKS.md` E14, decision 0030) |
| `src/client.rs`, `src/client/io_loop.rs`, `src/client/device_forward.rs` | the controller's camera and microphone senders: request, `CameraFrame`s or audio once accepted, `CameraControl`, their own queues into the io loop, ending the forward when the device goes away (`HOOKS.md` E6) |
| `src/client/device_forward/mic.rs`, `src/platform/macos_mic_capture.mm`, `src/platform/macos_mic_capture.rs` (and `build.rs`, `src/platform/mod.rs`) | the controller's microphone capture for a forward and macOS's microphone access (`HOOKS.md` E12) |
| `src/ui_session_interface.rs`, `src/flutter.rs`, `src/flutter_ffi.rs`, `src/client/io_loop.rs`, `src/client/device_forward.rs`, `flutter/lib/models/model.dart` | the Devices menu: the forward's state as the `rd_device_forward` session event, the menu's FFI calls (`HOOKS.md` E9 and #3) |
| `src/platform/macos_camera_sink.mm`, `src/platform/macos_camera_sink.rs` (and `build.rs`, `src/platform/mod.rs`) | the host's camera path: decode, letterbox, Remote Display Camera's sink (`HOOKS.md` E8); its fuzz pass runs in `docs/tests/camera-sink/` |
| `build.rs`, `src/platform/mod.rs`, `src/core_main.rs`, `src/platform/macos_camera_capture.mm`, `src/platform/macos_camera_capture.rs` | the controller's camera: capture, VideoToolbox encode, H.264 Annex B out, a camera unplugged mid-capture, and the `--camera-test-pattern` test card (`HOOKS.md` E5); the camera tests, `#[ignore]`d, run by `docs/tests/camera-capture/` |
| `build.rs`, `res/vcpkg-triplets/arm64-osx.cmake` | macOS builds below 15: compiler-rt linked for `@available`, and the codec libraries built for macOS 12.0 (`HOOKS.md` E18, decision 0039) |
| `libs/base/protos/message.proto` (in `libs/hbb_common` before 1.5), `tests/device_forward_messages.rs` | the camera and microphone forwarding messages at `Message.union` 200–204, in the block Remote Display reserves (200–219), and their tests (`HOOKS.md` E4) |
| `libs/scrap` | mirrored-display filter on macOS (`CGDisplayMirrorsDisplay`); a stopped stream is an error, not `WouldBlock` |
| `libs/hbb_common/src/config.rs`, `src/common.rs` | the fork's name, `RemoteDisplayMC` (`APP_NAME`: settings, logs, temporary files), and its link scheme `rdmc://` (`get_uri_prefix`) (`HOOKS.md` E17, decision 0036) |
| `libs/hbb_common` | serverless defaults in `config.rs`; `machine_id` in `DiscoveryPeer`/`PeerInfoSerde` (kept before the maps: confy stores with toml 0.5, which rejects a value after a table) |
| `libs/enigo` | macOS input tweaks |
| `flutter/` | hooks for `client/` (see `HOOKS.md`): `showToolbar`/`keyHelpHorizontal`, mobile keyboard focus, cursor crossing to an external display, etc. |
| `res/`, `fastlane/` | assets upstream force-adds against its `.gitignore` (here too, with `git add -f`) |
| `.gitignore`, `Cargo.toml` | our build helpers' files ignored; cpal from `libs/cpal`; the engine's bundle identifier `io.github.p-aq.rdmc.engine` |

## Sync history

| Date | Change | Result |
|---|---|---|
| 2026-08-18 | initial snapshot of upstream **1.4.9** + serverless patches | fork is born |
| 2026-08-19 | self-test: update 1.4.9 → 1.4.9 | ✓ identical (diff 0, 93 files re-applied) |
| 2026-08-19 | self-test of the layout sync: 1.4.9 → 1.4.9 | ✓ mechanism verified |
| 2026-09-03 | snapshot repair on 1.4.9: 123 upstream files that were missing (assets force-added against `.gitignore`, `.gitattributes`, `CLAUDE.md`), 28 `+x` bits lost in the export; `tools/patches/` removed (single source of truth = `diff.sh`); hbb_common baseline derived from the tag (`lib.sh`); `check.sh` added | ✓ self-test in a clean clone: 1.4.9 → 1.4.9 identical (193 files re-applied, 0 conflicts) |
| 2026-10-30 | update **1.4.9** → **1.5.1** (hbb_common 7e1c392 → fae47e0, cpal 6b374bc → 96d4da1); `message.proto` followed upstream to `libs/base` (`UPSTREAM_MOVES`) | ⚠ 18 files resolved by hand, see [decision 0030](../docs/architecture/decisions/0030-engine-rustdesk-1-5-1.md) |
| 2026-12-24 | baseline pinned by commit: `BASELINE` said `1.5.1`, but the snapshot is upstream `e1ca097` (checked: its pristine tree equals `f466347`'s `engine/rustdesk` exactly), 11 commits before the final 1.5.1 tag `23e5bb4`; the scripts read a full SHA and resolve tags in RustDesk's repo ([decision 0043](../docs/architecture/decisions/0043-engine-rustdesk-1-5-5.md)) | ✓ self-test in a clean clone without tags: e1ca097 → e1ca097 identical |
| 2026-12-24 | update **1.5.1~11** → **1.5.5** (upstream e1ca097 → c8fcee5, hbb_common fae47e0 → 4aa4ed2, cpal 96d4da1 → 3361bd6), with `BASELINE` as a SHA for the first time | ⚠ 10 files resolved by hand (85 re-applied); `.gitmodules`, deleted by our diff, had to be deleted again (`update.sh` now does it); see [decision 0043](../docs/architecture/decisions/0043-engine-rustdesk-1-5-5.md) |
