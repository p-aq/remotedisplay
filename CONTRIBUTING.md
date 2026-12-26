# Contributing

Issues and pull requests are welcome. A few things to know:

- The engine (`engine/rustdesk/`) is a vendored fork. Keep changes there minimal and
  list them in `HOOKS.md`; upstream updates are re-applied with `engine/update.sh`.
- macOS display behaviour is measured, not assumed: if you touch `server-mac/` or
  `src/platform/macos.mm`, add or run a harness in `docs/tests/vdisplay-vm/harness/`.
- Commit messages: short imperative summary, body explains *why*.
- By contributing you agree that your contribution is licensed under AGPL-3.0.

## Checks on pull requests

Every pull request into `phase0/spike` or the default branch runs **CI**
(`.github/workflows/ci.yml`, decision 0048): shellcheck on the fork's scripts, the engine's unit
tests, the Flutter bridge, `flutter analyze` and `flutter test` for the client, and the server
app's build, on GitHub's hosted runners (macOS where a job needs a Mac). Nothing there signs or
publishes, and no job has a secret. A job that needs the codec libraries builds them the first
time (about 6 minutes) and restores them from the Actions cache after that. **Advisories**
(`.github/workflows/advisories.yml`) runs cargo-deny on the engine's lock file when a pull
request changes it, on every push to the two branches and every Monday; it isn't a required
check. An ignored advisory needs its reason in `.github/deny.toml`.

Workflows pin each third-party action to a full commit, with its version in a comment, and keep
`permissions: contents: read`; never use `pull_request_target`. Dependabot
(`.github/dependabot.yml`) proposes the actions' updates weekly and only security updates for
the client's packages and the engine's crates; the engine's crates otherwise follow upstream
(`engine/SYNC.md`).

## Branch protection

`.github/rulesets/protect-branches.json` is the recommended ruleset for the default branch and
`phase0/spike`: changes through a pull request (no approval required), the five CI checks
passing on its last commit, no force push and no deletion; merge commits, squash and rebase stay
allowed. It isn't applied: that is the owner's call. Apply it once `ci.yml` is in both
branches: a pull request into a branch without it would wait for checks that never come.

```bash
gh api -X POST repos/p-aq/remotedisplay/rulesets --input .github/rulesets/protect-branches.json
```

To change it later: `gh api repos/p-aq/remotedisplay/rulesets` lists the ruleset's id, and
`gh api -X PUT repos/p-aq/remotedisplay/rulesets/<id> --input …` replaces it. A check's name is
its job's `name:` in `ci.yml`: rename a job and the ruleset must follow.

CI runs for pull requests into the two branches only. One opened on another branch and
retargeted onto them later (a stack merged bottom-up) has no run for its last commit: close and
reopen it, or push to it, to start one. A job that was cancelled waiting for a runner (*not
acquired*) blocks the merge until it is run again (*Re-run failed jobs*).

## Signed commits

Most commits here are unsigned. On `phase0/spike` (2026-12-26) the only signed ones are the
merges GitHub made, which GitHub signs; nothing committed on a Mac is. Whether to sign is the
account owner's choice; the ruleset doesn't require it. To sign with an SSH key you already use
for GitHub:

```bash
git config --global gpg.format ssh
git config --global user.signingkey ~/.ssh/id_ed25519.pub
git config --global commit.gpgsign true
git config --global tag.gpgsign true
```

Then add the same public key on GitHub a second time, as a **Signing key** (Settings → SSH and
GPG keys → New SSH key, key type *Signing Key*), and GitHub shows the commits as *Verified*.
To check them locally, list the key in an allowed-signers file
(`git config --global gpg.ssh.allowedSignersFile ~/.config/git/allowed_signers`, one line:
your e-mail, then the public key) and run `git log --show-signature`. Once every commit is
signed, the ruleset can require it: add `{ "type": "required_signatures" }` to its rules.
