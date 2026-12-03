# 0037. Remote users get the source offer from this fork's controller, the README and NOTICE

- **Status:** Accepted, 2026-12-02 (Paolo, issue #92), for the first release, 1.0.16-paq.1.
  Whether it is enough for AGPL-3.0 §13 stays an open question on #92.
- **Original design:** Outside the spec, which doesn't cover licensing. Keeps the original's
  way of linking the source from its apps' About sections.

## Context

AGPL-3.0 §13 asks a modified program to offer its source to everyone who interacts with it
remotely over a network. For Remote Display MC those are the people who control a Mac that
runs its server.

The offer reaches them in three places today:

- **This fork's controller:** its About section, at the foot of the home screen, links this
  fork's repository (*Source code*), next to its issues and the original project (#90, #94).
- **`NOTICE.md`,** shipped in both DMGs: the complete source is at the fork's repository, and
  each release's at its tag.
- **The README,** the repository's front page: its licence section names the AGPL-3.0 and
  points to `NOTICE.md`.

The host itself sends controllers no source link. Someone who controls a Remote Display MC
host with another controller, such as the original Remote Display 1.0.16, which still connects
(0036), sees only that controller's own About, which links the original project. The server
app's *Source code* row is on the host Mac, so it serves the host's own user (§6), not remote
ones.

#92 proposed a fix: the host sends its source URL and version at login, as a
`platform_additions` key (`rd_source`), and this fork's controller shows it in the session.
Other controllers ignore keys they don't know, so it wouldn't reach the people the question is
about.

## Decision

- **The first release ships with the offer where it is now:** this fork's controller's About
  section, `NOTICE.md` in each DMG, and the README. No host-side key.
- **The release's tag is the source.** Each release is built from the commit its tag names
  (`release/README.md`; the tags are the fork's own, decision 0035), so the source archives of
  `v1.0.16-paq.1` match its binaries.
- **Whether this meets §13 for users of other controllers stays open** on #92, as a question
  for a lawyer.

## Consequences

- **People using another controller aren't shown this fork's source.** No change on the host
  could show it to them, since their controllers ignore new keys. If a lawyer says the offer
  must reach them, the answer can't be a new key alone: for example, the host could refuse
  controllers that don't show the offer, which would undo 0036's "older peers still connect".
- **`rd_source` isn't built.** It would only repeat, inside the session, what this fork's
  controller already links from its About. It stays on #92 as a possible later change.
- **Each release must keep its tag on the commit it was built from**, and the DMGs must keep
  `LICENSE.txt` and `NOTICE.md` beside the apps (`release-mac.sh`'s `make_dmg`).
