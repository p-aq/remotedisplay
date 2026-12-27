#!/bin/bash
# Removes Remote Display MC from this Mac, for the user who runs it (decision 0045).
#
# Usage: uninstall.sh [--server] [--controller] [--dry-run] [--yes] [--app PATH]
#                     [--controller-app PATH] [--no-sudo]
#   --server         Remote Display MC Server (the host): its engine, LaunchAgent, logs, status
#                    files, settings, Keychain items and, with sudo, its microphone driver.
#   --controller     Remote Display MC (the controller): its settings, caches, saved passwords.
#                    Neither flag: both.
#   --dry-run        List what would be removed and what is left for you; change nothing.
#   --yes            Don't ask before removing.
#   --app PATH       The server app (default /Applications/Remote Display MC Server.app).
#   --controller-app PATH  The controller app (default /Applications/Remote Display MC.app).
#   --no-sudo        Leave the microphone driver (it needs an administrator); say so instead.
#   --from-app       Run by the server app's Uninstall: the app is running, removes its own
#                    defaults and microphone driver itself. Implies --yes and --no-sudo.
#
# Only this user's things: its own home folder (as $HOME says), its own processes, and a
# LaunchAgent only when the loaded one is this home's plist. The apps themselves are left for you
# to move to the Trash; so are the privacy permissions, which only you can remove. The folders
# both apps use go only when the other app isn't on this Mac: not at its path, nowhere Spotlight
# knows of outside a Trash, not running, and without its own settings here.
set -u

SERVER=0 CONTROLLER=0 DRY=0 YES=0 SUDO=1 FROM_APP=0
APP="/Applications/Remote Display MC Server.app"
CAPP="/Applications/Remote Display MC.app"
while [ $# -gt 0 ]; do
  case "$1" in
    --server) SERVER=1 ;;
    --controller) CONTROLLER=1 ;;
    --dry-run) DRY=1 ;;
    --yes) YES=1 ;;
    --no-sudo) SUDO=0 ;;
    --from-app) FROM_APP=1 YES=1 SUDO=0 ;;
    --app) shift; APP="${1:?--app needs a path}" ;;
    --controller-app) shift; CAPP="${1:?--controller-app needs a path}" ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "uninstall.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done
[ "$SERVER$CONTROLLER" = "00" ] && SERVER=1 CONTROLLER=1
APP="${APP%/}" CAPP="${CAPP%/}"

UID_NUM="$(id -u)"
SERVER_LABEL=io.github.p-aq.rdmc.server
HEADLESS_LABEL=io.github.p-aq.rdmc.engine
SERVER_DEFAULTS=io.github.p-aq.rdmc.server
CLIENT_ID=io.github.p-aq.rdmc.client
CLIENT_EXE=RemoteDisplayMC
DRIVER=/Library/Audio/Plug-Ins/HAL/RemoteDisplayMicrophone.driver
DRIVER_ID=io.github.p-aq.rdmc.server.mic
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
SHARED_PREFS="$HOME/Library/Preferences/RemoteDisplayMC"
SHARED_LOGS="$HOME/Library/Logs/RemoteDisplayMC"
USER_TEMP="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"

REMOVE=()   # paths
STOP=()     # "pattern" of this user's processes to stop
AGENTS=()   # "label|plist"
KEYS=()     # "service|account"
DEFAULTS=() # domains
LEFT=()     # sentences
SUDO_DRIVER=0

# A POSIX extended regex that matches only $1, for pgrep/pkill.
regex_quote() { printf '%s' "$1" | sed -e 's/[][\.*^$(){}?+|]/\\&/g'; }
running() { pgrep -U "$UID_NUM" -f "$1" >/dev/null 2>&1; }
add_path() { [ -e "$1" ] || [ -L "$1" ] && REMOVE+=("$1"); return 0; }
# The real home folder of this user, which `defaults` and cfprefsd use whatever $HOME says.
REAL_HOME="$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"

agent() { # $1 label, $2 plist in this home
  local loaded
  loaded="$(launchctl print "gui/$UID_NUM/$1" 2>/dev/null | awk -F' = ' '/^\tpath = /{print $2; exit}')"
  if [ -n "$loaded" ] && [ "$loaded" = "$2" ]; then
    AGENTS+=("$1|$2")
  elif [ -n "$loaded" ]; then
    LEFT+=("the loaded LaunchAgent $1 comes from $loaded, not from this home folder: left running")
  fi
  add_path "$2"
}

