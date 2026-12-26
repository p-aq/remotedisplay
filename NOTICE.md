# Notices

Remote Display — Copyright © 2026 Samuel Rioja.
Licensed under the GNU Affero General Public License, version 3 (see `LICENSE`).

## This modified version

Remote Display MC is a modified version of Remote Display, changed since 23 October 2026
by the p-aq/remotedisplay fork: camera and microphone forwarding from the controller to the host,
the host's sound, and the other changes recorded in its git history and in
`docs/architecture/README.md` ("Changes against the spec"). Its complete source is at
https://github.com/p-aq/remotedisplay; each release's is at that release's tag. The
modifications are licensed under the same AGPL-3.0. Its apps say so in their About sections.
It is an independent fork under its own name and identifiers (decision 0036), not made or
endorsed by Remote Display's author.

## Third-party software

- **RustDesk** — https://github.com/rustdesk/rustdesk — Copyright © RustDesk
  contributors, licensed under the GNU AGPL-3.0. `engine/rustdesk/` is a modified
  copy of RustDesk 1.5.5 (the commit in `engine/BASELINE`); the modifications are
  documented in `engine/SYNC.md` and `HOOKS.md`, and `bash engine/diff.sh` prints the
  complete diff against upstream.
  Neither Remote Display nor Remote Display MC is affiliated with or endorsed by RustDesk.
- **BlackHole** — https://github.com/ExistentialAudio/BlackHole — Copyright ©
  Existential Audio Inc., licensed under the GNU GPL-3.0, which section 13 of the AGPL-3.0
  lets us combine with. `server-mac/AudioDriver/BlackHole/` is BlackHole.c and its LICENSE at
  v0.7.3 (commit `fd80bb0`; `SOURCE.md` there gives the full commit and the file's SHA-256),
  unmodified; Remote Display Microphone is built from it with our
  own names and constants. Its LICENSE reserves the BlackHole name and branding. The device
  that users pick, its manufacturer and its bundle carry our names instead, but the compiled
  driver keeps the names that BlackHole's build constants don't cover: its function names
  (such as the factory, `BlackHole_Create`, which the bundle's `Info.plist` also names), one
  log message, and the Core Audio "box" object it publishes, whose name is "BlackHole Box",
  model "BlackHole" and manufacturer "Existential Audio Inc.". Remote Display MC is not
  affiliated with or endorsed by Existential Audio. The server's disk image carries
  BlackHole's LICENSE as `BlackHole-LICENSE.txt`.
- **Codec libraries** — the engine in both Mac apps contains, compiled in statically,
  FFmpeg 7.1.1 (GNU LGPL 2.1 or later), libvpx, aom, libyuv and Opus (built with vcpkg from
  `engine/rustdesk/res/vcpkg/`), and mozjpeg and libwebm (bundled in the `mozjpeg-sys` and
  `webm-sys` crates), each under its own licence; a few files in FFmpeg and aom are under MIT,
  BSD, ISC or zlib terms. The Mac controller also contains **FMDB** (MIT), which the sqflite
  plugin uses. `THIRD-PARTY-LICENSES.txt`, at the top of the source and in each Mac disk
  image, has their licences, notices and patent grants, and says where FFmpeg's source and
  this build's changes to it are. This software is based in part on the work of the
  Independent JPEG Group. The Windows build, not released yet, uses a GPL build of FFmpeg
  and has no such file yet (#98).
- The other Flutter, Rust and third-party dependencies keep their own licenses; see
  the respective `pubspec.yaml`, `Cargo.toml` and `Cargo.lock`, and the license files in
  the tree.
