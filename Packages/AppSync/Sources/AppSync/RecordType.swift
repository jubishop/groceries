import Foundation

// A type of record: its name, on the wire and in both databases, and what it holds. An app defines
// each once, usually as a static property of an extension, and both sides read, store, and check
// its records from that. Two types with one name are the same type.
public struct RecordType: Sendable {
  // Checks a pushed record once it is read and changes no immutable field, throwing why the server
  // refuses it.
  public typealias Check = @Sendable (PushedRecord) throws(RejectionReason) -> Void

  public let rawValue: String
  // Whether records of this type go only to the server, which keeps them out of every feed. A phone
  // sends them from a queue of the app's own, and the server hands each to the app.
  public let isApart: Bool
  // The fields, in the order the app gives them.
  public let fieldNames: [FieldName]
  // The fields that hold photos.
  public let photoFields: [FieldName]
  private let rules: [FieldName: FieldRule]
  private let check: Check?

  public init(
    _ rawValue: String,
    _ fields: KeyValuePairs<FieldName, FieldRule>,
    isApart: Bool = false,
    check: Check? = nil
  ) {
    self.rawValue = rawValue
    self.isApart = isApart
    self.check = check
    fieldNames = fields.map(\.key)
    photoFields = fields.filter { $0.value.kind.isPhoto }.map(\.key)
    rules = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.value) })
  }

  // What a field holds, or nil for one this type doesn't have.
  public func rule(_ name: FieldName) -> FieldRule? { rules[name] }

  func check(_ record: PushedRecord) throws(RejectionReason) {
    try check?(record)
  }
}

extension RecordType: Hashable {
  public static func == (lhs: RecordType, rhs: RecordType) -> Bool { lhs.rawValue == rhs.rawValue }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(rawValue)
  }
}

// A record a phone pushed, as a type's check sees it.
public struct PushedRecord: Sendable {
  // The fields the phone pushed.
  public let pushed: SyncRecord
  // The server's copy, or nil when it has none.
  public let current: SyncRecord?
  // The server's copy with the pushed fields merged in.
  public let merged: SyncRecord
}

// A field's name, on the wire and in the phone's database.
public struct FieldName: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(stringLiteral value: String) {
    self.init(rawValue: value)
  }

  // A type with this field, a bool, keeps its deleted records, which hold it as true. A phone
  // fetches no photo for one.
  public static let deleted: FieldName = "deleted"
}

// What a field holds and how it may change.
public struct FieldRule: Sendable {
  public let kind: FieldKind
  // Whether the field keeps the first value anyone writes. Phones write it with the zero clock.
  public let isImmutable: Bool
  // What the field reads as in a record that no one wrote it in.
  public let absent: FieldValue

  // A field that anyone may change. `absent` replaces its kind's own.
  public static func mutable(_ kind: FieldKind, absent: FieldValue? = nil) -> FieldRule {
    FieldRule(kind: kind, isImmutable: false, absent: absent ?? kind.absent)
  }

  // A field set at creation and never changed.
  public static func immutable(_ kind: FieldKind, absent: FieldValue? = nil) -> FieldRule {
    FieldRule(kind: kind, isImmutable: true, absent: absent ?? kind.absent)
  }
}

