import Foundation

public enum SyncAPI {
  public enum Path {
    public static let health = "/health"
    public static let records = "/v1/records"
    public static let changes = "/v1/changes"
    public static let photos = "/v1/photos"
    // The query parameter that carries a pull's cursor.
    public static let after = "after"
    // The query parameter that has the server hold a pull that would answer 304, for at most this
    // many seconds, until something changes.
    public static let wait = "wait"

    public static func photo(_ address: String) -> String { "\(photos)/\(address)" }
  }

  // 1 to 64 letters, digits, underscores, or hyphens.
  public static func isRequestID(_ text: String) -> Bool {
    (1...64).contains(text.utf8.count)
      && text.utf8.allSatisfy {
        isLetterOrDigit($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
      }
  }

  static func isLetter(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
      || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
  }

  static func isLetterOrDigit(_ byte: UInt8) -> Bool {
    isLetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
  }
}

// The names of the headers that phones and the server send, which begin with the app's name.
public struct SyncHeaders: Hashable, Sendable {
  public let appKey: String
  // ClientHeader's value.
  public let client: String
  // The ID of the member who uses the phone.
  public let member: String
  // A phone may name each request, as isRequestID allows, and every response echoes it.
  public let requestID: String

  init(app: String) {
    appKey = "\(app)-App-Key"
    client = "\(app)-Client"
    member = "\(app)-Member"
    requestID = "\(app)-Request-Id"
  }
}

// The client header, "ios/<version>/<build>", such as "ios/1.4.0/42": the app's version, of
// letters, digits, periods, underscores, and hyphens, and its whole-number build of at most 15
// digits.
public struct ClientHeader: Hashable, Sendable, LosslessStringConvertible {
  public let version: String
  public let build: Int

  public init?(version: String, build: Int) {
    guard !version.isEmpty,
      version.utf8.allSatisfy({
        SyncAPI.isLetterOrDigit($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_")
          || $0 == UInt8(ascii: "-")
      }),
      (0...999_999_999_999_999).contains(build)
    else { return nil }
    self.version = version
    self.build = build
  }

  public init?(_ description: String) {
    let parts = description.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "ios", parts[2].utf8.count <= 15,
      let build = parts[2].decimalNumber
    else { return nil }
    self.init(version: String(parts[1]), build: build)
  }

  public var description: String { "ios/\(version)/\(build)" }
}

// A position in a change feed, "<feed ID>:<seq>", which phones treat as opaque. A pull's ETag names
// the feed ID and head in the same form.
public struct FeedCursor: Hashable, Sendable, LosslessStringConvertible {
  public let feedID: UUID
  public let seq: Int

  public init(feedID: UUID, seq: Int) {
    self.feedID = feedID
    self.seq = seq
  }

  public init?(_ description: String) {
    let parts = description.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, let feedID = UUID(uuidString: String(parts[0])),
      let seq = parts[1].decimalNumber
    else { return nil }
    self.init(feedID: feedID, seq: seq)
  }

  public var description: String { "\(feedID.uuidString):\(seq)" }

  // The ETag of a pull whose page read this cursor's position as the feed's head.
  public var entityTag: String { "\"\(description)\"" }
}
