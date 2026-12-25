import Foundation

public enum RecordType: String, CaseIterable, Hashable, Sendable {
  case member
  case store
  case item
  case entry
  case purchase
  case drag
  case sighting
  // Something that happened in the app, which phones send and the server keeps apart from the rest.
  case event

  // The types the change feed carries, which every phone holds. An event reaches no phone.
  public static let inFeed = allCases.filter { $0 != .event }
}

public enum FieldName: String, CaseIterable, Hashable, Sendable {
  case name
  case deleted
  case address
  case latitude
  case longitude
  case includesItemsWithoutStores
  case stores
  case note
  case art
  case photo
  case renamedTo
  case checked
  case addedBy
  case addedAt
  case cartedBy
  case cartedAt
  case cartedIn
  case itemID
  case boughtBy
  case boughtAt
  case boughtIn
  case draggedIn
  case order
  case seen
  case storeID
  case memberID
  case foundAt
  case session
  case number
  case happenedAt
  case kind
  case location
  case payload
}

// A field's value. IDs are UUIDs on the phone and server, and uppercase UUID strings on the wire.
// `renames` are the renames that moved an item, each one's clock with the item it moved to, `clocks`
// are the latest writes seen of several members, one each, and `object` is any JSON object, which
// nothing here interprets.
public enum FieldValue: Hashable, Sendable {
  case null
  case bool(Bool)
  case integer(Int)
  case number(Double)
  case string(String)
  case id(UUID)
  case ids([UUID])
  case renames([SyncClock: UUID])
  case clocks([SyncClock])
  case object([String: JSONValue])
}

// A field's value and the clock of the write that set it.
public struct SyncField: Hashable, Sendable {
  public var value: FieldValue
  public var clock: SyncClock

  public init(_ value: FieldValue, clock: SyncClock) {
    self.value = value
    self.clock = clock
  }
}

// A typed set of fields under a UUID, whole or, as a write, only the fields it sets. A field never
// written has no entry in `fields`.
public struct SyncRecord: Hashable, Sendable {
  public let type: RecordType
  public let id: UUID
  public var fields: [FieldName: SyncField]

  public init(type: RecordType, id: UUID, fields: [FieldName: SyncField] = [:]) {
    self.type = type
    self.id = id
    self.fields = fields
  }

  // The shared merge rule, for fields of a copy of this record. For each incoming field, it keeps
  // the incoming value when this record has no clock for that field or the incoming clock is
  // later. Otherwise this record's own value stays, including when the clocks are equal, since a
  // clock names a single write. It returns whether anything changed.
  @discardableResult
  public mutating func merge(_ incoming: [FieldName: SyncField]) -> Bool {
    var changed = false
    for (name, field) in incoming {
      if let own = fields[name], field.clock <= own.clock { continue }
      fields[name] = field
      changed = true
    }
    return changed
  }

  // A field's value, or for a field never written, its empty value: "", [], no renames, false, or
  // null.
  public func value(_ name: FieldName) -> FieldValue {
    guard let field = fields[name] else { return name.empty }
    return field.value
  }
}

extension FieldName {
  var empty: FieldValue {
    switch self {
    case .name, .address, .note, .art, .kind: .string("")
    case .stores, .order: .ids([])
    case .seen: .clocks([])
    case .renamedTo: .renames([:])
    case .payload: .object([:])
    case .deleted, .includesItemsWithoutStores, .checked: .bool(false)
    case .latitude, .longitude, .photo, .addedBy, .addedAt, .cartedBy, .cartedAt, .cartedIn,
      .itemID, .boughtBy, .boughtAt, .boughtIn, .draggedIn, .storeID, .memberID, .foundAt, .session,
      .number, .happenedAt, .location:
      .null
    }
  }
}
