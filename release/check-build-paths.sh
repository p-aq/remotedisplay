#!/usr/bin/env bash
# check-build-paths.sh <App.app | Mach-O>...
# Fails if a Mach-O file (each one inside an app) has an LC_RPATH into a Rust toolchain, or an
# absolute path of the Mac that built it: this checkout, CARGO_HOME, RUSTUP_HOME, or the home
# folder (#109, decision 0040). release-mac.sh runs it on both engine binaries once they are
# built, and on both apps before notarizing them.
# How they are kept out: the engine is built without rpath and with --remap-path-prefix
# (release-mac.sh), and the Swift and Objective-C binaries lose their debug map, the STABS that
# name every source and object file (strip -S in client/build-sign.sh and server-mac/Makefile).
# Left by choice, and not counted (decision 0040); the output says how many there are:
# - the codec libraries' source paths (<vcpkg>/buildtrees/<port>/src/...), from the static
#   libraries in $VCPKG_ROOT/installed that both engine binaries link. Taking them out means
#   rebuilding those libraries with -ffile-prefix-map. They name the vcpkg folder the libraries
#   were built in, which needn't be today's VCPKG_ROOT, so the home folder is checked only when
#   VCPKG_ROOT isn't in it.
# - in App.framework, the file: URI of the Dart plugin registrant Flutter generates,
#   <checkout>/client/.dart_tool/flutter_build/dart_plugin_registrant.dart, which the Dart AOT
#   snapshot keeps.
set -euo pipefail
[ $# -gt 0 ] || { echo "usage: check-build-paths.sh <App.app | Mach-O>..." >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REGISTRANT=/client/.dart_tool/flutter_build/dart_plugin_registrant.dart
resolved() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }   # as cargo and Flutter see it
unique() { printf '%s\n' "$@" | awk 'NF && $0 != "/" && !seen[$0]++'; }

CARGO="${CARGO_HOME:-$HOME/.cargo}"; RUSTUP="${RUSTUP_HOME:-$HOME/.rustup}"; VCPKG="${VCPKG_ROOT:-$HOME/vcpkg}"
CANDIDATES=("$ROOT" "$(resolved "$ROOT")" "$CARGO" "$(resolved "$CARGO")" "$RUSTUP" "$(resolved "$RUSTUP")")
HOME_CHECKED=""
case "$(resolved "$VCPKG")/" in
  "$HOME"/*|"$(resolved "$HOME")"/*) ;;
  *) CANDIDATES+=("$HOME" "$(resolved "$HOME")"); HOME_CHECKED=1 ;;
esac
PATHS=(); ROOTS=()
while IFS= read -r p; do PATHS+=("$p"); done < <(unique "${CANDIDATES[@]}")
while IFS= read -r p; do ROOTS+=("$p"); done < <(unique "$ROOT" "$(resolved "$ROOT")")

count() { { LC_ALL=C grep -aoF -- "$1" "$2" || true; } | wc -l | tr -d ' '; }   # count <text> <file>
FAIL=0; FILES=0
check() { # check <Mach-O>
  local f="$1" name="${1#"$ROOT/"}" p r n rp
  rp=$(otool -l "$f" | grep -A2 'cmd LC_RPATH' | grep rustlib || true)
  if [ -n "$rp" ]; then
    echo "ERROR: $name has an LC_RPATH into a Rust toolchain:"; echo "$rp"; FAIL=1
  fi
  for p in "${PATHS[@]}"; do
    n=$(count "$p" "$f")
    if [ "$n" != 0 ]; then
      case "$f" in */App.framework/Versions/*/App)
        for r in "${ROOTS[@]}"; do
          case "$r$REGISTRANT" in "$p"/*) n=$((n - $(count "$r$REGISTRANT" "$f"))) ;; esac
        done ;;
      esac
    fi
    if [ "$n" -gt 0 ]; then echo "ERROR: $name contains $n path(s) in $p"; FAIL=1; fi
  done
  n=$(count /buildtrees/ "$f")
  if [ "$n" != 0 ]; then echo "  left by choice: $name has $n codec library source path(s) (vcpkg buildtrees)"; fi
  case "$f" in */App.framework/Versions/*/App)
    for r in "${ROOTS[@]}"; do
      n=$(count "$r$REGISTRANT" "$f")
      if [ "$n" != 0 ]; then echo "  left by choice: $name has the Dart plugin registrant's path ($n)"; fi
    done ;;
  esac
}
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in Mach-O*) ;; *) continue ;; esac
  check "$f"; FILES=$((FILES + 1))
done < <(for t in "$@"; do if [ -d "$t" ]; then find "$t" -type f -print0; else printf '%s\0' "$t"; fi; done)

if [ "$FILES" = 0 ]; then echo "ERROR: check-build-paths: no Mach-O file in $*"; exit 1; fi
if [ "$FAIL" = 1 ]; then echo "ERROR: build paths in the files above (#109, release/check-build-paths.sh)"; exit 1; fi
echo "build paths: none in $FILES Mach-O file(s): no LC_RPATH into a Rust toolchain, nothing of this checkout, CARGO_HOME, RUSTUP_HOME${HOME_CHECKED:+ or the home folder}"
