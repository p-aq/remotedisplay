#!/bin/bash
# Remote Display MC live-session test (../README.md), on the Mac that hosts. AirDrop it in
# one folder with the server app (server-mac/.build/Remote Display MC Server.app), then run
# from Terminal there:
#
#   bash host.sh before   notes what's on this Mac, then moves the app to /Applications
#   bash host.sh after    removes only what the test added, and shows what differs
#
# It stops at "before" if Remote Display MC is already here, so it never deletes
# anything the test didn't add. The original Remote Display can stay: its files have
# other names (decision 0036), but its server must be off, or port 21118 is taken.
# "before" leaves installed.txt beside this script once the app is in place, "after"
# removes only with that file there, and deletes it when nothing of the test is left. Remote Display Camera can only be removed by the app
# (Settings › Remove Camera and Microphone), so "after" stops while it's still installed:
# deleting the app first would leave the extension behind.
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
MARK="$DIR/installed.txt"
APP="/Applications/Remote Display MC Server.app"
DRIVER="/Library/Audio/Plug-Ins/HAL/RemoteDisplayMicrophone.driver"
ID=io.github.p-aq.rdmc.server
CAMERA_ID=$ID.camera
OURS=(
  "$APP"
  "$HOME/Library/LaunchAgents/$ID.plist"
  "$HOME/Library/Preferences/RemoteDisplayMC"
  "$HOME/Library/Preferences/$ID.plist"
  "$HOME/Library/Logs/RemoteDisplayMCServer"
  "$HOME/Library/Logs/RemoteDisplayMC"
  "$HOME/Library/Application Support/rdmc-forwarding.json"
  "$HOME/Library/Application Support/rdmc-perms.json"
  "$HOME/Library/Application Support/rdmc-sessions.json"
  "$HOME/Library/Saved Application State/$ID.savedState"
  "$HOME/Library/Caches/$ID"
  "$HOME/Library/HTTPStorages/$ID"
  "$HOME/Library/HTTPStorages/$ID.binarycookies"
  "/tmp/RemoteDisplayMC-$(id -u)"   # its IPC folder before 1.0.16-paq.2
  "$(getconf DARWIN_USER_TEMP_DIR)RemoteDisplayMC"   # and since (decision 0044)
  "/tmp/RemoteDisplayMC-service"
  "$DRIVER"
)
# The engine keeps its secrets in the login keychain (decisions 0044, 0048): they go with the
# test. The password, and the two-factor key when two-factor login was turned on.
KEYCHAIN_SERVICE="Remote Display MC Server"; KEYCHAIN_ACCOUNTS="permanent-password two-factor"
keychain_item() { security find-generic-password -s "$KEYCHAIN_SERVICE" -a "$1" >/dev/null 2>&1; }

# Remote Display Camera's states as macOS lists them, one per line: "activated enabled",
# "activated waiting for user", "terminated waiting to uninstall on reboot"; nothing when
# macOS doesn't know it; "unknown" when the list can't be read or a line of ours has no
# state, so a failure never reads as "not installed".
camera_states() {
  local list
  list=$(systemextensionsctl list 2>/dev/null) || { echo unknown; return; }
  printf '%s\n' "$list" | grep -F "$CAMERA_ID (" | sed -n -e 's/.*\[\(.*\)\]$/\1/p' -e t -e 's/.*/unknown/p'
}

