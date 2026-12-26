# 0048. Two-factor login keeps its key in the login Keychain, turns on only after a code from it and takes each code once; CI checks every pull request; the repository's protection is written down for the owner to apply

- **Status:** Proposed, 2026-12-26, for 1.0.16-paq.2 (security review, package H: findings
  transport-auth-10 and supply-chain-10).
- **Original design:** Outside the spec. Departs from upstream's two-factor login in where the
  key lives (upstream: the `2fa` option in `RemoteDisplayMC2.toml`), in failing closed, and in
  taking a code once; the set-up is in the server app, since this build shows none of
  upstream's settings pages. The repository part adds files only; every repository setting
  stays the owner's to change (Paolo).

## Context

- **Two-factor login could not be set up** (transport-auth-10). The engine asks for a code
  from an authenticator app (TOTP, RFC 6238) when its `2fa` option holds a key. Only upstream's
  own settings pages set it, and neither app shows them. The password was the only factor.
- **Upstream's key, as stored.** `auth_2fa.rs` keeps a JSON `TOTPInfo` in the option. Its
  secret is encrypted with `symmetric_crypt`, whose key is the Mac's hardware UUID. That UUID is
  no secret: every program can ask for it (`ioreg`). An option that doesn't decrypt counts as
  no key, so logins go on with the password alone. Upstream's check (`check_current`) takes
  the previous, the current and the next code, and the same code any number of times.
- **Wrong codes** (read in `connection.rs`, unchanged here). A wrong code counts against the
  address, like a wrong password, with its own counter (`LOGIN_FAILURES[1]`). After 7 wrong
  codes in a minute the address waits a minute. After 31 it gets *Too many wrong attempts*, the
  right code included: the count is checked before the code, and only a login resets it, so the
  address is out until the engine restarts. IPv6 prefixes have their own thresholds. On top of
  that, decision 0041 caps failed logins for the whole host at 20 a minute and 100 an hour, not
  counting Tailscale's ranges. A wrong code leaves the connection open, for the next try.
- **Trusted devices would have broken every login.** Upstream 1.5.5 can remember a controller
  for 90 days (*Trust this device*), so that it skips the code. The review's check said this
  needs an encrypted stream, so it couldn't work on a direct connection. In 1.5.5 it is also
  offered on a direct connection, and decision 0041 encrypts those. But once a key was on,
  every login with the right password would have failed. Two things went wrong before the code
  prompt:
  - Its settings check compares the password in memory with the one in the file. Since
    decision 0044 the host's password is in the Keychain and the file's field is empty, so the
    two never matched (*out of sync*).
  - It checks upstream's proof, SHA256(h1 ‖ challenge). Decision 0041 binds a direct login's
    proof to the host key, so the right password never matched.

  Both end the connection with an error. This was found by reading the code, before any key
  was on.
- **Repository process** (supply-chain-10). There were no CI runs and no Dependabot. The
  default branch, `feature/camera-audio-forwarding`, and `phase0/spike` had no protection.
  GitHub's private vulnerability reporting was off until 2026-12-24. On `phase0/spike`, 76 of
  417 commits are signed (2026-12-26). All 76 are merges GitHub made, which GitHub signs. Every
  commit made on a Mac is unsigned, merges included.

## Decision

### Two-factor login

- **The key is in the login Keychain**, in a new item of the host's service (`Remote Display
  MC Server`, account `two-factor`; decision 0044's store). Only `rdmcd --server` reads it: once
  at start, then from memory. It is never in a settings file. Reasons: the file's encryption key
  is the hardware UUID, which every program can read; settings files get copied (backups,
  Migration Assistant, a folder sent with a bug report); and another program that reads a
  Keychain item gets a macOS prompt, not a silent read (decision 0044). Other processes (the
  commands, the controller, tests) have no store and go on with upstream's option; there only
  the one-time rule below differs from upstream.
- **It fails closed.** The settings file keeps a marker with no secret in it, `rd-two-factor`
  = `Y`, while two-factor login is on. If the item can't be read or understood, or the marker
  is there but the item is gone, the host asks for a code from a key no one has. No device
  logs in, and the server app says *Key unreadable*. The owner then sets up a new key or turns
  it off, with the owner's check. If the Keychain doesn't answer on a Mac that never turned it
  on, the host stays as it was. Upstream's option, if a key was put there by hand, moves into
  the Keychain at the first start and leaves the file.
- **Setting up.** The server app runs `rdmcd --two-factor begin`. The running engine makes a
  20-byte key (160 bits, the size RFC 4226 recommends) and sends it back once, over the checked
  IPC socket (decision 0044), as an `otpauth://` URL and as base32 text. The app shows both, as
  a QR code it draws itself (CoreImage; no web service) and as grouped text with *Copy*. The
  Mac's name labels the key, under *Remote Display MC*. The key turns on only when a code made
  from it comes back (`--two-factor confirm`, the code on stdin). Until then the old state,
  and any old key, stay in use. A set-up waits 10 minutes and takes 5 wrong codes. Turning it
  on drops the trusted devices.
