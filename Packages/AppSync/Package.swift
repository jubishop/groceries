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

// What an app's phones and server share: its records, their clocks and merge, and the requests
// between them. It depends on nothing, so it builds everywhere.
let package = Package(
  name: "AppSync",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "AppSync", targets: ["AppSync"])
  ],
  targets: [
    .target(name: "AppSync", swiftSettings: swiftSettings)
  ],
  swiftLanguageModes: [.v6]
)
