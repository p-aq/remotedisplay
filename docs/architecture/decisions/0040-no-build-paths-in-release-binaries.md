# 0040. The Mac release binaries carry no path of the build Mac and no rpath into its Rust toolchain

- **Status:** Proposed, 2026-12-22, for 1.0.16-paq.2 (issue #109); the codec libraries
  2026-12-23.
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
- **Codec libraries without vcpkg's folders.** The overlay triplet
  `engine/rustdesk/res/vcpkg-triplets/arm64-osx.cmake` sets `VCPKG_C_FLAGS` and
  `VCPKG_CXX_FLAGS` to `-ffile-prefix-map=<vcpkg root>=/vcpkg` (and the same for its real path
  if that differs), from vcpkg's own `VCPKG_ROOT_DIR`, so no path is written into the repo.
  clang then writes `/vcpkg/buildtrees/…` for `__FILE__` in the asserts and in the debug
  libraries' debug info. vcpkg's toolchain gives the flags to the CMake ports (aom,
  libjpeg-turbo, libyuv, opus) and the ffmpeg port passes them to its configure in `CFLAGS`.
  The libvpx overlay port gave its configure none of the triplet's flags on macOS; it now
  exports them as `CFLAGS` and `CXXFLAGS`, not `--extra-cflags`, which libvpx would write
  into the configure line it builds into the library. The iOS and Android triplets are
  unchanged. vcpkg's buildtrees must stay under its root, as they are by default: one moved
  elsewhere (`--x-buildtrees-root`) isn't mapped.
- **A release check, `release/check-build-paths.sh`.** It runs on both engine binaries as
  soon as they're built and on every Mach-O in both apps before notarizing, and stops the
  build on an LC_RPATH with `rustlib` in it, or on any path under `/Users/<name>/` or
  `/Volumes/<name>/` (the issue's two patterns, with a folder name after them, which the
  engine's own strings don't have), or under one of the build's folders wherever they are:
  the checkout, `CARGO_HOME`, `RUSTUP_HOME`, `VCPKG_ROOT` and the home folder. That also
  covers what the fixes above don't name: the pub cache, the Flutter SDK, an Xcode on
  another drive. Paths packed next to each other are cut apart first, so one that is let
  through can't carry the next. A codec library's source path (`…/buildtrees/<port>/` for
  one of the six ports) must also read `/vcpkg/buildtrees/<port>/`, whatever vcpkg's root
  was; `release-mac.sh` checks that in the libraries themselves before it builds the engine.
- **One thing stays, and the check counts it in its output instead of failing:** the
  registrant's URI in `App.framework`, exactly. (Until 2026-12-23 the codec libraries' paths
  were let through too; the owner chose to rebuild the libraries before paq.2.)

## Consequences

- **The rpath is gone and so are the paths, but one:** `App.framework` names the checkout
  once, which shows the drive and the workspace folder.
- **The codec libraries must be rebuilt on every Mac that builds a release.** cargo doesn't
  notice: libraries built before the triplet change keep the paths, and `release-mac.sh`
  stops before the engine build, saying to rebuild them (`release/README.md`). The build
  Mac's shared `toolchains/vcpkg` was rebuilt 2026-12-23; the libraries from before are set
  aside outside the repository with the way back. Every checkout there links that one tree,
  so a `vcpkg install` from a checkout older than the triplet change puts the old libraries
  back, from vcpkg's binary cache in seconds; the next release then stops at that check.
- **What the libraries still name, unlinked:** ffmpeg's and libvpx's configure lines, which
  they keep as strings for `avcodec_configuration()` and its kin and for
  `vpx_codec_build_config()`: the `--prefix` in vcpkg's `packages` folder, the `pkg-config`
  path, a `-L` into `installed`. The engine calls none of them, so the linker leaves them out;
  if it ever does, the check stops the release.
