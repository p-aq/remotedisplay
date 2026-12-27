#!/bin/bash
# Remote Display MC live-session test (../README.md), on the Mac that controls, when it isn't
# the Mac the client was built on. AirDrop it in one folder with the client
# (client/build/macos/Build/Products/Release/RemoteDisplayMC.app), then run from Terminal
# there:
#
#   bash controller.sh before   notes what's on this Mac, then moves the app to /Applications
#   bash controller.sh after    removes only what the test added, and shows what differs
#
# It stops at "before" if the client is already here, so it never deletes anything the
# test didn't add. The original Remote Display's client can stay: its files have other
# names (decision 0036). "before" leaves installed.txt beside this script once the app is
# in place, "after" removes only with that file there, and deletes it when nothing of the
# test is left.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
MARK="$DIR/installed.txt"
APP="/Applications/RemoteDisplayMC.app"
ID=io.github.p-aq.rdmc.client
OURS=(
  "$APP"
  "$HOME/Library/Preferences/RemoteDisplayMC"
  "$HOME/Library/Preferences/$ID.plist"
  "$HOME/Library/Logs/RemoteDisplayMC"
  "$HOME/Library/Application Support/$ID"
  "$HOME/Library/Saved Application State/$ID.savedState"
  "$HOME/Library/Caches/$ID"
  "$HOME/Library/HTTPStorages/$ID"
  "$HOME/Library/HTTPStorages/$ID.binarycookies"
  "/tmp/RemoteDisplayMC-$(id -u)"   # its IPC folder before 1.0.16-paq.2
  "$(getconf DARWIN_USER_TEMP_DIR)RemoteDisplayMC"   # and since (decision 0044)
)
# The engine keeps a secret in the login keychain (decision 0044): it goes with the test.
KEYCHAIN_SERVICE="Remote Display MC"; KEYCHAIN_ACCOUNT=saved-passwords
keychain_item() { security find-generic-password -s "$KEYCHAIN_SERVICE" -a "$KEYCHAIN_ACCOUNT" >/dev/null 2>&1; }

snapshot() {
  echo "## system"; sw_vers; uname -m
  for d in ~ ~/Library ~/Library/LaunchAgents ~/Library/Preferences ~/Library/Logs \
      "$HOME/Library/Application Support" "$HOME/Library/Saved Application State" \
      ~/Library/Caches ~/Library/HTTPStorages /Applications; do
    echo "## $d"; ls -A "$d" 2>&1
  done
  echo "## /tmp RemoteDisplay"; ls -d /tmp/RemoteDisplay* "$(getconf DARWIN_USER_TEMP_DIR)"RemoteDisplay* 2>/dev/null
  echo "## keychain"; keychain_item && echo "$KEYCHAIN_SERVICE: $KEYCHAIN_ACCOUNT"
  echo "## audio defaults"
  system_profiler SPAudioDataType 2>/dev/null \
    | grep -E "^        [^ ].*:$|Default (Input|Output|System Output) Device: Yes" | grep -B1 Default
  echo "## volume"; osascript -e 'get volume settings'
}

case "${1:-}" in
before)
  found=0
  for p in "${OURS[@]}"; do
    [ -e "$p" ] && { echo "Already here: $p"; found=1; }
  done
  keychain_item && { echo "Already here: the keychain item $KEYCHAIN_SERVICE"; found=1; }
  if [ "$found" = 1 ] && [ -f "$MARK" ]; then
    echo "Stopped: this folder's test is still installed. \"bash controller.sh after\" removes it."
    exit 1
  elif [ "$found" = 1 ]; then
    echo "Stopped: Remote Display MC was already on this Mac. Tell Claude what's listed above."
    exit 1
  fi
  snapshot > "$DIR/before.txt"
  mv "$DIR/RemoteDisplayMC.app" /Applications/ || exit 1
  # AirDrop quarantines the app; this build isn't notarized, so Gatekeeper would block it.
  xattr -dr com.apple.quarantine "$APP"
  date > "$MARK"
  echo "Saved what was here in $DIR/before.txt and moved RemoteDisplayMC to /Applications."
  echo "Open it from Applications, or with the test card as a camera:"
  echo "  open \"$APP\" --args --camera-test-pattern"
  ;;
after)
  if [ ! -f "$DIR/before.txt" ] || [ ! -f "$MARK" ]; then
    echo "Nothing removed: this folder has no test installed. \"bash controller.sh before\" comes first."
    exit 1
  fi
  osascript -e "quit app id \"$ID\"" 2>/dev/null
  sleep 2
  pkill -f "$APP/Contents/MacOS/" 2>/dev/null
  # tccutil finds the app through Launch Services, so reset before deleting it.
  [ -d "$APP" ] && tccutil reset All "$ID"
  defaults delete "$ID" 2>/dev/null
  left=0
  for p in "${OURS[@]}"; do
    [ -e "$p" ] && rm -rf "$p" && echo "removed $p"
    [ -e "$p" ] && { echo "STILL HERE: $p"; left=1; }
  done
  if keychain_item; then
    security delete-generic-password -s "$KEYCHAIN_SERVICE" -a "$KEYCHAIN_ACCOUNT" >/dev/null 2>&1 \
      && echo "removed the keychain item $KEYCHAIN_SERVICE"
    keychain_item && { echo "STILL HERE: the keychain item $KEYCHAIN_SERVICE"; left=1; }
  fi
  snapshot > "$DIR/after.txt"
  echo "== What differs from before (nothing below this line means all clean):"
  diff "$DIR/before.txt" "$DIR/after.txt"
  echo "== Check by hand in System Settings > Privacy & Security: Camera and Microphone"
  echo "   should no longer list RemoteDisplayMC. Local Network may keep an entry; macOS has"
  echo "   no reset for it."
  if [ "$left" = 1 ]; then
    echo "== Something above is still here. Run \"bash controller.sh after\" again."
  else
    rm -f "$MARK"
  fi
  ;;
*)
  echo "usage: $0 before|after"; exit 2
  ;;
esac
