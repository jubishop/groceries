---
status: current
---

# Development workflow

This page records this project's own commands and integrations. Shared rules
are in the [foundation pages](foundation/README.md).

## Setup

```sh
bin/setup
bin/doctor
bin/check --full
```

Setup needs Git, Python 3, and QMD, plus direnv when the project has an
`.envrc`, and checks also need ShellCheck; see
[required tools](foundation/knowledge-search.md#required-tools).
`bin/setup` then runs an executable `bin/setup-application`, when present, for
application dependencies such as `npm ci`; a new worktree runs it too.
Create `.envrc` only when the project needs environment settings, and review
it before running `direnv allow`; search does not need it.

## Checks

Follow the [check schedule](foundation/engineering-policy.md#checks).
`bin/check --full` runs the foundation checks, then `bin/check-application`,
which needs Swift and fails on any warning, from the compiler, linker, or
tools. On a Mac with Xcode, it runs every step; elsewhere, such as in GitHub
Actions on Linux, only the clip art check and the shared package's and the
server's tests:

1. The [clip art](#clip-art) set, with `bin/check-clip-art`.
2. The Swift formatting of `ios/`, `shared/`, `server/`, and `harness/`, with
   `bin/format-swift --check`.
3. The [shared sync package](#shared-sync-package)'s tests, then the
   [sync server](#sync-server)'s, with `swift test`.
4. A native build of `groceries-server`, from which `bin/smoke-server` serves
   the API, as CI's `release` job does from the
   [static binary](#static-linux-binary).
5. The [iPhone app](ios-app.md)'s GroceriesKit tests on the Mac, then the
   [two-phone harness](#two-phone-harness)'s, with `swift test`.
6. A Release build of the app for the Simulator.
7. The Groceries scheme's tests: GroceriesKit's again, on iOS, the hosted
   tests, and the UI tests, in an iPhone Simulator that it creates on the
   newest iOS runtime and deletes afterward. A failed or skipped test, or a
   run with none passed, fails it.

Each step has a time limit, and a run in one checkout waits for another
there to finish. A run first deletes the Simulators that ended runs left
behind. Logs and result bundles from the last run are in `build/check/`.
Hosted CI's `repository` job runs `bin/check --full` in the `swift:latest`
container, so it checks neither formatting, since Xcode's `swift-format` is
the reference, nor the app. Its `release` job builds the server's
[static binary](#static-linux-binary), runs `bin/smoke-server` on it, and
packages it for [deployment](#deployment), and its `check` job passes only
when both pass.
Run `bin/check --full` on a Mac before pushing a change to `server/`, `ios/`,
`shared/`, `harness/`, `.swift-format`, or `bin/format-swift`. The `ios-app`
bundle's `bin/check-ios` replaces these checks when
[jubishop/groceries#15](https://github.com/jubishop/groceries/issues/15)
adopts it.

## Clip art

`bin/check-clip-art` checks the [clip art](clip-art.md) set in
`ios/ClipArt/`: that its catalog is well formed and ordered, that each item
has exactly one drawing, and that each drawing is an SVG on the square canvas
using only the features CoreSVG draws. It needs only Python 3. On a Mac,
`swift ios/ClipArt/contact-sheet.swift` renders the set for review, as the
[contact sheet](clip-art.md#contact-sheet) describes.

## Shared sync package

`shared/` is the GroceriesSync library, which implements the
[sync design](sync-design.md)'s records, clocks, merge, validation, name
normalization, derived IDs, and wire types for the app and the server. Run its
tests, or one suite with `--filter`, from the repository root:

```sh
swift test --package-path shared --scratch-path build/shared \
  --filter MergeOutcomeTests
```

## Sync server

`server/` is the GroceriesServer library and the `groceries-server`
executable, which serve the [sync design](sync-design.md)'s requests from
SQLite with Hummingbird and SQLiteNIO. Run its tests, or one suite with
`--filter`, from the repository root:

```sh
swift test --package-path server --scratch-path build/server --filter PushTests
```

For the Dev app in the Simulator, run it with the development
[app key](ios-app.md#app-key); it listens on `127.0.0.1:8080`:

```sh
GROCERIES_DATA_DIRECTORY=build/server-data \
  GROCERIES_APP_KEY=groceries-local-development-key \
  swift run --package-path server --scratch-path build/server groceries-server
```

| Variable | Setting |
| --- | --- |
| `GROCERIES_DATA_DIRECTORY` | Required: holds `groceries.sqlite` and `photos/` |
| `GROCERIES_APP_KEY` | Required to serve: the key every request must send |
| `GROCERIES_IOS_MINIMUM_BUILD` | The oldest build served; unset or empty serves every build |
| `HOST`, `PORT` | The listening address, `127.0.0.1` and `8080` by default |
| `SENTRY_DSN` | Where failures go; unset sends none |
| `SENTRY_ENVIRONMENT` | The reports' environment, `production` by default |

`groceries-server rotate-feed` gives the database a new feed ID, as
[restoring a backup](sync-design.md#restoring-a-backup) requires. Each failure
prints one JSON line on standard error, without list content or error
messages, and with `SENTRY_DSN` set goes to the `groceries-server` Sentry
project as Screenr's server failures do: the first of a kind at once, then at
most one more an hour carrying how many the hour folded. Reports name the
Git revision in a `REVISION` file beside the executable as their release.

Every migration in `server/Sources/GroceriesServer/Migrations.swift` is
immutable once a deployed server has run it; change the schema with a new one.

### Static Linux binary

`bin/build-server` builds `build/groceries-server/groceries-server`, a fully
static binary for `bishop`'s x86-64 CPU, with the Swift Static Linux SDK, and
writes the checkout's revision beside it in `REVISION`. It installs the SDK
release that matches the toolchain from swift.org's release index when none
is installed. The SDK needs an open-source toolchain, such as the
`swift` Docker image's or one from swift.org, not Xcode's.
`bin/smoke-server` then starts that binary, or one it is given, on a
temporary data directory and drives registration, photos, a push, a pull, a
poll, a clean stop, and `rotate-feed` through it.

## Two-phone harness

`harness/` runs two GroceriesKit sync engines, each on its own database,
against the server's application in process, as the
[sync design](sync-design.md#two-phone-harness) describes. It needs
GroceriesKit, so it runs only on the Mac. Run it, or one suite with
`--filter`, from the repository root:

```sh
swift test --package-path harness --scratch-path build/harness \
  --filter MergeTests
```

To see two Simulators converge, run the [local server](#sync-server) and
Groceries Dev in two Simulators of your own, as
[run the Dev app](ios-app.md#run-the-dev-app) shows; Dev syncs with
`http://localhost:8080`. When another service holds that port, serve on
another with `PORT`, and build Dev with
`GROCERIES_SERVER_URL=http://localhost:<port>` on the `xcodebuild` command
line.

## Runtime and toolchain versions

Follow the
[version policy](foundation/engineering-policy.md#runtime-and-toolchain-versions).
Beside the foundation tools under [Setup](#setup), the app, the shared
package, and the server need:

- **Swift 6.4** or later: every `Package.swift` declares
  `swift-tools-version: 6.4`. On a Mac it comes with **Xcode 27** or later on
  macOS 27, and CI's `swift:latest` container has the newest release.
- **iOS 27:** `IPHONEOS_DEPLOYMENT_TARGET` in `ios/Config/Base.xcconfig` and
  the package's platforms. `bin/check-application` requires an iOS 27 or
  later Simulator runtime.
- **GRDB 7.12.1** or later: `ios/GroceriesKit/Package.swift`, with the
  resolved version in `ios/GroceriesKit/Package.resolved`.
- **Hummingbird 2.29.0** and **SQLiteNIO 1.13.3** or later:
  `server/Package.swift`, with the resolved versions in
  `server/Package.resolved`. The server's static binary uses the Static Linux
  SDK of the toolchain's own release.

## Deployment

The server runs on `bishop` as `groceries-web.service`, deployed by Project
Starter's `vps-service` bundle, whose [page](vps-service/README.md) describes
the deploy kit, releases, isolation, backups, and recovery. Its settings are
under `bundles.vps-service` in `.project-starter.json`: the `groceries` user,
loopback port 3090, `GROCERIES_DATA_DIRECTORY=/var/lib/groceries`, and
backups of `groceries.sqlite` and `photos/`.
[Running Groceries](running-groceries.md#production-server) lists the
records it runs on.

- **Deploys:** a push to `main` runs the check workflow, whose `release` job
  packages the static binary with its `REVISION`. Once the `check` job
  passes, the `deploy` job hands the release to `bishop`, which backs up the
  database, switches `/opt/groceries/current` to it, and restarts
  `groceries-web`, rolling back unless `/health` answers. The job then
  requires `https://groceries.jubishop.com/health` to answer through
  Cloudflare. The server migrates its database when it starts, so the
  settings list no activation commands, and a rollback keeps the migrations,
  so keep each compatible with the release before it.
- **Skipping:** a push of only Markdown runs no checks and deploys nothing.
  Any other commit that changes nothing a release or the deploy kit holds,
  such as a test or a tooling change, skips deployment when it ends with the
  trailers `Groceries-Deploy: skip` and `Groceries-Deploy-Reason: <why>`,
  as [skipping a deployment](vps-service/README.md#skipping-a-deployment)
  describes.
- **Manual override:** run the Repository checks workflow on `main`, as
  `gh workflow run check.yml --ref main` does, which always deploys.
- **Deploy kit:** a change to `ops/vps-service/`, `ops/Caddyfile`, or the
  bundle's settings changes the kit, so install it before that change
  deploys, from a trusted checkout, with
  `bin/install-deploy-kit root@<bishop's tailnet address> <revision>`.
- **Secrets:** `/etc/groceries/app.env`, readable only by root, holds
  `GROCERIES_APP_KEY` and `SENTRY_DSN`, plus `GROCERIES_IOS_MINIMUM_BUILD`
  when one is set, and `/etc/groceries/backup.env` the backup and alert
  settings. Recovery copies of both are in the owner's
  `~/.config/groceries`, and vps-infra's alert settings sync keeps
  `backup.env`'s alert lines current in both places.

### Restoring a backup

Restore as [restoring data](vps-service/README.md#restoring-data) describes,
with one more step: after step 4 installs the restored database, and before
step 5 starts the units, rotate the feed, as
[restoring a backup](sync-design.md#restoring-a-backup) requires, so every
phone reconciles:

```sh
runuser -u groceries -- env GROCERIES_DATA_DIRECTORY=/var/lib/groceries \
  /opt/groceries/current/groceries-server rotate-feed
```

It prints the feed's new ID. Without it, a phone that pulled past the
restored `head` gets 410 only until new writes pass its cursor, and then
silently skips the writes that reuse sequence numbers it already passed.

## Sentry intake and triage

The `ios-app` bundle's
[Sentry intake and triage](../.agents/scripts/sentry-cli/README.md) tracks
each unresolved error issue and feedback item of `groceries-ios` and
`groceries-server` in a GitHub issue:

- `.github/workflows/sentry-intake.yml` runs `bin/sentry-intake` every day at
  14:00 UTC, or on `gh workflow run sentry-intake.yml`. It labels each issue
  it files `sentry-issue` or `sentry-feedback`, and `p2`; the title's short
  ID names the project. It reads Sentry with the `SENTRY_AUTH_TOKEN` secret
  of the `sentry` environment, which only `main` can use, from the
  integration that [Running Groceries](running-groceries.md#sentry) records.
- `bin/snissue` and `bin/snfeedback` list the unresolved items with their
  tracking issues and start Claude Code on the one picked, with the
  `analyze-sentry-issue` or `analyze-sentry-feedback` skill, which
  `.claude/skills` links for Claude Code. They and the skills' helpers need
  the [`sentry` CLI](https://cli.sentry.dev) signed in.
- The skills read [Sentry triage](sentry-triage.md) for what is particular to
  Groceries.

## Project Starter

`.project-starter.json` records the installed Project Starter release and the
hashes of its managed files. Update them with Project Starter's `bin/sync`,
and record any intentional local change as an override with its reason.
