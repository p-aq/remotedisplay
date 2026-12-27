# 0043. The engine moves to RustDesk 1.5.5, pinned by commit, and the host checks who opens its IPC socket

- **Status:** Proposed, 2026-12-24, for 1.0.16-paq.2 (security review, package C: findings
  supply-chain-2, -3, -6, -7, -8, -11, -12, local-privilege-2, fork-parsers-10).
- **Original design:** Follows `engine/SYNC.md`'s update flow, as decision 0030 did: a pristine
  snapshot of the new upstream commit in a commit of its own, then our diff re-applied with a
  3-way merge. Changes how the scripts name a baseline: a commit, not a tag. Departs from
  upstream on one line of its new IPC check (below).

## Context

- **The baseline was a tag, and the tag had moved.** `engine/BASELINE` said `1.5.1`, but the
  snapshot is upstream `e1ca097`, 11 commits before the commit the final 1.5.1 tag names
  (`23e5bb4`). A clone's local tag still pointed at `e1ca097`; RustDesk's now points at
  `23e5bb4`. `diff.sh` diffed against whichever it found, so the fork's delta depended on
  the clone. Checked: the pristine tree of `e1ca097` (with hbb_common `fae47e0` and cpal
  `96d4da1`) equals the `engine/rustdesk` of the snapshot commit `f466347` exactly.
- **The engine was 186 commits behind 1.5.5** (`c8fcee5`), among them fixes the review
  counted as ours to take:
  - **#17235**: the main IPC socket checks its peer (root or the same user; the same
    executable when installed). Before, any process could open it.
  - **#16954**: default-net 0.14.1 panicked before login on some interfaces; with
    `panic = 'abort'` in the release profile that ends the host (fork-parsers-10). 1.5.5
    uses default-net 0.22.0.
  - **#16729**: privacy mode is turned off before the screen locks after a session.
  - **#17378**: cpal stops its ScreenCaptureKit stream when the stream is dropped.
  - **#16780**: the service is ready again after a restart.
  - **#16692**: whitelist entries are trimmed, as decision 0042 had done in our own code.
  - **#16974**: libsodium is initialised first.
  - rustls 0.23.28 → 0.23.46.
- **#17235 doesn't protect this fork's host.** It admits a same-user process without looking
  at its executable unless `is_installed()`, which means running from
  `/Applications/<app name>.app`, here `/Applications/RemoteDisplayMC.app`. That is only the
  controller's Xcode product name: the DMGs ship "Remote Display MC.app" and "Remote Display
  MC Server.app", whose engine is `rdmcd` inside the bundle. So `is_installed()` is false on
  every Mac, and on the host every process of the user still got in.
- **The sync scripts couldn't name a commit**, and the review found `SYNC.md` and `HOOKS.md`
  out of date: they listed 41 files, the delta had 85, and several changes weren't declared
  anywhere.

## Decision

