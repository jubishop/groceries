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

// The server that an app's phones sync through. It never reaches the app, and builds on Linux.
let package = Package(
  name: "AppSyncServer",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "AppSyncServer", targets: ["AppSyncServer"])
  ],
  dependencies: [
    .package(path: "../AppSync"),
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
    .package(url: "https://github.com/vapor/sqlite-nio.git", from: "1.13.3"),
    // Hummingbird's own dependencies, which the server imports directly.
    .package(url: "https://github.com/apple/swift-http-types.git", from: "1.9.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.18.0"),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
    .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.13.0"),
  ],
  targets: [
    .target(
      name: "AppSyncServer",
      dependencies: [
        .product(name: "AppSync", package: "AppSync"),
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "SQLiteNIO", package: "sqlite-nio"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
      ],
      swiftSettings: swiftSettings
    )
  ],
  swiftLanguageModes: [.v6]
)
