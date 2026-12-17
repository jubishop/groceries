import Foundation
import GroceriesKit
import Testing

struct AppConfigurationTests {
  private static var dev: [String: Any] {
    [
      "GroceriesVariant": "dev",
      "GroceriesServerURL": "http://localhost:8080",
      "GroceriesAppKey": "groceries-local-development-key",
      "CFBundleShortVersionString": "1.0",
      "CFBundleVersion": "1",
    ]
  }

  private static func release(_ changes: [String: Any] = [:]) -> [String: Any] {
    [
      "GroceriesVariant": "release",
      "GroceriesServerURL": "https://groceries.jubishop.com",
      "GroceriesAppKey": "Zm9vYmFy-_.~",
      "CFBundleShortVersionString": "1.0.1",
      "CFBundleVersion": "42",
    ]
    .merging(changes) { $1 }
  }

  @Test func readsDevSettings() throws {
    let configuration = try AppConfiguration(infoDictionary: Self.dev)
    #expect(configuration.variant == .dev)
    #expect(configuration.serverURL == URL(string: "http://localhost:8080"))
    #expect(configuration.appKey == "groceries-local-development-key")
    #expect(configuration.version == "1.0")
    #expect(configuration.build == 1)
  }

  @Test func readsReleaseSettings() throws {
    let configuration = try AppConfiguration(infoDictionary: Self.release())
    #expect(configuration.variant == .release)
    #expect(configuration.serverURL == URL(string: "https://groceries.jubishop.com"))
    #expect(configuration.appKey == "Zm9vYmFy-_.~")
    #expect(configuration.version == "1.0.1")
    #expect(configuration.build == 42)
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

  @Test(
    arguments: [
      "GroceriesVariant", "GroceriesServerURL", "GroceriesAppKey", "CFBundleShortVersionString",
      "CFBundleVersion",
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
}
