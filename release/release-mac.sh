#!/usr/bin/env bash
# Mac-side release: produces in release/out/ the artifacts that can only be
# built/signed on the Mac (graphical session: codesign needs the keychain):
#   RDMC-<ver>-android-arm64.apk         Android client (build-android.sh)
#   RDMC-<ver>-macos-client.dmg          macOS client (client/build-sign.sh + hdiutil)
#   RDMC-Server-<ver>-macos.dmg          Remote Display MC Server.app (server-mac/make sign)
#   RDMC-<ver>-ios.ipa                   iOS client signed with the development cert
# Each DMG carries LICENSE.txt, NOTICE.md and THIRD-PARTY-LICENSES.txt beside the app; the
# server's also carries BlackHole-LICENSE.txt, for its microphone driver (#106).
# With --upload it publishes them itself; release/release-fetch-mac.ps1 on the Windows PC is
# the alternative when the Mac's gh can't publish (scp, then upload from there).
#
# When the signing identity is a "Developer ID Application" certificate (see
# server-mac/sign-identity.sh) the macOS apps and DMGs are also notarized with Apple and
# stapled, so Gatekeeper opens them without warnings. The notarytool keychain profile
# (default `remotedisplay-notary`) and the dedicated signing keychain are described in
# release/README.md ("Signing and notarization").
#
# Usage:  release/release-mac.sh [--skip-android] [--skip-ios] [--skip-client] [--skip-server] [--skip-notarize] [--upload]
#   --skip-client: no macOS client DMG (with --skip-android --skip-ios: server-only build, e.g. when the
#   Flutter host tools cannot run — Flutter 3.24's gen_snapshot is x86_64 and needs Rosetta).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/release/out"; mkdir -p "$OUT"
VER=$(grep '^version:' "$ROOT/client/pubspec.yaml" | sed 's/version:[[:space:]]*//; s/+.*//')
BUILD=$(grep '^version:' "$ROOT/client/pubspec.yaml" | sed -n 's/.*+//p')
# The server's Info.plist holds Apple's numbers-only form of the version, 1.0.16.1 for
# 1.0.16-paq.1, and the same build number (decision 0035). Flutter makes that form for the
# client's macOS and iOS bundles; the server's is written by hand, so check it.
PLIST_VER=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ROOT/server-mac/Info.plist")
PLIST_BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$ROOT/server-mac/Info.plist")
APPLE_VER=$(printf '%s' "$VER" | tr -cd '0-9.')
if [ "$PLIST_VER" != "$APPLE_VER" ] || [ "$PLIST_BUILD" != "$BUILD" ]; then
  echo "ERROR: client/pubspec.yaml is $VER+$BUILD, so server-mac/Info.plist needs $APPLE_VER ($BUILD), not $PLIST_VER ($PLIST_BUILD)"
  exit 1
fi
# Homebrew first: over a non-interactive SSH session the PATH doesn't include it and gh/others don't show up.
export PATH="$HOME/flutter/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
echo "Remote Display MC $VER"

SKIP_ANDROID=0; SKIP_IOS=0; SKIP_CLIENT=0; SKIP_SERVER=0; SKIP_NOTARIZE=0; UPLOAD=0
for a in "$@"; do case "$a" in --skip-android) SKIP_ANDROID=1;; --skip-ios) SKIP_IOS=1;; --skip-client) SKIP_CLIENT=1;; --skip-server) SKIP_SERVER=1;; --skip-notarize) SKIP_NOTARIZE=1;; --upload) UPLOAD=1;; esac; done

