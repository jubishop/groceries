// swift-tools-version: 6.4

import PackageDescription

let package = Package(
  name: "ClipArt",
  platforms: [.iOS(.v27), .macOS(.v27)],
  products: [
    .library(name: "ClipArt", targets: ["ClipArt"])
  ],
  targets: [
    .target(
      name: "ClipArt",
      swiftSettings: [
        .defaultIsolation(nil),
        .strictMemorySafety(),
        .treatAllWarnings(as: .error),
        .enableUpcomingFeature("ExistentialAny"),
        .enableUpcomingFeature("MemberImportVisibility"),
        .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
        .enableUpcomingFeature("InferIsolatedConformances"),
      ]
    )
  ],
  swiftLanguageModes: [.v6]
)
