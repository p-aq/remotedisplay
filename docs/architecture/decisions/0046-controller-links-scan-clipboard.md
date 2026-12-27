# 0046. The controller asks before a link opens anything, and its Settings turn off the network scan, clipboard sharing, links and the update check

- **Status:** Proposed, 2026-12-25, for 1.0.16-paq.2 (security review, package F: findings
  controller-app-4 / local-privilege-9, discovery-egress-4 with controller-app-7,
  controller-app-8, supply-chain-13 / discovery-egress-3 for the controller, and #111's
  "Mobile deep-link passwords" item).
- **Original design:** Outside the spec. Departs from upstream on links (upstream opens any
  kind of session from a link, with the link's password and the saved one, without asking),
  on the clipboard (upstream remembers *Disable clipboard* per peer) and on the fork's own
  network scan (subnets up to /22, 128 connections at a time, at every return to the app).

## Context

The review found four things on the controller, the machine that connects to the Mac.

- **Links.** The controller registers `rdmc://`. Every way a request reaches it ends in the
  engine's `handleUriLink`: a link from the system or a browser (the uni_links plugin, at a
  cold start or while running), a second copy started with `--connect <address>` (turned into
  a link and forwarded over the `_url` socket, which since decision 0044 only our own code
  can reach), and the arguments the app was launched with (on Windows a link arrives that
  way too, as `"%1"`). `handleUriLink` opened the window at once: a screen session, file
  transfer, camera view, TCP or RDP tunnel, or terminal (`--terminal-admin` also set an
  environment variable while parsing), to whatever the link named, including an engine id,
  `id@server` (another rendezvous server) and `?key=`. It used the link's `password=` and,
  without it, the password saved for that address. On mobile the fork's own handler took
  `connection/new/<address>?password=` and connected at once. A web page could so connect
  the controller to a host of the attacker's choosing, which would then receive what the
  user types and copies in that window and could put text on the user's clipboard; or open a
  terminal or tunnel window to the user's own Mac with the saved password. Before package B
  the connection was also in plaintext.
- **The network scan.** At launch, at every return to the app and on Refresh, the engine
  (`lan.rs`) broadcast a discovery ping from every interface, sent a UDP ping to every host of
  every local subnet of /22 or smaller (up to 1,022 hosts each) and connected to port 21118
  on each, 128 connections at a time with a 300 ms timeout, plus the Tailscale peers. The
  home re-checked every known address with a TCP connection every 20 s, also with the app in
  the background. There was no switch; on an office, school or guest network this reads as a
  port scan.
- **The clipboard.** While a desktop session is open, text, formatted text and pictures copied
  on either side go to the other. The Input menu had the engine's *Disable clipboard* check,
  remembered per peer; there was no default and no words for what is sent.
- **The update check.** The controller asked GitHub for the latest release once per start,
  with no switch, and the README said so ("with no switch yet").

## Decision

