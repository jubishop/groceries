# iOS app tooling

Project Starter's `ios-app` bundle manages this page and the files it names;
change them in
[Project Starter](https://github.com/jubishop/project-starter/tree/main/bundles/ios-app),
not here. The bundle gives an iOS app built with Xcode and Swift packages:

- Swift checks: `bin/format-swift` and the rules in `.swift-format`,
  `bin/check-ios`, which can run on a second Mac, `bin/check-swift-results`,
  and the push gate `bin/pre-push-ios`.
- Release commands: `bin/testflight`, its alias `bin/shipit`,
  `bin/appstore`, and `bin/version`.
- [Sentry intake and triage](../../.agents/scripts/sentry-cli/README.md):
  a daily intake workflow, `bin/snissue`, `bin/snfeedback`, and their
  analysis skills.
- [AppTelemetry](../../Packages/AppTelemetry/README.md), the Swift package
  that starts Sentry in the app.

Each command's `--help` gives what it does and its options.

## Adopting

Besides recording the [settings](#settings), an adopter:

1. Runs `bin/check-ios --reuse` from `bin/check-application`, so
   `bin/check --full` runs the Swift checks, skipping them when the covered
   files, those `checkedPaths` names, `.swift-format`, and AppTelemetry's
   `Package.swift` and sources, have a recorded pass, or otherwise runs
   `bin/check-ios` before it pushes. Since `bin/check-ios` fails without
   Xcode, `bin/check-application` runs it only where `xcodebuild` exists, as
   `bin/pre-push-ios` checks pushes only there. Every Mac has `xcodebuild`,
   so one without Xcode fails, while Linux, such as the CI that
   `.github/workflows/check.yml` runs, passes. With no other application
   checks, that file is:

   ```sh
   #!/bin/sh
   if command -v xcodebuild >/dev/null; then
     exec bin/check-ios --reuse
   fi
   ```

2. Runs `bin/pre-push-ios "$@"` from `bin/pre-push-application`, passing
   Git's standard input on, so a push that changes the covered files, or the
   settings the check reads, needs a pass. A sync that changes only the
   bundle's check scripts, which `bin/sync` lists under `checked`, needs none
   to push, though the next `bin/check-ios --reuse` runs the check again.
   With no other pre-push checks, that file is:

   ```sh
   #!/bin/sh
   exec bin/pre-push-ios "$@"
   ```

3. To run checks on a second Mac, sets the Git config value that
   `testHostConfig` names to that Mac's SSH destination, once home-infra's
   lane lock helper there lists `testLane`.
4. Sets up the
   [Sentry intake and triage](../../.agents/scripts/sentry-cli/README.md#setup)
   and [AppTelemetry](../../Packages/AppTelemetry/README.md#use) as their
   pages describe.
5. To release or manage TestFlight testers, sets `ASC_KEY_PATH`,
   `ASC_KEY_ID`, and `ASC_ISSUER_ID` for an App Store Connect API key, which
   Xcode also signs with, whose role can upload and submit builds, such as
   App Manager. A release also needs `sentry` and `gh` signed in, and `llm`
   unless `--notes` is given. `bin/version` needs none of them.

## Settings

`.project-starter.json` holds the settings under `bundles.ios-app`, and
`bin/sync` names each one missing. The Sentry intake's
[setup](../../.agents/scripts/sentry-cli/README.md#setup) gives `sentryOrg`,
`sentryProjects`, `sentryLabels`, and `sentryIntakePriority`.

### Swift checks

`bin/_ios_app.py` checks these settings' form and names each wrong one, and
the [release commands](#releases) share `project`, `scheme`, and
`checkedPaths`.

| Setting | What it holds |
| --- | --- |
| `project` | The Xcode project's path, such as `ios/App.xcodeproj` |
| `scheme` | The app's shared scheme |
| `testPlan` | The scheme's test plan that `bin/check-ios` runs |
| `destinations` | Where the test plan runs: `iPhone`, `iPad`, or `My Mac`, each at most once |
| `packageTests` | Swift package folders whose tests run with `swift test` on the Mac; may be `[]` |
| `lintRoots` | Folders whose Swift files `bin/format-swift` formats and checks |
| `checkedPaths` | Git pathspecs, magic included, of the app's own files, which a pass covers and release notes read; both add AppTelemetry's `Package.swift` and sources, and a pass `.swift-format`, so name neither, nor another file the bundle manages, which a sync may change with no checks |
| `testHostConfig` | The Git config key that holds the second Mac's SSH destination, such as `app.testHost` |
| `testLane` | The adopter's lane in home-infra's lane lock helper on the second Mac |

### Releases

Besides `project`, `scheme`, `checkedPaths`, `sentryOrg`, and the first of
`sentryProjects`, the release commands read these.

| Setting | What it holds |
| --- | --- |
| `bundleId` | The app's bundle ID in App Store Connect |
| `appBinary` | The app's executable name inside its `.app` bundle |
| `versionFile` | The file that sets `MARKETING_VERSION`, such as an xcconfig or the `.pbxproj`; every configuration it sets must agree |
| `releaseGate` | The command, as a list, that must pass on a commit before a release pushes or uploads it, such as `["bin/check-ios", "--reuse"]` |
| `tagPrefix` | What release tags start with, such as `v` |
| `testflightGroup` | The TestFlight group's name; App Store Connect says whether it is external or internal |
| `buildSecrets` | A local file of build-time secrets, such as `~/.config/app/build.env`, or `""`; a value can't have `$`, whitespace, or a final backslash, which Xcode would alter; release logs show a value as its setting's name, such as `<APP_KEY>`, so leave out a short ordinary value, such as `1`, which would be replaced throughout |
| `versionTrailers` | Trailers for version commits, such as a deploy skip, or `{}` |
