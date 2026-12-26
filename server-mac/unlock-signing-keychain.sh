#!/bin/bash
# Unlocks the dedicated signing keychain described in ~/.config/remotedisplay/signing.env
# (RD_SIGNING_KEYCHAIN + RD_SIGNING_KEYCHAIN_PASSWORD). A custom keychain stays locked after a
# reboot or logout; without this, codesign pops a keychain password dialog on the build Mac and
# the release script hangs. No-op when the file or the variables are missing.
#
# The password never goes on a command line, where every user's `ps` would show it
# (decision 0045): bash's own printf (a builtin, no new process) pipes it to Security.framework's
# SecKeychainUnlock through Python's ctypes. Without RD_SIGNING_KEYCHAIN_PASSWORD, an already
# unlocked keychain is fine, and `security unlock-keychain` asks on the terminal otherwise.
ENV="$HOME/.config/remotedisplay/signing.env"
[ -f "$ENV" ] || exit 0
# The owner's own file, never in the repository.
# shellcheck source=/dev/null
. "$ENV"
[ -n "${RD_SIGNING_KEYCHAIN:-}" ] || exit 0
if [ -z "${RD_SIGNING_KEYCHAIN_PASSWORD:-}" ]; then
  security show-keychain-info "$RD_SIGNING_KEYCHAIN" >/dev/null 2>&1 && exit 0
  exec security unlock-keychain "$RD_SIGNING_KEYCHAIN"
fi
printf '%s' "$RD_SIGNING_KEYCHAIN_PASSWORD" | /usr/bin/python3 -I -c '
import ctypes, sys
sec = ctypes.CDLL("/System/Library/Frameworks/Security.framework/Security")
password = sys.stdin.buffer.read()
keychain = ctypes.c_void_p()
rc = sec.SecKeychainOpen(sys.argv[1].encode(), ctypes.byref(keychain))
if rc == 0:
    rc = sec.SecKeychainUnlock(keychain, ctypes.c_uint32(len(password)), password, ctypes.c_bool(True))
if rc != 0:
    sys.exit("unlock-signing-keychain.sh: could not unlock %s (OSStatus %d)" % (sys.argv[1], rc))
' "$RD_SIGNING_KEYCHAIN"
