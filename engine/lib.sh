#!/bin/bash
# Shared helpers for diff.sh, update.sh and check.sh (meant to be `source`d, not run).
#
# libs/hbb_common is a git SUBMODULE upstream (rustdesk/hbb_common); in
# engine/rustdesk/ it is vendored (expanded into the tree). Its baseline is never
# written by hand: it is the commit the `libs/hbb_common` gitlink of the baseline
# upstream commit points to (`git ls-tree <sha> libs/hbb_common`).
#
# libs/cpal isn't in the upstream tree at all: upstream takes cpal from a branch of
# rustdesk-org/cpal and its Cargo.lock pins the commit. engine/rustdesk/ vendors it the
# same way (decision 0022), so its baseline is that pinned commit.
UPSTREAM_URL=https://github.com/rustdesk/rustdesk.git
HBB_URL=https://github.com/rustdesk/hbb_common.git
CPAL_URL=https://github.com/rustdesk-org/cpal.git

# Files upstream moved that our diff changes: "old new" paths under engine/rustdesk/,
# one pair per line. Our diff is made against the old baseline commit, where the file is
# still at "old"; follow_moves points it at "new" when the new snapshot has moved it there.
# 1.5.0 moved message.proto out of hbb_common into its new `base` crate.
UPSTREAM_MOVES="libs/hbb_common/protos/message.proto libs/base/protos/message.proto"

# engine/BASELINE holds the FULL upstream commit SHA that engine/rustdesk/ is a snapshot
# of, then optionally a note (what it is, e.g. the tag it was taken at). Never a tag
# name alone: tags move. Upstream's 1.5.1 tag moved 11 commits on after our snapshot
# (e1ca097 → 23e5bb4), so a script that trusted the name would have diffed our changes
# against the wrong tree and quietly reverted those commits (decision 0043).
is_sha() { # <string>: a full commit SHA, 40 lowercase hex digits
    [[ $1 =~ ^[0-9a-f]{40}$ ]]
}

# The SHA in engine/BASELINE (its first word), or an error.
read_baseline() {
    local b
    b=$(awk 'NF { print $1; exit }' engine/BASELINE 2>/dev/null)
    is_sha "$b" || {
        echo "ERROR: engine/BASELINE must start with the full upstream commit SHA (40 hex digits), found '${b:-nothing}'" >&2
        return 1
    }
    echo "$b"
}

# Upstream's version number at <sha>: the root Cargo.toml's package version.
upstream_version_of() { # <sha>
    git show "$1:Cargo.toml" | awk '/^\[package\]/{p=1; next} /^\[/{p=0} p && /^version *=/{gsub(/[" ]/, ""); sub(/^version=/, ""); print; exit}'
}

# The commit an upstream tag points to NOW (peeled, for annotated tags), asked of
# RustDesk's repo by URL, never read from a local tag, which may be stale (this repo's
# own refs/tags/1.5.1 is still e1ca097). In a fork's clone the remote named `upstream` is
# the fork's own upstream, not RustDesk, so the URL is used, as for hbb_common and cpal.
upstream_tag_commit() { # <tag>
    local out sha
    out=$(git ls-remote --tags "$UPSTREAM_URL" "refs/tags/$1" "refs/tags/$1^{}") || return 1
    sha=$(awk -v p="refs/tags/$1^{}" '$2 == p { print $1 }' <<< "$out")
    [ -n "$sha" ] || sha=$(awk -v t="refs/tags/$1" '$2 == t { print $1 }' <<< "$out")
    is_sha "$sha" || { echo "ERROR: upstream has no tag '$1'" >&2; return 1; }
    local mine
    mine=$(git rev-parse -q --verify "refs/tags/$1^{commit}" 2>/dev/null) || true
    if [ -n "$mine" ] && [ "$mine" != "$sha" ]; then
        echo "note: the local tag $1 is ${mine:0:10}, upstream's is ${sha:0:10} now: using upstream's" >&2
    fi
    echo "$sha"
}

# <tag-or-sha> as a full upstream commit SHA: a full SHA as given, a tag by upstream_tag_commit.
resolve_upstream() { # <tag-or-sha>
    if is_sha "$1"; then echo "$1"; else upstream_tag_commit "$1"; fi
}

# Fetch upstream commit <sha> if we do not have it (by URL and SHA, shallow), and pin it
# under refs/upstream/<sha> so that gc does not prune it, as hbb_common's and cpal's are.
ensure_upstream_commit() { # <sha>
    is_sha "$1" || { echo "ERROR: '$1' is not a full commit SHA" >&2; return 1; }
    if ! git cat-file -e "$1^{commit}" 2>/dev/null; then
        git fetch -q --depth 1 "$UPSTREAM_URL" "$1:refs/upstream/$1"
    fi
    git update-ref "refs/upstream/$1" "$1"
}