# Signing identity (the team from server-mac/team-id.sh) and notarization. ~/.config/remotedisplay/signing.env
# may set RD_NOTARY_PROFILE; it is optional. Notarization is attempted only with a Developer ID.
# It may also set RD_SERVER_PROFILE and RD_CAMERA_PROFILE, the provisioning profiles for the
# server app and Remote Display Camera; without both the server ships without the camera
# extension (decision 0019).
# The environment's RD_TEAM_ID and RD_RELEASE_REPO win over signing.env (release/README.md),
# as they do for make sign and team-id.sh on their own.
ENV_TEAM_ID="${RD_TEAM_ID-}"; ENV_RELEASE_REPO="${RD_RELEASE_REPO-}"
[ -f "$HOME/.config/remotedisplay/signing.env" ] && . "$HOME/.config/remotedisplay/signing.env"
[ -n "$ENV_TEAM_ID" ] && export RD_TEAM_ID="$ENV_TEAM_ID"
[ -n "$ENV_RELEASE_REPO" ] && RD_RELEASE_REPO="$ENV_RELEASE_REPO"
"$ROOT/server-mac/unlock-signing-keychain.sh"   # locked after a reboot → codesign would prompt
NOTARY_PROFILE="${RD_NOTARY_PROFILE:-remotedisplay-notary}"
# The team (RD_TEAM_ID in signing.env for a fork; never in the repository) signs the Mac builds
# and goes into the server's designated requirement and entitlements, so make sign gets it too.
# iOS gets it from tools/build-ios.sh, which writes client/ios/Flutter/Signing.xcconfig.
TEAM_ID="$("$ROOT/server-mac/team-id.sh")"
SIGN_ID="$("$ROOT/server-mac/sign-identity.sh" "$TEAM_ID")" || SIGN_ID=""
# Where --upload publishes. The apps' update checks are compiled in (client/lib/update_check.dart,
# ServerController.swift): publishing elsewhere means changing those too.
RELEASE_REPO="${RD_RELEASE_REPO:-p-aq/remotedisplay}"
NOTARIZE=0
case "$SIGN_ID" in "Developer ID Application:"*) NOTARIZE=1;; esac
if [ $SKIP_NOTARIZE = 1 ]; then NOTARIZE=0; fi
if [ $NOTARIZE = 1 ] && ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "WARNING: notarytool profile '$NOTARY_PROFILE' is not usable; the DMGs will NOT be notarized"; NOTARIZE=0
fi
echo "signing: ${SIGN_ID:-ad-hoc}   notarize: $NOTARIZE"