keychain_item() { # $1 service, $2 account
  [ -f "$KEYCHAIN" ] || return 0
  # Attributes only (no -g): no Keychain prompt.
  security find-generic-password -s "$1" -a "$2" "$KEYCHAIN" >/dev/null 2>&1 && KEYS+=("$1|$2")
  return 0
}

# The first copy of the app with bundle id $1 that Spotlight knows of, outside a Trash.
found_app() {
  local p
  while IFS= read -r p; do
    case "$p" in "$HOME/.Trash/"*|/.Trashes/*|/Volumes/*/.Trashes/*) continue ;; esac
    [ -d "$p" ] && { printf '%s\n' "$p"; return 0; }
  done < <(mdfind "kMDItemCFBundleIdentifier == '$1'" 2>/dev/null)
  return 1
}

# Why the server stays on this Mac, if it does: printed, for "left for you".
server_stays() {
  local found
  [ -d "$APP" ] && { echo "it is at $APP"; return 0; }
  found="$(found_app "$SERVER_DEFAULTS")" && { echo "it is at $found"; return 0; }
  running "/Contents/MacOS/(RemoteDisplayServer|rdmcd)( |$)" && { echo "it is running"; return 0; }
  [ -e "$HOME/.local/share/rdmc/rustdesk" ] && { echo "its headless engine is in ~/.local/share/rdmc"; return 0; }
  for f in "Preferences/$SERVER_DEFAULTS.plist" "LaunchAgents/$SERVER_LABEL.plist" "LaunchAgents/$HEADLESS_LABEL.plist"; do
    [ -e "$HOME/Library/$f" ] && { echo "its ~/Library/$f is still here"; return 0; }
  done
  return 1
}

# The same for the controller.
controller_stays() {
  local found
  [ -d "$CAPP" ] && { echo "it is at $CAPP"; return 0; }
  found="$(found_app "$CLIENT_ID")" && { echo "it is at $found"; return 0; }
  running "/Contents/MacOS/$CLIENT_EXE( |$)" && { echo "it is running"; return 0; }
  for f in "Preferences/$CLIENT_ID.plist" "Application Support/$CLIENT_ID"; do
    [ -e "$HOME/Library/$f" ] && { echo "its ~/Library/$f is still here"; return 0; }
  done
  return 1
}

# Whether an engine of this user runs that this run doesn't stop: another copy of the server.
other_engine() {
  local pid pattern ours
  for pid in $(pgrep -U "$UID_NUM" -f "/rdmcd --server( |$)"); do
    ours=0
    for pattern in "${STOP[@]+"${STOP[@]}"}"; do
      pgrep -U "$UID_NUM" -f "$pattern" | grep -qx "$pid" && ours=1
    done
    [ "$ours" = 0 ] && return 0
  done
  return 1
}

# ---- what there is ----
if [ "$SERVER" = 1 ]; then
  ENGINE_RE="^$(regex_quote "$APP/Contents/MacOS/rdmcd")( |$)"
  HEADLESS_RE="^$(regex_quote "$HOME/.local/share/rdmc/rustdesk")( |$)"
  # Any copy, wherever it is: a running app would set its service up again.
  if [ "$FROM_APP" = 0 ] && running "/Contents/MacOS/RemoteDisplayServer( |$)"; then
    echo "Remote Display MC Server is running: quit it first (menu bar icon, Quit), or use its Uninstall." >&2
    exit 1
  fi
  running "$ENGINE_RE" && STOP+=("$ENGINE_RE")
  running "$HEADLESS_RE" && STOP+=("$HEADLESS_RE")
  agent "$SERVER_LABEL" "$HOME/Library/LaunchAgents/$SERVER_LABEL.plist"
  agent "$HEADLESS_LABEL" "$HOME/Library/LaunchAgents/$HEADLESS_LABEL.plist"
  add_path "$HOME/Library/Logs/RemoteDisplayMCServer"
  for d in "Caches/$SERVER_DEFAULTS" "Saved Application State/$SERVER_DEFAULTS.savedState" \
           "HTTPStorages/$SERVER_DEFAULTS" "HTTPStorages/$SERVER_DEFAULTS.binarycookies"; do
    add_path "$HOME/Library/$d"
  done
  for f in rdmc-perms.json rdmc-forwarding.json rdmc-sessions.json; do
    add_path "$HOME/Library/Application Support/$f"
    add_path "$HOME/Library/Application Support/$f.tmp"
  done
  add_path "$HOME/.local/share/rdmc"
  keychain_item "Remote Display MC Server" permanent-password
  keychain_item "Remote Display MC Server" two-factor  # decision 0048
  [ "$FROM_APP" = 0 ] && DEFAULTS+=("$SERVER_DEFAULTS")
  if [ -d "$DRIVER" ]; then
    id_now="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$DRIVER/Contents/Info.plist" 2>/dev/null)"
    if [ "$id_now" = "$DRIVER_ID" ] && [ "$SUDO" = 1 ]; then
      SUDO_DRIVER=1
    elif [ "$id_now" = "$DRIVER_ID" ] && [ "$FROM_APP" = 0 ]; then
      LEFT+=("Remote Display Microphone ($DRIVER): run again without --no-sudo, or use the app's Remove Camera and Microphone")
    elif [ "$id_now" != "$DRIVER_ID" ]; then
      LEFT+=("$DRIVER is not this app's driver ($id_now): left alone")
    fi
  fi
  if systemextensionsctl list 2>/dev/null | grep -q "$SERVER_LABEL.camera"; then
    LEFT+=("Remote Display Camera: use the app's Remove Camera and Microphone, or move the app to the Trash in Finder (macOS then removes its camera)")
  fi
  LEFT+=("Screen Recording, Accessibility and Local Network entries for Remote Display MC Server: System Settings > Privacy & Security")
  [ -d "$APP" ] && LEFT+=("the app itself: move $APP to the Trash")
fi
if [ "$CONTROLLER" = 1 ]; then
  if running "/Contents/MacOS/$CLIENT_EXE( |$)"; then
    echo "Remote Display MC (the controller) is running: quit it first." >&2
    exit 1
  fi
  DEFAULTS+=("$CLIENT_ID")
  for d in "Application Support/$CLIENT_ID" "Caches/$CLIENT_ID" "Saved Application State/$CLIENT_ID.savedState" \
           "HTTPStorages/$CLIENT_ID" "HTTPStorages/$CLIENT_ID.binarycookies" "WebKit/$CLIENT_ID" "Containers/$CLIENT_ID"; do
    add_path "$HOME/Library/$d"
  done
  keychain_item "Remote Display MC" saved-passwords
  LEFT+=("Local Network and any other privacy entries for Remote Display MC: System Settings > Privacy & Security")
  [ -d "$CAPP" ] && LEFT+=("the app itself: move $CAPP to the Trash")
fi
# What both apps' engines share: the RemoteDisplayMC settings (the host's key and the
# controller's pinned host keys among them) and logs, and the IPC folders. Gone only once
# neither app stays; when in doubt, they stay.
SERVICE_IPC=/tmp/RemoteDisplayMC-service
SHARED=("$SHARED_PREFS" "$SHARED_LOGS" "/tmp/RemoteDisplayMC-$UID_NUM" "$SERVICE_IPC")
[ -n "$USER_TEMP" ] && SHARED+=("${USER_TEMP%/}/RemoteDisplayMC")
stays=""
if [ "$SERVER" = 0 ] && why="$(server_stays)"; then
  stays="Remote Display MC Server stays: $why"
elif [ "$CONTROLLER" = 0 ] && why="$(controller_stays)"; then
  stays="Remote Display MC stays: $why"
elif other_engine; then
  # Another copy's engine would lose its settings and its socket.
  stays="an engine of another copy of the server runs"
fi
# The server's key goes with its Keychain item; if the shared settings stay for the controller,
# so would the mark that two-factor login was on, and a server installed again would let no
# device in until it was turned off (decision 0048). Not while another copy's engine runs: it
# shares the item, and with the mark kept it fails closed rather than starting with it off.
MARKER=""
SHARED_SETTINGS="$SHARED_PREFS/RemoteDisplayMC2.toml"
if [ "$SERVER" = 1 ] && [ -n "$stays" ] && ! other_engine \
    && grep -q "^rd-two-factor = " "$SHARED_SETTINGS" 2>/dev/null; then
  MARKER="$SHARED_SETTINGS"
fi
for p in "${SHARED[@]}"; do
  [ -e "$p" ] || [ -L "$p" ] || continue
  if [ -n "$stays" ]; then
    LEFT+=("$p: used by both apps, and $stays")
  elif [ "$p" = "$SERVICE_IPC" ] && [ "$(stat -f %u "$p")" != "$UID_NUM" ]; then
    LEFT+=("$p belongs to $(stat -f %Su "$p"), not to you: left alone")
  else
    REMOVE+=("$p")
  fi
done

# ---- the list ----
verb=$([ "$DRY" = 1 ] && echo "would" || echo "will")
for p in "${STOP[@]+"${STOP[@]}"}"; do echo "$verb stop: this user's processes matching $p"; done
for a in "${AGENTS[@]+"${AGENTS[@]}"}"; do echo "$verb unload: LaunchAgent ${a%%|*}"; done
for p in "${REMOVE[@]+"${REMOVE[@]}"}"; do echo "$verb remove: $p"; done
for k in "${KEYS[@]+"${KEYS[@]}"}"; do echo "$verb remove: Keychain item \"${k%%|*}\" (${k#*|}) in $KEYCHAIN"; done
for d in "${DEFAULTS[@]+"${DEFAULTS[@]}"}"; do
  [ -f "$HOME/Library/Preferences/$d.plist" ] && echo "$verb remove: the $d settings"
done
[ "$SUDO_DRIVER" = 1 ] && echo "$verb remove (with sudo): $DRIVER, then restart coreaudiod"
[ -n "$MARKER" ] && echo "$verb remove: the server's two-factor mark (rd-two-factor) from $MARKER"
for l in "${LEFT[@]+"${LEFT[@]}"}"; do echo "left for you: $l"; done
[ "$DRY" = 1 ] && exit 0

if [ "$YES" = 0 ]; then
  printf 'Remove these? [y/N] '
  read -r answer
  case "$answer" in y|Y|yes) ;; *) echo "Nothing removed."; exit 1 ;; esac
fi

# ---- removal ----
status=0
for a in "${AGENTS[@]+"${AGENTS[@]}"}"; do
  launchctl bootout "gui/$UID_NUM/${a%%|*}" 2>/dev/null && echo "unloaded: ${a%%|*}"
done
for p in "${STOP[@]+"${STOP[@]}"}"; do
  pkill -U "$UID_NUM" -f "$p" 2>/dev/null
  for _ in $(seq 1 40); do running "$p" || break; sleep 0.25; done
  running "$p" && pkill -KILL -U "$UID_NUM" -f "$p" 2>/dev/null
  # The connection manager (rdmcd --cm-no-ui) ignores SIGTERM.
  echo "stopped: $p"
done
for k in "${KEYS[@]+"${KEYS[@]}"}"; do
  if security delete-generic-password -s "${k%%|*}" -a "${k#*|}" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "removed: Keychain item \"${k%%|*}\""
  else
    echo "NOT removed: Keychain item \"${k%%|*}\"" >&2; status=1
  fi
done
for d in "${DEFAULTS[@]+"${DEFAULTS[@]}"}"; do
  plist="$HOME/Library/Preferences/$d.plist"
  [ -f "$plist" ] || continue
  if [ "$HOME" = "$REAL_HOME" ]; then
    defaults delete "$d" >/dev/null 2>&1 # through cfprefsd, which would write a cached copy back
  fi
  rm -f "$plist" && echo "removed: the $d settings"
done
for p in "${REMOVE[@]+"${REMOVE[@]}"}"; do
  if rm -rf "$p" 2>/dev/null && [ ! -e "$p" ]; then echo "removed: $p"; else echo "NOT removed: $p" >&2; status=1; fi
done
if [ -n "$MARKER" ]; then
  if sed -i '' '/^rd-two-factor = /d' "$MARKER" && ! grep -q "^rd-two-factor = " "$MARKER"; then
    echo "removed: the server's two-factor mark from $MARKER"
  else
    echo "NOT removed: the server's two-factor mark from $MARKER" >&2; status=1
  fi
fi
if [ "$SUDO_DRIVER" = 1 ]; then
  echo "Removing Remote Display Microphone needs an administrator: sudo asks for your password."
  if sudo rm -rf "$DRIVER" && sudo killall coreaudiod 2>/dev/null; [ ! -e "$DRIVER" ]; then
    echo "removed: $DRIVER"
  else
    echo "NOT removed: $DRIVER" >&2; status=1
  fi
fi
for l in "${LEFT[@]+"${LEFT[@]}"}"; do echo "left for you: $l"; done
exit $status
