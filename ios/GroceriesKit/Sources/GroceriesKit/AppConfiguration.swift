import Foundation

// The variant's build settings, which the app's Info.plist carries from its .xcconfig files.
public struct AppConfiguration: Equatable, Sendable {
  public enum Variant: String, Equatable, Sendable, CaseIterable {
    case dev
    case release
  }

  public enum Failure: Error, Equatable {
    case missingValue(key: String)
    case invalidValue(key: String)
  }

  public let variant: Variant
  public let bundleID: String
  public let serverURL: URL
  // The key every request to the server carries. Dev's is the local server's development key; a
  // Release build's comes from a build setting that Git ignores.
  public let appKey: String
  // Dev's are made up; a Release build's come from build settings that Git ignores.
  public let memberNames: MemberNames
  // The marketing version, such as `1.0`, and the build number.
  public let version: String
  public let build: Int
  // The full SHA of the commit the build came from.
  public let gitCommit: String

  public init(infoDictionary: [String: Any]) throws(Failure) {
    let variant = try Self.value(for: "GroceriesVariant", in: infoDictionary) {
      Variant(rawValue: $0)
    }
    self.variant = variant
    bundleID = try Self.value(for: "CFBundleIdentifier", in: infoDictionary) { text in
      text.isEmpty ? nil : text
    }
    serverURL = try Self.value(for: "GroceriesServerURL", in: infoDictionary) { text in
      guard let url = URL(string: text), url.host() != nil else { return nil }
      switch (variant, url.scheme) {
      case (_, "https"), (.dev, "http"): return url
      default: return nil
      }
    }
    // Only URL-safe characters, which an .xcconfig file keeps intact: it ends a value at two
    // slashes. The archive's Check App Key and Names build phase allows the same ones.
    appKey = try Self.value(for: "GroceriesAppKey", in: infoDictionary) { text in
      Self.matches(text, allowed: Self.digits + Self.letters + "-._~") ? text : nil
    }
    memberNames = MemberNames(
      owner: try Self.name(for: "GroceriesOwnerName", in: infoDictionary),
      second: try Self.name(for: "GroceriesSecondMemberName", in: infoDictionary)
    )
    version = try Self.value(for: "CFBundleShortVersionString", in: infoDictionary) { text in
      Self.matches(text, allowed: Self.digits + ".") ? text : nil
    }
    build = try Self.value(for: "CFBundleVersion", in: infoDictionary) { text in
      guard text.count <= 15, Self.matches(text, allowed: Self.digits), let number = Int(text),
        number > 0
      else { return nil }
      return number
    }
    gitCommit = try Self.value(for: "GitCommit", in: infoDictionary) { text in
      text.count == 40 && Self.matches(text, allowed: Self.digits + "abcdef") ? text : nil
    }
  }

  private static let digits = "0123456789"
  private static let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

  private static func matches(_ text: String, allowed: String) -> Bool {
    !text.isEmpty && text.allSatisfy { allowed.contains($0) }
  }

  private static func name(
    for key: String,
    in infoDictionary: [String: Any]
  ) throws(Failure) -> String {
    try value(for: key, in: infoDictionary) { text in
      text.contains { !$0.isWhitespace } ? text : nil
    }
  }

  private static func value<Value>(
    for key: String,
    in infoDictionary: [String: Any],
    parse: (String) -> Value?
  ) throws(Failure) -> Value {
    guard let text = infoDictionary[key] as? String else { throw .missingValue(key: key) }
    guard let value = parse(text) else { throw .invalidValue(key: key) }
    return value
  }
}