notarize() { # notarize <file>: submit to Apple, wait, fail unless Accepted (prints the log otherwise)
  local f="$1" out id status
  out=$(xcrun notarytool submit "$f" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1) || true
  id=$(echo "$out" | sed -n 's/^ *id: //p' | head -1); status=$(echo "$out" | sed -n 's/^ *status: //p' | tail -1)
  echo "notarization of $(basename "$f"): ${status:-no answer} (id ${id:-?})"
  if [ "$status" != "Accepted" ]; then
    echo "$out"; [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" || true
    return 1
  fi
}
notarize_app() { # notarize_app <App.app>: verify the signature, notarize a zip of it, staple the bundle
  local app="$1" tmp; [ $NOTARIZE = 1 ] || return 0
  codesign --verify --deep --strict "$app"
  tmp=$(mktemp -d); /usr/bin/ditto -c -k --keepParent "$app" "$tmp/app.zip"
  notarize "$tmp/app.zip"; rm -rf "$tmp"
  xcrun stapler staple -q "$app"; echo "stapled: $app"
}

make_dmg() { # make_dmg <App.app> <output.dmg> <volname> [<licence file> <its name in the DMG>]...
  local app="$1" dmg="$2" vol="$3" stage
  shift 3
  stage=$(mktemp -d); cp -R "$app" "$stage/"; ln -s /Applications "$stage/Applications"
  # The licences travel with the binaries (#106): the AGPL text and the notices; the licences
  # and patent grants of the codec libraries the engine links, which both apps contain (LGPL
  # 2.1 and the BSD licences ask for them with the binary); and any the caller adds, such as
  # BlackHole's GPL-3.0, which sections 4 and 6 want with the server's microphone driver.
  cp "$ROOT/LICENSE" "$stage/LICENSE.txt"; cp "$ROOT/NOTICE.md" "$stage/NOTICE.md"
  cp "$ROOT/THIRD-PARTY-LICENSES.txt" "$stage/THIRD-PARTY-LICENSES.txt"
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || { echo "make_dmg: $1 has no name for the DMG" >&2; rm -rf "$stage"; exit 1; }
    cp "$1" "$stage/$2"; shift 2
  done
  echo "dmg contents: $(cd "$stage" && ls | tr '\n' ' ')"
  rm -f "$dmg"; hdiutil create -volname "$vol" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
  rm -rf "$stage"
  if [ $NOTARIZE = 1 ]; then # signed + notarized + stapled DMG: Gatekeeper accepts it offline too
    codesign --force --timestamp --sign "$SIGN_ID" "$dmg"
    notarize "$dmg"; xcrun stapler staple -q "$dmg"
    spctl -a -vv --type open --context context:primary-signature "$dmg" 2>&1 | sed 's/^/  gatekeeper: /'
  fi
  echo "dmg: $dmg"
}

# 0) Engine: the macOS client embeds engine/rustdesk/target/release/liblibrustdesk.dylib
#    (Xcode project) and the server bundles target/release/rustdesk. Build both here so
#    the packages never ship a stale engine (the client dylib needs the `flutter` feature).
export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg}"   # scrap/build.rs needs libyuv from vcpkg
#    scrap/build.rs would link from $VCPKG_INSTALLED_ROOT if set, hwcodec and magnum-opus
#    never do: unset, all three link the $VCPKG_ROOT/installed the codec check below reads.
unset VCPKG_INSTALLED_ROOT
#    `hwcodec` = hardware H264/H265 through ffmpeg, which the hwcodec crate links from
#    $VCPKG_ROOT/installed (VideoToolbox here; the iOS and Android builds already had it).
#    Without it everything was VP9 in software, even at 3440x1440.
#    The client dylib is linked WITHOUT cargo's `strip = true` and stripped with Xcode's
#    `strip -x` afterwards: rustc's own strip leaves the LINKEDIT string pool 4-byte
#    aligned and Xcode 27's linker refuses to link the app against it ("ld: mis-aligned
#    LINKEDIT string pool"); Xcode's strip keeps it 8-byte aligned (same final size).
#    `screencapturekit` on the server binary only: host sound is the Mac's system audio,
#    never its microphone (decision 0008; host_sound.rs). The client library keeps
#    capturing the controller's mic. The feature's cidre crate needs full Xcode.
#    MACOSX_DEPLOYMENT_TARGET: without it, Rust 1.81's link step and cc-rs take the SDK's
#    version (27.2 with Xcode 27.2), and macOS refuses to start the engine on any older Mac.
#    Each engine binary is built for the macOS its app declares (decision 0039): the client
#    library for CLIENT_MACOS, rdmcd for SERVER_MACOS. Below 15.0 that needs three things,
#    each checked here before anything is signed:
#    - codec libraries (hwcodec's ffmpeg, opus, libvpx, aom, libyuv) built for CLIENT_MACOS
#      or older: engine/rustdesk/res/vcpkg-triplets/arm64-osx.cmake sets it, and
#      release/README.md has the command that rebuilds them;
#    - compiler-rt, for macos_camera_capture.mm's @available(macOS 14.0) check: build.rs links
#      libclang_rt.osx.a, which Rust 1.81's link step leaves out;
#    - no strong import newer than the binary's macOS (release/check-macos-imports.sh): Rust
#      links framework symbols strongly, and macOS won't start a binary missing one. rdmcd's
#      SCStreamErrorDomain (ScreenCaptureKit) is 12.3.
CLIENT_MACOS=12.0   # client/macos: Runner.xcodeproj and Podfile; Xcode 27 goes no lower
SERVER_MACOS=14.0   # server-mac: Info.plist and Package.swift
macos_minos() { vtool -show-build "$1" | awk '$1 == "minos" { print $2; exit }'; }
macos_le() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }   # $1 <= $2
CODECS="$VCPKG_ROOT/installed/arm64-osx/lib"
if ! ls "$CODECS"/*.a > /dev/null 2>&1; then echo "ERROR: no codec libraries in $CODECS (release/README.md)"; exit 1; fi
CODECS_MACOS=$(for a in "$CODECS"/*.a; do otool -l "$a"; done | awk '$1 == "minos" { print $2 }' | sort -V | tail -1)
if [ -z "$CODECS_MACOS" ] || ! macos_le "$CODECS_MACOS" "$CLIENT_MACOS"; then
  echo "ERROR: the codec libraries in $CODECS need macOS ${CODECS_MACOS:-?}, newer than $CLIENT_MACOS: rebuild them (release/README.md)"; exit 1
fi
#    Libraries from before the triplet's -ffile-prefix-map (#109) would fail
#    check-build-paths.sh only after both engine builds: stop here instead. Their configure
#    lines name vcpkg's packages and installed folders, never buildtrees.
UNMAPPED=$(for a in "$CODECS"/*.a; do LC_ALL=C grep -aoE '[A-Za-z0-9._+@/-]*/buildtrees/(aom|ffmpeg|libjpeg-turbo|libvpx|libyuv|opus)/' "$a" || true; done \
  | { grep -vc '^/vcpkg/buildtrees/' || true; })
