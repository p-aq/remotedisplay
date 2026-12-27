#!/bin/bash
# Show everything that is OURS in engine/rustdesk/ as a diff against the upstream snapshot
# (engine against the BASELINE commit + libs/hbb_common against that commit's submodule
# commit + libs/cpal against the commit that its Cargo.lock pins).
# Usage:
#   bash engine/diff.sh              → full diff (a single patch)
#   bash engine/diff.sh --stat       → per-file summary (the last blocks are libs/hbb_common, libs/cpal)
#   bash engine/diff.sh > ours.patch → export; re-apply with git apply --directory=engine/rustdesk
set -e
ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
source engine/lib.sh
BASE=$(read_baseline)
ensure_upstream_commit "$BASE"
HBB=$(hbb_commit_of "$BASE")
ensure_hbb_commit "$HBB"
CPAL=$(cpal_commit_of "$BASE")
ensure_cpal_commit "$CPAL"

# HEAD:engine/rustdesk is the tree of engine/rustdesk/; the baseline commit is the upstream tree.
if [ $# -gt 0 ] && [[ " $* " == *" --stat"* ]]; then
    git diff "$@" "$BASE" HEAD:engine/rustdesk -- . ':(exclude)libs/hbb_common' ':(exclude)libs/cpal'
    echo "libs/hbb_common (against rustdesk/hbb_common@${HBB:0:7}):"
    git diff "$@" "$HBB" HEAD:engine/rustdesk/libs/hbb_common
    echo "libs/cpal (against rustdesk-org/cpal@${CPAL:0:7}):"
    git diff "$@" "$CPAL" HEAD:engine/rustdesk/libs/cpal
else
    our_diff HEAD "$BASE" "$HBB" "$CPAL" "$@"
fi
