# 0036. The fork is Remote Display MC, with identifiers of its own

- **Status:** Accepted, 2026-11-28 (Paolo): the name Remote Display MC, identifiers that don't
  overlap with the original's, and the protocol unchanged. To be built after the open PRs merge.
- **Original design:** Outside the spec. Departs from what the fork inherited: the original
  project's name, its `app.remotedisplay.*` identifiers (its domain, `remotedisplay.app`,
  reversed) and its links.

## Context

The fork kept the original's name and identifiers. Nothing requires it to change them. The
AGPL here adds no terms about names, and its modification notice (§5(a)) is in `NOTICE.md`
and both About boxes. Apple's notarization keeps no list of app names. But on a device that
has both the original and the fork:

- **Mac:** the two apps would share a bundle identifier. macOS files Screen Recording and
  Accessibility under it but checks them against each team's signature, so one app's grant
  can break the other's. They would also share:
  - the LaunchAgent label;
  - the files in Application Support, and the engine's settings and temporary files;
  - the camera extension's and the microphone driver's identifiers.
- **Windows:** the installer has the original's `AppId`, so the fork's installer would
  upgrade over the original's install. It also names the original's author as publisher.
- **Android:** the same `applicationId`, so the two can't be installed side by side.
- **The controller's `remotedisplay://` link scheme**, which both would claim.

The identifiers also come from a domain the fork doesn't own. Nothing is published yet, so
changing them now costs only the fork's own test installs.

## Decision

- **The name is Remote Display MC**, "MC" for mic and camera, and RDMC for short. The Mac
  host is *Remote Display MC Server* and the controller *Remote Display MC*. About says it's
  an independent fork of Remote Display, built on RustDesk.
- **The identifiers come under `io.github.p-aq`**, the fork's GitHub namespace. Android allows
  no hyphens there, so it uses `io.github.p_aq`.

| What | Original | Remote Display MC |
|---|---|---|
| Server app and its LaunchAgent label | `app.remotedisplay.server` | `io.github.p-aq.rdmc.server` |
| Camera extension | `app.remotedisplay.server.camera` | `io.github.p-aq.rdmc.server.camera` |
| Microphone driver | `app.remotedisplay.server.mic` | `io.github.p-aq.rdmc.server.mic` |
| The engine's show-window notification | `app.remotedisplay.server.showWindow` | `io.github.p-aq.rdmc.server.showWindow` |
| Engine binary in the server app | `remotedisplayd` | `rdmcd` |
| Engine's name (settings, logs, temporary files) | `RemoteDisplay` | `RemoteDisplayMC` |
| Server's files in Application Support | `remotedisplay-*.json` | `rdmc-*.json` |
| Controller, macOS and iOS | `app.remotedisplay.client` | `io.github.p-aq.rdmc.client` |
| Controller, Android | `app.remotedisplay.client` | `io.github.p_aq.rdmc.client` |
| Controller's link scheme | `remotedisplay://` | `rdmc://` |
| Windows installer | the original's `AppId` and publisher | a new `AppId`; publisher p-aq |
| App and release file names | `Remote Display Server.app`, `RemoteDisplay-…` | `Remote Display MC Server.app`, `RDMC-…` |

- **The protocol stays as it is:** the discovery probes and the `_rdprobe._udp` service, the
  ports and the messages. Two things follow from the spec's "older peers" case, which hasn't
  been tried live yet:
  - The original's controller should still connect to a Remote Display MC host for the
    screen, keyboard, mouse and sound, without camera or microphone.
  - Remote Display MC's controller should still connect to the original's hosts.

  Paolo doesn't need either to work. The protocol stays because changing it is extra work,
  and it would also break compatibility with RustDesk's own discovery.
- **These stay as they are too:**
  - *Remote Display Camera* and *Remote Display Microphone*: the original has neither.
  - The version, 1.0.16-paq.1 (0035).
  - The repository, `p-aq/remotedisplay`, so the source links and the update checks keep
    working.

## Consequences

- **New App IDs and provisioning profiles**, Developer ID and development, for the server, the
  camera extension and the controller. The private `signing.env` points at them.
- **macOS asks for every permission again**, and the camera extension and the microphone
  driver install as new ones. The old test installs are removed with `host.sh` and
  `controller.sh`. They don't update into Remote Display MC, because they're different apps.
- **Text about the original's hosts changes.** For example, the Devices menu's "Update Remote
  Display Server on <host>" becomes "Install Remote Display MC Server on <host>".
- **The rename lands after the open PRs merge** (#74, #75, #79, #91, #94, #95), because it
  touches the files they change.
- **A test round at the Macs follows:** fresh installs on both Macs, and the original's 1.0.16
  installed next to the fork, to show the two no longer clash. The same round can try the
  older-peers case.
