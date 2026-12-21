# Releases of the fork

`eli0shin/AeroSpace` releases the way Eli's other repos do (eli0shin/horde's `docs/release.md` is
the standard): each user-visible PR adds a changeset, a bot PR gathers them into a version bump and
changelog, and merging that PR tags the version, creates its GitHub Release and builds, signs,
notarizes and uploads its download. Upstream's self-signed builds, zip and Homebrew cask
(`script/publish-release.sh`, `script/build-brew-cask.sh`) aren't used.

## The version

The fork has its own version line, starting at 1.0.0, kept in the root `package.json`, a private
package that exists only for versioning (nothing is published to npm). Upstream's versions are 0.x
and every upstream tag ends in `-Alpha` or `-Beta` (`v0.22.2-Beta`); the fork's are plain
`x.y.z` and its tags `v<x.y.z>`, so neither can be taken for the other. The fork's repository
holds upstream's tags too.

The release build passes the version to `build-release.sh --build-version`, so it's what
`aerospace --version`, `AeroSpace.app/Contents/MacOS/AeroSpace --version`, the menu bar and the
app's `CFBundleShortVersionString` report, beside the commit. Builds that aren't releases report
`0.0.0-SNAPSHOT`, as upstream's do. Never edit the version by hand.

## Adding a changeset

Every user-visible PR adds a changeset: a change Eli would notice in the app, the CLI, the
download or its install. Run `bun install` once, then:

```sh
bunx changeset          # pick the bump and write the summary
```

or write `.changeset/<any-name>.md` by hand:

```md
---
"aerospace": patch
---

Windows keep their size when a monitor is unplugged.
```

The summary is one line in the release notes, written for Eli: what changed for him, not how. Use
`minor` for a new feature or a change in behavior and `patch` for a fix; `major` is Eli's call.

The `changeset check` workflow fails a PR that changes what ships (`changedFilePatterns` in
`.changeset/config.json`: the sources, resources, docs and grammar the man pages and completions
come from, the build scripts and `install.sh`) and adds no changeset. A PR that touches those
files but changes nothing Eli would see adds an empty one with `bunx changeset --empty`.

## The flow

1. A PR adds `.changeset/*.md` and merges to `main`.
2. With changesets on `main`, `version.yml` opens or updates the **"chore: version packages"** PR,
   which bumps `package.json`, writes `CHANGELOG.md` and deletes the changesets.
3. Merging the version PR leaves `main` with no changesets. The run for that merge tags
   `v<version>` (skipped when the tag exists) and creates the GitHub Release `v<version>`, its
   notes that version's `CHANGELOG.md` entry.
