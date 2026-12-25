#!/bin/bash
# Check upstream RustDesk for new releases and dry-run an update. Touches nothing:
# no commits, no changes to the index or the working tree (it may fetch upstream
# commits and pin them under refs/upstream/, refs/hbb_common/ and refs/cpal/).
# Usage:
#   bash engine/check.sh                  → list upstream release tags newer than BASELINE
#   bash engine/check.sh <tag-or-sha>     → would our diff re-apply cleanly on it? (3-way, in a temp index)
set -e
ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
source engine/lib.sh
BASE=$(read_baseline)

if [ $# -eq 0 ]; then
    ensure_upstream_commit "$BASE"
    echo "baseline: upstream ${BASE:0:10}, version $(upstream_version_of "$BASE"): $(awk 'NF { $1 = ""; sub(/^ +/, ""); print; exit }' engine/BASELINE)"
    NEWER=$(upstream_tags_newer_than "$BASE")
    if [ -z "$NEWER" ]; then
        echo "up to date: no upstream release newer than the baseline"
        exit 0
    fi
    echo "newer upstream releases (tag, commit):"
    echo "$NEWER" | awk '{ print "  " $1 "  " substr($2, 1, 10) }'
    echo "dry-run the latest with: bash engine/check.sh $(echo "$NEWER" | tail -1 | awk '{ print $1 }')"
    exit 0
fi

NEW=$(resolve_upstream "$1")
ensure_upstream_commit "$BASE"
ensure_upstream_commit "$NEW"
OLD_HBB=$(hbb_commit_of "$BASE"); NEW_HBB=$(hbb_commit_of "$NEW")
ensure_hbb_commit "$OLD_HBB"
ensure_hbb_commit "$NEW_HBB"
OLD_CPAL=$(cpal_commit_of "$BASE"); NEW_CPAL=$(cpal_commit_of "$NEW")
ensure_cpal_commit "$OLD_CPAL"
ensure_cpal_commit "$NEW_CPAL"

echo "upstream ${BASE:0:10} → ${NEW:0:10} ($1):$(git diff --shortstat "$BASE" "$NEW" -- . ':(exclude)libs/hbb_common')"
echo "hbb_common ${OLD_HBB:0:7} → ${NEW_HBB:0:7}:$(git diff --shortstat "$OLD_HBB" "$NEW_HBB")"
echo "cpal ${OLD_CPAL:0:7} → ${NEW_CPAL:0:7}:$(git diff --shortstat "$OLD_CPAL" "$NEW_CPAL")"

OURS=$(mktemp -t rustdesk-ours.XXXXXX)
our_diff HEAD "$BASE" "$OLD_HBB" "$OLD_CPAL" > "$OURS"
echo "our diff: $(grep -c '^diff --git' "$OURS") files"

# Pristine snapshot of NEW in a TEMPORARY index, then 3-way apply of our diff on it.
TMPIDX=$(mktemp -t rustdesk-idx.XXXXXX); rm -f "$TMPIDX"
LOG=$(mktemp -t rustdesk-apply.XXXXXX)
export GIT_INDEX_FILE="$TMPIDX"
stage_pristine_snapshot "$NEW" "$NEW_HBB" "$NEW_CPAL"
PRISTINE=$(git write-tree)
follow_moves "$OURS" "$PRISTINE"
RC=0
git apply --binary --cached --3way --directory=engine/rustdesk "$OURS" 2>"$LOG" || RC=$?
CONFLICTS=$(git ls-files -u | awk '{print $4}' | sort -u)
CHANGED=$(git diff --cached --name-only "$PRISTINE" | wc -l | tr -d ' ')
unset GIT_INDEX_FILE
rm -f "$TMPIDX"

# Note: "repository lacks the necessary blob to perform 3-way merge" in the log is
# expected noise for mode-only changes; git then falls back to direct application.
if [ -n "$CONFLICTS" ]; then
    echo "⚠ conflicts to resolve by hand ($(echo "$CONFLICTS" | wc -l | tr -d ' ') files; $CHANGED files touched):"
    echo "$CONFLICTS" | sed 's/^/  /'
    echo "the rest of our diff applies; update with: bash engine/update.sh $1"
    exit 2
elif [ "$RC" -ne 0 ]; then
    echo "✗ the patch could not be applied (git apply exit $RC; log: $LOG):"
    grep -E '^error:' "$LOG" | grep -v 'lacks the necessary blob' | head -20 | sed 's/^/  /'
    exit 1
else
    echo "✓ our diff re-applies cleanly on $1 ($CHANGED files, no conflicts)"
    echo "to update for real: bash engine/update.sh $1"
fi
