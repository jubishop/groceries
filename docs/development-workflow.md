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
Actions on Linux, only the shared package's tests:

1. The Swift formatting of `ios/` and `shared/`, with
   `bin/format-swift --check`.
2. The [shared sync package](#shared-sync-package)'s tests, with `swift test`.
3. The [iPhone app](ios-app.md)'s GroceriesKit tests on the Mac, with
   `swift test`.
4. A Release build of the app for the Simulator.
5. The Groceries scheme's tests: GroceriesKit's again, on iOS, the hosted
   tests, and the UI tests, in an iPhone Simulator that it creates on the
   newest iOS runtime and deletes afterward. A failed or skipped test, or a
   run with none passed, fails it.

Each step has a time limit, and a run in one checkout waits for another
there to finish. A run first deletes the Simulators that ended runs left
behind. Logs and result bundles from the last run are in `build/check/`.
Hosted CI runs `bin/check --full` in the `swift:latest` container, so it
checks neither formatting, since Xcode's `swift-format` is the reference, nor
the app: run `bin/check --full` on a Mac before pushing a change to `ios/`,
`shared/`, or `bin/format-swift`. Project Starter's `ios-app` bundle replaces
these checks when
[jubishop/groceries#15](https://github.com/jubishop/groceries/issues/15)
adopts it.

## Shared sync package

`shared/` is the GroceriesSync library, which implements the
[sync design](sync-design.md)'s records, clocks, merge, validation, name
normalization, derived IDs, and wire types for the app and the server. Run its
tests, or one suite with `--filter`, from the repository root:

```sh
swift test --package-path shared --scratch-path build/shared \
  --filter MergeOutcomeTests
```

## Runtime and toolchain versions

Follow the
[version policy](foundation/engineering-policy.md#runtime-and-toolchain-versions).
Beside the foundation tools under [Setup](#setup), the app and the shared
package need:

- **Swift 6.4** or later: both `Package.swift` files declare
  `swift-tools-version: 6.4`. On a Mac it comes with **Xcode 27** or later on
  macOS 27, and CI's `swift:latest` container has the newest release.
- **iOS 27:** `IPHONEOS_DEPLOYMENT_TARGET` in `ios/Config/Base.xcconfig` and
  the package's platforms. `bin/check-application` requires an iOS 27 or
  later Simulator runtime.
- **GRDB 7.12.1** or later: `ios/GroceriesKit/Package.swift`, with the
  resolved version in `ios/GroceriesKit/Package.resolved`.

## Deployment

Nothing deploys yet. When the project first deploys, describe how it deploys,
how nonfunctional changes skip deployment, and the manual override, following
the [deployment policy](foundation/engineering-policy.md#deployment-decisions).

## Project Starter

`.project-starter.json` records the installed Project Starter release and the
hashes of its managed files. Update them with Project Starter's `bin/sync`,
and record any intentional local change as an override with its reason.