- **Who may change it.** The first set-up needs no owner check. The code proves the phone has
  the key, and turning it on only takes access away. Replacing a key that is on, and turning it
  off, need macOS's owner check (Touch ID or the login password), like the powers (decision
  0044). *Forget All* (trusted devices) needs none, since it only takes access away.
- **Each code works once, from the key in use.** A login that began before the key was
  replaced or turned off needs to start again: its code must come from the key in use when the
  code arrives. The engine remembers, for each key, the time step of the last code it accepted,
  in memory. It refuses a code from that step or an earlier one (RFC 6238 §5.2),
  the enrolment's code included. So a code someone saw on the owner's phone, or in a session,
  opens nothing afterwards. Two logins within the same 30 seconds need the next code. The
  window stays upstream's: the previous, current and next step, for a phone's clock up to about
  a minute off. Codes are compared in constant time.
- **Trusted devices stay.** They are on by default, as upstream, with a switch in the server
  app (*Devices can be trusted for 90 days*). Turning it on asks the owner; turning it off
  doesn't, and ends the grants. A trusted device still needs the password. Its grant ends after
  90 days, with *Forget All*, or when the key or the password changes, since the grant's scope
  hashes both. The window lists the trusted devices by name while the service runs. The two
  breakages are fixed:
  - the stored password is the one in memory wherever the Keychain keeps it;
  - the proof the trusted-device check verifies is bound to the host key as the login's was
    (`LoginProof.host_key`).
- **What the app reads.** `--host-options` adds `rd-2fa` (`Y`, `N` or `unreadable`) and, while
  the service runs, `rd-2fa-trusted`, the names. With the service off it reads the item's
  attributes only, which brings up no prompt.
- **The controller needs no change.** The engine's Flutter dialog (`enter2FaDialog`) asks for
  the code, with *Trust this device* when the host offers it. The fork's client already shows
  it, through the same message box as the wrong-password dialog.

### Repository checks

- **CI** (`.github/workflows/ci.yml`) runs on pull requests into, and pushes to, `phase0/spike`
  and the default branch, on GitHub's hosted runners. It has five jobs:
  - *Shell scripts*: shellcheck, warnings and errors, on the fork's own scripts (`tools/`,
    `release/`, `engine/*.sh`, `server-mac/`, `client/`), not upstream's nor the test
    harnesses.
  - *Engine tests*: `cargo test --lib` with `hwcodec,screencapturekit`, the device-forward
    message tests and the secret store's tests. One test is skipped there: the camera test
    wants 30 frames a second from a real Mac's H.264 encoder, and the runner's virtual Mac
    gave 9.
  - *Flutter bridge*: `flutter_rust_bridge_codegen` 1.80.1 regenerates the five bridge files,
    which the repository doesn't keep.
  - *Client analysis and tests*: `flutter analyze` and `flutter test` against the generated
    bridge.
  - *Server app build*: `make build camera driver` with no team: the app, the camera extension
    and the microphone driver, unsigned.

  The engine and bridge jobs run on macOS 15 (Apple silicon), the oldest the apps support
  (decision 0038), with the image's Xcode 26.3; the server app's on macOS 15 on Intel, since it
  builds both architectures and needs no engine; the client's, and the scripts', on Linux, since
  neither depends on the host. Nothing signs, notarizes or publishes there.
  Releases are still built and signed on the owner's Mac with `release/release-mac.sh`. Rust is
  1.81.0, upstream's `MAC_RUST_VERSION`; Flutter is 3.24.5, both as `tools/README.md` pins them.
  Flutter comes from its release archive, checked against the SHA-256 and commit in Flutter's
  own release list (`.github/actions/flutter-sdk`), not from `subosito/flutter-action`: that
  action runs `actions/cache` by tag inside it, which the SHA-pinning setting below would
  refuse.