snapshot() {
  echo "## system"; sw_vers; uname -m
  for d in ~ ~/Library ~/Library/LaunchAgents ~/Library/Preferences ~/Library/Logs \
      "$HOME/Library/Application Support" "$HOME/Library/Saved Application State" \
      ~/Library/Caches ~/Library/HTTPStorages /Library/Audio/Plug-Ins/HAL /Applications; do
    echo "## $d"; ls -A "$d" 2>&1
  done
  echo "## /tmp RemoteDisplay"; ls -d /tmp/RemoteDisplay* "$(getconf DARWIN_USER_TEMP_DIR)"RemoteDisplay* 2>/dev/null
  echo "## keychain"
  for a in $KEYCHAIN_ACCOUNTS; do keychain_item "$a" && echo "$KEYCHAIN_SERVICE: $a"; done
  echo "## system extensions"; systemextensionsctl list 2>&1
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
  for a in $KEYCHAIN_ACCOUNTS; do
    keychain_item "$a" && { echo "Already here: the keychain item $KEYCHAIN_SERVICE: $a"; found=1; }
  done
  for s in $(camera_states | tr ' ' '_'); do
    if [ "$s" = unknown ]; then
      echo "Stopped: can't read this Mac's system extensions (systemextensionsctl list)."
      exit 1
    fi
    echo "Already here: Remote Display Camera [${s//_/ }]"; found=1
  done
  if [ "$found" = 1 ] && [ -f "$MARK" ]; then
    echo "Stopped: this folder's test is still installed. \"bash host.sh after\" removes it."
    exit 1
  elif [ "$found" = 1 ]; then
    echo "Stopped: Remote Display MC was already on this Mac. Tell Claude what's listed above."
    exit 1
  fi
  if lsof -nP -iTCP:21118 -sTCP:LISTEN 2>/dev/null | grep -q .; then
    echo "Stopped: something already listens on port 21118:"; lsof -nP -iTCP:21118 -sTCP:LISTEN
    exit 1
  fi
  snapshot > "$DIR/before.txt"
  mv "$DIR/Remote Display MC Server.app" /Applications/ || exit 1
  # AirDrop quarantines the app; this build isn't notarized, so Gatekeeper would block it.
  xattr -dr com.apple.quarantine "$APP"
  date > "$MARK"
  echo "Moved the app to /Applications. This Mac's addresses:"
  for i in en0 en1 en2; do ip=$(ipconfig getifaddr $i) && echo "  $i $ip"; done
  echo "Saved what was here in $DIR/before.txt. Now open Remote Display MC Server from Applications."
  ;;
after)
  if [ ! -f "$DIR/before.txt" ] || [ ! -f "$MARK" ]; then
    echo "Nothing removed: this folder has no test installed. \"bash host.sh before\" comes first."
    exit 1
  fi
  restart=0
  for s in $(camera_states | tr ' ' '_'); do
    case "$s" in
    terminated*) restart=1 ;;
    unknown)
      echo "Stopped: can't tell whether Remote Display Camera is installed"
      echo "(systemextensionsctl list). Nothing was removed."
      exit 1
      ;;
    *)
      echo "Stopped: Remote Display Camera is still installed [${s//_/ }]."
      echo "In Remote Display MC Server, open Settings and click Remove Camera and Microphone,"
      echo "then run this again. Nothing was removed."
      exit 1
      ;;
    esac
  done
  osascript -e "quit app id \"$ID\"" 2>/dev/null
  sleep 2
  launchctl bootout "gui/$(id -u)/$ID" 2>/dev/null
  pkill -f "$APP/Contents/" 2>/dev/null # the app, the engine and its helpers
  if [ -e "$DRIVER" ]; then
    echo "Remote Display Microphone is still installed; removing it needs your password:"
    sudo sh -c "rm -rf '$DRIVER' && (killall coreaudiod || true)"
  fi
  # tccutil finds the app through Launch Services, so reset before deleting it.
  [ -d "$APP" ] && tccutil reset All "$ID"
  # cfprefsd would write its cached copy back over a deleted plist.
  defaults delete "$ID" 2>/dev/null
  left=0
  for p in "${OURS[@]}"; do
    [ -e "$p" ] && rm -rf "$p" && echo "removed $p"
    [ -e "$p" ] && { echo "STILL HERE: $p"; left=1; }
  done
  for a in $KEYCHAIN_ACCOUNTS; do
    keychain_item "$a" || continue
    security delete-generic-password -s "$KEYCHAIN_SERVICE" -a "$a" >/dev/null 2>&1 \
      && echo "removed the keychain item $KEYCHAIN_SERVICE: $a"
    keychain_item "$a" && { echo "STILL HERE: the keychain item $KEYCHAIN_SERVICE: $a"; left=1; }
  done
  snapshot > "$DIR/after.txt"
  echo "== What differs from before (nothing below this line means all clean):"
  diff "$DIR/before.txt" "$DIR/after.txt"
  echo "== Check by hand in System Settings > Privacy & Security: remove any leftover"
  echo "   Remote Display MC Server or rdmcd entry under Screen & System Audio Recording"
  echo "   and Accessibility with the - button. Camera should list neither. Local Network may"
  echo "   keep an entry; macOS has no reset for it."
  if [ "$restart" = 1 ]; then
    echo "== Remote Display Camera finishes uninstalling when this Mac restarts. Restart, then"
    echo "   run \"bash host.sh after\" again: its system extensions should match before.txt."
  elif [ "$left" = 1 ]; then
    echo "== Something above is still here. Run \"bash host.sh after\" again."
  else
    rm -f "$MARK"
  fi
  ;;
*)
  echo "usage: $0 before|after"; exit 2
  ;;
esac
