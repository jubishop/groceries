import Foundation

// POST /v1/records, of at most SyncLimits.pushRecords records and SyncLimits.pushBytes bytes.
public struct PushRequest: Hashable, Sendable, Codable {
  // The phone's pull cursor, left out before its first pull and while it reconciles.
  public var cursor: String?
  public var records: [WireRecord]

  public init(cursor: String?, records: [WireRecord]) {
    self.cursor = cursor
    self.records = records
  }
}

public struct PushResponse: Hashable, Sendable, Codable {
  public var rejections: [Rejection]

  public init(rejections: [Rejection]) {
    self.rejections = rejections
  }
}

// A pushed record the server refused, with its copy of the record, or null when it has none or the
// phone's feed doesn't carry it.
public struct Rejection: Hashable, Sendable, Codable {
  public var type: String
  public var id: String
  public var reason: RejectionReason
  public var current: WireRecord?

  public init(type: String, id: String, reason: RejectionReason, current: WireRecord?) {
    self.type = type
    self.id = id
    self.reason = reason
    self.current = current
  }

  private enum CodingKeys: String, CodingKey {
    case type
    case id
    case reason
    case current
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(type, forKey: .type)
    try container.encode(id, forKey: .id)
    try container.encode(reason, forKey: .reason)
    // Written as null rather than left out.
    try container.encode(current, forKey: .current)
  }
}

// GET /v1/changes?after=<cursor>&wait=<seconds>: what changed in the member's feed after the
// cursor, in feed order: whole records, and the names of those the feed no longer carries. Each
// record has one entry in a feed, so none is in both.
public struct PullResponse: Hashable, Sendable, Codable {
  public var changes: [WireRecord]
  // Left out of the JSON when empty, as in an app with one feed.
  public var removed: [WireKey]
  public var cursor: String
  public var more: Bool

  public init(changes: [WireRecord], removed: [WireKey] = [], cursor: String, more: Bool) {
    self.changes = changes
    self.removed = removed
    self.cursor = cursor
    self.more = more
  }

  private enum CodingKeys: String, CodingKey {
    case changes
    case removed
    case cursor
    case more
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      changes: try container.decode([WireRecord].self, forKey: .changes),
      removed: try container.decodeIfPresent([WireKey].self, forKey: .removed) ?? [],
      cursor: try container.decode(String.self, forKey: .cursor),
      more: try container.decode(Bool.self, forKey: .more)
    )
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(changes, forKey: .changes)
    if !removed.isEmpty { try container.encode(removed, forKey: .removed) }
    try container.encode(cursor, forKey: .cursor)
    try container.encode(more, forKey: .more)
  }
}

// The type and ID of a record that a feed no longer carries, and nothing else of it.
public struct WireKey: Hashable, Sendable, Codable {
  public var type: String
  public var id: String

  public init(type: String, id: String) {
    self.type = type
    self.id = id
  }

  public init(_ key: RecordKey) {
    self.init(type: key.type.rawValue, id: key.id.uuidString)
  }
}

// Every error's body. A 426 adds the build required.
public struct ErrorResponse: Hashable, Sendable, Codable {
  public var error: String
  public var code: SyncErrorCode
  public var minimumBuild: Int?

  public init(error: String, code: SyncErrorCode, minimumBuild: Int? = nil) {
    self.error = error
    self.code = code
    self.minimumBuild = minimumBuild
  }
}

public struct SyncErrorCode: RawRepresentable, Hashable, Sendable, Codable {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  // 400
  public static let badRequest = SyncErrorCode(rawValue: "BAD_REQUEST")
  // 401
  public static let appKeyInvalid = SyncErrorCode(rawValue: "APP_KEY_INVALID")
  // 403
  public static let memberUnknown = SyncErrorCode(rawValue: "MEMBER_UNKNOWN")
  // 404
  public static let notFound = SyncErrorCode(rawValue: "NOT_FOUND")
  // 410
  public static let feedReset = SyncErrorCode(rawValue: "FEED_RESET")
  // 413
  public static let tooLarge = SyncErrorCode(rawValue: "TOO_LARGE")
  // 426
  public static let updateRequired = SyncErrorCode(rawValue: "UPDATE_REQUIRED")
}
