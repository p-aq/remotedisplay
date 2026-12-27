# 0047. Remote Display Camera takes only rdmcd where the kernel can say who feeds it, the app names other programs playing into the microphone, and the host bounds what a forward can make it hold

- **Status:** Proposed, 2026-12-26, for 1.0.16-paq.2 (security review, package G: findings
  fork-parsers-3, -4, -6, -7, -8, -9 and -11, local-privilege-12 (d), and issue #108).
  Updates [0033](0033-who-may-feed-the-camera.md) for who may feed the camera.
- **Original design:** Keeps the spec's goal, *no other program puts frames into a meeting
  through Remote Display Camera*, which 0033 could only partly meet. The rest is outside the
  spec: fork code only, plus a 6-line change in the fork's own refresh limiter in
  `connection.rs`.

## Context

- **Camera feeders (fork-parsers-3, #108 item 1).** The camera extension accepted any feeder
  its check couldn't verify. CoreMediaIO reports "unknown" as every feeder's signing
  identifier, and the sandbox forbids looking up another program's code or reading its file
  (0033). So the README's *Only rdmcd from the same team may feed the camera* and the
  architecture table's *only rdmcd from the same team may feed it* weren't true: any
  program could put its frames into a call, one at a time. The server app named it.
- **What the extension gets.** `CMIOExtensionClient` has a `clientID`, a `signingID` and a
  `pid`, and nothing else (the macOS 27.2 SDK's `CMIOExtensionProperties.h`): no audit token.
  `setDeviceProperties` doesn't say which client set a property, so a token presented
  through a property can't be tied to the client that then starts the sink.
- **What the kernel knows by pid.** `csops(2)`, the call under `codesign` and the Security
  framework, answers four questions about a running program without reading any file:
  - the flags of its running code (valid, hardened runtime, debugged);
  - the category of the certificate macOS checked when the program started (3: Apple
    Development, 6: Developer ID, 10: none, as for ad hoc);
  - its signing identifier and its team.

  An ad hoc program can take any identifier, ours included, but then it has no team and its
  category is 10. Probed on this Mac outside a sandbox (2026-12-26):
  - an ad hoc copy signed as `io.github.p-aq.rdmc.server`, hardened: category 10, no team;
  - a Developer ID app: category 6, its team;
  - an earlier team-signed engine, started suspended so it ran none of its code: category 3,
    hardened, the team.

  The kernel also answers with errors. For code that isn't valid, the identifier, team and
  category calls fail with EINVAL. An unsigned x86_64 program under Rosetta has no flags at
  all and gets EINVAL from all three. An identifier longer than the buffer gets ERANGE.
  Only the sandbox's denial, EPERM or EACCES, means the extension can't know.

  What isn't known: whether the camera extension's sandbox lets it ask.
  `SecCodeCopyGuestWithAttributes` failed there with the same errors as reading the file,
  EPERM under `/Applications` and EACCES in a temp folder. So it was the file read that
  failed, not the kernel lookup by pid.
- **The `sinkStopped()` race (#108 item 2).** `stopStream` doesn't say which client stops. A
  late stop from a feeder that died, after a new one had claimed the sink, released the new
  feeder's claim and stopped taking its frames.
- **The virtual microphone (fork-parsers-4, local-privilege-12 (d)).** BlackHole lets any
  program play into the hidden *Remote Display Microphone Feeder*, and the app said nothing.
  Core Audio's process objects (macOS 14, the server app's minimum) give each client's pid,
  whether it is playing, and its output devices. Tested here against the default output,
  with `afplay` at volume 0: seen while it played, not before or after.
- **Limits after login (fork-parsers-6).** After login upstream accepts messages up to the
  codec's 1 GiB. Three things in the fork's own code had no bound:
  - the decode thread copied a camera frame before the sink's 4 MiB check;
  - the microphone queued up to 50 Opus packets of any size;
  - the refresh limiter kept every display number a controller sent, forever.
- **The decode-thread join (fork-parsers-8).** Ending a camera forward waited, on the
  connection's task, for the decode thread to finish its unit and close the sink. The wait
  had a purpose: an old feed's close would also stop a stream a new feed had opened.
- **The forward switch (fork-parsers-9).** Camera frames checked the owner's
  `rd-allow-device-forward` on each frame. Microphone frames went on until the once-a-second
  tick ended the forward.
- **Names (fork-parsers-11).** The sessions list filters a controller's name for control and
  format characters (0045). The menu's *Camera from …* and *Microphone from …* lines showed it
  as received, cut to 64 characters.
- **BlackHole (fork-parsers-7).** `AudioDriver/BlackHole/BlackHole.c` was v0.7.2. Since then
  upstream has tagged v0.7.3 (commit `fd80bb0`, 2026-12-15). It moves host callbacks to a
  serial queue (the deadlock fix, issue #910, PR #911), guards a missing bundle in the
  firmware-version property (which crashed coreaudiod), and sets the size of the box UID
  property. Its LICENSE is unchanged.

## Options for the camera

1. **Ask the kernel, by pid, what the feeder is.** Small. No new process, permission or
   approval. It holds only where the sandbox lets the extension ask, which only an
   installed extension shows.
2. **A token only rdmcd holds** (a key in its Keychain, a challenge in a device property, the
   answer signed with the pid). The extension would have to learn rdmcd's key from the
   first program that offers one, the same first-come gap as today. The answer isn't tied to
   the client that starts the sink, so the pid has to be in it. Large, and as untestable here.
3. **A root broker** (0033 option 3): checks both sides by audit token over XPC. The
   strongest, but a privileged process and another admin approval. Not for this release.
4. **Keep 0033 as it is** and only correct the docs.

## Decision

1. **Option 1, with 0033's option 2 behind it** (`CameraExtension/main.swift`, `kernelCheck`).
   - **Who passes.** The extension accepts a feeder only when the kernel says it is rdmcd as
     this team signed it:
     - valid, hardened and never debugged;
     - certificate category 3 or 6;
     - the extension's own team;
     - the identifier `io.github.p-aq.rdmc.server`.

     The server app has the same identifier and team, so it would pass too. It never feeds
     the camera.
   - **Any other answer refuses the feeder.** That includes an error from the kernel other
     than the sandbox's: code that isn't valid (EINVAL), a program that has exited (ESRCH),
     an identifier too long for ours (ERANGE). The flags come first, since the kernel gives
     the rest only for valid code. The log says why (an ad hoc program: no team; another
     team; another identifier), never with the team itself.
   - **When the extension may not ask** (EPERM or EACCES), or the kernel has no category for
     a valid, hardened program with the team and identifier (category 0), the extension
     falls back to the old checks. A feeder they can't verify is accepted as before, one at
     a time, and the server app names a feeder that isn't the engine. CoreMediaIO naming
     another program still refuses it, as before.
   - **The kernel names the program, not who runs it.** A copy of the team's `rdmcd`, started
     by another account on the Mac, or by the same user with a `HOME` of its own, passes
     like the owner's engine. It still needs a controller that logs in to it, with
     forwarding allowed in its own settings. The server app still names it, since it isn't
     the app's engine. The check is by pid, as CoreMediaIO gives no audit token, so it also
     has the usual pid-reuse window between the check and the start.
   - The log shows which case happened (*Verified sink client N by the kernel's record*, or
     *the kernel's record isn't available here*). The round at the Macs reads it.
2. **The late stop.** `sinkStopped()` waits 100 ms. Then it releases the sink only if no
   start came since, and its holder is no longer among the stream's `streamingClients`.
   - A holder still listed is checked again, up to five times 100 ms apart, in case the
     list is late. After that the stop counts as another client's.
   - A stop from an old feeder after the new one started leaves the new one feeding. So
     does a stop followed by a start, as when the engine closes the sink and opens it again
     to switch cameras.
   - If CoreMediaIO doesn't list sink clients there, a stop that no start follows within
     100 ms releases the sink, as before. A late stop from a dead feeder after its successor
     started then still frees the successor, as before.
   - One consume loop runs at a time.
3. **The microphone** (`MicrophoneFeeder.swift`). Every 2 s, while the driver is installed,
   the app looks for a program other than the engine playing into the feeder. The menu says
   *Another program, NAME, is playing into Remote Display Microphone*. Setup's Microphone
   row adds *apps using it hear that program*. Nothing stops the program: the driver can't
   tell who plays into it. The query runs off the main thread.
   - Not seen: a program that plays through an aggregate or multi-output device built from
     the feeder, since Core Audio lists that device as its own.
   - It's a look every 2 s at who is playing now, and none while the menu is open. A clip
     shorter than that can play unnamed.
4. **Bounds after login.**
   - A camera access unit over 4 MiB is refused before it is copied. Nothing shows until the
     next key frame, as when the decoder refuses one.
   - An Opus packet over 16 KiB is not queued. At Opus's highest rate (510 kbit/s), its
     longest frame (120 ms) is under 8 KB. The microphone queue then holds at most 50 × 16
     KiB, 800 KiB.
   - The refresh limiter drops entries older than its 1.5 s, and takes at most 32 display
     numbers at once. A refresh for a display number the host doesn't have is dropped
     before the limiter, so made-up numbers can't fill the map, which every session shares.
   - Upstream's post-login message cap stays: the codec reads a message's length before its
     type, so a narrower cap for forward messages would mean parsing upstream's framing
     differently.
5. **Ending a camera forward doesn't wait.**
   - Dropping the feed tells its decode thread to stop and returns.
   - The thread owns everything it uses, the sink included. It drops the sink, then leaves
     the count of running decode threads (`Decoders`).
   - A new camera feed, from any controller, waits up to 1 s for that count to reach zero.
     If a decoder or the sink is stuck past that, the new forward is refused with
     `sink-failed`, and restarting the engine clears it.
   - The microphone's thread still joins: it only decodes Opus, and the wait is the frames
     still queued.
6. **The switch per frame.** Microphone frames check `rd-allow-device-forward` on every frame,
   as camera frames do. The first one after the switch goes off ends the microphone feed,
   and with it the audio still queued and buffered (up to about 100 ms). The tick tells
   the controller.
   - Inherent: with the switch on, a logged-in controller's H.264 reaches VideoToolbox and
     its Opus reaches libopus. The fork checks sizes and formats before both. A bug in either
     decoder is Apple's or libopus's, and the switch, off by default, is the way to keep
     them out of reach.
7. **Names.** *Camera from …*, *Microphone from …* and the program named in the camera and
   microphone warnings go through the sessions list's filter (`ServerController.displayName`).
   A name with nothing visible left shows as *a controller*.
8. **BlackHole v0.7.3**, pinned by commit in `AudioDriver/BlackHole/SOURCE.md`, with the file's
   SHA-256.
   - The Makefile still compiles it unmodified, with `-D` defines only, and the LICENSE is
     the same.
   - The driver's own version goes from 1.1 (2) to 1.2 (3), so Setup offers *Update…* on a
     Mac with the old one.
   - The ad hoc cdhash pin (0045) is computed when the driver is built, so it covers the new
     file.
   - For #106, the licence work: NOTICE.md names v0.7.3. The licence text is the same.

## Consequences

- If the kernel answers the extension, Remote Display Camera takes only the team's `rdmcd`.
  Another program that starts first is refused, not just named. A test feeder such as the
  live session's `sink_probe` is refused too. A copy of `rdmcd` that another account runs,
  with a controller of its own, is named, not refused (above).
- If it doesn't, nothing changes from 0033: one feeder at a time, and the app names one that
  isn't the engine.
- A controller can't make the host copy more than 4 MiB per camera frame or queue more than
  800 KiB of microphone audio. It can't grow the refresh map either. It can still send
  messages up to upstream's cap, which the host reads and drops.
- Ending a camera forward, or a connection with one, no longer blocks that connection on the
  decoder. A camera started within a second of a stuck one is refused with `sink-failed`.
- An installed Remote Display Microphone shows *Update…* once after this release, with an
  admin prompt.

## Tests

- **Engine unit tests** (`cargo test --lib --features hwcodec,screencapturekit`, HOME on a
  scratch folder), new in `device_forward.rs` and `mic.rs`:
  - ending a camera forward returns while its decoder is stuck, and a new feed waits until
    it ends;
  - a unit over 4 MiB never reaches the decoder, and the next key frame does;
  - no microphone frame reaches the device once the owner's switch is off, the feed ends
    with that frame, and the tick tells the controller even if the switch is back on;
  - an Opus packet over 16 KiB isn't queued, and the real frames after it play.
- **The kernel check, outside the sandbox,** on this Mac: the extension's own `kernelCheck`
  in a test program. Refused: an ad hoc copy with our identifier, hardened ("no team"); an
  unsigned x86_64 program under Rosetta ("its code isn't valid"); an ad hoc program with a
  1,100-character identifier; a Developer ID app ("another team"); an exited pid. Accepted:
  the earlier team-signed engine, started suspended, with its team and identifier.
- **Core Audio's process objects** against the default output and `afplay` (above).
- **Builds.** `swift build`, the camera extension with `swiftc`, and the server app, engine
  and driver with `release-mac.sh` (ad hoc, HOME on a scratch folder; the driver's cdhash
  pin checked).
- **For the round at the Macs** (a team-signed build with the camera; installing the
  extension and the driver needs the owner):
  - the extension's log names the case for the engine's forward: *Verified sink client N by
    the kernel's record*, or *the kernel's record isn't available here*;
  - `sink_probe` (`./p1 30`) holding the sink before the engine: refused in the first case;
    in the second, named by the app as before;
  - a camera forward, stopped and started again quickly, switched to another camera, then a
    connection closed during one: the camera comes back each time, and the session ends at
    once;
  - on an Intel Mac, if one is in the round: the same log line, since only Apple silicon
    was probed (category 0 falls back to 0033);
  - *Update…* for Remote Display Microphone, then a microphone forward;
  - the Phase 0 feeder, `rd-mic-feeder --option a` (`docs/tests/virtual-mic/harness/`,
    which opens the feeder by the same UID), playing during a session: the menu and Setup
    name it, and the warning goes when it stops;
  - forwarding switched off during a microphone forward: silence within about 0.1 s.