if [ "$UNMAPPED" != 0 ]; then
  echo "ERROR: the codec libraries in $CODECS have $UNMAPPED source path(s) not mapped to /vcpkg/: rebuild them with the overlay triplet (release/README.md)"; exit 1
fi
#    No path of this Mac and no LC_RPATH into its Rust toolchain in the engine (#109):
#    - Upstream's `[profile.release] rpath = true` (engine/rustdesk/Cargo.toml) gives both
#      binaries an LC_RPATH to rustup's lib/rustlib folder, relative to target/release. They
#      load no Rust dylib (otool -L), and the controller disables library validation, so
#      CARGO_PROFILE_RELEASE_RPATH=false leaves it out. rpath = true is also what gives the
#      client library its @rpath install name, which the Runner records when Xcode links it:
#      without it ld writes the absolute target/release/deps path, so the library's build
#      passes the install name itself (checked below).
#    - --remap-path-prefix for this checkout, CARGO_HOME and RUSTUP_HOME: panic messages and
#      file!() carry the source path of every crate (path, crates.io and git). It goes in
#      CARGO_TARGET_<host>_RUSTFLAGS, which cargo adds to .cargo/config.toml's
#      target.'cfg(target_os="macos")' rustflags. RUSTFLAGS or CARGO_ENCODED_RUSTFLAGS would
#      replace those and drop the __CGPreLoginApp section rdmcd needs at the login window
#      (checked below). Cargo splits the variable at spaces, so no path may have one.
#    - The codec libraries come without vcpkg's folders in their asserts: the overlay triplet
#      builds them with -ffile-prefix-map. Libraries built before it stop the release above.
#    What stays, by choice, is in release/check-build-paths.sh.
if [ -n "${RUSTFLAGS+x}${CARGO_ENCODED_RUSTFLAGS+x}" ]; then   # set at all, even empty, cargo uses it
  echo "ERROR: unset RUSTFLAGS and CARGO_ENCODED_RUSTFLAGS: they replace engine/rustdesk/.cargo/config.toml's rustflags and the remap"; exit 1
fi
HOST_TRIPLE=$(rustc -vV | sed -n 's/^host: //p')
REMAP=""
for p in "${CARGO_HOME:-$HOME/.cargo}=/cargo" "${RUSTUP_HOME:-$HOME/.rustup}=/rustup" \
         "$ROOT=/rdmc" "$(cd "$ROOT" && pwd -P)=/rdmc"; do
  case "$p" in *[[:space:]]*) echo "ERROR: --remap-path-prefix can't take a path with a space: $p"; exit 1;; esac
  REMAP="$REMAP --remap-path-prefix=$p"
