// swift-tools-version: 6.4

import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .defaultIsolation(nil),
  .strictMemorySafety(),
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
  name: "GroceriesKit",
  platforms: [.iOS(.v27), .macOS(.v27)],
  products: [
    .library(name: "GroceriesKit", targets: ["GroceriesKit"])
  ],
  dependencies: [
    .package(path: "../../shared"),
    .package(path: "../../Packages/AppSync"),
    .package(path: "../../Packages/AppSyncPhone"),
    .package(path: "../../Packages/AppTelemetry"),
    .package(path: "../../Packages/ClipArt"),
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    // The SDK AppTelemetry starts, whose exact pin there picks the version.
    .package(url: "https://github.com/getsentry/sentry-cocoa.git", from: "9.37.0"),
  ],
  targets: [
    .target(
      name: "GroceriesKit",
      dependencies: [
        .product(name: "AppSync", package: "AppSync"),
        .product(name: "AppSyncPhone", package: "AppSyncPhone"),
        .product(name: "GroceriesSync", package: "shared"),
        .product(name: "AppTelemetry", package: "AppTelemetry"),
        .product(name: "ClipArt", package: "ClipArt"),
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "Sentry", package: "sentry-cocoa"),
      ],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "GroceriesKitTests",
      dependencies: [
        "GroceriesKit",
        .product(name: "AppSync", package: "AppSync"),
        .product(name: "AppSyncPhone", package: "AppSyncPhone"),
        .product(name: "ClipArt", package: "ClipArt"),
        .product(name: "GroceriesSync", package: "shared"),
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "Sentry", package: "sentry-cocoa"),
      ],
      swiftSettings: swiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
