#!/usr/bin/env bash
# check-macos-imports.sh <Mach-O> <macOS version>
# Fails if the binary has a strong (not weak) import that the SDK's headers mark as newer
# than <macOS version>. macOS refuses to start a binary whose strong import is missing, so
# such a binary needs the newer macOS whatever `vtool -show-build` says. clang weak-links
# what C and Objective-C use behind @available; Rust code links every framework symbol
# strongly. The availability comes from clang itself: each import becomes a reference in a
# scratch Objective-C file compiled with -mmacosx-version-min=<macOS version>.
# Imports no header declares (runtime and libSystem internals, private symbols) aren't
# checked; their count is printed. Decision 0039.
set -euo pipefail
BIN="$1"; WANT="$2"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# "    0x0012  _AVMediaTypeVideo  (from AVFoundation)", "[weak-import]" before "(from" if weak;
# binaries without chained fixups have no 0x column.
xcrun dyld_info -imports "$BIN" > "$WORK/imports"
awk '/\(from / { i = ($1 ~ /^0x/) ? 2 : 1; if ($(i + 1) == "[weak-import]") next
  lib = $NF; gsub(/[()]/, "", lib); print $i, lib }' "$WORK/imports" > "$WORK/strong"
if ! grep -q '(from ' "$WORK/imports" && [ -n "$(nm -u "$BIN" 2>/dev/null | head -1)" ]; then
  echo "ERROR: check-macos-imports: couldn't read $(basename "$BIN")'s imports from dyld_info" >&2; exit 2
fi

{
  echo '#define _DARWIN_C_SOURCE 1'
  for lib in $(awk '{ print $2 }' "$WORK/strong" | sort -u); do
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
      IOKit)
        for h in IOKitLib.h hid/IOHIDLib.h hid/IOHIDManager.h pwr_mgt/IOPMLib.h \
            graphics/IOGraphicsLib.h ps/IOPowerSources.h ps/IOPSKeys.h; do
          printf '#if __has_include(<IOKit/%s>)\n#include <IOKit/%s>\n#endif\n' "$h" "$h"
        done ;;
      lib*|'<'*) ;;  # libc++, libiconv, weak definitions: nothing new on any macOS we target
      *) printf '#if __has_include(<%s/%s.h>)\n#import <%s/%s.h>\n#endif\n' "$lib" "$lib" "$lib" "$lib" ;;
    esac
  done
  echo 'void check_imports(void) {'
  while read -r sym lib; do
    case "$lib" in 'libc++'|'<'*) continue ;; esac
    case "$sym" in
      '_OBJC_CLASS_$_'*) echo "  (void)[${sym#'_OBJC_CLASS_$_'} class];" ;;
      '_OBJC_'*|__Z*) ;;
      _*) echo "  (void)&${sym#_};" ;;
    esac
  done < "$WORK/strong"
  echo '}'
} > "$WORK/check.m"

xcrun clang -fsyntax-only -x objective-c -fobjc-arc -arch arm64 -mmacosx-version-min="$WANT" \
  -Wno-everything -Wunguarded-availability -Wunguarded-availability-new -ferror-limit=0 \
  "$WORK/check.m" > "$WORK/diag" 2>&1 || true
if grep -q 'fatal error' "$WORK/diag"; then
  cat "$WORK/diag" >&2; echo "ERROR: check-macos-imports: clang couldn't read the SDK's headers" >&2; exit 2
fi
NEWER=$(sed -nE "s/.*'([^']+)' is only available on macOS ([0-9.]+).*/\1 (\2)/p" "$WORK/diag" | sort -u)
UNCHECKED=$(grep -cE "undeclared identifier|for class message is not declared" "$WORK/diag" || true)
NAME=$(basename "$BIN")
if [ -n "$NEWER" ]; then
  echo "ERROR: $NAME has strong imports newer than macOS $WANT, so it won't start there:" >&2
  echo "$NEWER" | sed 's/^/  /' >&2
  exit 1
fi
echo "$NAME: no strong import newer than macOS $WANT ($(wc -l < "$WORK/strong" | tr -d ' ') strong imports, $UNCHECKED not in the SDK's headers)"