- **The registrant's URI** has no option in Flutter 3.24's macOS build: it passes no
  file-system root to the Dart compiler (only `flutter run`, `attach` and `build bundle`
  take `--filesystem-root`). Building from a folder whose name says nothing, or a patched
  `flutter_tools`, would remove it. Dart obfuscation is a separate choice.
- **Windows, iOS and Android are unchanged, and not measured.** Each builds its engine
  with cargo in its own script (`release/release-windows.ps1`, `tools/build-ios.sh`,
  `tools/build-android.sh`), so the same remap would apply there, with a check on what each
  packages; the iOS pods have the same debug map question, and a Windows DLL may also record
  the path of its PDB. Their codec libraries would need the triplet's two lines too: the
  four Android overlay triplets in `engine/rustdesk/res/vcpkg-triplets`, and an overlay for
  vcpkg's own `arm64-ios`, which iOS uses; libvpx's port passes the triplet's flags to its
  configure only on macOS.
- **Builds by hand** (`tools/README.md`, `server-mac/README.md`) keep upstream's rpath and
  the paths; only `release-mac.sh` builds what ships.

## As built

Checked 2026-12-22, before the codec libraries were rebuilt (2026-12-23 is below), with a
whole `release-mac.sh --skip-android --skip-ios --skip-notarize` run, signed ad hoc (no
team, so without the camera extension, which paq.1 showed has no paths), against paq.1's
apps as shipped:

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

### The codec libraries, 2026-12-23

The six libraries rebuilt in the build Mac's shared vcpkg tree with the triplet's
`-ffile-prefix-map`, then the same `release-mac.sh` run:

- **The libraries:** the same ports and versions (aom 3.14.1, ffmpeg 7.1.1, libjpeg-turbo
  3.2.0, libvpx 1.15.2, libyuv 1857, opus 1.5.2); their vcpkg ABI records differ from the old
  ones only in the triplet's hash, the helper ports' and libvpx's port file; the same
  compiler. All 20 (release and debug) say `minos 12.0`. No source path of the build Mac is
  compiled into any of them: the release libraries had 68 (opus 63, libavcodec 5), the debug
  ones 21 to 898 each, all now `/vcpkg/buildtrees/…`. What remains are the configure lines
  (above): 3 paths in each of ffmpeg's three libraries and 1 in libvpx's. The flag is in every port's compile
  lines (`build.ninja` of the CMake ports and pkgconf, ffmpeg's `cflags.rsp`, libvpx's
  `libs-*.mk`) and in none of the configure lines the libraries keep. libvpx's objects say
  SDK 27.3, the others 27.2: libvpx's configure asks `xcrun`, which follows `DEVELOPER_DIR`,
  and CMake takes the Command Line Tools' SDK; it changes no minimum.
- **Paths:** the build Mac's path prefix occurs once in the controller (60 before the
  rebuild, 1,737 in paq.1), the registrant's in `App.framework`, and nowhere in the server
  (59, 1,038). The engine's codec asserts read `/vcpkg/buildtrees/opus/…` (57) and
  `/vcpkg/buildtrees/ffmpeg/…` (2) in each engine binary; neither links a configure line.
- **The rest as before:** no LC_RPATH in either engine binary, install name
  `@rpath/liblibrustdesk.dylib`, `__CGPreLoginApp` in both, `vtool` 12.0 and 14.0,
  `check-macos-imports.sh` passes (937 and 986 strong imports), no STABS in the 24 Mach-O
  files, and the controller starts and maps its library from its bundle.
- **The check:** both apps pass with only the registrant counted. It now fails paq.1's
  engine binaries on their 59 codec paths each, with the hint to rebuild the libraries, and
  test binaries with a codec path in the old vcpkg folder, in today's `VCPKG_ROOT`, or under
  `/opt/vcpkg` with `VCPKG_ROOT` unset; it passes one with a `/vcpkg/…` path. The check
  before the engine build finds 0 unmapped source paths in the rebuilt libraries, and 68 in
  both the 2026-12-21 set and paq.1's.
