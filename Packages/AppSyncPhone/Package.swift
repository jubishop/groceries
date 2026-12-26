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

// The phone's side of sync: its copy of the records in GRDB, the edits that wait, and the engine
// that keeps both in step with the server. The macOS platform is for tests, such as those of two
// phones and a server in one process.
let package = Package(
  name: "AppSyncPhone",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "AppSyncPhone", targets: ["AppSyncPhone"])
  ],
  dependencies: [
    .package(path: "../AppSync"),
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
  ],
  targets: [
    .target(
      name: "AppSyncPhone",
      dependencies: [
        .product(name: "AppSync", package: "AppSync"),
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      swiftSettings: swiftSettings
    )
  ],
  swiftLanguageModes: [.v6]
)
