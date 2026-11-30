#!/bin/bash
# Prints the Apple team that signs Remote Display MC. In order:
#   1. RD_TEAM_ID in the environment;
#   2. RD_TEAM_ID in ~/.config/remotedisplay/signing.env (mode 600, outside the repository,
#      release/README.md "Signing and notarization").
# Nothing when neither sets it: the builds are then signed ad hoc. The team is never
# written into the repository, and no other project's team is assumed (decision 0036).
if [ -z "${RD_TEAM_ID:-}" ] && [ -f "$HOME/.config/remotedisplay/signing.env" ]; then
  RD_TEAM_ID="$(. "$HOME/.config/remotedisplay/signing.env" >/dev/null 2>&1; echo "${RD_TEAM_ID:-}")"
fi
echo "${RD_TEAM_ID:-}"
