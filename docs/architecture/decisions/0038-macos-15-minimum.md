# 0038. Remote Display MC needs macOS 15, on the host and on the controller

- **Status:** Accepted, 2026-12-04 (Paolo), for the first release, 1.0.16-paq.1.
  [0039](0039-engine-below-macos-15.md) proposes lower minimums for the releases after it.
- **Original design:** Departs from the spec's "macOS 14+ hosts", and from the original's
  1.0.16, whose engine runs from macOS 11.

## Context

After the Mac round of 2026-12-02 passed, the release candidate's binaries showed a minimum
macOS of 27.2 for `rdmcd` and the controller's `liblibrustdesk.dylib`. The release script
didn't set `MACOSX_DEPLOYMENT_TARGET`, so Rust 1.81's link step and cc-rs took the SDK's
version. macOS doesn't start a program built for a newer macOS than its own, so the server's
engine wouldn't have started on any host older than 27.2. The server app said 14.0, and the
controller 12.0, so both would have installed where the engine can't run. The round couldn't
show it: its host runs 27.2.1.

The lowest target that links the engine is 15.0:

- **The codec libraries** (hwcodec's ffmpeg, opus, libvpx, aom, libyuv) are built for 15.0.
  At 12.0 the linker warned 832 times that objects were built for a newer macOS.
- **Below 15.0, an availability check needs a missing symbol.** `macos_camera_capture.mm`'s
  `@available(macOS 14.0)` check needs `___isPlatformVersionAtLeast`, and Rust 1.81's link
  step doesn't bring it in. At 15.0 the compiler resolves both of the engine's checks (14.0
  and 11.3) itself.

## Decision

- **The engine is built for macOS 15.0.** `release/release-mac.sh` sets
  `MACOSX_DEPLOYMENT_TARGET` for both engine builds.
- **Both apps declare macOS 15.0:**
  - **The server:** `LSMinimumSystemVersion` in `server-mac/Info.plist`, and `platforms` in
    `server-mac/Package.swift`.
  - **The controller:** `MACOSX_DEPLOYMENT_TARGET` in `client/macos/Runner.xcodeproj` and in
    `client/macos/Podfile`. Its `Info.plist` takes `LSMinimumSystemVersion` from that setting.
- **Remote Display Camera (14.0) and Remote Display Microphone (12.0) keep their own
  minimums.** They don't load the engine, and only the server app installs them, so the
  app's 15.0 already rules out older Macs. Their minimums still say what their own code needs.
- **The release checks all four.** `release-mac.sh` stops if `vtool -show-build` reports a
  minimum other than the engine's:
  - for either engine binary;
  - or, for either app, in its `LSMinimumSystemVersion` or its main executable.

## Consequences

- **Macs on macOS 14 can't run 1.0.16-paq.1.** The original's 1.0.16 still runs there. The
  release notes, the README and the website say macOS 15 or later.
- **The code for macOS 14 stays.** That includes the server's directions to Privacy &
  Security for the camera extension, used on macOS 14 only. It's unused for now, and needed
  again if the minimum comes down.
- **A lower minimum is separate work.** It needs the codec libraries built for the lower
  target, and a link step that brings in `___isPlatformVersionAtLeast`. Then this record's
  15.0 changes in the five places above, and the release check follows the engine's target.
