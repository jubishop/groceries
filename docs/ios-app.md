---
status: current
---

# iPhone app guide

The native iPhone app in `ios/`, in Swift and SwiftUI for iOS 27, follows
[Screenr's iPhone app](https://github.com/jubishop/screenr/blob/main/ios/README.md)
as the [architecture](architecture.md#ios-app-on-screenrs-structure-plus-grdb--2026-12-16)
decided. [`ios/AGENTS.md`](../ios/AGENTS.md) holds its coding rules.
Everything here runs from the repository root on the command line, without
opening Xcode. It needs macOS 27 with Xcode 27 or later and an iOS 27
Simulator runtime, which `xcodebuild -downloadPlatform iOS` installs.

## Layout

| Path | Contents |
| --- | --- |
| `ios/Groceries.xcodeproj` | The Groceries app, the GroceriesAppTests and GroceriesUITests targets, and the shared Groceries scheme. |
| `ios/Config/` | The `.xcconfig` build settings. |
| `ios/Groceries/` | The app target: the app lifecycle, its SwiftUI views, assets, and `Info.plist`. |
| `ios/GroceriesAppTests/` | Hosted tests, which run inside Groceries Dev. |
| `ios/GroceriesUITests/` | XCUITest UI tests. |
| `ios/GroceriesKit/` | A local Swift package of the app's logic: `Sources/GroceriesKit` and `Tests/GroceriesKitTests`. |
| `ios/Icons/` | The script that draws the [app icons](#app-icons). |
| `ios/ClipArt/` | The items' [clip art](clip-art.md): its catalog, drawings, and contact sheet script. |
| `ios/build/` | Build output. Git ignores it. |

`Groceries/`, `GroceriesAppTests/`, and `GroceriesUITests/` are synchronized
folders: a file added on disk joins its target with no `project.pbxproj`
change. The Groceries scheme builds the app and tests GroceriesKit, the
hosted tests, and the UI tests. GroceriesKit builds for macOS as well as iOS,
so `swift test` runs its tests on the Mac and a two-phone test harness can
run it beside the server. The shared sync package sits at the repository root
in `shared/`, and GroceriesKit depends on it as `../../shared`.

## Variants

The Debug configuration builds Groceries Dev, and the Release configuration
builds Groceries. Xcode builds local packages without optimization only under
a configuration named Debug, so the names stay Debug and Release.

| Setting | Groceries Dev (Debug) | Groceries (Release) |
| --- | --- | --- |
| Bundle ID | `com.artisanalsoftware.Groceries.dev` | `com.artisanalsoftware.Groceries` |
| Runs on | The Simulator | iPhones, through TestFlight |
| Server | `http://localhost:8080` | `https://groceries.jubishop.com` |
| App key | The local server's development key | From `Config/AppKey.xcconfig`; see [app key](#app-key) |
| Icon | `DevAppIcon`, light green | `AppIcon`, the accent green |

`Config/Base.xcconfig` holds the shared settings, `Dev.xcconfig` and
`Release.xcconfig` the variant values, and `Groceries.xcconfig`,
`GroceriesAppTests.xcconfig`, and `GroceriesUITests.xcconfig` the target
settings. `Config/Version.xcconfig` holds the marketing version, and local
builds are build 1. Both variants target iOS 27 on iPhone, in portrait only.
`Groceries/Info.plist` passes the variant, server, and app key to the app,
which reads them through GroceriesKit's `AppConfiguration` and stops at launch
when one is missing or invalid. Xcode preprocesses that file, so Dev's local
networking exception sits in an `#if GROCERIES_DEV` block.

## App key

Every request to the server carries the app key, as the
[app key gate](architecture.md#app-key-gate--2026-12-16) decided. Dev uses
`groceries-local-development-key`, which a local server accepts and the
production server never does, so it is committed. The production key never
enters this public repository: a Release build reads `GROCERIES_APP_KEY` from
`ios/Config/AppKey.xcconfig`, which Git ignores, or from a setting on the
`xcodebuild` command line, which takes precedence:

```text
GROCERIES_APP_KEY = <the production key>
```

The key itself lives in `~/.config/groceries`, where the server's deployment,
[jubishop/groceries#13](https://github.com/jubishop/groceries/issues/13),
keeps a copy for the release command that
[jubishop/groceries#15](https://github.com/jubishop/groceries/issues/15)
adopts. The key uses only letters, digits, and `-._~`, as
`openssl rand -hex 32` makes one: an `.xcconfig` file ends a value at two
slashes, so a key in base64's alphabet could arrive cut short. The app target's
Check App Key build phase runs only when archiving, and fails the archive when
the key is empty or has any other character, which `AppConfiguration` would
reject at launch, so no build for testers lacks a usable key. Release builds
for the Simulator, such as the checks', need no key.

## Local database

GroceriesKit's `AppDatabase` opens a GRDB `DatabasePool` at
`Application Support/Database/Groceries.sqlite` and runs its migrations at
launch. When the database can't open, the app shows why instead of the list.
Tests open their own database in a temporary directory.

Its `records` migration shapes the database as
[the phone's sync engine](sync-design.md#the-phones-sync-engine) describes:

- **Record tables:** a table per record type, named for it, with a value
  column and a clock column, such as `name` and `nameClock`, per field. A
  null clock means the field was never written. `RecordColumns` reads and
  writes them as GroceriesSync's `SyncRecord`, and merges into them with its
  merge. The migration's SQL is frozen, and a test fails when the columns and
  the shared schema drift apart, so a new field needs a new migration.
- **`syncState`:** one row, made when the person first enters a name, with the
  member ID and `latest`. The `sync` migration adds whether the server has
  registered the member, the pull cursor, and whether the phone is
  reconciling.
- **`outbox`:** each edit's writes, oldest first, numbered by the edit that
  made them, until a push reaches the server.

The `phoneSettings` migration adds a one-row table of what only this phone
keeps and never syncs: the store whose view the list shows, or null for All.

`Household` makes every edit as one user action: one transaction stamps a
clock from `latest`, merges the action's writes into the record tables,
appends them to the outbox, and raises `latest`. Views read through
`ValueObservation`, so they follow writes from anywhere, sync's included, and
apply the sync design's
[reference and deletion rules](sync-design.md#references-and-deletion) as
they read.

## Sync

GroceriesKit's `SyncEngine` runs the
[phone's sync engine](sync-design.md#the-phones-sync-engine) on the database,
through an `HTTPTransport`: URLSession in the app, and in-process fakes in
tests. `SyncModel` decides when it runs, as that design's **When** and
**Failures** say, and what the app shows: a bar below the list while the phone
is offline or can't reach the server, saying how many edits wait, and the
required-update screen once the server answers 426. Until Sentry arrives with
[jubishop/groceries#15](https://github.com/jubishop/groceries/issues/15),
sync logs its problems instead of reporting them, and photos, which no build
takes yet, sync with
[jubishop/groceries#11](https://github.com/jubishop/groceries/issues/11).

Groceries Dev syncs with the [local server](development-workflow.md#sync-server)
at `http://localhost:8080`, which the Simulator reaches on the Mac. The
[two-phone harness](development-workflow.md#two-phone-harness) tests two
engines against the server in process.

## Checks

`bin/check --full` runs `bin/check-application`, which on a Mac with Xcode
checks the app and fails on any warning, failed test, or skipped test; see
[checks](development-workflow.md#checks). Run `bin/check-application` alone to
skip the foundation checks. Its logs and result bundles are in
`build/check/`.

## Run one test

GroceriesKit on the Mac, by suite or by test:

```sh
swift test --package-path ios/GroceriesKit \
  --scratch-path ios/build/GroceriesKit --filter AppConfigurationTests
```

UI tests launch Groceries Dev with environment settings that only Dev reads:
`GROCERIES_FRESH_DATA=1` empties its database first, as at first launch,
and `GROCERIES_NOW` fixes its time, in milliseconds since the Unix epoch.
`GROCERIES_SAMPLE_PLACES=1` has store address searches find two made-up places
instead of asking Apple Maps. `GROCERIES_FAKE_SERVER` syncs with an in-process
fake server instead of the network: `accepting`, which takes every edit,
`offline`, or `update-required`, which answers 426. Every UI test sets the
last two, so none needs a server or Apple Maps. GroceriesKit's tests use a
fake search too, so no automated test reaches Apple Maps itself.

`GROCERIES_ANIMATIONS=0`, which every UI test sets too, turns UIKit's
animations off, so none can leave XCTest waiting for one to end; see
[lost animation stops](#toolchain-notes).

In the Simulator, name the target and suite with `-only-testing`, such as
`GroceriesKitTests/AppConfigurationTests`, `GroceriesAppTests`, or
`GroceriesUITests/LaunchTests`, with `udid` set as in
[run the Dev app](#run-the-dev-app):

```sh
env -u SDKROOT xcodebuild test -project ios/Groceries.xcodeproj \
  -scheme Groceries -configuration Debug \
  -destination "platform=iOS Simulator,id=$udid" \
  -derivedDataPath ios/build/DerivedData \
  -only-testing:GroceriesUITests/LaunchTests
```

## Run the Dev app

Use a Simulator of your own rather than one another checkout may have booted:

```sh
udid=$(xcrun simctl create groceries-dev "iPhone 18 Pro" \
  com.apple.CoreSimulator.SimRuntime.iOS-27-0)
xcrun simctl boot "$udid"
# The keyboard's slide-to-type introduction would cover UI tests' taps.
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences \
  DidShowContinuousPathIntroduction -bool true
open -a Simulator
env -u SDKROOT xcodebuild build -project ios/Groceries.xcodeproj \
  -scheme Groceries -configuration Debug \
  -destination "platform=iOS Simulator,id=$udid" \
  -derivedDataPath ios/build/DerivedData
xcrun simctl install "$udid" \
  ios/build/DerivedData/Build/Products/Debug-iphonesimulator/Groceries.app
xcrun simctl launch "$udid" com.artisanalsoftware.Groceries.dev
```

`xcrun simctl launch --console-pty` shows the app's output instead. Run
`xcrun simctl delete "$udid"` when you are done.

## App icons

`swift ios/Icons/generate-app-icons.swift` draws both app icons into
`Groceries/Assets.xcassets`: a white shopping cart on the accent green,
`#1E7A34`, for Groceries, and on the lighter dark-mode accent, `#6FD883`, for
Groceries Dev. After changing the drawing, run it and commit the images. Each
is one opaque 1024-pixel PNG, since App Store Connect rejects an icon with an
alpha channel, and iOS rounds the corners. `GROCERIES_APP_ICON` in each
variant's `.xcconfig` file picks the variant's icon. The cart is drawn rather
than an SF Symbol, since Apple's SF Symbols license excludes app icons.

## Formatting

`bin/format-swift`, from the [`ios-app` bundle](ios-app/README.md), formats
the Swift files Git lists under `ios/`, `shared/`, `server/`, and `harness/`,
its `lintRoots` setting, with the `swift-format` in Xcode and the bundle's
rules in `.swift-format`, which PodHaven and Screenr share. `bin/format-swift
--check` changes no files: it reports differences, and rule violations that
formatting can't fix, so run it after formatting. The app target's build
phase runs it, so either fails the build before Swift compiles.

## Toolchain notes

- **`SDKROOT`:** a macOS `SDKROOT` exported by a shell profile reaches clang
  through `xcodebuild`, which then warns while linking Simulator test
  bundles. `bin/check-application` removes it, as `env -u SDKROOT` does
  above.
- **App Intents notice:** the build prints "Metadata extraction skipped, no
  AppIntents.framework dependency found". It is not a build warning, and
  `bin/check-application` ignores it.
- **Dev on devices:** a Debug configuration limited to the Simulator through
  `SUPPORTED_PLATFORMS` stops `xcodebuild` from finding any device
  destination, even for Release builds, so Dev stays a Simulator variant by
  use only.
- **Clipped-text audit:** in the iOS 27 Simulator, `performGroceriesAudit()`
  flags a text field as possibly clipped when its placeholder can't fit on one
  line at the largest text size, even while the field holds a short value, so
  placeholders stay short, such as "Search" with a footer that explains it.
  It also flags an icon beside a destructive title as long as "Delete Store",
  so such buttons show their title alone, as Clear Cart does.
- **Keyboard deadlock:** iOS 26 and 27 can deadlock an app that brings its
  keyboard back while SwiftUI animates, as when a sheet closes over a focused
  text field. Screenr's
  [toolchain notes](https://github.com/jubishop/screenr/blob/main/ios/README.md#toolchain-notes)
  give the evidence and the patterns that avoid it. The app's
  `keyboardSafeNavigation(_:)`, `keyboardSafeSheet(item:content:)`, and
  `keyboardSafeAlert(item:title:actions:message:)` end editing before each new
  screen, sheet, and alert.
- **Lost animation stops:** before and after each step, XCTest waits up to 60
  seconds for UIKit's animations to end, by counting the starts and stops Core
  Animation reports. As the keyboard rises, Core Animation can report one of
  its animations starting twice and stopping once. The count then never
  returns to zero, so for the rest of that launch each step waits a minute or
  two and logs "App animations complete notification not received". On
  2026-12-21 it struck 1 of 66 launches in the iOS 27.0 Simulator, on a
  loaded Mac. So the UI tests run with UIKit's animations off, which leaves
  Core Animation nothing to report, but may miss a fault that strikes during
  an animation, as the keyboard deadlock above does. The count leaves out a
  text field's blinking caret.
