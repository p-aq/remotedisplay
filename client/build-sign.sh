#!/bin/bash
# Builds and SIGNS the client. --deep signs every framework and library with the app's own
# identity. Signed ad hoc there is no team for them to share, so macOS's library validation
# would refuse FlutterMacOS.framework at launch ("Library not loaded"): an ad hoc build keeps
# disable-library-validation (Release.entitlements). Signed with the team's identity, every
# nested library carries the same team, so the build drops it (Release-team.entitlements):
# the app then loads no library of another team, with its camera and microphone permission
# (decision 0044).
set -e
export PATH="$HOME/flutter/bin:$PATH"   # Flutter 3.24.5
cd "$(dirname "$0")"
flutter build macos --release
APP=build/macos/Build/Products/Release/RemoteDisplayMC.app
# Xcode's build action (not an archive) leaves each Swift and Objective-C binary's debug map:
# STABS naming every source and object file by its absolute path on this Mac (the Runner and
# the pods; #109, decision 0040). strip -S takes out only those: the symbols stay, and the
# dSYMs Xcode made from the debug map are untouched. strip warns that the signature goes; the
# codesign below signs everything again.
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in Mach-O*) ;; *) continue ;; esac
  if nm -ap "$f" 2>/dev/null | grep -qE '^[0-9a-f]+ - [0-9a-f]{2} [0-9a-f]{4} +(SO|OSO) '; then strip -S "$f"; fi
done < <(find "$APP" -type f -print0)
# Sign with the team's identity when present (team-id.sh; Developer ID Application, else
# Apple Development — see server-mac/sign-identity.sh), ad-hoc otherwise. Never an
# identity of another organisation.
SIGN_ID="${SIGN_ID:-$(../server-mac/sign-identity.sh || true)}" # it exits 1 with no identity (set -e)
../server-mac/unlock-signing-keychain.sh || true
if [ -n "$SIGN_ID" ]; then echo "Signing with: $SIGN_ID"; else echo "WARNING: no identity of the team, ad-hoc signing"; SIGN_ID=-; fi
# --timestamp: secure timestamp, required by notarization (ignored for ad-hoc signing).
TS=--timestamp; [ "$SIGN_ID" = - ] && TS=
ENTITLEMENTS=macos/Runner/Release-team.entitlements; [ "$SIGN_ID" = - ] && ENTITLEMENTS=macos/Runner/Release.entitlements
codesign --force --deep --options runtime $TS \
  --entitlements "$ENTITLEMENTS" --sign "$SIGN_ID" "$APP"
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
echo "OK -> $APP  (cp -R to /Applications to install)"
