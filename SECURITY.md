# Security policy

Remote Display MC gives remote control of a computer, so please handle vulnerabilities
privately.

## Reporting a vulnerability

Report it privately through GitHub's private vulnerability reporting, which is on for this
repository: the **Security** tab, **Report a vulnerability**
(<https://github.com/p-aq/remotedisplay/security/advisories/new>), with a description of the
problem, the affected version (client and host), and steps to reproduce. Only you and the
repository's maintainers see the report and the discussion that follows. If that page isn't
offered to you, open an issue that asks for a private contact, without details. Please do not open a public GitHub issue that describes the
problem. This fork's problems are not the original Remote Display's: don't send them to its
author. You should get an acknowledgement within a few days; the
fix ships in the next release and the report is credited in the release notes unless
you prefer otherwise.

## Scope

The clients (Windows, macOS, iOS/iPadOS, Android) and the macOS host in this
repository. Issues in the upstream RustDesk engine should be reported to
[RustDesk's security policy](https://github.com/rustdesk/rustdesk/blob/master/docs/SECURITY.md)
as well; we track upstream releases and re-apply our changes on top of them.

## Supported versions

Only the latest release is supported.
