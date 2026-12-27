#!/usr/bin/env bash
# check-build-paths.sh <App.app | Mach-O>...
# Fails if a Mach-O file (each one inside an app) has an LC_RPATH into a Rust toolchain, or an
# absolute path of the Mac that built it (#109, decision 0040): anything under /Users/<name>/
# or /Volumes/<name>/, and anything under the build's own folders wherever they are (this
# checkout, CARGO_HOME, RUSTUP_HOME, VCPKG_ROOT, HOME), or a codec library source path
# (<root>/buildtrees/<port>/) that isn't /vcpkg/buildtrees/<port>/. The engine's own strings
# with /Users/ or /Volumes/ in them (an AppleScript's "/Users/" & user & "/Library/...",
# launchctl's /Users/, the disk-image test's /Volumes/) have no folder name after it, so they
# don't count.
# release-mac.sh runs it on both engine binaries once they are built, and on both apps before
# notarizing them.
# How the paths are kept out: the engine is built without rpath and with --remap-path-prefix
# (release-mac.sh), the codec libraries it links with -ffile-prefix-map (the overlay triplet
# engine/rustdesk/res/vcpkg-triplets/arm64-osx.cmake), and the Swift and Objective-C binaries
# lose their debug map, the STABS that name every source and object file (strip -S in
# client/build-sign.sh and server-mac/Makefile).
# Left by choice, and counted instead of failed on (decision 0040): in App.framework, the
# file: URI of the Dart plugin registrant Flutter generates,
# <checkout>/client/.dart_tool/flutter_build/dart_plugin_registrant.dart, which the Dart AOT
# snapshot keeps.
set -euo pipefail
[ $# -gt 0 ] || { echo "usage: check-build-paths.sh <App.app | Mach-O>..." >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REGISTRANT=/client/.dart_tool/flutter_build/dart_plugin_registrant.dart
CODEC='(aom|ffmpeg|libjpeg-turbo|libvpx|libyuv|opus)'
resolved() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }   # as cargo and Flutter see it
unique() { printf '%s\n' "$@" | awk 'NF && $0 != "/" && !seen[$0]++'; }

CARGO="${CARGO_HOME:-$HOME/.cargo}"; RUSTUP="${RUSTUP_HOME:-$HOME/.rustup}"; VCPKG="${VCPKG_ROOT:-$HOME/vcpkg}"
DIRS=(); ROOTS=()
while IFS= read -r p; do DIRS+=("$p"); done < <(unique "$ROOT" "$(resolved "$ROOT")" "$CARGO" "$(resolved "$CARGO")" \
  "$RUSTUP" "$(resolved "$RUSTUP")" "$VCPKG" "$(resolved "$VCPKG")" "$HOME" "$(resolved "$HOME")")
while IFS= read -r p; do ROOTS+=("$p"); done < <(unique "$ROOT" "$(resolved "$ROOT")")
# One extended regex: a path under /Users/<name>/ or /Volumes/<name>/, or under one of DIRS.
PATHCHARS='[A-Za-z0-9._+@/-]*'
PATTERN='/(Users|Volumes)/[A-Za-z0-9._+@-]+/'
for p in "${DIRS[@]}"; do PATTERN="$PATTERN|$(printf '%s' "$p" | sed 's/[][\.*^$+?(){}|]/\\&/g')"; done
PATTERN="($PATTERN)$PATHCHARS"
# Paths packed next to each other (Rust's panic locations are) come out of grep -o as one
# match: cut them apart wherever another path starts, so a path left by choice can't hide
# the one after it.
SPLIT_AT=$(printf '%s\n' /Users/ /Volumes/ "${DIRS[@]}")
split_paths() {
  CBP_SPLIT_AT="$SPLIT_AT" LC_ALL=C awk '
    function cut(s, p,   out, i) {
      out = ""
      while ((i = index(s, p)) > 0) { out = out substr(s, 1, i - 1) "\n" p; s = substr(s, i + length(p)) }
      return out s
    }
    BEGIN { n = split(ENVIRON["CBP_SPLIT_AT"], at, "\n") }
    { s = $0; for (k = 1; k <= n; k++) if (at[k] != "") s = cut(s, at[k])
      m = split(s, part, "\n"); for (j = 1; j <= m; j++) if (part[j] != "") print part[j] }'
}

FAIL=0; FILES=0
check() { # check <Mach-O>
  local f="$1" name="${1#"$ROOT/"}" rp codec left registrant=0 r
  rp=$(otool -l "$f" | grep -A2 'cmd LC_RPATH' | grep rustlib || true)
  if [ -n "$rp" ]; then
    echo "ERROR: $name has an LC_RPATH into a Rust toolchain:"; echo "$rp"; FAIL=1
  fi
  # A codec library source path must read /vcpkg/buildtrees/<port>/, whatever vcpkg's root was.
  codec=$({ LC_ALL=C grep -aoE -- "$PATHCHARS/buildtrees/$CODEC/" "$f" || true; } | { grep -vc '^/vcpkg/buildtrees/' || true; })
  if [ "$codec" != 0 ]; then
    echo "ERROR: $name has $codec codec library source path(s) not mapped to /vcpkg/: the libraries in \$VCPKG_ROOT/installed were built before the triplet's -ffile-prefix-map, or with vcpkg's buildtrees outside its root; rebuild them (release/README.md)"; FAIL=1
  fi
  left=$({ LC_ALL=C grep -aoE -- "$PATTERN" "$f" || true; } | split_paths)
  [ -n "$left" ] || return 0
  case "$f" in */App.framework/Versions/*/App)
    for r in "${ROOTS[@]}"; do
      registrant=$((registrant + $(printf '%s\n' "$left" | { grep -cF -- "$r$REGISTRANT" || true; })))
      left=$(printf '%s\n' "$left" | { grep -vF -- "$r$REGISTRANT" || true; })
    done ;;
  esac
  if [ -n "$left" ]; then
    echo "ERROR: $name has $(printf '%s\n' "$left" | wc -l | tr -d ' ') path(s) of the build Mac, e.g.:"
    printf '%s\n' "$left" | sed -n '1,3s/^/  /p'; FAIL=1   # not head: SIGPIPE under pipefail
  fi
  if [ "$registrant" != 0 ]; then echo "  left by choice: $name has the Dart plugin registrant's path ($registrant)"; fi
}
for t in "$@"; do [ -e "$t" ] || { echo "ERROR: check-build-paths: $t doesn't exist"; exit 1; }; done
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in Mach-O*) ;; *) continue ;; esac
  check "$f"; FILES=$((FILES + 1))
done < <(for t in "$@"; do if [ -d "$t" ]; then find "$t" -type f -print0; else printf '%s\0' "$t"; fi; done)

if [ "$FILES" = 0 ]; then echo "ERROR: check-build-paths: no Mach-O file in $*"; exit 1; fi
if [ "$FAIL" = 1 ]; then echo "ERROR: build paths in the files above (#109, release/check-build-paths.sh)"; exit 1; fi
echo "build paths: none in $FILES Mach-O file(s) (no LC_RPATH into a Rust toolchain, nothing under /Users/<name>/, /Volumes/<name>/ or the build's folders) but what is left by choice"