- **Codec libraries from source, cached.** The engine links libvpx, libyuv, opus and aom from
  vcpkg. CI builds them with the repository's own overlay ports and triplet (decision 0040)
  at the baseline `vcpkg.json` names, as release builds do, and keeps vcpkg's binary cache in
  the Actions cache. Upstream's CI builds them the same way. There are no prebuilt libraries
  this fork could check. Homebrew's are other versions, built with other flags, so they would
  test something release builds don't ship. With nothing in the cache a job builds them in about
  6 minutes (2026-12-26); later runs restore them.
- **How the workflows are locked down.** Each third-party action is pinned to a commit, with
  its version in a comment. The token can only read (`permissions: contents: read`). Checkout
  keeps no credentials. There is no `pull_request_target`, no secret and no self-hosted
  runner, so a pull request from a fork runs with nothing worth taking. Every job has a time
  limit. A newer push to a pull request cancels the run in progress.
- **Advisories** (`.github/workflows/advisories.yml`, cargo-deny 0.22.2 with
  `.github/deny.toml`) check the engine's lock file. They run on pull requests that change it, a
  manifest or the check itself, on every push to the two branches, every Monday, and by hand.
  The graph is the Mac targets and the release builds' features. Each advisory that package C
  (decision 0043) read and found unreachable is ignored with its reason. So are two found since,
  for quick-xml 0.31: a build dependency of `os-version` that reads the build Mac's own
  `SystemVersion.plist`. Unmaintained and unsound crates are reported, not failed: upstream's
  tree has 27 and 22 of them, which package C read. This check is not meant to be required: an
  advisory published on any day would block every pull request until someone reads it.
- **Dependabot** (`.github/dependabot.yml`; GitHub reads it from the default branch only).
  Actions get version updates weekly, all in one pull request, at most 2 open, and only for
  releases at least 7 days old. The client's pub packages and the engine's crates get no
  version updates (`open-pull-requests-limit: 0`): only security updates, if the owner turns
  them on. The engine's lock file follows upstream (`engine/SYNC.md`), and a crate update is a
  sync decision, not a bot's.
- **Branch protection, written down, not applied.** `.github/rulesets/protect-branches.json`
  is one ruleset for the default branch and `phase0/spike`. Changes come through a pull
  request, with no approvals required, since the owner works alone. The five CI jobs must pass
  on the pull request's last commit. The branch needn't be up to date with its base first.
  CI runs only for pull requests into the two branches: one opened on another branch and
  retargeted later (a stack merged bottom-up) has no run for its last commit. Closing and
  reopening it, or a new push, starts one. Force pushes and deletion
  are blocked. Merge commits stay
  allowed, as do squash and rebase. Nobody can bypass it: the owner, as an administrator, can
  still turn it off. The commands are in `CONTRIBUTING.md` and the pull request.
- **Signed commits.** `CONTRIBUTING.md` says what is true: GitHub's merges are signed, commits
  made on a Mac are not, and turning signing on is the owner's choice. It says how to sign with
  an SSH key. The ruleset doesn't require signatures, since nothing made on the Macs is signed
  yet. The owner can add that rule once their commits are.
- **SECURITY.md** describes private reporting, which is on since 2026-12-24, with its direct
  link.

## Options not taken

- **The key in the settings file, as upstream keeps it.** Encrypted with a key every program
  can read, and copied with the file.
- **The data-protection Keychain or the Secure Enclave.** They need an access group and a
  provisioning profile for `rdmcd`, as decision 0044 found for the password.
- **The owner's check for the first set-up.** It would add nothing: the code proves the phone
  has the key, and the set-up only takes access away. It would also put a Touch ID prompt in
  the way of the safer state.
- **Dropping trusted devices.** They now work with the password still required, expire, end
  when the key or password changes, and can be turned off. Leaving them out would make every
  login of the owner's own devices need the phone.
