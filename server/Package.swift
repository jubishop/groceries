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
  name: "GroceriesServer",
  platforms: [.macOS(.v27)],
  products: [
    .library(name: "GroceriesServer", targets: ["GroceriesServer"]),
    .executable(name: "groceries-server", targets: ["groceries-server"]),
  ],
  dependencies: [
    .package(path: "../shared"),
    .package(path: "../Packages/AppSync"),
    .package(path: "../Packages/AppSyncServer"),
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
    .package(url: "https://github.com/vapor/sqlite-nio.git", from: "1.13.3"),
    // Hummingbird's own dependencies, which the tests import directly.
    .package(url: "https://github.com/apple/swift-http-types.git", from: "1.9.0"),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
  ],
  targets: [
    .target(
      name: "GroceriesServer",
      dependencies: [
        .product(name: "AppSync", package: "AppSync"),
        .product(name: "AppSyncServer", package: "AppSyncServer"),
        .product(name: "GroceriesSync", package: "shared"),
        .product(name: "SQLiteNIO", package: "sqlite-nio"),
      ],
      swiftSettings: swiftSettings
    ),
    .executableTarget(
      name: "groceries-server",
      dependencies: [
        "GroceriesServer",
        .product(name: "AppSyncServer", package: "AppSyncServer"),
        .product(name: "GroceriesSync", package: "shared"),
      ],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "GroceriesServerTests",
      dependencies: [
        "GroceriesServer",
        .product(name: "AppSync", package: "AppSync"),
        .product(name: "AppSyncServer", package: "AppSyncServer"),
        .product(name: "GroceriesSync", package: "shared"),
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "HummingbirdTesting", package: "hummingbird"),
        .product(name: "SQLiteNIO", package: "sqlite-nio"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "NIOCore", package: "swift-nio"),
      ],
      swiftSettings: swiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
