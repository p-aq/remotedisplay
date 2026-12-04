#!/usr/bin/env bash
# check-macos-imports.sh <Mach-O> <macOS version>
# Fails if the binary has a strong (not weak) import that the SDK's headers mark as newer
# than <macOS version>. macOS refuses to start a binary whose strong import is missing, so
# such a binary needs the newer macOS whatever `vtool -show-build` says. clang weak-links
# what C and Objective-C use behind @available; Rust code links every framework symbol
# strongly. The availability comes from clang itself: each import becomes a reference in a
# scratch Objective-C file compiled with -mmacosx-version-min=<macOS version>, first under
# its framework's umbrella header (a set of libSystem headers for libSystem), then, for what
# that doesn't declare, under each header that mentions it in usr/include or in a framework
# the binary links.
# What no such header declares (runtime, compiler and libSystem internals, private symbols)
# can't be checked: it is named in the output, and so is any library the binary needs that
# none of the checked imports come from (a library newer than <macOS version> stops the
# binary from starting too, and only its symbols' availability shows that). Decision 0039.
set -euo pipefail
BIN="$1"; WANT="$2"
if ! [[ "$WANT" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  echo "ERROR: check-macos-imports: '$WANT' isn't a macOS version" >&2; exit 2
fi
NAME=$(basename "$BIN")
SDK=$(xcrun --show-sdk-path)
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# "    0x0012  _AVMediaTypeVideo  (from AVFoundation)", "[weak-import]" before "(from" if weak;
# binaries without chained fixups have no 0x column.
xcrun dyld_info -imports "$BIN" > "$WORK/imports"
awk '/\(from / { i = ($1 ~ /^0x/) ? 2 : 1; if ($(i + 1) == "[weak-import]") next
  lib = $NF; gsub(/[()]/, "", lib); print $i, lib }' "$WORK/imports" > "$WORK/strong"
if ! grep -q '(from ' "$WORK/imports" && [ -n "$(nm -u "$BIN" 2>/dev/null | head -1)" ]; then
  echo "ERROR: check-macos-imports: couldn't read $NAME's imports from dyld_info" >&2; exit 2
fi
# The libraries it needs: LC_LOAD_DYLIB, not the weak kind.
otool -l "$BIN" | awk '$1 == "cmd" { load = ($2 == "LC_LOAD_DYLIB") } load && $1 == "name" { print $2 }' \
  > "$WORK/needed"

# "<kind> <name> <library>" for what clang can check: Objective-C classes (c) and C symbols
# (s), named as in source (`_realpath$DARWIN_EXTSN` is `realpath`). Not C++ or Swift (libc++,
# the Swift runtime, mangled names), other Objective-C metadata, or weak definitions.
awk '$2 == "libc++" || $2 ~ /^libswift/ || $2 ~ /^</ { next }
  $1 ~ /^_OBJC_CLASS_\$_/ { n = $1; sub(/^_OBJC_CLASS_\$_/, "", n); print "c", n, $2; next }
  $1 ~ /^_OBJC_/ || $1 ~ /^__Z/ || $1 ~ /^_\$/ || $1 !~ /^_/ { next }
  { n = $1; sub(/^_/, "", n); sub(/\$.*/, "", n); if (n != "") print "s", n, $2 }' "$WORK/strong" > "$WORK/names"

# A declaration clang must always warn about: if the warning is missing, the availability
# check didn't run, whatever else the output says.
CANARY='check_macos_imports_canary'
open_check() { echo "extern int $CANARY __attribute__((availability(macos, introduced=999)));"
  echo 'void check_imports(void) {'; }
close_check() { echo "  (void)&$CANARY;"; echo '}'; }
# references < "<kind> <name>" lines: the line that makes clang check each one.
references() {
  while read -r kind name _; do
    if [ "$kind" = c ]; then echo "  (void)[$name class];"; else echo "  (void)&$name;"; fi
  done
}
# compile <file.m>: 0 if clang ran its availability check over the whole file (diagnostics
# in <file.m>.diag). Undeclared and unavailable symbols are left for unchecked().
compile() {
  # -fno-spell-checking: an unknown name stays unknown, never "did you mean" another one.
  xcrun clang -fsyntax-only -x objective-c -fobjc-arc -arch arm64 -mmacosx-version-min="$WANT" \
    -Wno-everything -Wunguarded-availability -Wunguarded-availability-new -ferror-limit=0 \
    -fno-spell-checking "$1" > "$1.diag" 2>&1 || true
  grep -q "'$CANARY' is only available on macOS 999" "$1.diag" || return 1
  awk '/error:/ && !/use of undeclared identifier/ && !/is unavailable/ { bad = 1 } END { exit bad }' "$1.diag"
}
unchecked() {
  sed -nE "s/.*error: use of undeclared identifier '([^']+)'.*/\1/p; s/.*error: '([^']+)' is unavailable.*/\1/p" "$1" | sort -u
}
newer() {
  sed -nE "s/.*'([^']+)' is only available on macOS ([0-9.]+).*/\1 (\2)/p" "$1" | grep -v "^$CANARY " || true
}

# 1) Each library's usual headers.
{
  echo '#define _DARWIN_C_SOURCE 1'
  for lib in $(awk '{ print $3 }' "$WORK/names" | sort -u); do
    case "$lib" in
      libSystem)
        for h in stdlib.h stdio.h string.h unistd.h pthread.h dlfcn.h fcntl.h poll.h dirent.h \
            pwd.h termios.h util.h sys/ioctl.h sys/uio.h sys/random.h sys/clonefile.h \
            sys/socket.h sys/sysctl.h sys/mman.h sys/stat.h sys/time.h sys/event.h netdb.h \
            ifaddrs.h net/if.h mach/mach.h mach/mach_time.h mach-o/dyld.h dispatch/dispatch.h \
            os/log.h os/lock.h libproc.h copyfile.h notify.h xpc/xpc.h spawn.h signal.h \
            time.h sys/proc_info.h sys/xattr.h execinfo.h malloc/malloc.h; do
          echo "#include <$h>"
        done ;;
      libobjc) echo '#include <objc/runtime.h>'; echo '#include <objc/message.h>' ;;
      lib*) ;;  # libiconv and the like: step 2 finds their headers
      *) printf '#if __has_include(<%s/%s.h>)\n#import <%s/%s.h>\n#endif\n' "$lib" "$lib" "$lib" "$lib" ;;
    esac
  done
  open_check; references < "$WORK/names"; close_check
} > "$WORK/check.m"
if ! compile "$WORK/check.m"; then
  cat "$WORK/check.m.diag" >&2; echo "ERROR: check-macos-imports: clang couldn't check $NAME's imports" >&2; exit 2
