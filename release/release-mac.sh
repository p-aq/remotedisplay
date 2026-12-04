#!/usr/bin/env bash
# Mac-side release: produces in release/out/ the artifacts that can only be
# built/signed on the Mac (graphical session: codesign needs the keychain):
#   RDMC-<ver>-android-arm64.apk         Android client (build-android.sh)
#   RDMC-<ver>-macos-client.dmg          macOS client (client/build-sign.sh + hdiutil)
#   RDMC-Server-<ver>-macos.dmg          Remote Display MC Server.app (server-mac/make sign)
#   RDMC-<ver>-ios.ipa                   iOS client signed with the development cert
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

make_dmg() { # make_dmg <App.app> <output.dmg> <volname>
  local app="$1" dmg="$2" vol="$3" stage
  stage=$(mktemp -d); cp -R "$app" "$stage/"; ln -s /Applications "$stage/Applications"
  # AGPL: ship the license text and the third-party notices with the binaries.
  cp "$ROOT/LICENSE" "$stage/LICENSE.txt"; cp "$ROOT/NOTICE.md" "$stage/NOTICE.md"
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
#    `hwcodec` = hardware H264/H265 through the prebuilt ffmpeg the hwcodec crate ships
#    (VideoToolbox here; the iOS and Android builds already had it). Without it everything
#    was VP9 in software, even at 3440x1440.
#    The client dylib is linked WITHOUT cargo's `strip = true` and stripped with Xcode's
#    `strip -x` afterwards: rustc's own strip leaves the LINKEDIT string pool 4-byte
#    aligned and Xcode 27's linker refuses to link the app against it ("ld: mis-aligned
#    LINKEDIT string pool"); Xcode's strip keeps it 8-byte aligned (same final size).
#    `screencapturekit` on the server binary only: host sound is the Mac's system audio,
#    never its microphone (decision 0008; host_sound.rs). The client library keeps
#    capturing the controller's mic. The feature's cidre crate needs full Xcode.
#    MACOSX_DEPLOYMENT_TARGET: without it, Rust 1.81's link step and cc-rs take the SDK's
#    version (27.2 with Xcode 27.2), and macOS refuses to start rdmcd on any older Mac.
#    15.0 is the lowest that links cleanly: the codec libraries (hwcodec's ffmpeg, opus,
#    libvpx, aom, libyuv) are built for 15.0, and below it macos_camera_capture.mm's
#    @available(macOS 14.0) check needs ___isPlatformVersionAtLeast, which Rust 1.81's link
#    step doesn't bring in. The check below stops the release if either binary asks for
#    another version, and check_bundle_macos if either app declares another (decision 0038).
ENGINE_MACOS="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
( cd "$ROOT/engine/rustdesk" \
  && export MACOSX_DEPLOYMENT_TARGET="$ENGINE_MACOS" \
  && CARGO_PROFILE_RELEASE_STRIP=false cargo build --release --features flutter,hwcodec --lib \
  && strip -x target/release/liblibrustdesk.dylib \
  && cargo build --release --features hwcodec,screencapturekit --bin rustdesk )
for b in "$ROOT/engine/rustdesk/target/release/liblibrustdesk.dylib" "$ROOT/engine/rustdesk/target/release/rustdesk"; do
  minos=$(vtool -show-build "$b" | awk '$1 == "minos" { print $2; exit }')
  if [ "$minos" != "$ENGINE_MACOS" ]; then
    echo "ERROR: $(basename "$b") needs macOS ${minos:-?}, not $ENGINE_MACOS (MACOSX_DEPLOYMENT_TARGET)"; exit 1
  fi
done
echo "engine: macOS $ENGINE_MACOS or later"
# Each app must declare the macOS its engine needs, or it installs on a Mac where the engine
# won't start: LSMinimumSystemVersion (server-mac/Info.plist; the client's comes from its
# Runner project) and the main executable's own minimum (Package.swift, Runner project).
check_bundle_macos() { # check_bundle_macos <App.app>
  local app="$1" plist exe minos
  plist=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist" 2>/dev/null || true)
  exe="$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")"
  minos=$(vtool -show-build "$exe" | awk '$1 == "minos" { print $2; exit }')
  if [ "$plist" != "$ENGINE_MACOS" ] || [ "$minos" != "$ENGINE_MACOS" ]; then
    echo "ERROR: $(basename "$app") declares macOS ${plist:-?} and its executable needs ${minos:-?}; its engine needs $ENGINE_MACOS"; exit 1
  fi
  echo "$(basename "$app"): macOS $ENGINE_MACOS or later"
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
  check_bundle_macos "$STAGED"
  notarize_app "$STAGED"
  make_dmg "$STAGED" "$OUT/RDMC-$VER-macos-client.dmg" "Remote Display MC"
fi

# 3) macOS Server (stable signing by the team; the identity lives in the dedicated
#    signing keychain, so no keychain prompt)
if [ $SKIP_SERVER = 0 ]; then
  ENGINE_BIN="${ENGINE_BIN:-$ROOT/engine/rustdesk/target/release/rustdesk}"
  ( cd "$ROOT/server-mac" && make sign ENGINE_BIN="$ENGINE_BIN" TEAM_ID="$TEAM_ID" ${SIGN_ID:+SIGN_ID="$SIGN_ID"} \
      ${RD_SERVER_PROFILE:+APP_PROFILE="$RD_SERVER_PROFILE"} ${RD_CAMERA_PROFILE:+EXT_PROFILE="$RD_CAMERA_PROFILE"} )
  check_bundle_macos "$ROOT/server-mac/.build/Remote Display MC Server.app"
  notarize_app "$ROOT/server-mac/.build/Remote Display MC Server.app"
  make_dmg "$ROOT/server-mac/.build/Remote Display MC Server.app" "$OUT/RDMC-Server-$VER-macos.dmg" "Remote Display MC Server"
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

echo "OK -> $OUT"; ls -la "$OUT" | grep -E "RDMC-"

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
  if ! gh release view "$TAG" --repo "$RELEASE_REPO" >/dev/null 2>&1; then
    gh release create "$TAG" --repo "$RELEASE_REPO" --target "$SHA" --title "Remote Display MC $VER" --notes "Build $VER."
  fi
  # Upload only THIS version's artifacts (don't overwrite Windows's if they're already there).
  FILES=("$OUT"/RDMC-*"$VER"-*)   # "-*": 1.0.16-paq.1 leaves 1.0.16-paq.10's files out
  [ -e "${FILES[0]}" ] && gh release upload "$TAG" "${FILES[@]}" --repo "$RELEASE_REPO" --clobber
  echo "uploaded to GitHub Releases ($TAG)"
fi