# Upstream release tags (x.y.z) newer than the snapshot at <sha>, oldest first, as
# "<tag> <sha>" lines: tags with a higher version, and tags with the same version on a
# different commit (a tag that moved on after the snapshot, as 1.5.1 did).
upstream_tags_newer_than() { # <sha>
    local ver
    ver=$(upstream_version_of "$1")
    git ls-remote --tags "$UPSTREAM_URL" | awk '
        { ref = $2; sub(/^refs\/tags\//, "", ref) }
        ref ~ /\^\{\}$/ { sub(/\^\{\}$/, "", ref); peeled[ref] = $1; next }
        { plain[ref] = $1 }
        END { for (r in plain) print r, (r in peeled ? peeled[r] : plain[r]) }' \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+ ' | sort -V \
        | awk -v v="$ver" -v b="$1" '
            function newer(a, c,  x, y, i) { split(a, x, "."); split(c, y, ".")
                for (i = 1; i <= 3; i++) if (x[i] + 0 != y[i] + 0) return x[i] + 0 > y[i] + 0
                return 0 }
            newer($1, v) || ($1 == v && $2 != b)'
}

# Points <patch>'s files at where upstream moved them, for each UPSTREAM_MOVES pair
# whose "new" is in <tree> (the new pristine snapshot, a tree of the whole repository)
# and whose "old" isn't. The patch keeps the old file's blob, so `git apply --3way` can
# still merge it.
follow_moves() { # <patch> <tree>
    local old new
    while read -r old new; do
        [ -n "$old" ] || continue
        git cat-file -e "$2:engine/rustdesk/$new" 2>/dev/null || continue
        git cat-file -e "$2:engine/rustdesk/$old" 2>/dev/null && continue
        OLD="$old" NEW="$new" perl -pi -e '
            s{^diff --git a/\Q$ENV{OLD}\E b/\Q$ENV{OLD}\E$}{diff --git a/$ENV{NEW} b/$ENV{NEW}};
            s{^--- a/\Q$ENV{OLD}\E$}{--- a/$ENV{NEW}};
            s{^\+\+\+ b/\Q$ENV{OLD}\E$}{+++ b/$ENV{NEW}};' "$1"
        echo "our $old follows upstream to $new"
    done <<< "$UPSTREAM_MOVES"
}

# hbb_common commit referenced by the upstream commit's gitlink.
hbb_commit_of() { # <sha>
    git ls-tree "$1" libs/hbb_common | awk '$2=="commit"{print $3}'
}

# Fetch that commit from the hbb_common repo (by SHA, shallow) and pin it under a
# ref so that gc does not prune it.
ensure_hbb_commit() { # <sha>
    [ -n "$1" ] || { echo "ERROR: the upstream commit has no libs/hbb_common gitlink" >&2; return 1; }
    git cat-file -e "$1^{commit}" 2>/dev/null || git fetch -q --depth 1 "$HBB_URL" "$1:refs/hbb_common/$1"
}

# cpal commit pinned by the upstream commit's Cargo.lock.
cpal_commit_of() { # <sha>
    git show "$1:Cargo.lock" | awk '/^name = "cpal"$/{f=1} f && /^source = /{sub(/.*#/, ""); sub(/"$/, ""); print; exit}'
}

# Fetch that commit from rustdesk-org/cpal (by SHA, shallow), pinned like hbb_common's.
ensure_cpal_commit() { # <sha>
    [ -n "$1" ] || { echo "ERROR: the upstream commit's Cargo.lock pins no cpal commit" >&2; return 1; }
    git cat-file -e "$1^{commit}" 2>/dev/null || git fetch -q --depth 1 "$CPAL_URL" "$1:refs/cpal/$1"
}

# Our complete diff as ONE patch applicable with `git apply --directory=engine/rustdesk`:
#   engine (without libs/hbb_common and libs/cpal) against the upstream commit + libs/hbb_common and
#   libs/cpal against their commits, with their path prefixes.
# <rev> is the monorepo revision (normally HEAD) whose engine/rustdesk/ is compared.
# Extra args (e.g. --stat) go to every diff; with no args, --binary.
our_diff() { # <rev> <upstream-sha> <hbb-sha> <cpal-sha> [git diff args]
    local REV=$1 TAG=$2 HBB=$3 CPAL=$4; shift 4
    local ARGS=("$@"); [ ${#ARGS[@]} -gt 0 ] || ARGS=(--binary)
    git diff "${ARGS[@]}" "$TAG" "${REV}:engine/rustdesk" -- . ':(exclude)libs/hbb_common' ':(exclude)libs/cpal'
    git diff "${ARGS[@]}" --src-prefix=a/libs/hbb_common/ --dst-prefix=b/libs/hbb_common/ "$HBB" "${REV}:engine/rustdesk/libs/hbb_common"
    git diff "${ARGS[@]}" --src-prefix=a/libs/cpal/ --dst-prefix=b/libs/cpal/ "$CPAL" "${REV}:engine/rustdesk/libs/cpal"
}

# Stage the pristine snapshot of upstream commit <sha> under engine/rustdesk/ in the CURRENT
# index (whatever GIT_INDEX_FILE points to), with the hbb_common commit expanded in
# place of the gitlink and the cpal commit at libs/cpal. read-tree stages the trees
# directly: exact blobs and modes, without going through the filesystem (tar on
# Windows loses the +x bit).
stage_pristine_snapshot() { # <sha> <hbb-sha> <cpal-sha>
    git read-tree --prefix=engine/rustdesk/ "$1"
    git update-index --force-remove engine/rustdesk/libs/hbb_common
    git read-tree --prefix=engine/rustdesk/libs/hbb_common/ "$2"
    git read-tree --prefix=engine/rustdesk/libs/cpal/ "$3"
}