done
# The crates that use the codec libraries keep the path and headers of their last build, and
# cargo doesn't see either change: build them again, so what gets linked is what was checked.
( cd "$ROOT/engine/rustdesk" \
  && export CARGO_PROFILE_RELEASE_RPATH=false "CARGO_TARGET_$(printf '%s' "$HOST_TRIPLE" | tr 'a-z-' 'A-Z_')_RUSTFLAGS=${REMAP# }" \
  && cargo clean --release -p scrap -p hwcodec -p magnum-opus \
  && MACOSX_DEPLOYMENT_TARGET="$CLIENT_MACOS" CARGO_PROFILE_RELEASE_STRIP=false cargo rustc --release --features flutter,hwcodec --lib \
       -- -C link-arg=-Wl,-install_name,@rpath/liblibrustdesk.dylib \
  && strip -x target/release/liblibrustdesk.dylib \
  && MACOSX_DEPLOYMENT_TARGET="$SERVER_MACOS" cargo build --release --features hwcodec,screencapturekit --bin rustdesk )
check_engine_macos() { # check_engine_macos <binary> <macOS>
  local minos; minos=$(macos_minos "$1")
  if [ "$minos" != "$2" ]; then
    echo "ERROR: $(basename "$1") needs macOS ${minos:-?}, not $2 (MACOSX_DEPLOYMENT_TARGET)"; exit 1
  fi
  bash "$ROOT/release/check-macos-imports.sh" "$1" "$2" || exit 1
}
check_engine_macos "$ROOT/engine/rustdesk/target/release/liblibrustdesk.dylib" "$CLIENT_MACOS"
check_engine_macos "$ROOT/engine/rustdesk/target/release/rustdesk" "$SERVER_MACOS"
# The install name the Runner will load the library by, and the section the login window
# looks for in rdmcd (see the engine build above).
ENGINE_ID=$(otool -D "$ROOT/engine/rustdesk/target/release/liblibrustdesk.dylib" | sed -n 2p)
if [ "$ENGINE_ID" != "@rpath/liblibrustdesk.dylib" ]; then
  echo "ERROR: liblibrustdesk.dylib's install name is ${ENGINE_ID:-?}, not @rpath/liblibrustdesk.dylib"; exit 1
fi
if ! otool -l "$ROOT/engine/rustdesk/target/release/rustdesk" | grep -c 'segname __CGPreLoginApp' > /dev/null; then   # -c reads it all: no SIGPIPE under pipefail
  echo "ERROR: rdmcd has no __CGPreLoginApp section (engine/rustdesk/.cargo/config.toml's rustflags were replaced)"; exit 1
fi
bash "$ROOT/release/check-build-paths.sh" \
  "$ROOT/engine/rustdesk/target/release/liblibrustdesk.dylib" "$ROOT/engine/rustdesk/target/release/rustdesk" || exit 1
echo "engine: client library macOS $CLIENT_MACOS, rdmcd macOS $SERVER_MACOS, codec libraries $CODECS_MACOS"
# Each app must declare the macOS its engine is built for, and nothing inside it may need a
# newer one: LSMinimumSystemVersion (server-mac/Info.plist; the client's comes from its
# Runner project), the main executable's minimum (Package.swift, Runner project), and every
# other Mach-O's (the engine, the Podfile's pods, the camera extension, the mic driver).
check_bundle_macos() { # check_bundle_macos <App.app> <macOS>
  local app="$1" want="$2" plist exe minos f a m
  plist=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist" 2>/dev/null || true)
  exe="$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")"
  minos=$(macos_minos "$exe")
  if [ "$plist" != "$want" ] || [ "$minos" != "$want" ]; then
    echo "ERROR: $(basename "$app") declares macOS ${plist:-?} and its executable needs ${minos:-?}, not $want"; exit 1
  fi
  while IFS= read -r -d '' f; do
    case "$(file -b "$f")" in Mach-O*) ;; *) continue ;; esac
    for a in $(lipo -archs "$f"); do
      m=$(vtool -arch "$a" -show-build "$f" | awk '$1 == "minos" { print $2; exit }')
      if [ -z "$m" ] || ! macos_le "$m" "$want"; then
        echo "ERROR: ${f#"$app/"} ($a) needs macOS ${m:-?}, newer than $(basename "$app")'s $want"; exit 1
      fi
    done
  done < <(find "$app" -type f -print0)
  echo "$(basename "$app"): macOS $want or later"
}