// What a field's values are, which decides how each side reads, stores, and checks them. The server
// refuses a value of another kind, and one outside a limit. A phone takes any value of the kind
// from the server, since a newer one may have raised a limit.
public indirect enum FieldKind: Hashable, Sendable {
  // A string with this many characters after trimming.
  case name(ClosedRange<Int>)
  // A string of at most this many characters.
  case text(Int)
  // A string of ASCII decimal digits, at least one and at most this many.
  case digits(Int)
  case bool
  // A whole number, such as a time in milliseconds since the Unix epoch.
  case integer
  // A number within the range, such as degrees of latitude.
  case number(ClosedRange<Double>)
  // A calendar date, such as "2026-12-25", or a time in milliseconds since the Unix epoch.
  case dateOrTime
  case id
  // The ID of one of these members.
  case member([UUID])
  // Distinct IDs sorted by their uppercase strings.
  case idSet
  // Distinct IDs in an order of their own.
  case idList
  // An object from distinct clocks to IDs.
  case idsByClock
  // Clocks of distinct phones, sorted by those phones' uppercase strings.
  case clocks
  // A photo's address.
  case photo
  // Any JSON object, which nothing here interprets.
  case object
  // At most this many items, not counting those removed, by their random IDs, each with these
  // fields. Writes to different items, and to different fields of one, all survive a merge, which
  // no other kind's do. Only a mutable field holds items, and none of theirs holds a photo or items.
  case items(upTo: Int, [FieldName: FieldKind])
  // A value of the other kind, or null.
  case optional(FieldKind)

  var isPhoto: Bool {
    switch self {
    case .photo, .optional(.photo): true
    default: false
    }
  }

  var holdsItems: Bool {
    switch self {
    case .items: true
    case .optional(let kind): kind.holdsItems
    default: false
    }
  }

  // What a field of this kind reads as when no one wrote it, unless its rule says otherwise.
  var absent: FieldValue {
    switch self {
    case .name, .text, .digits: .string("")
    case .bool: .bool(false)
    case .idSet, .idList: .ids([])
    case .idsByClock: .idsByClock([:])
    case .clocks: .clocks([])
    case .object: .object([:])
    case .items: .items([:])
    case .integer, .number, .dateOrTime, .id, .member, .photo, .optional: .null
    }
  }

  // The value that JSON holds for a field of this kind, or nil when it holds another kind's.
  // `FieldReader` reads items, whose fields it reads as it does a record's.
  func read(_ json: JSONValue) -> FieldValue? {
    switch (self, json) {
    case (.optional, .null):
      return .null
    case (.optional(let kind), _):
      return kind.read(json)
    case (.name, .string(let text)), (.text, .string(let text)):
      return .string(text)
    case (.digits, .string(let text)):
      return Self.areDigits(text) ? .string(text) : nil
    case (.bool, .bool(let flag)):
      return .bool(flag)
    case (.integer, .integer(let number)), (.dateOrTime, .integer(let number)):
      return .integer(number)
    case (.dateOrTime, .string(let text)):
      return CalendarDate.isValid(text) ? .string(text) : nil
    // JSON writes a whole number without a fraction, which reads as an integer.
    case (.number, .integer(let number)):
      return .number(Double(number))
    case (.number, .number(let number)):
      return .number(number)
    case (.id, .string(let text)), (.member, .string(let text)):
      return UUID(uuidString: text).map(FieldValue.id)
    case (.photo, .string(let text)):
      return PhotoAddress.isValid(text) ? .string(text) : nil
    case (.idSet, .array(let items)):
      guard let ids = Self.ids(items),
        zip(ids, ids.dropFirst()).allSatisfy({ $0.uuidString < $1.uuidString })
      else { return nil }
      return .ids(ids)
    case (.idList, .array(let items)):
      guard let ids = Self.ids(items), Set(ids).count == ids.count else { return nil }
      return .ids(ids)
    case (.clocks, .array(let items)):
      return Self.clocks(items)
    case (.idsByClock, .object(let members)):
      return Self.idsByClock(members)
    case (.object, .object(let members)):
      return .object(members)
    default:
      return nil
    }
  }

  // Whether a value of this kind, other than items, is within its limits.
  func allows(_ value: FieldValue) -> Bool {
    switch (self, value) {
    case (.optional(let kind), _):
      kind.allows(value)
    case (.name(let lengths), .string(let text)):
      lengths.contains(SyncText.trimmed(text).count)
    case (.text(let length), .string(let text)), (.digits(let length), .string(let text)):
      text.count <= length
    case (.number(let range), .number(let number)):
      range.contains(number)
    case (.member(let members), .id(let id)):
      members.contains(id)
    default:
      true
    }
  }

  private static func areDigits(_ text: String) -> Bool {
    !text.isEmpty
      && text.utf8.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
  }

  private static func ids(_ items: [JSONValue]) -> [UUID]? {
    var ids: [UUID] = []
    for item in items {
      guard case .string(let text) = item, let id = UUID(uuidString: text) else { return nil }
      ids.append(id)
    }
    return ids
  }

  private static func clocks(_ items: [JSONValue]) -> FieldValue? {
    var clocks: [SyncClock] = []
    for item in items {
      guard case .string(let text) = item, let clock = SyncClock(text) else { return nil }
      if let last = clocks.last, last.phone.uuidString >= clock.phone.uuidString { return nil }
      clocks.append(clock)
    }
    return .clocks(clocks)
  }

  private static func idsByClock(_ members: [String: JSONValue]) -> FieldValue? {
    var ids: [SyncClock: UUID] = [:]
    for (key, value) in members {
      guard let clock = SyncClock(key), ids[clock] == nil, case .string(let text) = value,
        let id = UUID(uuidString: text)
      else { return nil }
      ids[clock] = id
    }
    return .idsByClock(ids)
  }
}

// A calendar date as a dateOrTime field holds one, "<year>-<month>-<day>" with four, two, and two
// digits.
enum CalendarDate {
  static func isValid(_ text: String) -> Bool {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.map(\.utf8.count) == [4, 2, 2],
      let year = parts[0].decimalNumber, let month = parts[1].decimalNumber,
      let day = parts[2].decimalNumber
    else { return false }
    let isLeap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
    let days = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    return days.indices.contains(month - 1) && (1...days[month - 1]).contains(day)
  }
}
