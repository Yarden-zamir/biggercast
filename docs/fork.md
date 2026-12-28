# Fork operations

[Yarden-zamir/biggercast](https://github.com/Yarden-zamir/biggercast), named `tinycast` until
December 2026, is a fork of
[abue-ammar/tinycast](https://github.com/abue-ammar/tinycast), under the same AGPL-3.0 licence
and with upstream's copyright and notices kept. This page is the fork's own procedure. The rest of
`docs/` is upstream's and applies unchanged.

## Remotes and history

- `origin` is the fork and `upstream` is abue-ammar/tinycast. The fork sends nothing upstream: no
  pull requests and no issues.
- Fork `main` only moves forward, through reviewed pull requests. Nothing rebases or force-pushes it.
- `git diff upstream/main...origin/main` shows every fork change.
- Fork code lives in fork files where it can: `Scripts/fork/`, `.github/workflows/fork-*.yml`,
  `Tests/TinycastTests/Fork/` and this page. A hook in an upstream file stays as small as possible
  and carries a `Fork:` comment.

## Sync upstream

```sh
Scripts/fork/sync-upstream.sh
```

It fetches both remotes and stops if fork `main` already holds upstream `main`. Otherwise it merges
upstream `main` into `fork-sync/<date>-<commit>` from `origin/main`, pushes the branch and opens
the pull request "chore(sync): merge abue-ammar/tinycast main". Use `--no-push` to only merge locally.

- On a conflict it stops on the branch and lists the files. Resolve them, commit the merge and run it
  again on that branch; it pushes and opens the pull request.
- A workflow file upstream adds is removed on the sync branch in its own commit, so it never runs here.
  When upstream later changes that file, the sync shows a modify/delete conflict: keep it deleted.
- Fork CI checks GitHub's merge of the pull request into `main`, the tree that would land. Merge only
  when it is green, with a merge commit. Branch protection requires Fork CI and allows only merge
  commits, so upstream's commits stay ancestors of fork `main`.
- No schedule runs the sync. Agree a schedule with the migration owner before adding one.

## Removed features

The fork is a launcher: it moves between apps, runs scripts and programs, and manages windows. It
removes these upstream features, with their settings, commands, tests, strings and docs:

- **AI**: Quick AI, AI Chat, plan usage, Quick Actions and MCP servers (`Features/AI`,
  `Features/QuickActions`, `Features/MCP`)
- **Dictation** and its helper app (`Features/Dictation`)
- **Calendar**: the join card, schedule, menu bar item and auto-join (`Features/Calendar`)
- **Camera** (`Features/Camera`) and **Uninstall** (`Features/Uninstall`)

An upstream sync that changes one of them shows a modify/delete conflict: keep it deleted, and drop
its hooks from shared files. The app asks for no camera, microphone or calendar access. It keeps the
calendars entitlement, which macOS also requires for the Reminders access an extension can ask for.
Data the removed features saved stays on disk and in the Keychain, unused.

## Guards against upstream

- **Workflows.** Upstream's workflows need upstream's runners and secrets. They stay disabled in the
  fork; `Scripts/fork/disable-upstream-workflows.sh` disables any that GitHub registers, and reports
  any it could not disable.
- **In-app updates.** Tinycast updates itself from GitHub Releases. The fork build reads the fork's
  releases (`ReleaseFeed.repository`), and fork tags never parse as an app version, so the updater
  offers nothing. Upstream's app writes the same `update-check.json` cache, so the fork ignores a
  cached release that is not hosted by the fork. Upstream's releases are never offered, even though
  upstream's updater would trust them. `ForkTests` fails if a merge undoes either guard. About still
  reports "up to date"; the installer is the update path.
- **Homebrew.** Upstream's cask would replace or delete the fork's app, so the installer refuses to
  run while the cask is installed.

## Fork CI

`.github/workflows/fork-ci.yml` runs on each pull request to `main` and on demand. Branch protection
requires `kitshn / build`, `Installer` and `Upstream workflows stay disabled`. For a branch of this
repository a personal Mac runs lint, the suite and the installer check
([below](#checks-on-your-own-mac)); GitHub skips its own `Installer` job, which counts as passed. For a
pull request from another fork the `Lint and test` and `Installer` jobs do it on GitHub's runners;
`kitshn / build` stays missing there, so an owner merges it. A separate job checks that no upstream
workflow is active. The installer check is `Scripts/fork/test-install.sh`. It runs only when
`Scripts/fork/installer-changed.sh` finds a change to the installer, its certificate pin or the check.
Builds use ad-hoc signing and need no secrets.

[Focus locally](testing.md#the-test-suite) during iteration. CI exercises the full default suite
except for the five live Vision OCR tests in [the exclusion list](../Scripts/fork/ci-skipped-tests.txt).
The hosted runner returns no recognized text. Run `-only-testing:TinycastTests/ClipboardTextTests`
locally for extraction changes. CI still checks file errors, cancellation, scheduling, search and
recovery. Form rendering runs in CI with the other AppKit tests.

If GitHub reports that a runner never acquired the job, no test ran. Check runner availability
before investigating the suite, and requeue it with
`gh run rerun <run> -R Yarden-zamir/biggercast --failed`. Once the job starts, compare the Test step
duration with Xcode's `Testing started completed` elapsed time. The step also includes building the
test host and bundle.

### Checks on your own Mac

GitHub's `xcode-27` runners can be busy for hours, so [kitshn](https://github.com/Yarden-zamir/kitshn)
also checks a pull request on a personal Mac and reports it as `kitshn / build`. It runs
`Scripts/fork/mac-checks.sh` in a checkout of the head commit. The script merges `main` in a clone of
its own, runs the installer check if it applies, then lint and the full suite, including the Vision
tests that the hosted runner skips. The installer check adds a temporary keychain to the search list and
removes it at the end.
It needs Xcode 27, `swiftlint` and `node`.

Exit 75 means "not on this Mac": a tool is missing, the lid is closed on battery, or another test run
is still active after ten minutes. When every Mac says so or is offline, kitshn starts Fork CI with the
inputs `sha` and `pr`. If GitHub has no machine free either, it tries both again, up to three rounds.
A failed check never falls back. Code from another fork never runs on a personal Mac; GitHub checks it.

Tests run inside the Debug app, so only one run at a time is safe. Start one by hand with
`lockf -k /tmp/tinycast-tests.lock xcodebuild test …`, which waits for its turn.

## Fork Release

1. A push to `main` that changes more than docs, workflows or `Scripts/fork` gets the tag
   `fork-v<upstream version>-<build>.0-<commit>` from `.github/workflows/fork-release.yml`. The build is
   the number of commits on `main`.
2. kitshn runs `Scripts/fork/mac-release.sh` for that tag on a personal Mac: lint, the full suite, then
   `Scripts/fork/build-release.sh`. It publishes `Tinycast-<tag>.zip` and its `.sha256` as the release.
3. When no Mac can, kitshn starts the workflow with `sha` and `tag`. GitHub runs the same steps and the
   same `build-release.sh`, and publishes. A failed test or build publishes nothing.

The app keeps upstream's bundle id. Its version is the newest upstream release tag in the tree, and its
build number is 100000 plus the build, above upstream's.

The build is signed with the fork's self-signed certificate **Tinycast Fork**. macOS keeps
Accessibility and Input Monitoring grants across updates only while the certificate stays the same.

- The certificate, key and `.p12` password are in `_shared/signing/` of the local repository
  container, never in Git.
- The kitshn card **Tinycast signing keys** holds the same two values for the personal Mac. Only a commit
  on `main` gets them. The scripts take them out of the environment before tests or builds run, and sign
  from a temporary keychain that is deleted afterwards.
- The `fork-release` environment holds `FORK_SIGNING_P12_BASE64` and `FORK_SIGNING_P12_PASSWORD`. It
  deploys from `main` only, and no pull request workflow references it.
- `Scripts/fork/signing-cert.sha256` pins the certificate. The release job and the installer refuse
  a build signed by any other certificate.
- A self-signed build cannot claim iCloud's entitlements, so iCloud Sync is unavailable in the fork.

## Install, update and roll back

Without a checkout, as on a Mac with no Xcode:

```sh
curl -fsSL https://raw.githubusercontent.com/Yarden-zamir/biggercast/main/Scripts/fork/install.sh | bash
curl -fsSL https://raw.githubusercontent.com/Yarden-zamir/biggercast/main/Scripts/fork/install.sh | bash -s -- --rollback
```

The script then reads the pinned certificate from fork `main`, the same source as the script.

In a checkout:

```sh
Scripts/fork/install.sh                # install or update to the newest fork release
Scripts/fork/install.sh --tag <tag>    # a specific fork release
Scripts/fork/install.sh --zip <file>   # a local build
Scripts/fork/install.sh --rollback     # put back the app the last install replaced
Scripts/fork/install.sh --list         # the apps kept for rollback
```

The installer checks the zip's SHA-256, the bundle id, the code signature and the pinned certificate,
then stages and checks the copy beside the installed app. Only then does it quit Tinycast normally, so
the Hyper Key hands its key back. It refuses when Tinycast runs from another folder.
It zips the installed app into `~/Library/Application Support/Tinycast Fork/Rollback/`, swaps in the
new app and opens it. If the swap fails, it puts the old app back. It keeps the three newest replaced
apps, as zips so macOS never opens one. `--app-dir`, `--state-dir` and `--no-launch` point it at a
scratch folder, which is how `Scripts/fork/test-install.sh` tests it.

Preferences, data and the bundle id stay the same, so an update keeps every setting. The first
install over upstream's Developer ID build changes the signature, and macOS does not ask again:
System Settings keeps showing Tinycast turned on under Accessibility and Input Monitoring, but those
rows still name upstream's signature, so Tinycast reads as not allowed. Once, select Tinycast in each
list, remove it with −, and add it again (or `tccutil reset Accessibility com.abueammar.tinycast`, then
grant it). The fork's designated requirement names only the bundle id and the certificate, so later
fork updates keep the grants. Keychain items ask once for access. Rolling back to
the upstream build brings back its signature, while that zip is still among the three kept.

Updates are manual: run the installer again. No job checks for updates on any Mac.

## One-time repository setup

Done once for the fork; repeat only after replacing the certificate.

1. Create the environment `fork-release` with a deployment branch policy of `main` only, and add the
   two secrets from `_shared/signing/` (`base64 -i cert.p12`, and the password at `gh`'s prompt).
2. After GitHub registers the workflows, run `Scripts/fork/disable-upstream-workflows.sh`.
3. Protect `main`: require the Fork CI checks, and allow only merge commits.