1. **Every request from outside the app is confirmed in the app.** `handleUriLink` hands each
   request it parsed to the client (`uriLinkHook`, HOOKS.md #12) with whether it came from a
   link: true for every path but the process's own launch arguments. The client's gate
   (`client/lib/link_gate.dart`) then:
   - **Opens only screen sessions** (`connect`, `play`, `connection/new/…`, a bare address).
     File transfer, camera view, TCP and RDP tunnels and terminals are refused with a notice
     that names the request: the controller's UI never opens them, the host turns them off by
     default (decision 0042), and a link is the one way a page could ask for them. Config and
     password links stay refused as upstream does on desktop (they act only on mobile, behind
     build options that are off).
   - **Takes only an address the engine connects to directly**: an IPv4 or IPv6 address, with
     or without a port, or a name with a port, as hbb_common's `is_ip_str` and
     `is_domain_port_str` read them, with a port of 1-65535. Engine ids, `id@server`,
     `/r` and `?key=` are refused, so a link can't send the controller to a rendezvous or relay
     server. What can pass is plain ASCII, and an address made of numbers must be a plain
     dotted quad (no leading zeros, short or hex forms, which resolvers can read as another
     address), so the address shown is the one connected to.
   - **Asks**, on the main window (shown and focused; a launch by link no longer hides it),
     naming the address in a box of its own: whether a key is pinned for it, read from the
     peer file (then the name on its card, and that another key stops the connection) or not
     (then a key pinned under another address means that Mac, and any other key is shown
     before any login: package B's key check), whether it will log in with the password saved
     for the address, with one saved for another address of the same Mac (the same key), or
     ask, and that what the user types, and copies while the clipboard is shared, goes to that
     computer. **Cancel** has the focus, so Enter, Escape, a click outside and closing the
     dialog all cancel; only **Connect** connects. The name a computer gives itself is shown
     only once its key is pinned: an unknown host can call itself anything.
   - **Never uses a password from a link.** `password=` is dropped, and the dialog says the
     link contained one: a password in a URL lands in browser history, logs and the
     clipboard, an attacker's host accepts any password anyway, and a link to the user's own
     Mac needs none, since the saved password (only after Connect) or the password dialog
     logs in. A password passed with `--password` on the launch command line comes from a
     program on this computer, which could do anything the app does; it is used for that
     session after Connect, and the password saved for the address, if any, stays as it is
     (`rd-remember` = `K`, `keep_saved_password`; a password typed in the session is saved or
     not as the user chooses there). Arguments that carry a link, in any case of the scheme
     and anywhere among them, count as a link's. A `--password` that a second
     copy forwards is read as a link's, because what arrives over `_url` can't be told apart
     from a link. `--relay`, `--switch_uuid` and `--request-approval` are dropped: there is no
     relay or rendezvous server, no switching sides, and no one at a headless Mac to approve.
     Upstream's two log lines for a received link (standard output) now leave out the
     query, so a password in an old link isn't printed either.
   - **Shows one at a time.** A request that arrives while one is being asked about is
     dropped, so a page can't stack dialogs; one that arrives before the home is up (a cold
     start) waits for it.
   - **Can be turned off**: *Open rdmc:// links* in the controller's Settings (on). Off, a link
     gets a notice that names the setting; the launch arguments are still asked about.
   - On mobile the home hands its links to the same gate, through the same parser forms;
     with the hook set, the engine's own mobile link branches (connect, `config`,
     `password`) don't act either.
   - Windows: the installer still registers the scheme (`release/windows/remotedisplay.iss`);
     whether to keep that waits for the Windows work. The gate is shared Dart, so a Windows
     build asks the same way.
2. **The network scan has a switch and a lighter default.** *Find computers on this network*
   (on) is the local option `rdmc-lan-scan`, read by `lan.rs` (`src/controller_settings.rs`).
   Off, discovery sends no broadcast and asks no local subnet, only the Tailscale peers (the
   Tailscale CLI) and the Tailscale addresses this controller already knows; the home neither
   lists nor re-checks LAN addresses an earlier scan found, and says so under the cards and in
   Refresh's tooltip. Addresses added by hand and the ones connected to are still re-checked.
   macOS's local network check (a Bonjour service announced and looked for) runs then only
   when such an address is on a network other than Tailscale, and its 20 s repeat only while
   the app is in front.
   The default is lighter, on or off:
   - each network the controller is on (Wi-Fi, Ethernet, a VPN) is asked, as before, and
     the broadcast goes out on each: the Settings text says so;
   - a /24 or smaller subnet is scanned whole as before; on a /22 or /23 only this address's
     own /24 (at most 256 instead of 1,022); a larger subnet is still never scanned. Home
     networks are /24; a larger one is almost always managed, where a scan raises alarms, and
     a Mac outside the own /24 can be added by address;
   - 32 connections at a time instead of 128: a /24 still takes under 3 s at 300 ms each,
     which the home's 5 s spinner covers;
   - coming back to the app rescans only when the last scan is a minute old or more; sooner,
     it only re-checks the known addresses. Switching apps is not a reason to ask the whole
     network again, and coming home after a while still finds the Mac;
   - the 20 s re-check of the known addresses runs only while the app is in front (desktop)
     or on screen (mobile).
   The host doesn't scan, so nothing changes there.
3. **The clipboard: a default in Settings and a clear switch per session.** *Share the
   clipboard in sessions* (on, as today) is the local option `rdmc-share-clipboard`. Every
   session starts with it, whatever the peer file says (`LoginConfigHandler::initialize`,
   HOOKS.md E27), and keeps it when the engine reloads and saves the peer file during the
   session (at login and for every other menu setting: `save_config`); the Input menu shows
   **Share clipboard** (checked while shared, "text, formatting, pictures · both ways") and
   changes only the session in progress, not the peer file. Upstream's per-peer memory is given up: one rule, the setting for
   every start and the menu for now, is easier to know than which Mac remembered what. The
   default stays on: copying between the Mac and the controller is a main use, and a session
   is a deliberate act. Since package B every direct session is encrypted and the host
   authenticated, with no plaintext fallback on either side, so the clipboard no longer
   crosses the LAN in plaintext; a fake host is what the link dialog, the key check and this
   switch are for. Files go only with *Enable file copy and paste*, which also needs the Mac's
   file transfer, off by default (decision 0042).
