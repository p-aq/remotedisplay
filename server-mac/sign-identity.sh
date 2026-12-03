#!/bin/bash
# Prints the code-signing identity to use for Remote Display MC, chosen by TEAM, never by
# name: a Mac can hold certificates of several teams, and only the one team-id.sh names
# (RD_TEAM_ID, else signing.env) may sign this project; never the first match in the
# keychain. A "Developer ID Application" certificate of that team wins (distribution
# outside the App Store); otherwise its "Apple Development" one. Exit 0 with the name on
# stdout, 1 if no team is set or the team has no identity (callers under `set -e` rely on
# that; they then sign ad hoc).
# Usage: sign-identity.sh [TEAM_ID]   (default: team-id.sh's answer)
TEAM="${1:-$("$(dirname "$0")/team-id.sh")}"
[ -n "$TEAM" ] || exit 1
pick() { # $1 = certificate kind; no pipe into `while` (a `return` there only leaves the subshell)
  local name ou
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    ou=$(security find-certificate -c "$name" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU=\([A-Z0-9]*\).*/\1/p')
    if [ "$ou" = "$TEAM" ]; then echo "$name"; return 0; fi
  done < <(security find-identity -v -p codesigning 2>/dev/null | grep -o "\"$1: [^\"]*\"" | tr -d '"')
  return 1
}
pick "Developer ID Application" || pick "Apple Development"
