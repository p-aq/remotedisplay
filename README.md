<p align="center">
  <img src="tools/branding/out/master-macos-1024.png" width="112" alt="Remote Display MC">
</p>

<h1 align="center">Remote Display MC</h1>

<p align="center">
  Remote desktop for your Mac from Windows, iPad or another Mac — <b>direct, discovered, no accounts</b>,
  and your camera and microphone on the Mac you control.
</p>

<p align="center"><sub>
  Remote Display MC ("MC" for mic and camera) is an independent fork of
  <a href="https://remotedisplay.app">Remote Display</a>, changed since 23 October 2026 by
  p-aq/remotedisplay (camera and microphone forwarding); see <a href="NOTICE.md">NOTICE.md</a>.
  It is not made or supported by Remote Display's author.
</sub></p>

<p align="center">
  <a href="https://github.com/p-aq/remotedisplay/releases/latest">Downloads</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="LICENSE">AGPL-3.0</a>
</p>

---

Remote Display MC is a self-hosted remote desktop for macOS hosts, built on the
[RustDesk](https://github.com/rustdesk/rustdesk) engine (AGPL-3.0). It adds camera and
microphone forwarding to [Remote Display](https://remotedisplay.app): a Mac controller's
camera and microphone show up on the Mac it controls as *Remote Display Camera* and
*Remote Display Microphone*, for calls and dictation there. It installs beside the original
Remote Display under its own name and identifiers. Its sessions are encrypted and the client
checks the Mac's key, so since 1.0.16-paq.2 it connects only to Remote Display MC 1.0.16-paq.2
or later, not to the original Remote Display or older versions: update both apps together.

Remote Display itself started as a fork to control a Mac Studio from a Windows PC over
Tailscale without signing up anywhere: a direct connection with a password, machines discovered on the LAN, and the
same Mac reachable from outside. It shows the Mac's displays as they are; the monitors
themselves are the Mac's business (add virtual ones with
[SimpleDisplay](https://github.com/SamuelRioTz/SimpleDisplay) if you want them).

## Features

- **Any display, any window.** Pick which of the Mac's displays you see, open each one
  in its own window, or show them all at once (desktop clients).
- **Works with SimpleDisplay.** Want a monitor the size of your window? Add a virtual
  display on the Mac with SimpleDisplay or macOS itself; Remote Display MC shows it like any
  other display and never changes the Mac's configuration.
- **Finds your Mac, at home and away.** Computers on your LAN show up by themselves, and
  once a client has logged in, the Mac tells it its Tailscale address, so it stays reachable
  from other networks. To find them, the controller broadcasts and asks the addresses of
  each network it is on (Wi-Fi, Ethernet, a VPN): all of one up to a /24, the own /24 of a
  /22 or /23, none of a larger one; at start, on Refresh and when you come back after a
  minute. Its Settings can turn that off, and computers added by address and Tailscale
  devices still work (decision 0046).
  Pick the network per computer; passwords are remembered per address.
- **iPad with an external monitor.** Put one of the Mac's displays on the connected
  monitor and keep another on the iPad. Trackpad-style touch input.
- **No accounts, no cloud, no IDs.** Direct, encrypted connection over your LAN or VPN
  (Tailscale works well), with a password you set. With no server to vouch for the Mac, the
  client remembers its key the first time, once you have compared it with the one the server
  shows, and refuses a changed one. Sessions never leave your network. What does: each app
  asks GitHub (api.github.com) for the latest release, which shows GitHub this network's
  internet address and the app's name and version; nothing is downloaded. The server app asks
  at launch and every 6 hours, the controllers once each time they start, and each has a
  *Check for updates* switch, on until you turn it off (decisions 0045, 0046).
- **A link asks before it opens anything.** An `rdmc://` link or a command line can only ask
  the controller for a screen session with an address; the app names the address and waits
  for *Connect* (*Cancel* is the default), and never uses a password from a link. The
  controller's Settings also turn off links, and clipboard sharing in sessions (text,
  formatted text and pictures, both ways), which each session's Input menu changes for that
  session (decision 0046).
- **You see who is connected.** When a controller logs in, the Mac shows a notification
  (who, from which address, and whether it is screen control, view only, terminal, file
  transfer or a tunnel), the menu bar icon gets a person while a session is open, and the
  server's window lists each session with *End*. The server app's *Uninstall* removes the
  service and its files (decision 0045).
- **The Mac's owner decides what a client can do.** Screen, keyboard and mouse, clipboard,
  sound and privacy mode are on; terminal, file transfer, TCP tunnels and restarting the Mac
  are off unless turned on in the server's window, which also has *View only*, *Tailscale
  only*, LAN discovery, locking the Mac when the last session ends (on) and an idle disconnect
  (off). The server asks for the current password, or Touch ID or the Mac's login password,
  before it changes the password or turns any of those on, whichever program asks, and keeps
  the password's hash in the login keychain; a program running as you on the Mac can still
  replace that keychain item (decision 0044). Details in [`server-mac/README.md`](server-mac/README.md).
- **Two-factor login, if you want it.** The server's window can add a 6-digit code from an
  authenticator app (the Passwords app on an iPhone or Mac, or another one) to the password. It
  shows a QR code and turns on only once a code from your phone comes back. The key stays in the
  Mac's login keychain, and each code works once. Turning it off or replacing the key needs
  Touch ID or the Mac's login password. A controller you trust skips the code for 90 days, but
  still needs the password. Now that the client checks the Mac's key (decision 0041), what it
  adds is this: a password that leaked, was reused, was guessed or was seen being typed no longer
  logs anyone in. It doesn't protect a session already open, a trusted controller, or the Mac
  from a program running as you, which can turn it off at the next start, or put in a key or a
  trusted controller of its own (decision 0048).
- Clients for **Windows, macOS 12+, Android and iOS** (Flutter); server for **macOS 14+**
  on Apple silicon (menu-bar app, notarized).

## Downloads

Binaries are on this fork's [Releases](https://github.com/p-aq/remotedisplay/releases)
page, named `RDMC-…`: Windows installer and portable zip, macOS client and server DMGs,
Android APK, iOS IPA (development signing for now). The original Remote Display's releases
are on its own site. Both servers can be installed on one Mac, but only one serves at a time:
they use the same port, so turn the other one's service off (Remote Display MC Server says
when another server holds its port).

The macOS builds are Apple silicon only for now (the engine is not built for Intel). The
client and server DMGs are signed with a Developer ID certificate and notarized by Apple,
so macOS opens them without Gatekeeper warnings.

## Quick start

1. On the Mac, install **Remote Display MC Server** from the DMG, open it, turn the service
   on, grant Screen Recording and Accessibility, and set a password (12 characters or more;
   *Generate* makes one).
2. On the client, tap the Mac in *Your computers* (or connect to its IP, port `21118`, with
   that password). Machines on the same LAN are discovered automatically, and after the
   first login the server tells the client its Tailscale address too, so the Mac stays
   reachable from other networks. Only the computers that answer from where you are show
   up, each with its addresses (Tailscale first, then LAN); the ones that do not answer wait
   behind a one-line note you can expand. Tap a chip to pick the network, the card to
   connect; the gear renames the computer, adds an address or forgets a password. The first
   time, the client shows the Mac's key: check that it matches *This Mac's key* in the
   server's window.
3. Open the display menu in the toolbar: pick a display, open it in a new window, or
   show all of them. Want a virtual monitor? Add it on the Mac with SimpleDisplay; it
   shows up as one more display.

## How it works

- `server-mac/` — the macOS menu-bar server (SwiftUI) bundling the engine as
  `rdmcd`, a per-user service. It shows the Mac's displays as macOS reports
  them (physical ones and any virtual display added with SimpleDisplay) and ignores the
  reconfiguration noise a hardware mirror produces, so a mirrored display no longer
  restarts the video every second.
- `engine/rustdesk/` — a vendored fork of RustDesk 1.5.5 with the changes listed in
  [`HOOKS.md`](HOOKS.md) and [`tools/patches/`](tools/patches/): serverless LAN
  discovery, the Tailscale address given at login, the host's own policy and settings
  ([decision 0042](docs/architecture/decisions/0042-host-policy-and-settings.md)), and
  stability work around macOS display reconfiguration (mirrored displays, Retina capture
  with several clients).
- `client/` — the Flutter client (new UI on top of the engine's `flutter_hbb` package).
- `docs/tests/` — measurements, VM harnesses and verification notes behind the macOS 26
  quirks we hit (mirror sets, per-process display lists, capture streams going silent),
  including the virtual display backend this project shipped up to 1.0.8 and then
  handed back to SimpleDisplay.
- `website/` — a landing page, from the original's
  [remotedisplay.app](https://remotedisplay.app): static HTML with EN/ES/DE strings in
  `website/l10n/`.

Build recipes: [`tools/README.md`](tools/README.md) (Windows and Mac),
[`release/README.md`](release/README.md) (how the release artifacts are produced).

## Known limitations

- Remote Display MC does not create virtual monitors or change the Mac's display
  configuration; use SimpleDisplay or macOS for that.
- "All displays" is available on the desktop clients (Windows, macOS); the iPad shows one
  display at a time, plus one on an external monitor.
- Connections are direct (no relay yet). Use a LAN or a VPN.

## Contact

Questions, feedback, bugs and feature requests: this fork's
[GitHub issues](https://github.com/p-aq/remotedisplay/issues). Please don't send them to
the original Remote Display's author: this fork isn't theirs. For security problems, report
privately instead of opening a public issue (see [`SECURITY.md`](SECURITY.md)).

## Support

Remote Display MC is free and open source. The original Remote Display's author takes
support on [Ko-fi](https://ko-fi.com/samuelriotz).

## License

Remote Display MC is free software under the **GNU Affero General Public License v3.0**
(see [`LICENSE`](LICENSE)). It contains a modified copy of
[RustDesk](https://github.com/rustdesk/rustdesk) (© RustDesk contributors, AGPL-3.0);
see [`NOTICE.md`](NOTICE.md), and [`THIRD-PARTY-LICENSES.txt`](THIRD-PARTY-LICENSES.txt) for the
codec libraries in the engine. RustDesk is a trademark of its owners; this project is not
affiliated with them.