4. **The update check has a switch**, *Check for updates* (on, as the server app's in decision
   0045), the local option `rdmc-update-check`. Off, the controller sends nothing to GitHub;
   turning it on asks once then. The README says what the request sends (this network's
   internet address, and the app's name and version in the User-Agent) and to whom
   (api.github.com), and that nothing is downloaded.
5. **Settings**: a button in the home's header opens the controller's Settings with the four
   switches, each with the words for what it does. All four are on until turned off; a
   missing value means on, so nothing changes for an existing install.

## Consequences

- A link always costs one click, and a launch with `--connect` too: scripts and test rigs that
  started sessions with `--connect <address> --password <pw>` now stop at the dialog (the
  password is still used after Connect). `open rdmc://…` no longer leaves the home hidden.
- Links can no longer open file transfer, tunnels, terminals or camera views, nor reach
  engine ids or other servers. The engine's own Flutter app (not shipped) keeps upstream's
  behaviour: the hook is unset there.
- On a /22 or /23 network, a Mac outside this computer's /24 is no longer found by the scan;
  add it by address. A known address is re-checked only while the app is in front.
- *Share clipboard* turned off for one Mac in an earlier session no longer carries over: the
  setting decides each start.
- Known limits:
  - The confirmation is the protection; a user who clicks Connect on a link to an unknown
    address and then accepts its key without comparing it is connected to that host. The key
    dialog (decision 0041) is the second check, and the clipboard switch limits what such a
    host gets.
  - A program running as the user can still start the app with `--connect` and
    `--password`; it is asked about, but such a program could also click.
  - A page can still make the browser ask to open the app, and drop requests in a loop; each
    needs the browser's own prompt, and the app shows one dialog at a time.
  - With the scan off, the Tailscale part still asks every peer the Tailscale CLI lists,
    including devices shared into the tailnet by others.
  - iOS and Android are not built for this release; their link path goes through the same
    gate but was only unit-tested.

## Tests

- `client/test/link_gate_test.dart` (19 tests): the parser (every kind, the last kind
  winning, a missing or empty target, `--password` kept only from the command line), the
  mobile forms, `isDirectAddress` (IPv4/IPv6 with and without a port, names with a port;
  refused: engine ids, `id@server`, `?key=`, `/r`, ports 0 and 70000, leading zeros, short
  and hex forms, Cyrillic look-alikes, direction and control characters, over-long input),
  `decideLink`, the queue (a request
  before the home waits, one during a dialog is dropped), the engine hook through
  `handleUriLink(uri:)` and `(uriString:)`, and the dialog (its lines; Enter and Escape cancel,
  Cancel is focused, only Connect returns true; the clipboard line follows the setting).
  `flutter test`: 111 pass; `flutter analyze`: the 20 old infos, none in the new files.
- Engine (`cargo test --lib --features hwcodec,screencapturekit`, HOME on a scratch folder):
  393 pass, 18 ignored, with 5 new tests: the settings, the subnet arithmetic (/24 and
  smaller whole, the own /24 on a /22 or /23, nothing larger or for a non-contiguous mask,
  never the own address), and the session's clipboard state kept over the peer-file reloads
  and changed by the menu toggle without touching the file, with the file and the session
  disagreeing both ways.
- The macOS controller built with `release/release-mac.sh --skip-android --skip-ios
  --skip-server --skip-notarize` (ad hoc), run from the build folder with HOME on a scratch
  folder, the screen locked (so read through its log, not looked at). Every request went
  through the gate and nothing connected to the test addresses (192.0.2.x):
  - a link to a running app (`open -a <build> rdmc://connect/192.0.2.6:21118`): asked;
  - a link with `?password=`: asked, marked as carrying a password; the password appears in
    no log (standard output, the engine's log file, the system log);
  - a second link while the first was asked about: dropped; a second copy started with
    `--connect 192.0.2.3 --password …`: exited at once, and its request arrived as a link's,
    password marked and not used;
  - the app started with a link as its argument, and with `--connect 192.0.2.4 --password …`:
    asked (as a link, and as the command line);
  - `terminal`, `file-transfer`, `port-forward`, an engine id and `id@server`: refused;
  - links off: a link refused, the launch arguments still asked;
  - scan and update check off: no TCP connection at all in the first 12 s (on, one to
    api.github.com every time; this Mac's network is a /16, so the scan asked no hosts
    either way).
- Not run here: a start by link through Launch Services (`open` launching the app hung at
  startup opening a folder, most likely macOS's access check for the external drive the build
  was on, which a locked screen can't answer), looking
  at the dialogs and Settings, Connect and Cancel by hand, the clipboard in a session, and iOS
  and Android (not built for this release). These are in the final round at the Macs.