# 1) Android
if [ $SKIP_ANDROID = 0 ]; then
  bash "$ROOT/tools/build-android.sh"
  cp "$ROOT/tools/out/remotedisplay-client-android-arm64.apk" "$OUT/RDMC-$VER-android-arm64.apk"
  echo "apk: $OUT/RDMC-$VER-android-arm64.apk"
fi

# 2) macOS client (signed by build-sign.sh with the team's identity, hardened runtime)
if [ $SKIP_CLIENT = 0 ]; then
  ( cd "$ROOT/client" && SIGN_ID="$SIGN_ID" bash ./build-sign.sh )
  CLIENT_APP="$ROOT/client/build/macos/Build/Products/Release/RemoteDisplayMC.app"
  STAGED="$ROOT/client/build/macos/Build/Products/Release/Remote Display MC.app"
  rm -rf "$STAGED"; cp -R "$CLIENT_APP" "$STAGED"
  check_bundle_macos "$STAGED" "$CLIENT_MACOS"
  bash "$ROOT/release/check-build-paths.sh" "$STAGED" || exit 1
  notarize_app "$STAGED"
  make_dmg "$STAGED" "$OUT/RDMC-$VER-macos-client.dmg" "Remote Display MC"
fi

# 3) macOS Server (stable signing by the team; the identity lives in the dedicated
#    signing keychain, so no keychain prompt)
if [ $SKIP_SERVER = 0 ]; then
  ENGINE_BIN="${ENGINE_BIN:-$ROOT/engine/rustdesk/target/release/rustdesk}"
  ( cd "$ROOT/server-mac" && make sign ENGINE_BIN="$ENGINE_BIN" TEAM_ID="$TEAM_ID" ${SIGN_ID:+SIGN_ID="$SIGN_ID"} \
      ${RD_SERVER_PROFILE:+APP_PROFILE="$RD_SERVER_PROFILE"} ${RD_CAMERA_PROFILE:+EXT_PROFILE="$RD_CAMERA_PROFILE"} )
  check_bundle_macos "$ROOT/server-mac/.build/Remote Display MC Server.app" "$SERVER_MACOS"
  # The rdmcd it ships: ENGINE_BIN may be another binary than the one checked above.
  bash "$ROOT/release/check-macos-imports.sh" \
    "$ROOT/server-mac/.build/Remote Display MC Server.app/Contents/MacOS/rdmcd" "$SERVER_MACOS" || exit 1
  bash "$ROOT/release/check-build-paths.sh" "$ROOT/server-mac/.build/Remote Display MC Server.app" || exit 1
  notarize_app "$ROOT/server-mac/.build/Remote Display MC Server.app"
  make_dmg "$ROOT/server-mac/.build/Remote Display MC Server.app" "$OUT/RDMC-Server-$VER-macos.dmg" "Remote Display MC Server" \
    "$ROOT/server-mac/AudioDriver/BlackHole/LICENSE" BlackHole-LICENSE.txt
fi

