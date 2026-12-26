#!/bin/bash
# Installs the headless Remote Display MC host on the Mac (run ON the Mac).
# Usage: bash install-host.sh [--no-password]
#
# Headless alternative (no menu bar) to server-mac/'s "Remote Display MC Server.app".
# The two share port 21118 and the IPC socket, so they are MUTUALLY EXCLUSIVE:
# this script boots out the app before starting to avoid a double bind.
#
# The password is never an argument, which every user's `ps` and the shell history would show
# (decision 0045): it is asked on the terminal without echo, or read from stdin, one line each:
# the current password when one is set (an empty line keeps it), then the new one. Setting the
# first password, macOS asks for Touch ID or the login password (decision 0044). Remove it all
# with uninstall.sh --server.
set -e

SET_PASSWORD=1
[ "${1:-}" = "--no-password" ] && SET_PASSWORD=0
[ $# -gt 0 ] && [ "$1" != "--no-password" ] && {
  echo "Usage: install-host.sh [--no-password]   (the password is asked, never an argument)" >&2
  exit 2
}
DIR="$(cd "$(dirname "$0")" && pwd)"
# Engine binary: this repository's build. Override with ENGINE_BIN=<path> only for a binary you
# built from reviewed source.
INSTALL_DIR="$HOME/.local/share/rdmc"
CONF_DIR="$HOME/Library/Preferences/RemoteDisplayMC"
UID_NUM="$(id -u)"
BIN_SRC="${ENGINE_BIN:-$DIR/../../engine/rustdesk/target/release/rustdesk}"
test -x "$BIN_SRC" || { echo "ERROR: engine binary does not exist: $BIN_SRC (did it build? use ENGINE_BIN=<path>)"; exit 1; }

mkdir -p "$INSTALL_DIR" "$CONF_DIR" "$HOME/Library/LaunchAgents"
chmod 700 "$INSTALL_DIR"
cp -f "$BIN_SRC" "$INSTALL_DIR/rustdesk"

# Always with the hardened runtime, which keeps other programs' code out of a process that holds
# Screen Recording and Accessibility (no DYLD_INSERT_LIBRARIES). A stable identity, if one exists,
# keeps those permissions across rebuilds. Create it once with Keychain Access: a "Code Signing"
# certificate named RemoteDisplaySign. Otherwise ad hoc, with an identifier no release uses.
if security find-identity -v -p codesigning 2>/dev/null | grep -q RemoteDisplaySign; then
    SIGN=RemoteDisplaySign IDENT=io.github.p-aq.rdmc.engine
else
    SIGN=- IDENT=io.github.p-aq.rdmc.engine.adhoc
    echo "WARNING: no RemoteDisplaySign certificate — signed ad hoc: the permissions are lost on every rebuild (see README)"
fi
codesign --force --sign "$SIGN" --identifier "$IDENT" --options runtime \
    --entitlements "$DIR/../../server-mac/Entitlements.plist" "$INSTALL_DIR/rustdesk"
echo "Engine signed ($IDENT, hardened runtime)"

# The configuration: written only when there is none. An existing one keeps the owner's keys
# (whitelist, switches); the engine puts the security keys back itself at every start
# (decision 0042), as the server app does.
CONF="$CONF_DIR/RemoteDisplayMC2.toml"
if [ ! -s "$CONF" ] || ! grep -q '[^[:space:]]' "$CONF"; then
    cp "$DIR/RemoteDisplayMC2.toml" "$CONF"
    chmod 600 "$CONF"
    echo "Configuration written: $CONF"
else
    echo "Configuration kept: $CONF"
fi

# Avoid conflicting with "Remote Display MC Server.app" (same port/IPC socket).
launchctl bootout "gui/$UID_NUM/io.github.p-aq.rdmc.server" 2>/dev/null || true

