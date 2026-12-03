#!/bin/sh
# Shows the cause of #97 and checks its fix (README.md). A second window's Flutter
# engine, opened while the app is on screen, stops drawing for good once the app loses
# focus without being covered, unless the client's syncAppState has told it the app's
# state. Builds a small app in a temporary folder and runs it twice. Each run takes the
# screen for about 10 s: two small windows and a dialog that closes by itself. Exit
# status: 0 pass, 1 fail, 2 no answer (the build failed, or the app didn't lose focus).
#
#   FLUTTER=/path/to/flutter harness/run.sh
#
# RD_KEEP=1 keeps the two runs' logs (the app itself is always deleted).
# With xcode-select on the Command Line Tools, set DEVELOPER_DIR to Xcode's.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../../.." && pwd)
FLUTTER=${FLUTTER:-flutter}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/rd-window-lifecycle.XXXXXX")
PROJ="$WORK/window_lifecycle"
APP="$PROJ/build/macos/Build/Products/Release/window_lifecycle.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

cleanup() {
    pkill -f "$APP/Contents/MacOS/" 2>/dev/null || true
    if [ -d "$APP" ]; then "$LSREGISTER" -u "$APP" 2>/dev/null || true; fi
    # The Metal shader caches macOS keeps for the app.
    rm -rf "$(getconf DARWIN_USER_CACHE_DIR)io.github.example.windowLifecycle"
    if [ -n "${RD_KEEP:-}" ]; then
        rm -rf "$PROJ"
        echo "Logs kept in $WORK"
    else
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

# The client's function, from its signature to its closing brace.
awk '/static func syncAppState/ {on = 1} on {print} on && /^    }$/ {exit}' \
    "$REPO/client/macos/Runner/MainFlutterWindow.swift" > "$WORK/sync.swift"
if [ ! -s "$WORK/sync.swift" ]; then
    echo "syncAppState isn't in client/macos/Runner/MainFlutterWindow.swift" >&2
    exit 2
fi

"$FLUTTER" create --no-pub --platforms=macos --org io.github.example \
    --project-name window_lifecycle "$PROJ" > /dev/null
rm -rf "$PROJ/test" "$PROJ/analysis_options.yaml"
cat > "$PROJ/pubspec.yaml" <<'YAML'
name: window_lifecycle
publish_to: 'none'
environment:
  sdk: '>=3.5.0 <4.0.0'
dependencies:
  flutter:
    sdk: flutter
YAML
cp "$HERE/main.dart" "$PROJ/lib/main.dart"
awk -v f="$WORK/sync.swift" \
    '/^\/\/ SYNC_APP_STATE$/ {while ((getline l < f) > 0) print l; next} {print}' \
    "$HERE/MainFlutterWindow.swift" > "$PROJ/macos/Runner/MainFlutterWindow.swift"
# Newer Xcodes refuse the template's 10.14. No sandbox, so no container is left behind.
sed -i '' 's/MACOSX_DEPLOYMENT_TARGET = 10.14;/MACOSX_DEPLOYMENT_TARGET = 12.0;/' \
    "$PROJ/macos/Runner.xcodeproj/project.pbxproj"
/usr/libexec/PlistBuddy -c "Set :com.apple.security.app-sandbox false" "$PROJ/macos/Runner/Release.entitlements"

echo "Building the harness app…"
# One architecture: Xcode 27's lipo refuses Flutter 3.24's two-architecture check.
if ! (cd "$PROJ" && { "$FLUTTER" pub get --offline || "$FLUTTER" pub get; } \
        && FLUTTER_XCODE_ARCHS=$(uname -m) "$FLUTTER" build macos --release) \
        > "$WORK/build.log" 2>&1; then
    tail -30 "$WORK/build.log"
    exit 2
fi

# $1: 0 as Flutter does it, 1 through syncAppState. Leaves the log in $WORK/run-$1.log.
run() {
    LOG="$WORK/run-$1.log"
    RD_SYNC=$1 "$APP/Contents/MacOS/window_lifecycle" > "$LOG" 2>&1 &
    PID=$!
    sleep 0.5
    open -a "$APP"  # to the front, as when it's opened from the Dock
    sleep 4.5
    # Another app's dialog takes focus and covers neither window, as macOS's camera
    # prompt does.
    osascript -e 'display dialog "Remote Display MC window test. This closes by itself." giving up after 3' \
        > /dev/null 2>&1 || true
    sleep 1
    open -a "$APP"
    sleep 3
    kill "$PID" 2> /dev/null || true
    wait "$PID" 2> /dev/null || true
}

# The second window's states, in order, and whether Flutter lets it draw at the end
# (SchedulerBinding.framesEnabled), in STATES and DRAWS. Its frame count only shows that
# Dart runs: this app's second window gets vsync erratically, with or without
# syncAppState.
report() {
    LINES=$(grep "WINDOW second" "$WORK/run-$1.log" || true)
    STATES=$(echo "$LINES" | sed 's/.*state=\([a-z]*\).*/\1/' | uniq | tr '\n' ' ' | sed 's/ $//; s/ / → /g')
    case $(echo "$LINES" | tail -1) in
        *drawing=true*) DRAWS=drawing ;;
        *) DRAWS="not drawing" ;;
    esac
    echo "$2: $STATES; at the end, $DRAWS"
}

run 0
run 1
echo
report 0 "As Flutter does it      "
S0=$STATES
report 1 "Through syncAppState    "
S1=$STATES D1=$DRAWS
# A run whose engine never left its first state didn't lose focus: the dialog didn't
# show, or didn't take focus. Then the run says nothing either way.
for S in "$S0" "$S1"; do
    case "$S" in
        *hidden* | *inactive*) ;;
        *)
            echo "INCONCLUSIVE: the app didn't lose focus in a run (is the screen locked? did the dialog show?)"
            exit 2
            ;;
    esac
done
# Flutter after 3.24 resumes once the app is active again, but still reports hidden
# while the dialog is up, so the hint goes by the whole run, not its end.
case "$S0" in
    *hidden*) ;;
    *) echo "  (this Flutter never reports hidden here: syncAppState may not be needed)" ;;
esac
case "$S1" in
    *hidden*) ;;
    *inactive*resumed)
        if [ "$D1" = drawing ]; then
            echo "PASS"
            exit 0
        fi
        ;;
    *)
        echo "INCONCLUSIVE: the app wasn't brought back to the front in the second run"
        exit 2
        ;;
esac
echo "FAIL: Flutter stopped drawing the second window"
exit 1
