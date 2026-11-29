# Session windows and the app's lifecycle (#97)

Shows why the Devices menu froze after macOS's first camera prompt (issue #97), and checks
the fix: `syncAppState` in `client/macos/Runner/MainFlutterWindow.swift`.

**Status:** passes on the build Mac (2026-11-28). Without the fix, a second window's engine
reports `hidden` once another app's dialog takes focus, and still `hidden` after the app is
active again, so Flutter stops drawing that window. With it, the engine reports
`inactive`, then `resumed`, and the window goes on drawing.

## The cause

Each session window is a separate `NSWindow` with its own Flutter engine
(desktop_multi_window). Flutter 3.24's macOS engine starts out taking the app for hidden
(`_visible = NO`), and learns otherwise only from `NSApplicationDidChangeOcclusionState`,
which comes when the app as a whole goes from covered to on screen or back. A window opened
while the app is already on screen never gets it. So when the app loses focus without
being covered, as it does when macOS shows its camera or microphone prompt, that engine
reports `hidden` where the home's engine reports `inactive`. Becoming active again reports
`hidden` too. While the state is `hidden`, Flutter schedules no frames
(`SchedulerBinding.framesEnabled` is false), so the window keeps its last picture.

In #97 the tap on Camera started the menu's closing animation, then asked macOS for
access. The prompt took focus before the animation finished, so the menu stayed on screen
as it was before the tap, although the camera came on. Reconnecting cleared it: a new
window has a new engine, and nothing took its focus away.

Later Flutter versions resume on becoming active
([flutter/flutter#188772](https://github.com/flutter/flutter/pull/188772), for
[#155977](https://github.com/flutter/flutter/issues/155977)). They still report `hidden`
while the prompt is up, so without `syncAppState` the menu would still stop closing until
the prompt closed.

## The fix

When desktop_multi_window creates a window, `syncAppState` passes the engine the app's
occlusion state and, if the app is active, that it is. The engine isn't running yet at that
point, so it logs that it couldn't send either state, twice each:
`Failed to send message to Flutter engine on channel 'flutter/lifecycle'`. What it keeps is
what counts: from then on, losing focus without being covered reports `inactive`, and
coming back reports `resumed`, as for the home window. Dart sees no change when the window
opens.

## What's here

| Piece | What it is |
|---|---|
| `harness/run.sh` | Builds a small Flutter app in a temporary folder and runs it twice, as Flutter does it and through `syncAppState`, which it copies from the client's `MainFlutterWindow.swift`. It reports the second window's states and whether Flutter still lets it draw at the end. Exit status 0 when the fixed run goes `inactive`, then `resumed`, and draws; 1 when it doesn't; 2 when a run never lost focus (the dialog didn't show) or the build failed |
| `harness/MainFlutterWindow.swift` | The app's windows: the home's engine, then, 1.5 s after launch, a second window with its own engine, as desktop_multi_window makes a session window |
| `harness/main.dart` | Each window's Dart side: an animation, and a line twice a second with its frame count, its lifecycle state and `framesEnabled` |

The app's bundle ID is `io.github.example.windowLifecycle`. It isn't sandboxed, so it gets
no container. `run.sh` quits it, unregisters it from Launch Services, removes the Metal
caches macOS keeps for it and deletes the folder. Xcode's build leaves its usual temporary
files in `$TMPDIR`.

## Running it

```bash
FLUTTER=<the toolchain's flutter, tools/README.md> DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  docs/tests/window-lifecycle/harness/run.sh
```

It takes about 35 s: the build, then two runs of about 10 s. During each, the app's two
windows come to the front, and a dialog from `osascript` takes focus for 3 s and closes by
itself. The dialog stands in for macOS's camera prompt, which can't be scripted. It covers
neither window, as the prompt doesn't. Run it with the screen unlocked: on a locked screen
nothing takes focus, and it says `INCONCLUSIVE`. `RD_KEEP=1` keeps the two runs' logs.

## Result

Run 2026-11-28 on the build Mac (Mac mini M4, macOS 27.2.1, Xcode 27.2, Flutter 3.24.5):

```
As Flutter does it      : null → hidden; at the end, not drawing
Through syncAppState    : null → inactive → resumed; at the end, drawing
PASS
```

The home window went `resumed → inactive → resumed` in both runs. In the first try the
second window's frame count also stopped when it went `hidden`, and didn't move again. That
count isn't part of the check: this app's second window gets vsync erratically, with or
without the fix (in some runs thousands of frames a second, in others a handful in all).

That run's states give the same verdict under the stricter check added after review, which
also wants the fixed run to go `inactive`, then `resumed`. Run again at 21:13 with the screen
locked, it said `INCONCLUSIVE`, as it should: neither window lost focus.

Not tried here: the real prompt, and the client itself in a session. Those are in #97's
pull request, to try at the Macs.
