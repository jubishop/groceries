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

// The two-phone harness: two GroceriesKit sync engines against the server's application in process.
// It runs only on the Mac, since GroceriesKit needs GRDB, which the server leaves out.
let package = Package(
  name: "GroceriesHarness",
  platforms: [.macOS(.v27)],
  dependencies: [
    .package(path: "../shared"),
    .package(path: "../server"),
    .package(path: "../ios/GroceriesKit"),
    .package(path: "../Packages/ClipArt"),
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    // Hummingbird's own dependencies, which the harness imports directly.
    .package(url: "https://github.com/apple/swift-http-types.git", from: "1.9.0"),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
  ],
  targets: [
    .testTarget(
      name: "HarnessTests",
      dependencies: [
        .product(name: "GroceriesSync", package: "shared"),
        .product(name: "GroceriesServer", package: "server"),
        .product(name: "GroceriesKit", package: "GroceriesKit"),
        .product(name: "ClipArt", package: "ClipArt"),
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "HummingbirdTesting", package: "hummingbird"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "NIOCore", package: "swift-nio"),
      ],
      swiftSettings: swiftSettings
    )
  ],
  swiftLanguageModes: [.v6]
)
