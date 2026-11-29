# 0035. The fork's versions are X.Y.Z-paq.N, and X.Y.Z.N where only numbers fit

- **Status:** Accepted, 2026-11-28 (Paolo, issue #93): 1.0.16-paq.1 for the fork's first
  release.
- **Original design:** Outside the spec, which doesn't number releases. Departs from the
  repository's convention of plain `X.Y.Z` versions (`release/README.md`).

## Context

The fork's builds still called themselves 1.0.16: `client/pubspec.yaml` said `1.0.16+17`
and `server-mac/Info.plist` said 1.0.16 (17), the original's numbers. The fork also inherited
the original's tags, and `v1.0.16` names the original's commit from before the fork. A fork
release tagged `v1.0.16` would carry the original's source archives next to the fork's
binaries. Since #75 the release scripts stop when `v<ver>` already names another commit.

Two choices were offered: 1.1.0, a plain number newer than the original's 1.0.16, or a
version that marks the build as the fork's, 1.0.16-paq.1.

## Decision

- **The version is `X.Y.Z-paq.N`.** X.Y.Z is the original's release the fork builds on; N
  counts the fork's releases on top of it, from 1. The tag is `vX.Y.Z-paq.N`, and the
  release's file names carry the same version.
- **The source of truth stays `version:` in `client/pubspec.yaml`**, now `X.Y.Z-paq.N+B`.
  B is the build number and always goes up by one: 18 for 1.0.16-paq.1.
- **Where a field takes only numbers, the version is `X.Y.Z.N`.** That is the version with
  everything but digits and dots removed, which is Flutter's rule for Apple platforms.
  - The controller on macOS and iOS: Flutter writes `CFBundleShortVersionString` 1.0.16.1
    itself (it logs "Invalid build-name" only in verbose output).
  - The server: `Info.plist` has `CFBundleShortVersionString` 1.0.16.1 and `CFBundleVersion`
    B, written by hand. `release-mac.sh` stops when they don't match `pubspec.yaml`.
    Remote Display Camera gets the same pair from the Makefile, so the new version replaces
    the installed extension (0032).
  - Windows: Flutter's file version is 1,0,16,B, the build number in fourth place. The
    exe's version strings say 1.0.16-paq.1+B, and the installer's `AppVersion` 1.0.16-paq.1.
  - Android: `versionName` 1.0.16-paq.1, `versionCode` B.
- **Both apps show `X.Y.Z-paq.N (B)`.** They turn a four-number version back into that form,
  so the About boxes, the server's menu and the controller's footer read the same on every
  platform. On macOS that includes the controller's standard About panel, from its app menu.
- **The update checks compare four numbers, N being the fourth** (0 when there is none):
  1.0.16 < 1.0.16-paq.1 < 1.0.16-paq.2 < 1.0.17 < 1.1.0. Before, they stopped at three, so
  1.0.16-paq.2 wouldn't have counted as newer than 1.0.16-paq.1.

## Consequences

- **This isn't semver's order.** In semver a hyphen marks a pre-release, which sorts before
  1.0.16. Nothing here sorts versions that way: the update checks use the order above, and
  GitHub's `releases/latest` is the newest release not marked as a pre-release. The release
  scripts don't mark them.
- **Builds already installed as 1.0.16 (17) aren't told about 1.0.16-paq.N.** Their update
  checks stop at three numbers, so they find 1.0.16-paq.1 equal to their own 1.0.16. Only
  1.0.17 or later would reach them. Those are the fork's own test installs (the original's
  builds ask the original's releases), so they are updated by hand once. 1.1.0 wouldn't have
  had this gap.
- **The macOS and iOS bundles read 1.0.16.1** in Finder's Get Info and in macOS's own
  dialogs, where the apps' text doesn't reach. Apple asks for three numbers in
  `CFBundleShortVersionString`; Flutter makes four for the client anyway, and only the App
  Store is known to refuse them. Still to see at a Mac: macOS replacing the installed
  camera extension, 1.0.16 (17), with 1.0.16.1 (18).
- **Moving to a newer original release starts N again**, as 1.0.17-paq.1. Releases that
  stay on 1.0.16 go on as 1.0.16-paq.2, and so on.
- **Not decided here:** stamping the git commit into both apps, so About can link the exact
  source (#93's second point).