- **`BASELINE` starts with the full upstream SHA**, then a note (`c8fcee5… 1.5.5`). `lib.sh`
  refuses anything else. `update.sh`, `check.sh` and `diff.sh` take a SHA or a tag; a tag is
  looked up in RustDesk's repository with `git ls-remote`, never in the clone's own tags
  (a stale local tag is reported and ignored), and a commit is fetched by SHA and kept under
  `refs/upstream/<sha>`. `check.sh` with no argument lists upstream's tags newer than the
  baseline, or on another commit at the same version. The self-test, `update.sh` to the same
  commit in a clone with neither tags nor upstream's objects (`git clone --no-local
  --no-tags`, so the fetches by SHA run), gave an identical tree.
- **The engine is RustDesk 1.5.5** (`c8fcee5`), hbb_common `4aa4ed2`, cpal `3361bd6`.
  Upstream changed 315 files (+14,903/−2,999) since `e1ca097`. Our diff re-applied with 10
  files in conflict, each resolved by keeping both sides:
  - `.gitignore`: both sets of entries. `Cargo.lock`: cpal's line without a `source`, as
    for a path dependency. `libs/hbb_common/src/config.rs`: upstream's two new tests and our
    `LanPeers` test. `src/platform/macos.rs`: upstream's `is_host_unreachable_error` and our
    display functions.
  - `src/server.rs`: `ConnectionMeta` has upstream's `is_kcp` and our `direct`;
    `start_server` runs `host_policy::enforce_at_start()` first, then upstream's new
    Windows block. `src/rendezvous_mediator.rs`: upstream builds `ConnectionMeta` with
    `..Default::default()`, which covers our `direct: false`; our direct listener passes
    `direct: true` the same way.
  - `src/server/connection.rs`: both fields destructured; in the login response upstream's
    macOS `support_view_camera` and our capability keys (`rd_host_sound`, `rd_host_screen`,
    `rd_host_control`, forwarding).
  - `flutter/lib/common/widgets/peer_card.dart`: upstream now builds the menus in
    `_buildConnectionMenuItems`; our SimpleDisplay item is added to its result in both cards
    instead of to the hand-built lists upstream removed.
  - `flutter/lib/mobile/pages/remote_page.dart`: upstream moved the auxiliary keys into
    `withKeyHelpTools`; our `horizontal` and `visibleOverride` go there, and our old block
    goes.
  - `flutter/lib/models/model.dart`: `start()` takes upstream's `loginMethod` and our
    `getCachedSessionData`.
  - `.gitmodules`, which our diff deletes, came back as an untracked file in the conflict path
    and would have been committed again. `update.sh` now deletes what our diff deletes before
    it stages the result.
- **One whitelist parser.** Upstream's `ip_whitelist_entries` (#16692) replaces the trimming
  decision 0042 wrote; it is `pub(crate)` so that `host_key::whitelist_admits`, which checks a
  direct connection before its handshake, reads the whitelist with the same parser as the
  login.
- **The host build always checks the peer's executable** on the main IPC socket
  (`main_ipc_checks_peer_executable` in `src/ipc/auth.rs`, `HOOKS.md` E21): on macOS without
  the `flutter` feature, a same-user peer must run the same executable as the engine. Upstream's
  waits that keep a sender alive until the host has checked it (`set_data`, the codec check's
  readback) follow the same condition, not `is_installed()`. The
  server app's commands (`--set-lan-password`, `--set-host-option`, `--host-options`,
  `--set-device-forward`, `--host-key-fingerprint`, `--check-perms`, `--version`, `--forgot`)
  are all `rdmcd` itself, so they keep working. The controller's engine keeps upstream's rule.
  `is_installed()` itself is unchanged: its 40-odd other uses (elevation and root commands,
  quick support, virtual displays, privacy mode, IPC paths) mean "installed as RustDesk
  installs itself", which neither app is, and changing it would turn those on. The controller
  no longer polls the main socket (`client/lib/main.dart` drops upstream's
  `mainCheckConnectStatus()` on desktop). On a Mac that is also a host, the socket is the
  host engine's: refused, the poll logged an error every second in the controller and a
  warning every 5 seconds in the host. The one option the controller reads
  (`direct-access-port`) comes from the settings file, which both apps share. It never set
  options through the socket: only the engine's own settings pages do, and the controller
  doesn't use them.
- **A refused command says so.** The rdmcd of another copy of the server app (one opened from
  the DMG, or a test build elsewhere, while the copy that started the engine still runs) is
  a different executable, so the engine refuses it. `--set-host-option` and
  `--set-device-forward` would have printed "Done!" without changing anything, and
  `--set-lan-password` failed with "rejected by daemon". All three now say the running engine
  didn't answer, and to turn the service off and on in this app, which starts this copy's
  engine. `--host-options` still reports the settings file then.
- **Viewing the host's camera** works on a Mac host since 1.5.5 (`support_view_camera`).
  `enable-camera` is among the powers decision 0042 keeps off with no switch, so the login
  for it is refused; the controller doesn't offer it.
- **Dependencies:** `Cargo.lock` is 1.5.5's plus ours, and two updates: serde_json 1.0.118 →
  1.0.157 (RUSTSEC-2026-0649, -0650, -0659; the controller's engine library too) and
  crossbeam-channel 0.5.13, yanked, → 0.5.15 (RUSTSEC-2025-0024). serde_json 0.9.10 remains,
  a build-time dependency of magnum-opus's build script only. vcpkg's manifest and commit
  are unchanged, so the codec libraries aren't rebuilt.
- **cargo-audit** (0.21.2, advisory database of 2026-12-24) finds 36 advisories in the lockfile
  for all platforms. 0.21.2 can't read CVSS 4.0 scores, so it ran on a copy of the database
  with those lines removed. In the Mac builds (`cargo tree` for `aarch64-apple-darwin`, host
  and controller features), none is reachable as far as we can tell:
  - crypto-bigint 0.5.5 (p256 and p384, via webrtc's DTLS): no TLS or DTLS runs serverless.
  - curve25519-dalek 4.1.3: the AVX-512 backend only, x86.
  - idna 0.5.0 and url 2.5.2 (`origin()` of nested `blob:` URLs): not on peer input.
  - ringbuf 0.3.3: `skip` on a buffer whose items' `Drop` panics; ours hold `f32`.
  - time 0.1.45 (fruitbasket) and 0.3.36 (rcgen and x509-parser, via webrtc): not on peer
    input in serverless mode.
  - zstd-safe 7.1.0: the advisory is about the streaming write decoder; hbb_common's
    `decompress` uses the read decoder. zstd-sys 2.0.11: wasm only.
  - libgit2-sys and libz-sys are build-time only (keepawake's build script, through
    shadow-rs and git2): never in the binaries, never on peer input.
  - openssl, quinn-proto, quinn-udp, quick-xml and users are not in
    the Mac builds.
  Unmaintained crates (sodiumoxide, bincode and others) stay; replacing them is upstream's
  call.
- **The Flutter bridge is regenerated**, not copied (flutter_rust_bridge_codegen 1.80.1,
  `tools/README.md`). The codegen parses the crate with syn 1, which panics on C string
  literals, so decision 0042's `c"..."` in `host_policy.rs` is a nul-ended byte string now.
  The two header copies under `client/` match the generated header.
- **`client/pubspec.yaml`** follows 1.5.5's `desktop_multi_window` (27d0a46; the change is
  Linux-only), or `flutter pub get` can't resolve the engine package.
- **`SYNC.md` and `HOOKS.md` describe the whole delta**: 86 files on 1.5.5 (82 upstream,
  `.gitmodules` among them, 2 in hbb_common, 2 in cpal), each in `SYNC.md`'s table. `HOOKS.md` gains the client hooks it
  didn't list (6–11), the engine app's own UI changes, and E21–E24: the IPC check, the
  serverless defaults (`127.0.0.1` as the only rendezvous server, a blank `RS_PUB_KEY`, an
  empty `ORG`, nothing sent to a server), `--check-perms` and `--test-inject`, and video
  recovery (the refresh limiter, resolution changes only on virtual displays, software HEVC
  on one thread).

## Consequences

- The fork's delta: 85 files (+13,355/−279) on 1.5.1~11; re-applied on 1.5.5, 85 files
  (+13,350/−280); at the head, with this change's own fixes, 86 (+13,457/−295), the new one
  being `src/ipc/auth.rs`. Every line that differs between the first two is accounted for:
  cpal's lockfile line, two blank lines in `peer_card.dart`, the indentation in
  `remote_page.dart`, the one whitelist parser, the `direct: false` upstream's default now
  covers, and `ip_whitelist_entries` made `pub(crate)`. Replaying only the ten resolutions on a clean apply gives the same tree but
  `host_key.rs`, which is the parser change.
- The engine is on upstream's current release, so the next sync starts from a commit that
  names itself, and the scripts no longer depend on the clone's tags.
- Same-user programs that don't run `rdmcd` (scripts, other tools, the controller) no longer
  get the host's configuration or set its password or options through the main IPC socket.
  This is not a boundary against code running as the owner: it can run the bundle's `rdmcd`
  itself (`--set-host-option` turns a power on without the owner's confirmation, decision
  0042) or edit the settings files. And the check identifies the peer by its pid when the
  host accepts the connection, which a process can pass by connecting and then executing
  `rdmcd` before the host looks. Package D goes further: the peer identified by its audit
  token (`LOCAL_PEERTOKEN`), not its pid, its code signature, the stored hash, the `/tmp`
  folder.
- Upstream builds its macOS arm64 app with Flutter 3.44.9, because 3.24.5 crashes in
  `attributedSubstringForProposedRange` (#16817, text input). The controller stays on 3.24.5
  for now; whether it is hit is a check at the Macs.

## Tests

- Engine: `cargo test --lib --features hwcodec,screencapturekit` 375 passed and 18 ignored,
  at the head too. The passes include `rdmc_host_main_ipc_checks_the_peer_executable`: its
  own pid admitted, `/bin/sleep`'s refused, an unknown pid refused. `cargo test --test
  device_forward_messages` 3 passed.
- Controller: `flutter analyze` 20 infos, no warnings or errors; `flutter test` 92 passed.
- Both apps built with `release/release-mac.sh` (ad hoc, no notarization): the controller
  needs macOS 12.0, the server 14.0, no strong import newer than that, and
  `check-build-paths.sh` passes (the controller keeps the Dart registrant's path, the server
  nothing).
- Loopback on this Mac, with the built server's rdmcd as `--server` on a scratch home
  (discovery off, whitelist `127.0.0.1`):
  - IPC: a Python client asking for the options got the connection closed, and the host
    logged the refusal with its pid. The bundle's own rdmcd ran `--set-lan-password`,
    `--host-options`, `--set-host-option`, `--set-device-forward` and
    `--host-key-fingerprint`. The same build from another file (`target/release/rustdesk`)
    was refused: `--set-host-option`, `--set-device-forward` and `--set-lan-password` said
    so, and nothing changed.
  - Whitelist: a connection from the Mac's LAN address was closed before the handshake;
    from 127.0.0.1 the host sent its signed key.
  - Sessions, with a temporary test that logs in as a controller does (never committed):
    each connection encrypted, the host key equal to `--host-key-fingerprint`, a 32-byte
    challenge. With file transfer off: "No permission of file transfer". After the server
    app's switch (`--set-host-option enable-file-transfer Y`): wrong password and an
    unbound proof refused, the right password logged in.
  - The built controller (`--connect 127.0.0.1`, scratch home) started with the
    regenerated bridge, held the session at the first-use key prompt for two minutes
    without logging in, and pinned nothing.
