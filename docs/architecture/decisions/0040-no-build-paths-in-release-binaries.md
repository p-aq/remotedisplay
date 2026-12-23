# 0040. The Mac release binaries carry no path of the build Mac and no rpath into its Rust toolchain

- **Status:** Proposed, 2026-12-22, for 1.0.16-paq.2 (issue #109).
- **Original design:** Outside the spec. Leaves out upstream RustDesk's release `rpath` in
  the Mac release build only; `engine/rustdesk/Cargo.toml` keeps `rpath = true`.

## Context

A blind audit of 1.0.16-paq.1 found two things in its apps (#109):

- **An LC_RPATH into the build Mac's Rust toolchain.** Upstream's `[profile.release]
  rpath = true` gives `liblibrustdesk.dylib` and `rdmcd`
  `@loader_path/../../../../../../../toolchains/rustup/toolchains/1.81.0-aarch64-apple-darwin/lib/rustlib/aarch64-apple-darwin/lib`.
  Neither loads a Rust dylib, so dyld never needs it. But the controller is signed with
  `disable-library-validation`, and from an app folder nested deep enough in a folder a user
  can write to, that path ends inside it.
- **The build Mac's paths,** which name its drive, home folder and workspace layout.
  Occurrences of the build Mac's path prefix in paq.1's apps:
  - the engine: 1,564 in the library and 988 in `rdmcd`. Rust's panic locations and
    `file!()` for every crate (crates.io and git sources under `CARGO_HOME`, the checkout's
    own), and 59 in each from the codec libraries' C asserts (opus 57, ffmpeg 2), compiled
    into vcpkg's static libraries with the paths of its `buildtrees`;
  - the Swift and Objective-C binaries: the server's executable (50), the Runner (5) and
    each of the 17 pods (6 to 20). It is their debug map, the STABS naming every source and
    object file, which Xcode's build action (not an archive) and `swift build` leave in;
  - `App.framework`: 1, the file: URI of the Dart plugin registrant that Flutter generates
    in `client/.dart_tool/flutter_build`.

The check the audit suggests, no `/Volumes/` or `/Users/` at all, can't be used as it
stands: the engine's own code has both (an AppleScript that builds
`"/Users/" & user & "/Library/Preferences/…"`, `launchctl` arguments, a test for disk
images under `/Volumes/`).

## Decision

- **No rpath in the release engine.** `release/release-mac.sh` builds it with
  `CARGO_PROFILE_RELEASE_RPATH=false`. `rpath = true` was also what gave the library its
  install name, `@rpath/liblibrustdesk.dylib`, which the Runner records when Xcode links it;
  without it `ld` writes the absolute `target/release/deps` path, and the controller couldn't
  load its engine. So the library's build passes `-install_name @rpath/liblibrustdesk.dylib`
  itself (`cargo rustc … -- -C link-arg=…`), and the script checks it.
- **Rust paths remapped.** `--remap-path-prefix` maps the checkout to `/rdmc`, `CARGO_HOME`
  to `/cargo` and `RUSTUP_HOME` to `/rustup`; a panic still says which crate and file
  (`/cargo/registry/src/index.crates.io-…/<crate>/src/…`). The flags go in
  `CARGO_TARGET_<host>_RUSTFLAGS`, which cargo adds to `engine/rustdesk/.cargo/config.toml`'s
  `target.'cfg(target_os="macos")'` rustflags. `RUSTFLAGS` or `CARGO_ENCODED_RUSTFLAGS`
  would replace those and drop the `__CGPreLoginApp` section `rdmcd` needs at the login
  window, so the script checks that the section is there.
- **No debug map in the Swift and Objective-C binaries.** `strip -S` after they are built:
  `client/build-sign.sh` on every Mach-O in the controller that has STABS,
  `server-mac/Makefile` on the server's executable. It takes out only the STABS: the symbols
  stay, for crash reports, and Xcode has already made its dSYMs from the debug map.
- **A release check, `release/check-build-paths.sh`.** It runs on both engine binaries as
  soon as they're built and on every Mach-O in both apps before notarizing, and stops the
  build on an LC_RPATH with `rustlib` in it, or on any path under `/Users/<name>/` or
  `/Volumes/<name>/` (the issue's two patterns, with a folder name after them, which the
  engine's own strings don't have), or under one of the build's folders wherever they are:
  the checkout, `CARGO_HOME`, `RUSTUP_HOME`, `VCPKG_ROOT` and the home folder. That also
  covers what the fixes above don't name: the pub cache, the Flutter SDK, an Xcode on
  another drive. Paths packed next to each other are cut apart first, so one that is let
  through can't carry the next.
- **Two things stay, and the check counts them in its output instead of failing:** the codec
  libraries' paths (any path with `/buildtrees/<port>/` for one of the six codec ports), and
  the registrant's URI in `App.framework`, exactly. Taking the first out means rebuilding the
  codec libraries; the owner decides when (#109).

## Consequences

- **The rpath is gone and so are nearly all the paths**, but not every one: until the codec
  libraries are rebuilt, both engine binaries still name the vcpkg folder they were built in
  (59 each), and `App.framework` names the checkout once. Both show the drive and the
  workspace folder.
- **The codec libraries' paths** would go with `-ffile-prefix-map=<vcpkg>/buildtrees=/vcpkg`
  in the overlay triplet (`VCPKG_C_FLAGS`, `VCPKG_CXX_FLAGS`) and a rebuild of the six
  libraries in the shared `toolchains/vcpkg`, which other checkouts link; then the check
  would cover the vcpkg folder too.
- **The registrant's URI** has no option in Flutter 3.24's macOS build: it passes no
  file-system root to the Dart compiler (only `flutter run`, `attach` and `build bundle`
  take `--filesystem-root`). Building from a folder whose name says nothing, or a patched
  `flutter_tools`, would remove it. Dart obfuscation is a separate choice.
- **Windows, iOS and Android are unchanged, and not measured.** Each builds its engine
  with cargo in its own script (`release/release-windows.ps1`, `tools/build-ios.sh`,
  `tools/build-android.sh`), so the same remap would apply there, with a check on what each
  packages; the iOS pods have the same debug map question, and a Windows DLL may also record
  the path of its PDB.
- **Builds by hand** (`tools/README.md`, `server-mac/README.md`) keep upstream's rpath and
  the paths; only `release-mac.sh` builds what ships.

## As built

Checked 2026-12-22 with a whole `release-mac.sh --skip-android --skip-ios --skip-notarize`
run, signed ad hoc (no team, so without the camera extension, which paq.1 showed has no
paths), against paq.1's apps as shipped:

- **Paths:** the build Mac's path prefix occurs 60 times in the controller (1,737 in
  paq.1): 59 in the library, the codec libraries' (opus 57, ffmpeg 2), and the registrant's 1
  in `App.framework`. The server has 59 (1,038), all in `rdmcd`, the same codec ones. The
  other 21 Mach-O files have none, and none has STABS left; their symbols are still there.
  The engine's panic paths now read `/cargo/…` and `/rdmc/…`.
- **rpath:** neither engine binary has an LC_RPATH. `otool -L` lists only system libraries
  for `rdmcd`; the library's install name is `@rpath/liblibrustdesk.dylib`, the Runner loads
  it by that name, weak as before, and the controller starts and maps it from its bundle.
- **Unchanged:** both engine binaries keep `__CGPreLoginApp`; `vtool` says 12.0 for the
  library and 14.0 for `rdmcd`, and every Mach-O in each app is within its app's minimum;
  `check-macos-imports.sh` passes for both (937 and 986 strong imports).
- **The check stops where it should:** on paq.1's apps it fails on both rustup LC_RPATHs and
  on 22 of the 25 Mach-O files (1,505 paths in the library, 929 in `rdmcd`, the debug maps,
  the registrant of another checkout). On test binaries it fails on: a checkout path beside
  the registrant's; a `CARGO_HOME` path packed after a codec path; a pub cache path in the
  home folder with the default `VCPKG_ROOT`; an rpath into an Xcode on another drive; a
  Flutter SDK path. It passes the engine's own `/Users/` and `/Volumes/` strings.
- **What it doesn't touch:** the Runner and the server's executable keep the absolute rpath
  into Xcode's Swift libraries that Xcode and SwiftPM add, after `/usr/lib/swift`. The
  server links every Swift library by its `/usr/lib/swift` path and the Runner finds its
  `@rpath` frameworks in its bundle first, so neither is used; it's not the toolchain rpath
  #109 is about.
- **For a build in a new worktree:** `release-mac.sh` needs the flutter_rust_bridge output,
  which git ignores: `engine/rustdesk/src/bridge_generated.rs` and `bridge_generated.io.rs`
  for the engine, `engine/rustdesk/flutter/lib/generated_bridge.dart` and
  `generated_bridge.freezed.dart` for the controller (`tools/README.md` has the codegen
  command). Without them the engine and then the controller stop at compile time.
