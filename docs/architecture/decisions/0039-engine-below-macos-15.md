# 0039. The engine runs below macOS 15 again: controller from 12.0, host from 14.0

- **Status:** Accepted, 2026-12-21 (Paolo; proposed 2026-12-04), for the release after
  1.0.16-paq.1. Changes 0038's minimums from that release on; 0038 stays true for
  1.0.16-paq.1. Not yet run on macOS 12, 13 or 14.
- **Original design:** Follows the spec's "macOS 14+ hosts", and the controller's 12.0 from
  before 0038. Still above the original's 1.0.16, whose engine runs from macOS 11.

## Context

[0038](0038-macos-15-minimum.md) raised both apps to macOS 15 because the engine wouldn't
link lower. It named two causes and left a lower minimum for separate work:

- **The codec libraries were built for 15.0.** Not by choice: vcpkg's `arm64-osx` triplet
  sets no minimum, so CMake and the configure scripts passed none, and clang took the
  SDK's version. That was 15.0 for the Command Line Tools SDK that built them on
  2026-10-25. Built the same way today, they would ask for 27.2.
- **`@available` needs compiler-rt below its version.** `macos_camera_capture.mm` checks
  `@available(macOS 14.0)`. Below 14.0 the compiler turns that into a call to
  `___isPlatformVersionAtLeast`, in compiler-rt's `libclang_rt.osx.a`. clang's driver
  links it; rustc links with `-nodefaultlibs`, so it was missing.

Lowering the target found a third:

- **A low `minos` doesn't mean the binary starts.** Rust code links framework symbols
  strongly, whatever their availability, and macOS refuses to start a binary whose strong
  import is missing. `rdmcd` imports ScreenCaptureKit's `SCStreamErrorDomain` (12.3)
  through cidre, so it can't run below 12.3 whatever `vtool` says. The C and Objective-C
  files are fine: clang weak-links what they use behind `@available`.

And one about the libraries themselves: the toolchain's vcpkg was still at `120deac`, the
baseline from before the 1.5.1 engine. [0030](0030-engine-rustdesk-1-5-1.md) left vcpkg
alone for that move, so 1.0.16-paq.1 shipped aom 3.12.1 and ffmpeg 7.1, not the 3.14.1
and 7.1.1 of the engine's own overlay ports. The manifest's baseline, `9e593bb`, needs
vcpkg tool 2026-07-27.

## Decision

- **Each engine binary is built for the macOS its app declares.** The controller's
  `liblibrustdesk.dylib` for **12.0**, and `rdmcd` for **14.0**. 12.0 is as low as Xcode 27
  builds the controller, and the controller's minimum before 0038. 14.0 is the spec's host
  minimum and Remote Display Camera's. `release/release-mac.sh` sets
  `MACOSX_DEPLOYMENT_TARGET` for each `cargo build`.
- **The apps declare those minimums again:** the server's `LSMinimumSystemVersion` and
  `Package.swift` say 14.0; the controller's Runner project and Podfile say 12.0.
- **The codec libraries are built for 12.0,** by an overlay triplet,
  `engine/rustdesk/res/vcpkg-triplets/arm64-osx.cmake`: vcpkg's own `arm64-osx` plus
  `VCPKG_OSX_DEPLOYMENT_TARGET`. They come from the manifest's baseline, so the release
  gets the engine's own versions: aom 3.14.1, ffmpeg 7.1.1, libjpeg-turbo 3.2.0; libvpx,
  libyuv and opus are unchanged.
- **`build.rs` links compiler-rt on macOS.** It asks the C compiler for
  `libclang_rt.osx.a` (`-print-file-name`) and passes it to the linker. The other way, a
  runtime check in place of `@available`, would leave the next `@available` failing to
  link; this keeps the usual way of writing it. The linker takes only the part that's
  used, so a build for 15.0 gains nothing.
- **The release checks what makes the binaries start, before signing anything:**
  - every codec library is built for 12.0 or older;
  - each engine binary's `minos` is its app's;
  - neither has a strong import that the SDK's headers mark as newer than that, by
    `release/check-macos-imports.sh`: clang's own availability check over
    `dyld_info -imports`, under each header in `usr/include` or a linked framework that
    mentions the import. What it can't check, it names for a person to judge: imports no
    header declares, C++ imports, and needed libraries that none of the checked imports
    come from.
- **And, before notarizing, what each app declares:** `LSMinimumSystemVersion` and the
  main executable say the app's version, and no other Mach-O in it needs a newer one. The
  `rdmcd` the server bundles passes the import check again.
- **The release builds the codec crates again every time.** scrap, hwcodec and magnum-opus
  keep the path and headers of the libraries they last used, and cargo doesn't see either
  change. Without this the check could pass on one set of libraries and the engine link
  another.

## Consequences

- **The next release runs on macOS 14 hosts and macOS 12 controllers.** README, website
  and release notes say macOS 15 until a release built this way ships; that release
  changes them.
- **The codec versions change** from 1.0.16-paq.1's, to the ones the engine's sources
  name. The screen and camera paths need the usual Mac round before a release.
- **The build Mac's toolchain moved on 2026-12-21,** outside the repo: vcpkg to `9e593bb`
  with its tool (`bootstrap-vcpkg.sh`), and the codec libraries to 12.0 (release/README.md).
  On another Mac, `release-mac.sh` stops at the codec check until both are done. The
  libraries 1.0.16-paq.1 was built with are kept beside it, to build that release again.
- **Not tested on macOS 12 to 14 yet.** The checks are static. Apple's virtualization runs
  macOS guests from 12, so a VM can try both apps (issue #59 sets up the bench); macOS 11
  can't be tried that way, and Xcode 27 doesn't build for it.

## As built

Built 2026-12-21 on Apple silicon (macOS 27.2.1, Xcode 27.3) by `release-mac.sh
--skip-android --skip-ios --skip-notarize` with no team set, so signed ad hoc. The whole
script ran, both DMGs included, and every check passed:

- **Codec libraries:** all ten static libraries in `$VCPKG_ROOT/installed` say `minos 12.0`,
  and both engine binaries carry aom 3.14.1.
- **Engine:** `vtool` says 12.0 for the library and 14.0 for `rdmcd`. The library links
  compiler-rt's version check, and imports the two macOS 14 camera constants weakly.
  `check-macos-imports.sh` passes the library at 12.0 and `rdmcd` at 14.0. At 12.0 it names
  `rdmcd`'s `SCStreamErrorDomain` and the camera constants.
- **Apps:**
  - **The controller:** every Mach-O says 12.0, except FlutterMacOS's 11.0.
  - **The server:** the app and `rdmcd` say 14.0, the microphone driver 12.0. Remote Display
    Camera, built on its own (a build without profiles leaves it out), says 14.0.
- **The checks also stop where they should:** on 1.0.16-paq.1's 15.0 codec libraries and
  15.0 controller, and on a 14.0 server app with a 15.0 `rdmcd` inside.
- **The engine's unit tests,** `cargo test --release --lib --features hwcodec` built for
  12.0: 318 pass, 15 ignored. With `flutter` they don't compile, before this change too: a
  test in `src/client/io_loop.rs` builds a `VideoThread` without `last_overflow_refresh`.