# 4) iOS: signed build (development) packaged as a .ipa (Payload/). Install with
#    xcrun devicectl device install app --device <UDID> RDMC-<ver>-ios.ipa
#    (or Finder / Apple Configurator). The device must be in the development profile.
if [ $SKIP_IOS = 0 ]; then
  bash "$ROOT/tools/build-ios.sh"
  IOS_APP="$ROOT/client/build/ios/iphoneos/Runner.app"
  stage=$(mktemp -d); mkdir -p "$stage/Payload"; cp -R "$IOS_APP" "$stage/Payload/"
  ( cd "$stage" && rm -f "$OUT/RDMC-$VER-ios.ipa" && zip -qr "$OUT/RDMC-$VER-ios.ipa" Payload )
  rm -rf "$stage"; echo "ipa: $OUT/RDMC-$VER-ios.ipa"
fi

echo "OK -> $OUT"; ls -la "$OUT"/RDMC-*

# 5) Upload to GitHub Releases in $RELEASE_REPO (gh authenticated as an account that can publish there).
if [ "$UPLOAD" = 1 ]; then
  TAG="v$VER"
  # The release's source archives come from its tag, so the tag goes on the commit these files
  # were built from; without --target GitHub tags the default branch's head (AGPL: the source
  # offered has to match the binaries). The commit has to be on GitHub already.
  SHA="$(git -C "$ROOT" rev-parse HEAD)"
  git -C "$ROOT" branch -r --contains "$SHA" | grep -q . \
    || { echo "ERROR: $SHA isn't pushed; push it, then run with --upload again"; exit 1; }
  [ -z "$(git -C "$ROOT" status --porcelain --untracked-files=no)" ] \
    || echo "WARNING: uncommitted changes: these files may not match $SHA"
  # A tag that already names another commit (a fork inherits the original's v<ver> tags) would
  # put these files beside someone else's source: bump the version instead.
  # (For a missing tag gh prints an error body, not a commit: keep only a commit id.)
  TAG_SHA="$(gh api "repos/$RELEASE_REPO/commits/$TAG" --jq .sha 2>/dev/null | grep -E '^[0-9a-f]{40}$' || true)"
  if [ -n "$TAG_SHA" ] && [ "$TAG_SHA" != "$SHA" ]; then
    echo "ERROR: $TAG in $RELEASE_REPO is commit $TAG_SHA, not $SHA; bump the version"; exit 1
  fi
  # FFmpeg's source goes beside the binaries that contain it (LGPL 2.1 section 6(d);
  # THIRD-PARTY-LICENSES.txt says so, #106): the archive the build used, as vcpkg named it,
  # checked against the SHA-512 that the port pins.
  FF_PORT="$ROOT/engine/rustdesk/res/vcpkg/ffmpeg"
  FF_VER="$(sed -n 's/^ *"version": *"\(.*\)",*$/\1/p' "$FF_PORT/vcpkg.json")"
  FF_SRC="$VCPKG_ROOT/downloads/ffmpeg-ffmpeg-n$FF_VER.tar.gz"
  FF_SHA="$(awk '$1 == "SHA512" {print $2}' "$FF_PORT/portfile.cmake")"
  [ -n "$FF_VER" ] && [ -n "$FF_SHA" ] \
    && [ "$(shasum -a 512 "$FF_SRC" 2>/dev/null | cut -d' ' -f1)" = "$FF_SHA" ] \
    || { echo "ERROR: $FF_SRC is missing or isn't the archive that $FF_PORT/portfile.cmake pins"; exit 1; }
  if ! gh release view "$TAG" --repo "$RELEASE_REPO" >/dev/null 2>&1; then
    gh release create "$TAG" --repo "$RELEASE_REPO" --target "$SHA" --title "Remote Display MC $VER" --notes "Build $VER."
  fi
  # Upload only THIS version's artifacts (don't overwrite Windows's if they're already there).
  FILES=("$OUT"/RDMC-*"$VER"-*)   # "-*": 1.0.16-paq.1 leaves 1.0.16-paq.10's files out
  [ -e "${FILES[0]}" ] && gh release upload "$TAG" "${FILES[@]}" "$FF_SRC" --repo "$RELEASE_REPO" --clobber
  echo "uploaded to GitHub Releases ($TAG)"
fi
