# release/ — Remote Display MC binaries

> **Current version: 1.0.16-paq.2**, build 19 (source of truth: `version:` in
> `client/pubspec.yaml`, `1.0.16-paq.2+19`; it's reflected here, in `server-mac/Info.plist`,
> and in the `v<version>` tag).
>
> **The fork's versions** (decision 0035): `X.Y.Z-paq.N`, where X.Y.Z is the original's
> release the fork builds on and N counts the fork's releases on it, from 1. Apple's bundle
> versions, which take only numbers, get `X.Y.Z.N` (`1.0.16.2`; Flutter makes it for the
> client's macOS and iOS bundles). Windows' numeric file version is `X.Y.Z.B` (`1.0.16.19`).
> Both apps show `1.0.16-paq.2 (19)`. Builds installed as 1.0.16 (17) don't see
> 1.0.16-paq.N as an update: update them by hand once.
>
> **Version bump**: only when explicitly requested. When requested, the number changes
> in `client/pubspec.yaml` (`version: X.Y.Z-paq.N+B`, B the build number, always one more),
> in `server-mac/Info.plist` (`CFBundleShortVersionString` `X.Y.Z.N`, `CFBundleVersion` B;
> `release-mac.sh` stops if they don't match), in the Windows fallbacks for a build that
> passes no version (`VERSION_AS_STRING` in `client/windows/runner/Runner.rc`, `AppVersion`
> in `release/windows/remotedisplay.iss`) and in this line, and the next release uses
> the new tag. If not requested, the current version is reused (the artifacts are
> re-uploaded/updated to the existing Release with `--clobber`).

Binaries go to **GitHub Releases** of the (private) repo, tag `v<version>`. No
binaries in git (`release/out/` is in .gitignore).

## Artifacts and how they're produced

| Artifact | Built on | Command |
|---|---|---|
| `RDMC-Setup-<ver>.exe` (Inno) + `RDMC-<ver>-windows-x64-portable.zip` | Windows PC | `release/release-windows.ps1 -Upload` |
| `RDMC-<ver>-android-arm64.apk` | Mac | `release/release-mac.sh` |
| `RDMC-<ver>-macos-client.dmg` | Mac | `release/release-mac.sh` |
| `RDMC-Server-<ver>-macos.dmg` | Mac | `release/release-mac.sh` |
| `RDMC-<ver>-ios.ipa` | Mac | `release/release-mac.sh` |

## Full release flow

1. Bump `version:` in `client/pubspec.yaml` and the two versions in `server-mac/Info.plist`,
   commit+push.
2. **Windows PC**: `powershell -ExecutionPolicy Bypass -File release/release-windows.ps1 -Upload`
   (builds, validates, creates the `v<ver>` Release and uploads zip+installer). Over a
   non-interactive SSH session `gh` on the PC may be unauthenticated (401): then fetch the
   two files from `release\out` with `scp` and upload them from the Mac
   (`gh release upload v<ver> <files> --repo p-aq/remotedisplay`).
   Requires an up-to-date engine DLL (`engine/rustdesk/target/release/librustdesk.dll`,
   recipe in `tools/README.md`).
3. **Mac** (run by the Mac's Claude or Sam; codesign needs the graphical session):
   `git pull && bash release/release-mac.sh [--upload]` → builds the 4 artifacts into
   `release/out/`; with `--upload` it also uploads them to the `v<ver>` Release (creates it if it doesn't exist).
   The three Flutter builds (macOS client, iOS, Android) need **Rosetta**: Flutter 3.24.5's host tools
   (`gen_snapshot`) are x86_64. macOS 27 came without it (1.0.13 shipped server + Windows first for that
   reason); `softwareupdate --install-rosetta --agree-to-license` brings it back (on macOS 27.0 it ran
   without sudo). Without Rosetta, `--skip-client --skip-ios --skip-android` still builds and notarizes
   the server DMG. Xcode 27 notes (2026-10-06): deployment targets must be ≥ 12.0 (macOS) / 15.0 (iOS),
   set in the two Podfiles and Runner projects (the macOS ones are 12.0, below); the client dylib is linked unstripped and stripped with
   Xcode's `strip -x` (rustc's strip mis-aligns the LINKEDIT string pool and Xcode 27's `ld` refuses it).
   Each engine binary is built for the macOS its app declares (decision 0039): the client
   library with `MACOSX_DEPLOYMENT_TARGET=12.0`, `rdmcd` with 14.0. Unset, Rust 1.81 and cc-rs
   take the SDK's version: the 1.0.16-paq.1 candidate's `rdmcd` asked for macOS 27.2, and
   1.0.16-paq.1 itself shipped at 15.0 for both apps (decision 0038). Below 15.0 the engine needs:
   - **Codec libraries built for 12.0.** `engine/rustdesk/res/vcpkg-triplets/arm64-osx.cmake`
     sets it, and maps vcpkg's folders out of their asserts and debug info
     (`-ffile-prefix-map`, #109; `release-mac.sh` stops before the engine build on libraries
     built without it). Rebuild them with a vcpkg checkout at the manifest's baseline (`9e593bb`, vcpkg
     tool 2026-07-27), from `engine/rustdesk`:
     `$VCPKG_ROOT/vcpkg install --triplet arm64-osx --x-install-root=$VCPKG_ROOT/installed`.
     Nothing tells cargo that the libraries changed or moved: the crates that use them keep
     the old path and headers. `release-mac.sh` rebuilds those crates every time; before a
     build by hand, run `cargo clean --release -p scrap -p hwcodec -p magnum-opus` there
     (without `--release` it cleans nothing).
   - **compiler-rt**, which `engine/rustdesk/build.rs` links for `@available` checks; Rust
     1.81's link step leaves it out.
   The apps declare it in `server-mac/Info.plist` (`LSMinimumSystemVersion`) and
   `server-mac/Package.swift` (`platforms`) for the server, 14.0, and in
   `client/macos/Runner.xcodeproj` and `client/macos/Podfile` (`MACOSX_DEPLOYMENT_TARGET`)
   for the controller, 12.0. Remote Display Camera says 14.0 and Remote Display Microphone 12.0.
   Before anything is signed, `release-mac.sh` stops if the codec libraries need a newer macOS
   than 12.0, if either engine binary's minimum (`vtool -show-build`) isn't its app's, or if
   either has a strong import newer than that: macOS won't start a binary missing one.
   `release/check-macos-imports.sh` asks clang about every strong C and Objective-C import
   that a header in the SDK's `usr/include`, or in a framework the binary links, declares. It
   names what it can't check: imports no header declares (the Objective-C runtime's, private
   ones like `CGSCurrentCursorSeed`), C++ imports (`std::to_string(int)`, `__cxa_throw`), and
   libraries the binary needs that none of the checked imports come from (`Cocoa`,
   `QuartzCore`, …). A newer one of those would stop the binary too, so look at the lists when
   they change. Before notarizing an app, it stops if the
   app's `LSMinimumSystemVersion` or main executable says another version, or any other
   Mach-O in it a newer one, and it checks the imports of the `rdmcd` the server bundles
   (`ENGINE_BIN` can be another binary). For a hand-built engine, export the same variable
   first: 12.0 for the library, 14.0 for `rdmcd`.
   The two Mac apps carry no `LC_RPATH` into the Rust toolchain and, with one exception, no
   path of the build Mac (decision 0040, #109). The engine is built without upstream's
   release `rpath` and with `--remap-path-prefix` for the checkout, `CARGO_HOME` and
   `RUSTUP_HOME`, and links codec libraries built with `-ffile-prefix-map` (above);
   `client/build-sign.sh` and `server-mac/Makefile` take the debug map out of the Swift and
   Objective-C binaries (`strip -S`). `release/check-build-paths.sh` stops the build if a
   Mach-O in either app has an `LC_RPATH` into a Rust toolchain, or a path under
   `/Users/<name>/`, `/Volumes/<name>/` or one of the build's folders (the checkout,
   `CARGO_HOME`, `RUSTUP_HOME`, `VCPKG_ROOT`, the home folder). The exception, which it
   counts instead: `App.framework`'s Dart plugin registrant (1). The APK and the IPA get none of this yet. `release-mac.sh` stops if
   `RUSTFLAGS` or `CARGO_ENCODED_RUSTFLAGS` is set: either replaces
   `engine/rustdesk/.cargo/config.toml`'s rustflags, and `rdmcd` would lose the
   `__CGPreLoginApp` section the login window looks for (the script checks it too).
   The Mac's `gh` must be authenticated as an account that can publish to the release repo
   (`RD_RELEASE_REPO`, by default `p-aq/remotedisplay`); then it uploads directly — step 4 (fetch
   from Windows) is only an alternative if it can't. All three scripts publish to the same repo,
   and the one that creates the `v<ver>` release tags the commit it built (`--target`), so the
   release's source archives match its binaries: build from a pushed commit, and from the same
   commit on both machines. They stop when `v<ver>` already names another commit: this fork
   inherited the original's tags up to `v1.0.16`, so its releases need versions of their own
   (`1.0.16-paq.N`, decision 0035).
   With the Developer ID identity present the two DMGs come out notarized and stapled
   (about 2–5 minutes per submission; `--skip-notarize` for a quick local build).
   - Server's `ENGINE_BIN`: defaults to `engine/rustdesk/target/release/rustdesk` (the monorepo's
     engine binary, already with the serverless patches). Pass another path if you want.
4. **Windows PC** (alternative, if the Mac doesn't have `gh`): `release/release-fetch-mac.ps1` —
   fetches the artifacts from the Mac via scp and uploads them to the same Release.

## Signing and notarization (Mac)

- Team: `server-mac/team-id.sh` says which Apple team signs:
  - `RD_TEAM_ID` from the environment (also inside `release-mac.sh`, which sources `signing.env`);
  - else from `~/.config/remotedisplay/signing.env`;
  - else none, and the builds are signed ad hoc.

  The team goes in `signing.env` and is never committed (decision 0036). The Makefile and
  `release-mac.sh` pass it on: it goes into the server's designated requirement and its
  entitlements. A `SIGN_ID=` override with another team's certificate would break that
  requirement: `make sign` then fails at its `codesign --verify -v`.
  iOS takes the same team: `tools/build-ios.sh` writes it to `client/ios/Flutter/Signing.xcconfig`
  (`DEVELOPMENT_TEAM`, ignored by git), which the Xcode project includes. Opening the project in
  Xcode without that file leaves the team unset there.
- Identity: `server-mac/sign-identity.sh` picks that team's *Developer ID Application*
  certificate, else its *Apple Development* one. Never another team's certificate.
- `signing.env` (mode 600, sourced by `release-mac.sh`) holds:
  - `RD_TEAM_ID`;
  - `RD_SIGNING_KEYCHAIN` and `RD_SIGNING_KEYCHAIN_PASSWORD`, for a dedicated keychain;
  - `RD_NOTARY_PROFILE`, by default `remotedisplay-notary`;
  - `RD_SERVER_PROFILE` and `RD_CAMERA_PROFILE`: the Developer ID provisioning profiles for
    `io.github.p-aq.rdmc.server` and `io.github.p-aq.rdmc.server.camera`. Without both, the
    server ships without the camera extension;
  - `RD_RELEASE_REPO`, by default `p-aq/remotedisplay`, where `--upload` publishes (the Windows
    scripts take the same variable, or `-Repo`). The apps' update checks are compiled in
    (`client/lib/update_check.dart`, `server-mac/.../ServerController.swift`): publishing
    elsewhere means changing those too.
- The Developer ID identity is kept in a dedicated keychain,
  `~/Library/Keychains/remotedisplay-signing.keychain-db`, unlocked for `codesign` without
  prompts (`security set-key-partition-list`) and listed in the user search list. Its
  password and the notary profile name are in `~/.config/remotedisplay/signing.env`
  (mode 600, outside the repo; `release-mac.sh` sources it if present). The keychain locks on
  every reboot; `server-mac/unlock-signing-keychain.sh` (run by the release script, the client
  build script and `make sign`) unlocks it, otherwise codesign shows a password dialog and the
  build hangs. The identity was
  imported from Sam's private backup of the certificate and key; nothing of it is in this
  repository.
- Notarization uses `xcrun notarytool --keychain-profile remotedisplay-notary`, an App
  Store Connect API key stored with `notarytool store-credentials`. Apps are submitted as
  zips and stapled, then the DMG is signed, submitted and stapled too; the script fails on
  anything but `Accepted` and prints Apple's log. `spctl` must report
  `source=Notarized Developer ID`.
- The macOS server signs with an explicit designated requirement (identifier + team), so a
  development build and a notarized build share the TCC grants; see `server-mac/README.md`.

## Installing the IPA on the iPad/iPhone

The `.ipa` is signed with the signing team's development certificate: the device has to be
in that team's development profile. From the Mac, with the device connected
and unlocked:

```sh
xcrun devicectl list devices            # UDID
xcrun devicectl device install app --device <UDID> RDMC-<ver>-ios.ipa
```

(Also: drag it onto the device in Finder, or Apple Configurator.)
The development signature expires: reinstall when the profile lapses.

## Notes

- The Windows portable ZIP runs from any folder without installing; the config
  lives in `%APPDATA%\RemoteDisplayMC` (the original Remote Display's is `%APPDATA%\RemoteDisplay`).
- Installer validated with silent install/uninstall (`/VERYSILENT`).
- The release scripts pass `--repo` to every `gh release` call. For other `gh` commands, point
  `gh` at this repo: it's a fork, and unconfigured `gh` resolves to the parent
  (`gh repo set-default p-aq/remotedisplay`; run it again after a reclone).