4. The same run calls `release-artifacts.yml`, which builds the download on one `macos-latest`
   runner (Apple silicon, the image's default Xcode), uploads it and adds an **Install** section to
   the release notes.

Version runs go one at a time, each push's in turn. Merge the version PR after the run for the
latest push to `main` has updated it: a run only tags when `main` has no changesets.

A release's download can be built again by hand (after setting the secrets, say), from `main`:
`gh workflow run release-artifacts.yml -f tag=v<version>`. Uploads replace the release's files.

## CI

The `ci` workflow's `test` job runs `./test.sh` (the build, Swift tests, install tests, lint and
generated files) on one `macos-latest` runner for every PR and every push to `main`, and reports
its failures there. It's best effort: no merge and no release waits for it. GitHub's macOS arm64
runners often never start a job ("The job was not acquired by Runner of type hosted even after
multiple attempts"), sometimes for hours, and a release must still go out then, the Mac release
included.

- A PR merges on its review and on the checks that run on Linux (`changeset check`), not on
  `test`. A `test` that fails is still a failure to fix; one that never got a runner isn't waited
  for, and is re-run automatically ([Jobs GitHub never started](#jobs-github-never-started)).
- Nothing in the release path depends on a macOS test job: `version.yml` and
  `release-artifacts.yml` neither call `ci.yml` nor wait for its runs. The release's own
  `macos` job builds the download; it runs no tests.
- The repository has no branch protection or ruleset on `main`, so GitHub requires no check. Keep
  it that way: never make `test` a required check.

## Jobs GitHub never started

GitHub's arm64 macOS pool often never hands a queued job a runner, and cancels it about 15
minutes later with the annotation "The job was not acquired by Runner of type hosted even after
multiple attempts", lately beside "Due to capacity constraints, jobs targeting macOS arm64 runners
may experience longer queue times." v1.1.1's `artifacts / macos` (version run 50113734215) went
unacquired six times on 2026-12-17 and v1.1.2's (version run 50823729834) four times on
2026-12-21, each re-run by hand, and `main`'s `ci` runs the same.

`rerun-unacquired.yml` re-runs them automatically when a `ci` or `version` run finishes without
passing, on PRs and `main` alike. It's Horde's (eli0shin/horde's `docs/ci.md`, "Jobs GitHub never
started"), `script/rerun-unacquired`:

- **Only a job that never started counts**: cancelled, with no runner, no steps, and that
  annotation. A job that ran and failed, or was cancelled for anything else (a newer push's
  concurrency, a person, a timeout), never starts a re-run, and the run stays as it is.
- **Re-run failed jobs**, as the button does, when every failed job is one that never started.
  When another job failed as well, only the jobs that never started are re-run (each with its
  dependents), so the real failure stays.
- **At most twice per run.** Attempts 1 and 2 may be re-run; attempt 3 is left failed, and a
  release still without its download is re-run by hand (`gh run rerun <run> --failed`).
- **Not over a newer run.** A `ci` re-run joins its concurrency group and would cancel a newer
  push's run, and the `version` job would version or tag from an older `main`, so neither is re-run
  once a newer run of its workflow has started on the branch. The release's own jobs
  (`artifacts / …`) build their tag, so they're re-run anyway.
- **It waits for its own attempt.** GitHub starts no workflow for something `GITHUB_TOKEN` did, so
  the attempt it starts may never start this workflow again. It waits for that attempt to finish
  (up to 130 minutes, looking every minute) and looks at it the same way, which is how a second
  re-run happens. Runs of it for the same run take turns, so if GitHub does start it for that
  attempt, that run finds the attempt already handled.
- **The job summary says what it did**: each job that never started, with its annotation, and what
  it re-ran, or why it re-ran nothing.

A workflow that starts on another run always runs from `main`, so a change to it takes effect
once merged and can't be tried on a PR. Its tests, `script/rerun_unacquired_test.py`, which
`./test.sh` runs, take its place: `plan` against AeroSpace's own runs in
`script/fixtures/rerun-unacquired/` (each fixture's `note` says which are real and which built),
and the re-run loop against a fake GitHub. `script/rerun-unacquired plan <fixture>` prints what it
would do with one.

## The download

Each release has:

- `aerospace-<version>-macos.dmg`: `AeroSpace.app`, beside an Applications link to drag it onto;
- `aerospace-<version>-macos.dmg.sha256`, its SHA-256 (`shasum -a 256 -c` checks it).

`AeroSpace.app` holds everything:

- `Contents/MacOS/AeroSpace`, the app;
- `Contents/Helpers/aerospace`, the CLI. It's inside the app so one signature and one notarization
  ticket cover both, and the link `install.sh` makes follows the app through updates. It isn't in
  `Contents/MacOS` because `aerospace` and `AeroSpace` are one name on a case-insensitive volume;
- `Contents/Resources/man/man1/*.1`, the man pages, and `Contents/Resources/shell-completion/`
  (`bash/aerospace`, `zsh/_aerospace`, `fish/aerospace.fish`);
- `Contents/Resources/LICENSE.txt` and `Contents/Resources/legal/`, the licenses;
- `Contents/Resources/install.sh`, the installer the app runs for its own updates ([Updates](#updates)).

It's built for Apple silicon only (`build-release.sh --arch arm64`), the app keeps upstream's
bundle identifier `bobko.aerospace` and name, and its minimum macOS is upstream's (`versions.sh`),
so it stays a drop-in replacement: the same app, the same `aerospace` command, the same config.

`script/release-macos.sh` builds it: `build-release.sh` (which checks the binaries, their
libraries and their commit) signed ad hoc, then the CLI, man pages, completions and licenses are
put in the app and everything is signed again with the hardened runtime, inside out. Every check a
download gets is then run on the mounted `.dmg`: the signature, arm64 alone, the files and the
stapled ticket. The app is then copied off it as `install.sh` copies it, and the `.dmg` detached,
before that copy's `Info.plist`, the app's own `--version` and the CLI's `--version` must report the
version being released and the commit: a program run from the mounted `.dmg` leaves it busy for a
moment, and the detach failed v1.0.0's release. A detach that's refused anyway doesn't fail the
release: the cleanup forces it, and the `.dmg` is mounted read-only, so that can't change it.

**Entitlements:** `resources/AeroSpace.entitlements` as upstream has it (no sandbox), and nothing
for the hardened runtime: AeroSpace uses the Accessibility API, which is a permission, not an
entitlement, and no JIT, DYLD variables, plug-ins or Apple Events. The processes it starts
(`exec-and-forget`) aren't limited by it.

## Signing

Signing uses the standard's six secrets, by the same names, as secrets of the GitHub environment
`signed-release` (Settings > Environments), not repository secrets:

| Secret | What |
| --- | --- |
| `DEVELOPMENT_ID_CERTIFICATE_BASE64` | The Developer ID Application certificate and its private key, a .p12, base64 |
| `DEVELOPMENT_ID_CERTIFICATE_PASSWORD` | The .p12's password |
| `DEVELOPER_ID_APPLICATION_IDENTITY` | `Developer ID Application: <name> (<team ID>)` |
| `APPLE_TEAM_ID` | The 10-character team ID |
| `NOTARY_APPLE_ID` | The Apple ID notarytool signs in with |
| `NOTARY_APP_SPECIFIC_PASSWORD` | An app-specific password for that Apple ID |

The environment's deployment branch policy allows only `main`, and the `macos` job names it, so
only a run on `main` gets the secrets. `version.yml` passes all six to the workflow it calls.

- **All six set:** the app, the CLI and the `.dmg` are signed with the Developer ID and a secure
  timestamp; the app and the `.dmg` are notarized and stapled. A rejected notarization fails the job.
- **None set:** everything is signed ad hoc, still with the hardened runtime, and the `.dmg` isn't
  signed. The release notes' Install section says in bold that it isn't notarized, and the job
  summary and a warning annotation say it too.
- **Some set:** the job fails and names the missing ones.

**The Accessibility permission.** macOS keeps it for the app's designated requirement, which for a
Developer ID build is its bundle identifier and team: every release signed with the same
Developer ID keeps the permission across updates. The first install of the fork on each Mac needs
it granted once, since upstream's builds are signed with a different, self-signed certificate. An
ad hoc build's requirement is its own hash, so each ad hoc install asks again. `install.sh` says
which of these applies.

### Setting the secrets

`script/bootstrap-release-secrets.sh` sets all six in eli0shin/AeroSpace's `signed-release`
environment:

```sh
script/bootstrap-release-secrets.sh              # export the identity from your login keychain
script/bootstrap-release-secrets.sh cert.p12     # or use a .p12 you exported
```

Without a .p12 it exports the Developer ID Application identity you pick from your keychains,
with its private key (macOS asks you to allow the export). It asks for the team ID (defaulting to
the certificate's), the Apple ID, and an app-specific password (account.apple.com > Sign-In and
Security > App-Specific Passwords). It shows what it's about to set and asks first, makes the
environment deployable from `main` only, and lists any same-named repository secrets to delete.
Nothing is written to disk and no value goes on a command line. It's safe to run again.

### Checking it without the secrets

- `script/release-macos.sh` builds the release with no secrets, signed ad hoc, into
  `.release/dist`, with every check the release job runs. It needs a clean working tree (as
  `build-release.sh` does) and Ruby 3 for the man pages.
- `script/release-signing-dry-run.sh` runs the Developer ID path with a throwaway self-signed
  "Developer ID Application: AeroSpace dry run (DRYRUN0000)" certificate, up to notarization, and
  checks every signature, timestamp and hardened runtime in the `.dmg`.

What only a real run shows: the Developer ID chain on the runner, notarytool's credentials,
notarization and stapling, and `spctl`'s verdict.

## Installing and updating

```sh
curl -fsSL https://raw.githubusercontent.com/eli0shin/AeroSpace/main/install.sh | bash
```

`install.sh`, at the repository root, works as Horde's does:

1. On anything but macOS on Apple silicon it prints one line,
   `aerospace: macOS on Apple silicon only; skipping install on <os>/<arch>.`, and exits 0 having
   installed nothing. A shell under Rosetta still installs. On a Mac, every real error (a
   download, the checksum, the signature) exits non-zero.
2. Reads the latest release's tag from GitHub's `releases/latest`, with `gh`'s token when `gh` is
   logged in, as Horde's does.
3. Downloads `aerospace-<version>-macos.dmg` and its `.sha256` and checks the SHA-256; a mismatch
   stops it before anything is mounted.
4. Mounts the `.dmg` read-only and checks that its `AeroSpace.app` is `bobko.aerospace` at the
   release's version, with the CLI inside, and validly signed (`codesign --verify --deep --strict`,
   which covers the CLI). It doesn't run anything from the download.
5. Swaps it in for `~/Applications/AeroSpace.app` (making `~/Applications` if needed): beside the
   old app, then two renames, so a running AeroSpace keeps running. Then it checks the signature
   again and registers the app with Launch Services. Nothing needs sudo.
6. Links `~/.local/bin/aerospace` to the CLI in the app, and the man pages into
   `~/.local/share/man/man1`, where `man` looks for a `~/.local/bin` on `PATH`, removing links to
   pages an older version had. It links the shell completions in the app into
   `~/.local/share/fish/vendor_completions.d`, `~/.local/share/bash-completion/completions` and
   `~/.local/share/zsh/site-functions` (under `XDG_DATA_HOME` when it's set): fish and
   bash-completion look there with no setup, zsh only with that folder on `fpath`. A file of Eli's
   own at any of these links is left alone. It says how to add `~/.local/bin` to `PATH` when it
   isn't there, and when another `aerospace` comes first on `PATH`.
7. Says to quit AeroSpace and `brew uninstall --cask aerospace` when Homebrew's upstream cask is
   still installed, and leaves it. A copy of the fork in `/Applications` (dragged from the `.dmg`,
   with the same signature) is removed; any other AeroSpace there is left, with a word to remove it.
8. When the signature differs from the one it replaced (the first install of the fork, or an ad
   hoc build), says to grant the Accessibility permission once, and how.
9. Never quits or restarts a running AeroSpace: when one is running, it says it's still the
   version it started with, and to quit it and open the new one. An installed release restarts
   itself on an update only when asked ([Updates](#updates)).

It's safe to run again: the same version already installed and validly signed is left alone (the
links and the notes are redone). `AEROSPACE_APP_DIR`, `AEROSPACE_BIN_DIR`, `AEROSPACE_MAN_DIR` and
`AEROSPACE_DATA_DIR` (the completions' `~/.local/share`) move the app and the links; `AEROSPACE_VERSION` installs a given version;
`AEROSPACE_RELEASE_URL` and `AEROSPACE_DOWNLOAD_URL` point it at another server, `file://`
included. `script/test-install.sh`, which `./test.sh` runs, tests it against releases it makes
with stand-in apps.

### Updates

An installed AeroSpace updates itself the way Horde does (Horde's `docs/release.md` "Updates"),
with the `install.sh` its release carries in `Contents/Resources`. The app runs it (the script read
first, since a swap removes the app it's in) with `AEROSPACE_UPDATE` set to one of two modes,
which leave out the install's notes about `PATH` and a running AeroSpace:

- `stage` downloads `AEROSPACE_VERSION` and checks it exactly as an install does (checksum,
  bundle identifier, version, signature) into
  `~/Library/Application Support/bobko.aerospace/update/<version>/AeroSpace.app`
  (`AEROSPACE_STAGE_DIR`), and leaves the installed app alone. It writes into a hidden partial
  folder first and renames it into place, and removes older and unfinished downloads.
- `swap` checks the download's signature and version again and swaps it in for
  `~/Applications/AeroSpace.app` as an install does, wherever the running copy is, then links the
  CLI, man pages and shell completions and removes a copy of the fork in `/Applications`. Its notes (a copy it had to
  leave, Homebrew's cask, the Accessibility permission) go to stderr: `aerospace update` prints
  them, and the menu's restart records them in the decision log.

**Which builds update.** Only an installed release: a release build (its version a plain `x.y.z`,
not `0.0.0-SNAPSHOT`) running from an `AeroSpace.app` that carries `install.sh`. A debug build
(`./run-debug.sh`, Xcode), a build from sources (`./build-release.sh`, `install-from-sources.sh`)
and an AeroSpace started with `--read-only` never check, and `aerospace update` says why.

**Checks.** The app checks `releases/latest` when it starts (once it has the Accessibility
permission and has read the config), then every hour, looking at the clock every 30 s. It also
checks at the first look after the Mac wakes: the clock that stops during sleep fell behind the
one that doesn't. The request carries the GitHub CLI's token when `gh` is installed and logged in
(`gh auth token --hostname github.com`, given 5 s, looked for on `PATH` and where Homebrew, mise,
Nix and `~/.local/bin` put it, since an app started at login has launchd's `PATH`). Only
`https://api.github.com/` gets the token, which goes to no process's arguments, no log and no disk;
a token GitHub refuses is dropped and the request made again without it, as `install.sh` does.
A check whose request never left the Mac (no network, no DNS, nothing answered) is tried again at
each look, so it runs as soon as the network is back, and is recorded once in the decision log;
nothing is shown. `AEROSPACE_RELEASE_URL` points the check at another server, `file://` included.

**Downloads.** When the latest release is newer than the running version and its `.dmg` and
`.sha256` are up, the app stages it in the background without asking. Once it's downloaded and
checked, the menu bar menu says **AeroSpace <version> is ready** under the version line, with a
**Restart to update** button. A download staged by an earlier run is ready at startup. Failures of
background checks and downloads only go to the decision log.

**Restart to update** (the menu's button, or `aerospace update` from the command line) checks for
the latest release first, since one may have come out after the download that's ready; the menu
says "Checking for updates…", then "Downloading AeroSpace <version>…" when there's a newer one to
download. When the check fails, the latest release's download isn't up yet, or the newer download
fails, it installs the download that's ready, and says so. With nothing newer, `aerospace update`
says AeroSpace is up to date. Then it swaps the version in (`swap`), and AeroSpace restarts on it:
a small shell waits for this AeroSpace to end, then opens `~/Applications/AeroSpace.app` with
`open`, with the flags this one started with (`--config-path`), so launchd starts it as it does
from the Dock and macOS checks the Accessibility permission against AeroSpace itself. AeroSpace
then quits as the menu's Quit does; the new one puts the windows back on their workspaces
(`restorePersistedWorldAtStartup`). `aerospace update` restarts AeroSpace once its answer is sent,
so the CLI prints what happened. A failure shows in the menu as "Can't update: <why>", and
`aerospace update` prints it and exits non-zero.

AeroSpace never restarts on its own, as Horde doesn't. Every step (each check and what it decided,
downloads, the restart) is recorded in the decision log as an `update` entry
(`dev-docs/decision-log.md`).

The Accessibility permission survives an update signed with the same Developer ID. An ad hoc
release (one made before the signing secrets were set) is a new signature each time, so after such
an update macOS asks for the permission again, as AeroSpace does at any start without it.

## Left for Eli

1. Run `script/bootstrap-release-secrets.sh` once and pick the Developer ID Application identity
   MacParakeet and Horde sign with; it's in the personal Mac's login keychain. Make an
   app-specific password for AeroSpace when it asks.
2. Merge the version PR. The release's artifacts job builds, notarizes and uploads the `.dmg`; its
   summary says whether it was notarized. A release made before the secrets were set can be redone
   with `gh workflow run release-artifacts.yml -f tag=v<version>`.
3. On each Mac: quit AeroSpace, `brew uninstall --cask aerospace`, run `install.sh`, open
   `~/Applications/AeroSpace.app` and grant it the Accessibility permission once.

## Repository settings

`changesets/action` opens the version PR with `GITHUB_TOKEN`, so Settings > Actions > General >
Workflow permissions must have **Allow GitHub Actions to create and approve pull requests** on.
Each job declares the token permissions it needs, so the default workflow permissions stay
read-only.
