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
  name: "GroceriesSync",
  platforms: [.iOS(.v27), .macOS(.v27)],
  products: [
    .library(name: "GroceriesSync", targets: ["GroceriesSync"])
  ],
  dependencies: [
    .package(path: "../Packages/AppSync")
  ],
  targets: [
    .target(
      name: "GroceriesSync",
      dependencies: [.product(name: "AppSync", package: "AppSync")],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "GroceriesSyncTests",
      dependencies: ["GroceriesSync", .product(name: "AppSync", package: "AppSync")],
      swiftSettings: swiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
