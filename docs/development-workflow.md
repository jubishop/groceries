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
tools. It starts with the tests of the repository's own scripts, in `tests/`.
On a Mac with Xcode, it then:

1. Builds `groceries-server` natively and serves the API from it with
   `bin/smoke-server`, as CI's `release` job does from the
   [static binary](#static-linux-binary). It skips both, naming the pass it
   reuses, when they passed in the last seven days, in any worktree, for the
   same toolchain and committed files: the server, the local packages it builds
   on, `.project-starter.json`, and the scripts that run them.
2. Runs `bin/check-ios --landing --reuse`, the [Swift checks](#swift-checks).

Elsewhere, such as in GitHub Actions on Linux, it instead runs the
[shared sync package](#shared-sync-package)'s and the
[sync server](#sync-server)'s tests with `swift test`. Logs of its own steps
are in `build/check/`.

It stops one of its own steps that outlasts its time limit, 15 minutes for a
build. On a Mac whose `swift` wrapper limits how many builds run at once, an
unattended step may first wait for a build slot: the check prints what the wait
is for, and starts the step's limit over once it ends. The wrapper gives up on
its own, after 2 hours by default, and then the step fails with its message.

Hosted CI's `repository` job runs `bin/check --full` in the `swift:latest`
container, so it checks neither formatting, since Xcode's `swift-format` is
the reference, nor the app. Its `release` job builds the server's
[static binary](#static-linux-binary), runs `bin/smoke-server` on it, and
packages it for [deployment](#deployment), and its `check` job passes only
when both pass.

### Swift checks

`bin/check-ios`, from the [`ios-app` bundle](ios-app/README.md), checks every
Swift part of Groceries under the settings in `.project-starter.json`:

1. The Swift formatting of `ios/`, `shared/`, `server/`, and `harness/`.
2. The tests of the shared package, the server,
   [GroceriesKit](ios-app.md#layout), and the
   [two-phone harness](#two-phone-harness), with `swift test`.
3. A Release build of the app for the Simulator.
4. The `Groceries` test plan, which runs GroceriesKit's tests again on iOS,
   the hosted tests, and the UI tests, in an iPhone Simulator that it creates
   and deletes afterward. The [UI tests](ios-app.md#parallel-ui-tests) run on
   two or three clones of that Simulator at once. With `--landing`, only those
   run that the change since `origin/main` could affect.

[`ios/ui-tests.json`](../ios/ui-tests.json) maps each UI test class to the files
it tests most directly, as [landing checks](ios-app/README.md#landing-checks)
describes. A file that most changes touch, such as `ListModel.swift`, selects at
most about a quarter of the UI tests' time. A new class needs its entry there. A
UI bug outside a change's own screens may sit on `main` until a TestFlight
release, which first runs `bin/check-ios` alone, with every UI test. So a pair
the map leaves out is no defect. When a change does break a class that its files
don't select, add them to that class's entry.

A pass is recorded for the committed files under those four folders,
`Packages/ClipArt`, and the [`app-sync` bundle](app-sync/README.md)'s four
packages, except Markdown, and for the `.swift-format` and AppTelemetry code
that Project Starter syncs, and lasts seven days. `--reuse` skips a check that
has passed, and `bin/pre-push-application` refuses a push from a
Mac that changes those files without a recorded pass, so run `bin/check --full`
first. Evidence from the last three runs is in `.build/xcode/check/`.

At most two such checks run on the primary Mac at once, across every repository
that uses the bundle; another waits. The Git config value `groceries.testHost`
names a second Mac to run them on; set it once in a clone, with
`git config groceries.testHost mac-mini`, and every worktree shares it. That
Mac has lanes that every app's checks share, and Groceries can run a check in
each free one at once, since each lane has a checkout of its own.

## Shared sync package

`shared/` is the GroceriesSync library, which defines the [sync
design](sync-design.md#data-model)'s records, their checks, and derived IDs for
the app and the server, on the [`app-sync` bundle](app-sync/README.md)'s clocks,
merge, and wire types. The bundle's own code is tested in Project Starter, where
changes to it go. Run the library's tests, or one suite with `--filter`, from
the repository root:

```sh
swift test --package-path shared --scratch-path build/shared \
  --filter MergeOutcomeTests
```

## Sync server

`server/` is the GroceriesServer library and the `groceries-server` executable,
which serve the [sync design](sync-design.md)'s requests through the bundle's
[`AppSyncServer`](app-sync/README.md#the-server), with SQLite, Hummingbird, and
SQLiteNIO. Run its tests, or one suite with `--filter`, from the repository
root:

```sh
swift test --package-path server --scratch-path build/server --filter EventTests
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

Every migration in `server/Sources/GroceriesServer/GroceriesServer.swift` is
immutable once a deployed server has run it; change the schema with a new one.

### Static Linux binary

The [`app-sync` bundle](app-sync/README.md#the-static-binary)'s
`bin/build-server` builds `.build/server/groceries-server` for `knight`'s
x86-64 CPU, and its `bin/smoke-server` checks that binary, or one it is given.
The bundle's `smokeTest` setting has it sync Milk, with a photo, as one of the
two members. The item's ID [derives from its name](sync-design.md#item-identity),
so change both together.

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
  `swift-tools-version: 6.4`. On a Mac it comes with **Xcode 27.3** or later on
  macOS 27, whose SDK is the first with the API for the app's Siri tool, and
  CI's `swift:latest` container has the newest release.
- **iOS 27:** `IPHONEOS_DEPLOYMENT_TARGET` in `ios/Config/Base.xcconfig` and
  the package's platforms. The checks need the
  [Simulator runtime](ios-app.md#toolchain-notes) of Xcode's own iOS version.
- **GRDB 7.12.1** or later: `ios/GroceriesKit/Package.swift`, and the bundle's
  `AppSyncPhone`, with the resolved version in
  `ios/GroceriesKit/Package.resolved`.
- **Hummingbird 2.29.0** and **SQLiteNIO 1.13.3** or later:
  `server/Package.swift`, with the resolved versions in
  `server/Package.resolved`. The server's static binary uses the Static Linux
  SDK of the toolchain's own release.

## Releasing the app

`bin/testflight`, from the [`ios-app` bundle](ios-app/README.md#releases),
releases the app to the "Groceries team" TestFlight group from a clean
checkout of `origin/main`. It checks the commit with `bin/check-ios --reuse`,
archives the Release app with the next build number, uploads its debug files to
Sentry and the build to App Store Connect, tags the commit
`ios-v<version>b<build>`, creates its GitHub release, and waits until the group
can install the build. Its `--help` gives every step and what it needs.

- **Notes:** `--notes "<text>"` gives What to Test. Without it, `llm` drafts
  the notes from the changes since the build the group has, so the first build
  needs it.
- **Retrying:** running it again on the same commit resumes a release that
  already uploaded its build, and `--distribute-only` retries what follows the
  upload once `main` has moved on.
- **App key and names:** it reads `GROCERIES_APP_KEY`, `GROCERIES_OWNER_NAME`,
  and `GROCERIES_SECOND_MEMBER_NAME` from `~/.config/groceries/build.env`, and
  the archive fails without any of them; see the [app key](ios-app.md#app-key)
  and the [members' names](ios-app.md#members-names).
- **Version:** `bin/version` prints or changes the marketing version. A
  TestFlight version has three parts, such as 1.0.1.
- **Testers:** `--testers` lists the group, with names and email addresses,
  which stay out of the repository, issues, and logs. A new tester must be an
  App Store Connect user, since the group is internal. Both testers went from
  `NOT_INVITED` to `INVITED` on their own when the first build reached the
  group; `--add-tester <email>` invites one still listed as `NOT_INVITED`.
- **Database:** a shipped build freezes the migrations it ran, as the
  [app's rules](../ios/AGENTS.md#project) say.

## Deployment

The server runs on `knight` as `groceries-web.service`, deployed by Project
Starter's `vps-service` bundle, whose [page](vps-service/README.md) describes
the deploy kit, releases, isolation, backups, and recovery. Its settings are
under `bundles.vps-service` in `.project-starter.json`: the `groceries` user,
loopback port 3090, `GROCERIES_DATA_DIRECTORY=/var/lib/groceries`, and
backups of `groceries.sqlite` and `photos/`.
[Running Groceries](running-groceries.md#production-server) lists the
records it runs on.

- **Deploys:** a push to `main` runs the check workflow, whose `release` job
  packages the static binary with its `REVISION`. Once the `check` job
  passes, the `deploy` job hands the release to `knight`, which backs up the
  database, switches `/opt/groceries/current` to it, and restarts
  `groceries-web`, rolling back unless `/health` answers. The job then
  requires `https://groceries.jubishop.com/health` to answer through
  Cloudflare. The server migrates its database when it starts, so the
  settings list no activation commands, and a rollback keeps the migrations,
  so keep each compatible with the release before it.
- **Skipping:** a push of only Markdown runs no checks and deploys nothing. A
  commit to only Markdown and the settings' `deploySkipPaths`, such as `ios/`,
  [never deploys](vps-service/README.md#paths-that-never-deploy). Any other that
  changes nothing a release or the deploy kit holds, such as tooling, skips
  deployment with the trailers `Groceries-Deploy: skip` and
  `Groceries-Deploy-Reason: <why>`, as
  [skipping a deployment](vps-service/README.md#skipping-a-deployment)
  describes.
- **Manual override:** run the Repository checks workflow on `main`, as
  `gh workflow run check.yml --ref main` does, which always deploys.
- **Deploy kit:** a change to `ops/vps-service/`, `ops/host/`, `ops/Caddyfile`,
  or the bundle's settings changes the kit. Within minutes of one reaching
  `main`, the owner's `~/bin/auto-deploy`, through `.auto-deploy.json`,
  applies a changed Caddy site to `knight`'s shared Caddyfile, installs that
  kit there, and reruns the deployment if it was refused first;
  `~/bin/auto-deploy groceries` does so at once. To install one from
  elsewhere, run
  `bin/install-deploy-kit root@<knight's tailnet address> <revision>` in a
  trusted checkout.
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

### Reading events

Production's database holds [what each phone recorded](sync-design.md#events--2026-12-24)
in `events`, and each write the server merged in `writes`. Copy it to read them,
which changes nothing on `knight` and leaves the server its database:

```sh
ssh root@<knight's tailnet address> runuser -u groceries -- python3 - \
  >build/production.sqlite <<'PY'
import sqlite3, sys
live = sqlite3.connect("file:/var/lib/groceries/groceries.sqlite?mode=ro", uri=True)
sys.stdout.buffer.write(live.serialize())
PY
```

This counts each kind of event by member, whose ID is one of the two in
[`Member.swift`](../shared/Sources/GroceriesSync/Member.swift).

```sql
SELECT member, kind, COUNT(*) AS events,
  datetime(MAX(time) / 1000, 'unixepoch', 'localtime') AS latest
FROM events GROUP BY member, kind ORDER BY member, kind;
```

`location` and `payload` are JSON, which SQLite reads with `->>`. IDs in them
join `records`, whose fields are JSON too. This gives the check-offs with the
rule that named their store and where the app last found the phone:

```sql
SELECT datetime(events.time / 1000, 'unixepoch', 'localtime') AS at,
  item.fields ->> '$.name.value' AS item, payload ->> 'rule' AS rule,
  store.fields ->> '$.name.value' AS store, payload ->> 'place' AS place,
  location ->> 'latitude' AS latitude, location ->> 'longitude' AS longitude
FROM events
LEFT JOIN records AS item ON item.type = 'item' AND item.id = payload ->> 'item'
LEFT JOIN records AS store ON store.type = 'store' AND store.id = payload ->> 'store'
WHERE kind = 'checkOff' ORDER BY events.time;
```

Delete the copy when done. It holds where people were, so keep it, and anything
worked out from one person's movements, out of this public repository, its
issues, and Sentry.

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
