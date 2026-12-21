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

The release build (`script/release-on-linux.sh`) builds at that version, as
`build-release.sh --build-version` does, so it's what `aerospace --version`,
`AeroSpace.app/Contents/MacOS/AeroSpace --version`, the menu bar and the app's
`CFBundleShortVersionString` report, beside the commit. Builds that aren't releases report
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
4. The same run calls `release-artifacts.yml`. Its `dmg` job builds, signs and notarizes the
   download on GitHub's Linux runner (`ubuntu-24.04`, [Built on Linux](#built-on-linux)), uploads
   it and adds an **Install** section to the release notes. Its `macos-check` job then checks the
   published download on a `macos-latest` runner, best effort
   ([Checking the published download](#checking-the-published-download)).

Version runs go one at a time, each push's in turn. Merge the version PR after the run for the
latest push to `main` has updated it: a run only tags when `main` has no changesets.

A release's download can be built again by hand, from `main`:
`gh workflow run release-artifacts.yml -f tag=v<version>`. Uploads replace the release's files. A
tag from before the Linux build (v1.1.2 and older, which have no `script/release-on-linux.sh`) gets
no new build: the `dmg` job says so and leaves the Mac-built download as it is, and `macos-check`
checks that download.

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
- Nothing in the release path depends on a macOS job: `version.yml` and `release-artifacts.yml`
  neither call `ci.yml` nor wait for its runs, the download is built on Linux, and the release's
  one macOS job, `macos-check`, runs after the upload and blocks nothing.
- The repository has no branch protection or ruleset on `main`, so GitHub requires no check. Keep
  it that way: never make `test` a required check.

## Jobs GitHub never started

GitHub's arm64 macOS pool often never hands a queued job a runner, and cancels it about 15
minutes later with the annotation "The job was not acquired by Runner of type hosted even after
multiple attempts", lately beside "Due to capacity constraints, jobs targeting macOS arm64 runners
may experience longer queue times." v1.1.1's `artifacts / macos` (version run 50113734215) went
unacquired six times on 2026-12-17 and v1.1.2's (version run 50823729834) four times on
2026-12-21, each re-run by hand, and `main`'s `ci` runs the same. That's why the download is now
built on Linux; the release's only macOS job left is the best-effort `artifacts / macos-check`.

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
- `Contents/Resources/install.sh`, the installer the app runs for its own updates ([Updates](#updates));
- `Contents/Resources/Assets.car` and `Contents/Resources/AppIcon.icns`, the icon ([The icon](#the-icon)).

It's built for Apple silicon only, the app keeps upstream's bundle identifier `bobko.aerospace` and
name, and its minimum macOS is upstream's (`versions.sh`), so it stays a drop-in replacement: the
same app, the same `aerospace` command, the same config. Unlike an Xcode build it has no
`Contents/Frameworks/libswiftCompatibilitySpan.dylib`, the Swift runtime's back-deployment library
for macOS 13 to 25: macOS 26 and later have it, and Eli uses nothing older than macOS 27, so an
older macOS may not open the app.

**Entitlements:** `resources/AeroSpace.entitlements` as upstream has it (no sandbox), and nothing
for the hardened runtime: AeroSpace uses the Accessibility API, which is a permission, not an
entitlement, and no JIT, DYLD variables, plug-ins or Apple Events. The processes it starts
(`exec-and-forget`) aren't limited by it.

## Built on Linux

`script/release-on-linux.sh` builds the download on the `dmg` job's `ubuntu-24.04` runner, with
ticket 017's pipeline (its trial, run 50877409209, passed every Mac check):

1. The man pages and shell completions, as `build-docs.sh` and `build-shell-completion.sh` make
   them.
2. An Xcode project generated by XcodeGen from `xcode/project.yml`, with what
   `script/build-release-app.sh` passes `xcodebuild` (the version, the build info section), a tool
   target for the CLI (xtool builds only Xcode targets, and `swift build` can't target macOS from
   Linux) and no asset catalog.
3. The app and the CLI, built by [xtool](https://github.com/eli0shin/xtool) against the extracted
   Xcode ([The Xcode SDK](#the-xcode-sdk)) with swift.org's Linux Swift of the same version.
4. The app bundle: the CLI, man pages, completions, licenses, `install.sh` and the icon are put in
   it, every Mach-O must be arm64 alone, and it's signed inside out with the hardened runtime by
   [rcodesign](https://github.com/indygreg/apple-platform-rs), then notarized and stapled.
5. The `.dmg`, an HFS+ image filled by `hfsplus` and compressed by `dmg`
   ([libdmg-hfsplus](https://github.com/mozilla/libdmg-hfsplus)), as Firefox builds its `.dmg` on
   Linux; then signed, notarized and stapled.
6. What Linux can check of the `.dmg` as uploaded: it's unpacked again, and the app must hold every
   file above, the Applications link, arm64 binaries carrying the commit, `assets/icon`'s
   `Assets.car`, and an `Info.plist` with `bobko.aerospace`, the version and the icon.

The tools are fetched or built fresh in each run, each pinned in `release-artifacts.yml`'s `env`:
xtool is eli0shin/xtool's prebuilt Linux release (`XTOOL_VERSION`), checked against its SHA-256
(`XTOOL_SHA256`), so nothing is cached; rcodesign's download is checked against its SHA-256 too;
XcodeGen and libdmg-hfsplus are built from a pinned tag and commit. A new xtool is a new
eli0shin/xtool release (its `FORK.md`) and a change to both of its variables.

### The icon

xtool's `actool` compiles only iOS asset catalogs, so the icon is compiled on a Mac and committed:
`assets/icon/Assets.car` (it holds only `AppIcon`; the catalog's empty `AccentColor` compiles to
nothing, and the menu bar uses SF Symbols) and `assets/icon/AppIcon.icns`, both from v1.1.2's
GitHub-built release, and the release copies them in. The app is `LSUIElement` (no Dock icon), so
the icon shows in Finder, Spotlight, System Settings and Activity Monitor.

They're refreshed only when `resources/Assets.xcassets` changes, and never compiled on Eli's Macs.
Take them from a GitHub-built `.dmg` that has the new catalog compiled by Xcode (a release from
before the Linux build, or a build on a GitHub macOS runner), or compile the catalog with Xcode's
`actool` in a job on GitHub's macOS runner, as an Xcode build of the app does
(`xcrun actool resources/Assets.xcassets --compile <out> --platform macosx --target-device mac
--minimum-deployment-target 13.0 --app-icon AppIcon --output-partial-info-plist <plist>`). Then
commit `Contents/Resources/Assets.car` and `AppIcon.icns` to `assets/icon` in the PR that changes the
catalog.

### The Xcode SDK

xtool builds with an extracted Xcode: the subset xtool keeps (the macOS, iOS and simulator SDKs and
the Swift and clang resources) plus the Swift back-deployment folders, about 250 MB compressed. It's
in the private repository `eli0shin/xcode-sdk`, one folder per Xcode, `<version>-<build>` (now
`27.3-27C47`), in parts under GitHub's file size limit with their SHA-256s. The `dmg` job fetches
the folder named by `XCODE_SDK` in `release-artifacts.yml` with a read-only deploy key, the
`signed-release` secret `XCODE_SDK_DEPLOY_KEY`, so only runs on `main` can.

**After an Xcode update**, on a Mac with the new Xcode installed (it copies files and builds
nothing):

```sh
script/bootstrap-xcode-sdk.sh                       # /Applications/Xcode.app
script/bootstrap-xcode-sdk.sh /path/to/Xcode.app
```

It adds the new folder to `eli0shin/xcode-sdk` (a folder already there is left alone) and prints
the two values to set in `release-artifacts.yml`'s `env` in a PR: `XCODE_SDK`, the folder, and
`SWIFT_VERSION`, that Xcode's Swift, which swift.org's Linux toolchain of the same version matches.
It adds a deploy key only when `signed-release` has none. `--notary-key <AuthKey_XXXXXXXXXX.p8>`
also sets the App Store Connect API key ([Signing](#signing)); the first run, on 2026-12-21, set it
and created the repository.

### Checking the published download

What only macOS can check runs afterwards, on the download as published:
`script/check-release-download.sh <dmg> <version> <commit> [notarized|ad-hoc]` checks the SHA-256,
`hdiutil verify`, the `.dmg`'s and the app's signatures (`codesign --verify --deep --strict`, the
hardened runtime, the Developer ID), `spctl` and the stapled tickets, the arm64 binaries and the
files, then copies the app off the `.dmg` as `install.sh` does and runs the app's and the CLI's
`--version`, which must report the version and the tag's commit. It starts no AeroSpace.

The `macos-check` job runs it on a `macos-latest` runner once the `dmg` job has uploaded the
download. It's best effort: nothing waits for it, and it never removes or replaces what was
published. When it fails, the run fails with a "macOS check failed" annotation and its summary
says so, and the release stays as it is; fixing it is a new release. When GitHub never gives it a
runner in a `version` run, `rerun-unacquired.yml` re-runs it like the release's other jobs. The
same script checks a download by hand on a Mac.

## Signing

Signing and notarizing use these secrets of the GitHub environment `signed-release` (Settings >
Environments), not repository secrets:

| Secret | What |
| --- | --- |
| `DEVELOPMENT_ID_CERTIFICATE_BASE64` | The Developer ID Application certificate and its private key, a .p12, base64 |
| `DEVELOPMENT_ID_CERTIFICATE_PASSWORD` | The .p12's password |
| `APPLE_TEAM_ID` | The 10-character team ID |
| `APP_STORE_CONNECT_API_KEY_ID` | The App Store Connect API team key notarizing uses (`492QYC8H8J`, "GIthub Actions", Horde's) |
| `APP_STORE_CONNECT_API_ISSUER_ID` | That key's issuer ID |
| `APP_STORE_CONNECT_API_KEY_P8` | That key's private key, the `.p8` file's contents |
| `XCODE_SDK_DEPLOY_KEY` | The read-only deploy key of `eli0shin/xcode-sdk` ([The Xcode SDK](#the-xcode-sdk)) |

The environment's deployment branch policy allows only `main`, and the `dmg` job names it, so only
a run on `main` gets the secrets. `version.yml` passes them to the workflow it calls. rcodesign
signs with the .p12 and notarizes through Apple's Notary API with the API key; `signed-release`
also holds `DEVELOPER_ID_APPLICATION_IDENTITY`, `NOTARY_APPLE_ID` and
`NOTARY_APP_SPECIFIC_PASSWORD`, which only the Mac build used.

- **The six signing secrets set:** the app, the CLI and the `.dmg` are signed with the Developer
  ID and a secure timestamp; the app and the `.dmg` are notarized and stapled. A rejected
  notarization fails the job.
- **None set:** everything is signed ad hoc, still with the hardened runtime, and the `.dmg` isn't
  signed. The release notes' Install section says in bold that it isn't notarized, and the job
  summary and a warning annotation say it too.
- **Some set:** the job fails and names the missing ones.
- `XCODE_SDK_DEPLOY_KEY` is needed either way: without the SDK nothing builds.

**The Accessibility permission.** macOS keeps it for the app's designated requirement, which for a
Developer ID build is its bundle identifier and team: every release signed with the same
Developer ID keeps the permission across updates. The first install of the fork on each Mac needs
it granted once, since upstream's builds are signed with a different, self-signed certificate. An
ad hoc build's requirement is its own hash, so each ad hoc install asks again. `install.sh` says
which of these applies.

### Setting the secrets

`script/bootstrap-release-secrets.sh` sets the Developer ID's secrets in eli0shin/AeroSpace's
`signed-release` environment (and the Apple ID ones the Mac build used):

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

`script/bootstrap-xcode-sdk.sh --notary-key <AuthKey_XXXXXXXXXX.p8>` sets the App Store Connect
API key and, the first time, `XCODE_SDK_DEPLOY_KEY` ([The Xcode SDK](#the-xcode-sdk)).

### What only a real run shows

The release can't be built off `main`: the SDK's deploy key and the signing secrets are only in
`signed-release`, and the build only runs on Linux, never on Eli's Macs. A change to the release's
build is proven by the next release, or by building an existing release's download again by hand
(which replaces its files, so only with Eli's say). `script/check-release-download.sh` checks any
download on a Mac.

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

1. After each Xcode update: `script/bootstrap-xcode-sdk.sh`, then a PR setting the `XCODE_SDK` and
   `SWIFT_VERSION` it prints ([The Xcode SDK](#the-xcode-sdk)).
2. On a new Mac: run `install.sh`, open `~/Applications/AeroSpace.app` and grant it the
   Accessibility permission once (after quitting AeroSpace and `brew uninstall --cask aerospace`
   if Homebrew's upstream cask is there).

## Repository settings

`changesets/action` opens the version PR with `GITHUB_TOKEN`, so Settings > Actions > General >
Workflow permissions must have **Allow GitHub Actions to create and approve pull requests** on.
Each job declares the token permissions it needs, so the default workflow permissions stay
read-only.
