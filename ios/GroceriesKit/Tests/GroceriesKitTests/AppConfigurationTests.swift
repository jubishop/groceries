import AppSync
import AppSyncPhone
import Foundation
import GroceriesKit
import Testing

struct AppConfigurationTests {
  private static var dev: [String: Any] {
    [
      "GroceriesVariant": "dev",
      "CFBundleIdentifier": "com.artisanalsoftware.Groceries.dev",
      "GroceriesServerURL": "http://localhost:8080",
      "GroceriesAppKey": "groceries-local-development-key",
      "GroceriesOwnerName": "Alex",
      "GroceriesSecondMemberName": "Sam",
      "CFBundleShortVersionString": "1.0",
      "CFBundleVersion": "1",
      "GitCommit": "1d852446366909f8bd7bcbfa219127ff7a27a9d4",
    ]
  }

  private static func release(_ changes: [String: Any] = [:]) -> [String: Any] {
    [
      "GroceriesVariant": "release",
      "CFBundleIdentifier": "com.artisanalsoftware.Groceries",
      "GroceriesServerURL": "https://groceries.jubishop.com",
      "GroceriesAppKey": "Zm9vYmFy-_.~",
      "GroceriesOwnerName": "Alex",
      "GroceriesSecondMemberName": "Sam",
      "CFBundleShortVersionString": "1.0.1",
      "CFBundleVersion": "42",
      "GitCommit": "1d852446366909f8bd7bcbfa219127ff7a27a9d4",
    ]
    .merging(changes) { $1 }
  }

  @Test func readsDevSettings() throws {
    let configuration = try AppConfiguration(infoDictionary: Self.dev)
    #expect(configuration.variant == .dev)
    #expect(configuration.bundleID == "com.artisanalsoftware.Groceries.dev")
    #expect(configuration.serverURL == URL(string: "http://localhost:8080"))
    #expect(configuration.appKey == "groceries-local-development-key")
    #expect(configuration.version == "1.0")
    #expect(configuration.build == 1)
  }

  @Test func readsReleaseSettings() throws {
    let configuration = try AppConfiguration(infoDictionary: Self.release())
    #expect(configuration.variant == .release)
    #expect(configuration.bundleID == "com.artisanalsoftware.Groceries")
    #expect(configuration.serverURL == URL(string: "https://groceries.jubishop.com"))
    #expect(configuration.appKey == "Zm9vYmFy-_.~")
    #expect(configuration.memberNames == MemberNames(owner: "Alex", second: "Sam"))
    #expect(configuration.version == "1.0.1")
    #expect(configuration.build == 42)
    #expect(configuration.gitCommit == "1d852446366909f8bd7bcbfa219127ff7a27a9d4")
  }

  @Test func releaseNeedsHTTPS() {
    #expect(throws: AppConfiguration.Failure.invalidValue(key: "GroceriesServerURL")) {
      try AppConfiguration(
        infoDictionary: Self.release(["GroceriesServerURL": "http://groceries.jubishop.com"])
      )
    }
  }

  // A Release build without the ignored app key setting gets an empty key. An .xcconfig value
  // ends at two slashes, so a key from base64's alphabet could arrive cut short.
  @Test(arguments: ["", "has space", "line\nbreak", "has/slash", "has+plus", "padded="])
  func rejectsAnUnusableAppKey(_ key: String) {
    #expect(throws: AppConfiguration.Failure.invalidValue(key: "GroceriesAppKey")) {
      try AppConfiguration(infoDictionary: Self.release(["GroceriesAppKey": key]))
    }
  }

  // A Release build without the ignored settings gets empty names.
  @Test(arguments: ["GroceriesOwnerName", "GroceriesSecondMemberName"], ["", " "])
  func needsBothMembersNames(key: String, name: String) {
    #expect(throws: AppConfiguration.Failure.invalidValue(key: key)) {
      try AppConfiguration(infoDictionary: Self.release([key: name]))
    }
  }

  @Test(
    arguments: [
      "GroceriesVariant", "CFBundleIdentifier", "GroceriesServerURL", "GroceriesAppKey",
      "GroceriesOwnerName", "GroceriesSecondMemberName", "CFBundleShortVersionString",
      "CFBundleVersion", "GitCommit",
    ]
  )
  func needsEachSetting(_ key: String) {
    var info = Self.release()
    info.removeValue(forKey: key)
    #expect(throws: AppConfiguration.Failure.missingValue(key: key)) {
      try AppConfiguration(infoDictionary: info)
    }
  }

  @Test(arguments: ["0", "-1", "1.5", "1234567890123456"])
  func rejectsAnInvalidBuild(_ build: String) {
    #expect(throws: AppConfiguration.Failure.invalidValue(key: "CFBundleVersion")) {
      try AppConfiguration(infoDictionary: Self.release(["CFBundleVersion": build]))
    }
  }

  @Test(arguments: ["", "1d85244", "1D852446366909F8BD7BCBFA219127FF7A27A9D4"])
  func rejectsAnythingButAFullCommit(_ commit: String) {
    #expect(throws: AppConfiguration.Failure.invalidValue(key: "GitCommit")) {
      try AppConfiguration(infoDictionary: Self.release(["GitCommit": commit]))
    }
  }
}
