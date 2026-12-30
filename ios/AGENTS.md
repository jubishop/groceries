# iPhone app rules

<!-- project-starter:begin -->
Project Starter's `ios-app` bundle gives every iOS app these rules, so improve
them there. After this block, add only the app's own rules and each deliberate
exception, with its reason; those win.

## Project

- **No Xcode:** work from the command line and the Simulator. Write no
  `#Preview` blocks or preview content.
- **Synchronized folders:** add, move, or delete files on disk, and never edit
  `project.pbxproj` to register one. Change it only for a new target,
  capability, or setting that cannot live in an `.xcconfig` file.
- **Settings:** build settings live in `Config/*.xcconfig`, a variant's in
  `Dev.xcconfig` or `Release.xcconfig`. Set a standard `Info.plist` key there
  as an `INFOPLIST_KEY_` setting when Xcode supports one.
- **Code placement:** a local Swift package, `<App>Kit`, holds the app's
  logic, `@Observable` view models included. It also builds for macOS, for
  `swift test` on the Mac, so it imports UIKit only behind
  `#if canImport(UIKit)`. The app target holds the app lifecycle and
  declarative SwiftUI views.
- **Database:** change a schema only with a new migration. Never change a
  migration once a build that ran it has shipped.

## Swift

- **Language:** Swift 6 mode, with complete strict concurrency and strict
  memory safety. Default actor isolation is MainActor in targets that show an
  interface and nonisolated in every other, packages and tests included.
- **Warnings:** warnings are errors, and every build and test run ends with
  none. Fix a warning, and silence one only when nothing can fix it.
- **Formatting:** run `bin/format-swift`. The app's build phase fails on
  unformatted Swift: 2-space indents and 100-column lines.
- **Errors:** no `try?`; use `do`/`catch`. Catch where the code can recover or
  report the failure, and otherwise propagate. Never turn an error into a
  value that looks like success. Use `fatalError()` only for states a correct
  build never reaches, with no personal data in its message.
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

- **Look:** use standard iOS components, system fonts with Dynamic Type, and
  the `AccentColor` tint.
- **Icons:** SF Symbols only, through `Image(systemName:)` or
  `Label(_:systemImage:)`. Add no icon images or catalogs besides the app
  icons.
- **Accessibility:** every UI change keeps text contrast, supports Dynamic
  Type without clipping text, and keeps hit regions large enough to tap. UI
  tests audit each screen they reach with the app's `perform<App>Audit()`,
  never `performAccessibilityAudit` directly. The system's secondary and red
  text, section headers, and text toolbar buttons fail it, so use the colors
  in `TextColors.swift` and give toolbar buttons an SF Symbol.
- **Keyboards:** iOS can deadlock when a keyboard comes back during a
  transition, so end editing before a sheet opens or a screen is pushed, and
  give a text field focus as it opens, never each time its screen appears.

## Tests

- **Unit tests:** Swift Testing in the package. Give each database test its
  own database.
- **Hosted tests:** Swift Testing in `<App>AppTests`, which runs inside the
  app, only for what package tests cannot reach, such as the built app's
  settings and extensions.
- **UI tests:** an app with a real interface has XCUITest journeys in
  `<App>UITests`, against in-process fakes rather than a server. Mark test
  methods that drive the app `@MainActor`.
- **Waits:** a wait in a test or its doubles ends once its task is cancelled,
  and runs under a `.timeLimit`, so broken behavior fails its own test rather
  than hang the run. A bare continuation and `Task.value` ignore cancellation;
  wait on an `AsyncStream`.
- **Focused runs:** run part of the tests on a Simulator with `bin/test-ios`,
  which also uses the second Mac, never with `xcodebuild` directly.
- **Simulators:** never use a shared booted Simulator. `bin/check-ios` and
  `bin/test-ios` make their own; for anything else, make one with
  `bin/new-simulator`, and delete it after.
<!-- project-starter:end -->

These rules apply to everything under `ios/`, in addition to the root
[`AGENTS.md`](../AGENTS.md). Read the [iPhone app guide](../docs/ios-app.md)
for the layout, variants, and commands, and the
[product brief](../docs/product-brief.md) and
[architecture](../docs/architecture.md) before product work.

## Groceries

- **App key:** never commit the production app key; see where the
  [app key](../docs/ios-app.md#app-key) lives.
- **Migrations:** they go in `AppDatabase`.
- **Dependencies:** GRDB, and Sentry through the `ios-app` bundle's
  AppTelemetry package, are the only third-party packages. Use the platform or
  small in-house code for everything else.
- **Sentry:** report through `SentryReporter`, and send nothing that names a
  person or anything on the list, such as an error's description; see
  [Sentry and feedback](../docs/ios-app.md#sentry-and-feedback).
- **Drawings:** items show their photo or a drawing from the
  [clip art](../docs/clip-art/README.md) set, which nothing else uses.
- **Toolbars:** give a confirmation button `role: .confirm`.
- **Keyboards:** the helpers under the
  [keyboard deadlock](../docs/ios-app.md#toolchain-notes) end editing before
  each new screen, sheet, and alert.
- **Waits:** the `.timeLimit` is five minutes, and `until` and `end(of:)` wait
  on an `AsyncStream`.