fi
newer "$WORK/check.m.diag" > "$WORK/newer"
unchecked "$WORK/check.m.diag" > "$WORK/left"

# 2) What those headers don't declare, under each header that mentions it, one at a time:
#    usr/include (not C++) and the frameworks the binary links, sub-frameworks included.
#    A header that doesn't compile on its own leaves its symbols unchecked.
if [ -s "$WORK/left" ]; then
  dirs=(usr/include)
  while read -r d; do [ -d "$SDK/$d" ] && dirs+=("$d"); done < <(
    sed -nE 's#^/(System/Library/Frameworks/[^/]+\.framework)/.*#\1#p' "$WORK/needed" | sort -u)
  ( cd "$SDK" && find "${dirs[@]}" -path usr/include/c++ -prune -o -name '*.h' -type f -print0 \
      | xargs -0 awk -v want="$WORK/left" 'BEGIN { while ((getline l < want) > 0) w[l] = 1 }
          { n = split($0, t, /[^A-Za-z0-9_$]+/); for (i = 1; i <= n; i++) if (t[i] in w) print FILENAME "\t" t[i] }' ) \
    | sort -u > "$WORK/mentions"
  n=0
  for h in $(cut -f1 "$WORK/mentions" | sort -u); do
    [ -s "$WORK/left" ] || break
    case "$h" in  # <dir>/X.framework/[Versions/A/]Headers/y.h is included as <X/y.h>
      usr/include/*) inc="${h#usr/include/}"; fw= ;;
      */Headers/*) fw=$(sed -E 's#.*/([^/]+)\.framework/(Versions/[^/]+/)?Headers/.*#\1#' <<< "$h")
                   inc="$fw/${h##*/Headers/}" ;;
      *) continue ;;
    esac
    n=$((n + 1)); m="$WORK/h$n.m"
    awk -F '\t' -v h="$h" '$1 == h { print $2 }' "$WORK/mentions" | grep -xF -f "$WORK/left" > "$m.syms" || true
    [ -s "$m.syms" ] || continue
    {
      echo '#define _DARWIN_C_SOURCE 1'
      echo '#include <sys/types.h>'
      if [ -n "$fw" ]; then printf '#if __has_include(<%s/%s.h>)\n#import <%s/%s.h>\n#endif\n' "$fw" "$fw" "$fw" "$fw"; fi
      echo "#import <$inc>"
      open_check
      awk -v symf="$m.syms" 'BEGIN { while ((getline l < symf) > 0) want[l] = 1 } $2 in want' "$WORK/names" \
        | sort -u | references
      close_check
    } > "$m"
    compile "$m" || continue
    newer "$m.diag" >> "$WORK/newer"
    unchecked "$m.diag" > "$m.still"
    grep -vxF -f "$m.syms" "$WORK/left" > "$WORK/left2" || true   # left minus this header's...
    cat "$m.still" >> "$WORK/left2"                                  # ...but what it couldn't check
    sort -u "$WORK/left2" > "$WORK/left"
  done
fi

if [ -s "$WORK/newer" ]; then
  echo "ERROR: $NAME has strong imports newer than macOS $WANT, so it won't start there:" >&2
  sort -u "$WORK/newer" | sed 's/^/  /' >&2
  exit 1
fi

# Needed libraries none of the checked imports come from: whether they exist on macOS
# $WANT is up to whoever reads this (libSystem, libobjc and libc++ always do).
awk -v leftf="$WORK/left" 'BEGIN { while ((getline l < leftf) > 0) left[l] = 1 }
  !($2 in left) { print $3 }' "$WORK/names" | sort -u > "$WORK/proven"
UNPROVEN=$(sed -E 's#.*/##; s#\..*##' "$WORK/needed" | sort -u | grep -vxF -f "$WORK/proven" \
  | grep -vxE 'libc\+\+|libSystem|libobjc' | paste -sd ' ' - || true)
LEFT=$(paste -sd ' ' - < "$WORK/left")
echo "$NAME: no strong import newer than macOS $WANT ($(wc -l < "$WORK/strong" | tr -d ' ') strong imports)"
if [ -n "$LEFT" ]; then echo "  not in the SDK's headers, so not checked: $LEFT"; fi
if [ -n "$UNPROVEN" ]; then echo "  needed, but no checked import comes from it: $UNPROVEN"; fi
