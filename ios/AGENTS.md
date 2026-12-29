# iPhone app rules

These rules apply to everything under `ios/`, in addition to the root
[`AGENTS.md`](../AGENTS.md). Read the [iPhone app guide](../docs/ios-app.md)
for the layout, variants, and commands, and the
[product brief](../docs/product-brief.md) and
[architecture](../docs/architecture.md) before product work. They adapt
[Screenr](https://github.com/jubishop/screenr)'s iPhone app rules.

## Project

- **No Xcode:** work from the command line and the Simulator. Write no
  `#Preview` blocks or preview content.
- **Synchronized folders:** `Groceries/`, `GroceriesAppTests/`, and
  `GroceriesUITests/` are synchronized folder groups. Add, move, or delete
  files on disk; never edit `project.pbxproj` to register a file. Change it
  only for a new target, capability, or setting that cannot live in an
  `.xcconfig` file.
- **Settings:** build settings live in `Config/*.xcconfig`. Put a standard
  `Info.plist` key in `Config/Groceries.xcconfig` as an `INFOPLIST_KEY_`
  setting when Xcode supports one, and a variant value in `Dev.xcconfig` or
  `Release.xcconfig`.
- **App key:** never commit the production app key; see where the
  [app key](../docs/ios-app.md#app-key) lives.
- **Code placement:** `GroceriesKit` holds the app's logic: its settings, the
  local database, sync's setup, and `@Observable` view models. It builds
  for macOS as well as iOS, for `swift test` on the Mac, so it imports UIKit
  only behind `#if canImport(UIKit)`. The app target holds SwiftUI views and
  the app lifecycle.
- **Database:** change the schema only with a new migration in
  `AppDatabase`. Never change a migration once a build that ran it has
  shipped.
- **Dependencies:** GRDB, and Sentry through the `ios-app` bundle's
  AppTelemetry package, are the only third-party packages. Use the platform or
  small in-house code for everything else.
- **Sentry:** report through `SentryReporter`, and send nothing that names a
  person or anything on the list, such as an error's description; see
  [Sentry and feedback](../docs/ios-app.md#sentry-and-feedback).

## Swift

- **Language:** Swift 6 mode, with complete strict concurrency and strict
  memory safety. Default actor isolation is MainActor in the app target, and
  nonisolated in GroceriesKit and the test targets.
- **Warnings:** warnings are errors. Every build and test run ends with zero
  warnings; `bin/check-ios` enforces it.
- **Formatting:** run `bin/format-swift`, which formats every Swift file in
  `ios/`, `shared/`, `server/`, and `harness/`. The app's build phase fails on
  unformatted Swift: 2-space indents and 100-column lines.
- **Errors:** no `try?`; use `do`/`catch`. Catch where the code can recover or
  report the failure, and otherwise propagate. Never turn an error into a
  value that looks like success.
- **Safety:** no force unwraps or `try!`; use `guard` or handle the error. Do
  not use `map` or `flatMap` to unwrap optionals. Avoid `@unchecked`,
  `@retroactive`, and `unsafe` unless they are necessary.
- **Concurrency:** no `Task.detached`; use `Task { }` and keep handles for
  long-lived tasks. Prefer `@MainActor` declarations over `MainActor.run`.
  Wait with async/await or continuations, never by polling.
- **Types:** model state as enums rather than Bool flags. Prefer `struct`;
  use a `class` only for reference identity or shared mutable state. Put
  protocol conformances on the main declaration.
- **Comments:** use `//`, not doc comments, and only when needed. Do not cite
  issues, pull requests, or repository docs in code comments.

## Interface

- **Look:** use standard iOS 27 components, system fonts with Dynamic Type,
  and the `AccentColor` tint.
- **Icons:** SF Symbols only, through `Image(systemName:)` or
  `Label(_:systemImage:)`. Add no icon images or icon catalogs besides the
  [app icons](../docs/ios-app.md#app-icons). Items show their photo or a
  drawing from the [clip art](../docs/clip-art/README.md) set, which nothing
  else uses.
- **Accessibility:** required for every UI change. Keep text contrast,
  support Dynamic Type without clipping text, and keep hit regions large
  enough to tap. UI tests audit the screens they reach for those four with
  `performGroceriesAudit()`, never `performAccessibilityAudit` directly.
  The audit fails the system's secondary text, Form section headers, red
  text, and text toolbar buttons, so use `.muted` and `.danger` from
  `Groceries/TextColors.swift`, as Screenr does, and give toolbar buttons an
  SF Symbol, with `role: .confirm` for a confirmation.
- **Views:** keep views declarative. Put behavior in GroceriesKit view models.
- **Keyboards:** never bring a keyboard back during a transition: end
  editing before a sheet opens or a screen is pushed, and give a text field
  focus as it opens, never each time its screen appears. See the
  [keyboard deadlock](../docs/ios-app.md#toolchain-notes).

## Tests

- **Red-green:** a behavior change needs a test that fails before the change
  and passes after it.
- **GroceriesKit:** Swift Testing, run with `swift test`. Fake the network
  and other system boundaries behind protocols so GroceriesKit's own logic
  runs, and give each database test its own temporary directory.
- **Waits:** a wait in a test or its doubles ends once its task is cancelled,
  and runs under a five-minute `.timeLimit`, so broken behavior fails its own
  test rather than hang the run. A bare continuation and `Task.value` ignore
  cancellation; wait on an `AsyncStream`, as `until` and `end(of:)` do.
- **Hosted tests:** Swift Testing in `GroceriesAppTests`, which runs inside
  Groceries Dev, only for what package tests cannot reach, such as the built
  app's settings.
- **UI journeys:** XCUITest in `GroceriesUITests`, against in-process fakes
  rather than a server. Mark test methods that drive the app `@MainActor`.
- **Simulators:** never use a shared booted Simulator. `bin/check-ios`
  creates its own; for direct `xcodebuild` runs, create and delete one as the
  [guide](../docs/ios-app.md#run-the-dev-app) shows.