# LaunchAgent: starts with the session. Paths set with plutil, as strings: a path with & or <
# stays a path (decision 0045).
AGENT="$HOME/Library/LaunchAgents/io.github.p-aq.rdmc.engine.plist"
cp "$DIR/io.github.p-aq.rdmc.engine.plist" "$AGENT"
# -replace on an array index inserts, so the template's first argument goes, then the path.
plutil -remove ProgramArguments.0 "$AGENT"
plutil -insert ProgramArguments.0 -string "$INSTALL_DIR/rustdesk" "$AGENT"
plutil -replace StandardOutPath -string "$INSTALL_DIR/rustdesk.log" "$AGENT"
plutil -replace StandardErrorPath -string "$INSTALL_DIR/rustdesk.log" "$AGENT"
plutil -lint "$AGENT" >/dev/null
[ "$(plutil -extract ProgramArguments.0 raw -o - "$AGENT")" = "$INSTALL_DIR/rustdesk" ] &&
  [ "$(plutil -extract ProgramArguments.1 raw -o - "$AGENT")" = "--server" ] &&
  ! plutil -extract ProgramArguments.2 raw -o - "$AGENT" >/dev/null 2>&1 ||
  { echo "ERROR: the LaunchAgent's arguments came out wrong: $AGENT"; exit 1; }
launchctl bootout "gui/$UID_NUM/io.github.p-aq.rdmc.engine" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$AGENT"
launchctl kickstart -k "gui/$UID_NUM/io.github.p-aq.rdmc.engine"

[ "$SET_PASSWORD" = 1 ] || { echo "OK: host running on port 21118, password unchanged (log: $INSTALL_DIR/rustdesk.log)"; exit 0; }

# The engine must be up to take the password (it stores it, in the login Keychain).
for _ in $(seq 1 15); do
    OPTIONS="$("$INSTALL_DIR/rustdesk" --host-options 2>/dev/null || true)"
    case "$OPTIONS" in *'"rd-password-set"'*) break ;; esac
    sleep 1
done
case "$OPTIONS" in
  *'"rd-password-set":"Y"'*) HAS_PASSWORD=1 ;;
  *'"rd-password-set"'*) HAS_PASSWORD=0 ;;
  *) echo "ERROR: the engine did not answer (check $INSTALL_DIR/rustdesk.log)"; exit 1 ;;
esac

ask() { # $1 prompt; the answer in REPLY, without echo on a terminal
  if [ -t 0 ]; then
    IFS= read -rs -p "$1" REPLY; echo
  else
    IFS= read -r REPLY || REPLY=""
  fi
}
CURRENT=""
if [ "$HAS_PASSWORD" = 1 ]; then
    ask "Current password (Return keeps it): "
    CURRENT="$REPLY"
    [ -n "$CURRENT" ] || { echo "OK: host running on port 21118, password unchanged"; exit 0; }
fi
ask "New password (12 characters or more): "
NEW="$REPLY"
if [ -t 0 ]; then
    ask "The new password again: "
    [ "$REPLY" = "$NEW" ] || { echo "ERROR: the two new passwords differ; nothing changed"; exit 1; }
fi
[ ${#NEW} -ge 12 ] || { echo "ERROR: the password needs 12 characters or more; nothing changed"; exit 1; }
[ "$HAS_PASSWORD" = 1 ] || echo "macOS asks for Touch ID or this Mac's login password to confirm it's you."
# printf is bash's own: the passwords go to the engine's stdin, never onto a command line.
if [ "$HAS_PASSWORD" = 1 ]; then
    RESULT="$(printf '%s\n%s\n' "$CURRENT" "$NEW" | "$INSTALL_DIR/rustdesk" --set-lan-password 2>&1 || true)"
else
    RESULT="$(printf '%s\n' "$NEW" | "$INSTALL_DIR/rustdesk" --set-lan-password 2>&1 || true)"
fi
unset CURRENT NEW REPLY
case "$RESULT" in
  *"Done!"*) echo "Permanent password set" ;;
  *) echo "ERROR: the password was not set: $RESULT"; exit 1 ;;
esac

echo "OK: host running on port 21118 (log: $INSTALL_DIR/rustdesk.log)"