- **Remembering used codes across restarts.** Each code would need a write to disk or the
  Keychain. The gap is one code, for 90 seconds, right after a restart.
- **Prebuilt codec libraries or Homebrew in CI.** See *Codec libraries from source, cached*.
- **Applying the ruleset, Dependabot's alerts and security updates, and the Actions settings
  here.** Each is a repository setting, and each is the owner's to approve (*To apply* below).

## Consequences

- **What two-factor login adds now that the host is authenticated** (decision 0041). A
  password alone no longer logs in, whether it was guessed, reused from elsewhere, leaked, or
  seen being typed. A man in the middle could already not use a login since 0041; a relayed
  code doesn't change that.
- **What it doesn't do:**
  - It protects no session already open, and no device that is trusted, for which the password
    is enough.
  - Upstream's *recent session* rule stays. A new connection with the same controller id, name
    and session number as a session that passed the code, within 30 seconds of that session's
    last message, needs only the password. That is how a session's file-transfer window opens
    without a second code. The session number is a random 64-bit value each controller picks
    per session, and a direct session sends it encrypted (0041).
  - Someone with the password and the owner's phone, or the key from the QR code, logs in.
  - A program running as the owner on the Mac can still get around it. Some of these leave
    the window saying *On*:
    - delete the Keychain item and the marker, so that it is off at the next start (the
      server app then says *Off*);
    - replace the item with a key of its own, and the password's item too (decision 0044):
      after a restart it holds both factors;
    - add a trusted-device grant with a token of its own. The grants are in the settings file,
      encrypted with the hardware UUID (upstream). After a restart, that token and the password
      skip the code, and the window lists whatever name it gave;
    - create the item before the first set-up, with an access list that lets it read the item.
      The store updates an item that exists in place (0044), so the engine would write the key
      into it, and the program could read it with no prompt;
    - while it is off, set up a key of its own, which locks everyone out (no access gained);
    - edit the settings files or run `rdmcd` itself, as decision 0044 records.
  - A trusted device's token is in the controller's peer file, encrypted with that machine's
    hardware UUID (upstream). A copy of those files and the password skips the code until the
    grant ends.
- **The key crosses IPC once, new**, from the running engine to `rdmcd --two-factor begin`
  and the app, through a pipe. Nothing reads it back afterwards.
- **The window says *Key unreadable*** when the Keychain item is gone or can't be read. No
  device logs in until the owner sets up a new key or turns two-factor login off.
- **CI uses about half an hour of macOS runner time on a cold cache** (on 2026-12-26 the
  engine's job took 13 minutes and the bridge's 15), less once the caches are warm. A public
  repository's hosted runners are free. The Actions cache keeps 10 GB per repository and drops
  entries unused for a week.
- **Hosted Apple-silicon runners can be scarce.** On 2026-12-26, five of six jobs asking for
  `macos-26` waited 15 minutes and were cancelled (*not acquired … capacity constraints*), and
  two of three asking for `macos-15` did too. So only the jobs that need a Mac ask for one. A
  required check that never ran blocks a merge until the job is run again (*Re-run failed
  jobs*).
- **Fork hooks.** `HOOKS.md` E28; `engine/SYNC.md` counts the four new engine files.

## To apply (owner's approval, each at the time)

Every repository setting stays as it is until the owner runs these, as administrator, with
`gh` logged in to the account that owns the repository:

```bash
# The ruleset: pull requests only, the five CI checks, no force push, no deletion.
gh api -X POST repos/p-aq/remotedisplay/rulesets --input .github/rulesets/protect-branches.json
# Dependabot alerts, then Dependabot security updates (they need the alerts).
gh api -X PUT repos/p-aq/remotedisplay/vulnerability-alerts
gh api -X PUT repos/p-aq/remotedisplay/automated-security-fixes
# Actions: only actions pinned to a full commit may run (every workflow here already is).
gh api -X PUT repos/p-aq/remotedisplay/actions/permissions -F enabled=true -f allowed_actions=all -F sha_pinning_required=true
```

Apply the ruleset once this change is in both branches: a pull request into a branch without
`ci.yml` would wait for checks that never come. A check's name is its job's `name:` in `ci.yml`:
renaming a job means updating the ruleset.

