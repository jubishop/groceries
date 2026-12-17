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
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
  ],
  targets: [
    .target(
      name: "GroceriesKit",
      dependencies: [
        .product(name: "GroceriesSync", package: "shared"),
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "GroceriesKitTests",
      dependencies: [
        "GroceriesKit",
        .product(name: "GroceriesSync", package: "shared"),
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      swiftSettings: swiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
