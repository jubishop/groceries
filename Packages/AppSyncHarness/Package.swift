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

// For an app's tests alone: its phones and its server in one process, with every fault between them
// that a test sets. It runs only on the Mac, since the phones need GRDB, which the server leaves
// out.
let package = Package(
  name: "AppSyncHarness",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "AppSyncHarness", targets: ["AppSyncHarness"])
  ],
  dependencies: [
    .package(path: "../AppSync"),
    .package(path: "../AppSyncPhone"),
    .package(path: "../AppSyncServer"),
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
    // Hummingbird's own dependencies, which the harness imports directly.
    .package(url: "https://github.com/apple/swift-http-types.git", from: "1.9.0"),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
  ],
  targets: [
    .target(
      name: "AppSyncHarness",
      dependencies: [
        .product(name: "AppSync", package: "AppSync"),
        .product(name: "AppSyncPhone", package: "AppSyncPhone"),
        .product(name: "AppSyncServer", package: "AppSyncServer"),
        .product(name: "HummingbirdTesting", package: "hummingbird"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "NIOCore", package: "swift-nio"),
      ],
      swiftSettings: swiftSettings
    )
  ],
  swiftLanguageModes: [.v6]
)