## Tests

- Engine, with `HOME` on a scratch folder, after the review's fixes: `cargo test --lib
  --features hwcodec,screencapturekit`, 406 passed and 18 ignored, and `--test
  device_forward_messages`, 3 passed. `host_2fa`'s 9 tests cover a code taken once, the window,
  each key's own last code (one key's code doesn't clear another's), a login needing the key in
  use now, the stored key and its URL, an unreadable key matching no code, the trusted-device
  proof checked with and without the host key, the trusted-device check taking the kept key, and
  upstream's path without a store. `libs/hbb_common`: the secret store's 8 tests.
- Controller: `flutter analyze` 20 infos, no warnings or errors; `flutter test` 111 passed.
- Server app: `swift build` with no warnings. Both apps built with `release/release-mac.sh`
  (ad hoc, no notarization), the server again after the last engine fix; `check-build-paths.sh`
  and the import checks pass. The QR code, drawn as the sheet draws it, reads back as the same
  URL with CoreImage's detector.
- Loopback on one Mac, with the built server's `rdmcd --server` on a scratch home with a login
  keychain of its own. Discovery was off, the whitelist `127.0.0.1`, and file transfer on so
  that a login needed no screen capture. A temporary test, never committed, logged in through
  the real handshake and the bound proof, and made its codes from the key. The Mac's own
  keychain had none of these items before or after, and its search list didn't change.
  - Set-up: `confirm` with nothing begun, and a wrong code, were refused. `begin` gave an
    `otpauth://` URL for *Remote Display MC*, labelled with the host name, with a 32-character
    base32 key (160 bits). The right code turned it on. The file then had only `rd-two-factor =
    'Y'`, and the key was in the scratch keychain, labelled. The enrolment's code, within its
    30 seconds, didn't log in.
  - Logins: a wrong password was refused before any code. The right password got *2FA
    Required*. Then a wrong code got *Wrong 2FA Code* on the same connection, and the right one
    logged in. The same code again was refused, as was a code two steps ahead. After a restart
    the key came from the keychain (*two-factor login is on*), and logins needed its code.
  - Trusted devices: a code with *Trust this device* logged in and returned a 32-byte token,
    and the window's report named the controller. The token plus the password logged in with no
    code; the token with a wrong password was refused. *Forget All* emptied the list, and the
    token then needed the code again. Turning the switch off (no owner check) did the same, and
    the host no longer offered it.
  - Limits: after 7 wrong codes in a minute, the 8th and then the right code got *Please try
    1 minute later*.
  - Failing closed: with the item deleted and the marker left, the engine logged that the key
    was gone. `--host-options` said `unreadable`, with the service on and with it off. Logins
    got *2FA Required*, and the old key's code was refused. With the marker removed too, it
    was off, and the password alone logged in.
  - Upstream's option: a key written there the way upstream saves it moved into the keychain at
    start. It left the file, the marker was set, and its codes logged in.
  - `--two-factor off` asked for the owner's check. Unanswered (the screen was locked), it was
    refused after 120 s, and two-factor login stayed on.
  - Found by these tests and fixed: the trusted-device check parsed the kept key's value as
    upstream's encrypted option, so every login with the right password failed. Not a bug:
    logins reusing one session number skipped the code, as upstream's *recent session* rule
    does (see *Consequences*). The test then gave each connection its own number, as a
    controller does.
- After the blind review, live again on the fixed engine (its debug build, same scratch home,
  scratch items deleted first): with the marker set, the item gone and an upstream option that
  doesn't decrypt, the host said `unreadable`, asked for a code and kept the option; a valid
  option moved into the keychain, and a code, *Trust this device*, the used code refused again
  and the token all worked. With the service off, turning trusted devices off and on again
  (the second step in the file, as an owner's check would) left the old token needing the code.
- Found by CI on this change: the first per-key fix named its map with a type alias, on which
  the Flutter bridge's generator (cbindgen 0.24) panics, so the controller couldn't have been
  built. The alias is gone, and the generator runs here and in CI.
- Not tested here: the sheet and the section on screen (the screen was locked), the owner check
  answered (so no key replaced or turned off while a login waits), a real authenticator app, and
  the controller's code dialog. They are in the round at the Macs.
