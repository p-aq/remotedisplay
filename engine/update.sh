#!/bin/bash
# Update engine/rustdesk/ to a new upstream RustDesk release, re-applying our changes on
# top with a 3-way merge.
#
# Usage: bash engine/update.sh <upstream-tag-or-full-sha>   (e.g. bash engine/update.sh 1.5.5)
# Preview first with: bash engine/check.sh <upstream-tag-or-full-sha>
#
# A tag is resolved to the commit it points to NOW in RustDesk's repo (never a local
# tag), and engine/BASELINE records that commit's full SHA: the baseline is a commit,
# not a name (decision 0043).
#
# Flow:
#   1. Compute OUR complete diff: upstream(baseline commit) → current engine/rustdesk/.
#      libs/hbb_common (a submodule upstream, vendored here) is diffed separately
#      against the submodule commit of the baseline, and libs/cpal against the commit
#      the baseline's Cargo.lock pins (see engine/lib.sh).
#   2. Replace engine/rustdesk/ with the pristine snapshot of the new commit — with its
#      hbb_common expanded in place of the gitlink and its cpal at libs/cpal — and
#      commit it ("engine: snapshot upstream X.Y.Z (<sha>)"): history always tells
#      upstream from ours. Only upstream's files are added (build artifacts living in
#      engine/ are untouched).
#   3. Re-apply our diff with `git apply --3way`. Where upstream touched the same
#      lines, conflicts are left marked to resolve by hand.
#   4. Update engine/BASELINE. The final commit is yours, after reviewing/resolving:
#      git commit (everything is already staged).
set -e
NEW_ARG="${1:?Usage: update.sh <upstream-tag-or-full-sha>  (e.g. 1.5.5)}"
ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
source engine/lib.sh
OLD=$(read_baseline)
OLD_NOTE=$(awk 'NF { $1 = ""; sub(/^ +/, ""); print; exit }' engine/BASELINE)

if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "ERROR: the working tree has uncommitted changes — commit or stash first."
    exit 1
fi

echo "→ resolving $NEW_ARG in RustDesk's repo…"
NEW=$(resolve_upstream "$NEW_ARG")
echo "→ fetching upstream ${OLD:0:10} (baseline) and ${NEW:0:10} ($NEW_ARG)…"
ensure_upstream_commit "$OLD"
ensure_upstream_commit "$NEW"
# BASELINE's note after the SHA: the tag asked for, else the version at that commit
# (kept as it was when the commit is the baseline itself, as in the self-test).
if ! is_sha "$NEW_ARG"; then
    NEW_NOTE=$NEW_ARG
elif [ "$NEW" = "$OLD" ] && [ -n "$OLD_NOTE" ]; then
    NEW_NOTE=$OLD_NOTE
else
    NEW_NOTE="version $(upstream_version_of "$NEW"), not a tag"
fi
NEW_NAME=$NEW_NOTE
OLD_HBB=$(hbb_commit_of "$OLD"); NEW_HBB=$(hbb_commit_of "$NEW")
echo "→ fetching hbb_common ${OLD_HBB:0:7} (old) and ${NEW_HBB:0:7} (new)…"
ensure_hbb_commit "$OLD_HBB"
ensure_hbb_commit "$NEW_HBB"
OLD_CPAL=$(cpal_commit_of "$OLD"); NEW_CPAL=$(cpal_commit_of "$NEW")
echo "→ fetching cpal ${OLD_CPAL:0:7} (old) and ${NEW_CPAL:0:7} (new)…"
ensure_cpal_commit "$OLD_CPAL"
ensure_cpal_commit "$NEW_CPAL"

echo "→ 1/4 extracting our diff (${OLD:0:10} + hbb_common ${OLD_HBB:0:7} + cpal ${OLD_CPAL:0:7} → current engine/rustdesk/)…"
OURS=$(mktemp -t rustdesk-ours.XXXXXX)
our_diff HEAD "$OLD" "$OLD_HBB" "$OLD_CPAL" > "$OURS"
echo "   $(grep -c '^diff --git' "$OURS") files of ours ($OURS)"

echo "→ 2/4 pristine snapshot of upstream $NEW_NAME (${NEW:0:10}) into engine/rustdesk/…"
git rm -rq engine/rustdesk
stage_pristine_snapshot "$NEW" "$NEW_HBB" "$NEW_CPAL"   # see engine/lib.sh
git commit -qm "engine: snapshot upstream $NEW_NAME (${NEW:0:10}) + hbb_common ${NEW_HBB:0:7} + cpal ${NEW_CPAL:0:7} (pristine, none of our changes)" \
    -m "Upstream commit: $NEW"
git checkout -q -- engine/rustdesk

echo "→ 3/4 re-applying our diff with 3-way (in the index)…"
follow_moves "$OURS" HEAD | sed 's/^/   /'
APPLYLOG=$(mktemp -t rustdesk-apply.XXXXXX)
# --cached: applies against the index — immune to CRLF/locks of the working tree.
git apply --binary --cached --3way --directory=engine/rustdesk "$OURS" 2>"$APPLYLOG" || true
CONFLICTS=$(git ls-files -u | awk '{print $4}' | sort -u)
# Files our diff deletes (.gitmodules) are gone from the index but still in the working tree,
# where `git add -A` would bring them back: delete them there too, conflicts or not.
git diff --cached --name-only --diff-filter=D HEAD -- engine/rustdesk \
    | while read -r f; do rm -f -- "$f"; done

if [ -n "$CONFLICTS" ]; then
    # What applied cleanly is only in the index so far: put it in the working tree too,
    # so the build sees it while the conflicts are resolved.
    git diff --name-only | sort -u | comm -23 - <(echo "$CONFLICTS") \
        | while read -r f; do git checkout -q -- "$f"; done
    echo "   ⚠ CONFLICTS (upstream touched the same lines we did):"
    echo "$CONFLICTS" | sed 's/^/     /'
    echo "   Materialize the markers with: git checkout -m -- <file>"
    echo "   (apply log: $APPLYLOG)"
elif git diff --cached --quiet; then
    echo "   ✗ ERROR: the apply changed nothing — check $APPLYLOG:"
    tail -5 "$APPLYLOG" | sed 's/^/     /'
    exit 1
else
    N=$(git diff --cached --name-only | wc -l | tr -d ' ')
    echo "   ✓ applied cleanly ($N files staged)"
    git checkout -q -- engine/rustdesk
fi

echo "→ 4/4 updating the baseline and recording the run in SYNC.md"
echo "$NEW $NEW_NOTE" > engine/BASELINE
NFILES=$(grep -c '^diff --git' "$OURS")
if [ -n "$CONFLICTS" ]; then
    RES="⚠ conflicts: $(echo "$CONFLICTS" | tr '
' ' ')"
else
    RES="✓ clean ($NFILES files re-applied)"
fi
printf '| %s | update **%s** → **%s** (upstream %s → %s, hbb_common %s → %s, cpal %s → %s) | %s |
' "$(date +%F)" "${OLD_NOTE:-${OLD:0:10}}" "$NEW_NAME" "${OLD:0:10}" "${NEW:0:10}" "${OLD_HBB:0:7}" "${NEW_HBB:0:7}" "${OLD_CPAL:0:7}" "${NEW_CPAL:0:7}" "$RES" >> engine/SYNC.md
git add engine/BASELINE engine/SYNC.md

echo
echo "DONE. Review (git status / git diff --cached), resolve conflicts if any,"
echo "build to verify, and commit:"
echo "  git commit -m 'engine: re-apply our changes on top of $NEW_NAME'"
