import Foundation

// Why the server refused a pushed record. The phone reports it to Sentry, and retries a missing
// photo as the photo rules say.
public struct RejectionReason: RawRepresentable, Hashable, Sendable, Codable, Error {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public static let unknownType = RejectionReason(rawValue: "UNKNOWN_TYPE")
  public static let invalidID = RejectionReason(rawValue: "INVALID_ID")
  public static let unknownField = RejectionReason(rawValue: "UNKNOWN_FIELD")
  public static let invalidValue = RejectionReason(rawValue: "INVALID_VALUE")
  public static let invalidClock = RejectionReason(rawValue: "INVALID_CLOCK")
  public static let outsideLimits = RejectionReason(rawValue: "OUTSIDE_LIMITS")
  public static let immutableChanged = RejectionReason(rawValue: "IMMUTABLE_CHANGED")
  public static let idNotDerived = RejectionReason(rawValue: "ID_NOT_DERIVED")
  public static let photoMissing = RejectionReason(rawValue: "PHOTO_MISSING")
}

extension SyncRecord {
  // Reads a record a phone pushed. It refuses an unknown type or field, a malformed ID or clock, a
  // value of the wrong type, and a name or note outside the limits.
  public init(pushed wire: WireRecord) throws(RejectionReason) {
    guard let type = RecordType(rawValue: wire.type) else { throw .unknownType }
    guard let id = UUID(uuidString: wire.id), type != .household || id == RecordID.household
    else { throw .invalidID }
    let schema = type.schema
    var fields: [FieldName: SyncField] = [:]
    // In order, so a record with several faults always gets the same reason.
    for (key, field) in wire.fields.sorted(by: { $0.key < $1.key }) {
      guard let name = FieldName(rawValue: key), let rule = schema[name] else {
        throw .unknownField
      }
      fields[name] = try Self.read(field, as: rule.kind, checkingLimits: true)
    }
    self.init(type: type, id: id, fields: fields)
  }

  // Reads a record the server sent, or nil for a type this build doesn't know. It leaves out the
  // fields this build doesn't know, and skips the limits, which a newer server may have raised.
  public init?(pulled wire: WireRecord) throws(RejectionReason) {
    guard let type = RecordType(rawValue: wire.type) else { return nil }
    guard let id = UUID(uuidString: wire.id) else { throw .invalidID }
    let schema = type.schema
    var fields: [FieldName: SyncField] = [:]
    for (key, field) in wire.fields.sorted(by: { $0.key < $1.key }) {
      guard let name = FieldName(rawValue: key), let rule = schema[name] else { continue }
      fields[name] = try Self.read(field, as: rule.kind, checkingLimits: false)
    }
    self.init(type: type, id: id, fields: fields)
  }

  // Checks a pushed record against the server's copy, or nil when it has none. The record may not
  // change an immutable field, and an item's ID must derive from its list and name, and a store
  // order's from its list and store, both as pushed and once merged.
  public func validate(against current: SyncRecord?) throws(RejectionReason) {
    let schema = type.schema
    for (name, field) in fields where schema[name]?.immutable == true {
      if let own = current?.fields[name], own.value != field.value { throw .immutableChanged }
    }
    var merged = current ?? SyncRecord(type: type, id: id)
    merged.merge(fields)
    switch type {
    case .item:
      guard case .id(let listID)? = merged.fields[.listID]?.value,
        case .string(let name)? = merged.fields[.name]?.value,
        RecordID.item(listID: listID, name: name) == id
      else { throw .idNotDerived }
      if case .string(let pushed)? = fields[.name]?.value,
        RecordID.item(listID: listID, name: pushed) != id
      {
        throw .idNotDerived
      }
    case .storeOrder:
      guard case .id(let listID)? = merged.fields[.listID]?.value,
        case .id(let storeID)? = merged.fields[.storeID]?.value,
        RecordID.storeOrder(listID: listID, storeID: storeID) == id
      else { throw .idNotDerived }
    case .member, .household, .list, .section, .store, .entry:
      break
    }
  }

  private static func read(
    _ wire: WireField,
    as kind: FieldKind,
    checkingLimits: Bool
  ) throws(RejectionReason) -> SyncField {
    guard let clock = SyncClock(wire.clock) else { throw .invalidClock }
    guard let value = kind.read(wire.value) else { throw .invalidValue }
    if checkingLimits, !kind.allows(value) { throw .outsideLimits }
    return SyncField(value, clock: clock)
  }
}

extension FieldValue {
  // A set of IDs, such as an item's stores, sorted by their uppercase strings as the wire sends it.
  public static func idSet(_ ids: some Sequence<UUID>) -> FieldValue {
    .ids(Set(ids).sorted { $0.uuidString < $1.uuidString })
  }
}

// What a field holds, which decides how it is read from the wire and checked.
enum FieldKind {
  // A string with that many characters after trimming.
  case name(ClosedRange<Int>)
  // A string of at most SyncLimits.note characters.
  case note
  case bool
  case integer
  case id
  case optionalID
  // IDs in any order, which may name deleted or unknown records.
  case order
  // Distinct IDs sorted by their uppercase strings.
  case idSet
  // A photo address or null.
  case photo

  func read(_ json: JSONValue) -> FieldValue? {
    switch (self, json) {
    case (.name, .string(let text)), (.note, .string(let text)):
      return .string(text)
    case (.bool, .bool(let flag)):
      return .bool(flag)
    case (.integer, .integer(let number)):
      return .integer(number)
    case (.optionalID, .null), (.photo, .null):
      return .null
    case (.id, .string(let text)), (.optionalID, .string(let text)):
      guard let id = UUID(uuidString: text) else { return nil }
      return .id(id)
    case (.photo, .string(let text)):
      return PhotoAddress.isValid(text) ? .string(text) : nil
    case (.order, .array(let items)):
      guard let ids = Self.ids(items) else { return nil }
      return .ids(ids)
    case (.idSet, .array(let items)):
      guard let ids = Self.ids(items),
        zip(ids, ids.dropFirst()).allSatisfy({ $0.uuidString < $1.uuidString })
      else { return nil }
      return .ids(ids)
    default:
      return nil
    }
  }

  func allows(_ value: FieldValue) -> Bool {
    switch (self, value) {
    case (.name(let lengths), .string(let text)):
      lengths.contains(Names.trimmed(text).count)
    case (.note, .string(let text)):
      text.count <= SyncLimits.note
    default:
      true
    }
  }

  private static func ids(_ items: [JSONValue]) -> [UUID]? {
    var ids: [UUID] = []
    for item in items {
      guard case .string(let text) = item, let id = UUID(uuidString: text) else { return nil }
      ids.append(id)
    }
    return ids
  }
}

struct FieldRule {
  let kind: FieldKind
  let immutable: Bool

  static func mutable(_ kind: FieldKind) -> FieldRule {
    FieldRule(kind: kind, immutable: false)
  }

  // Set at creation and never changed.
  static func immutable(_ kind: FieldKind) -> FieldRule {
    FieldRule(kind: kind, immutable: true)
  }
}

extension RecordType {
  var schema: [FieldName: FieldRule] {
    switch self {
    case .member:
      [.name: .mutable(.name(SyncLimits.memberName))]
    case .household:
      [.listOrder: .mutable(.order)]
    case .list:
      [
        .name: .mutable(.name(SyncLimits.name)),
        .sectionOrder: .mutable(.order),
        .deleted: .mutable(.bool),
      ]
    case .section:
      [
        .listID: .immutable(.id),
        .name: .mutable(.name(SyncLimits.name)),
        .deleted: .mutable(.bool),
      ]
    case .store:
      [.name: .mutable(.name(SyncLimits.name)), .deleted: .mutable(.bool)]
    case .storeOrder:
      [
        .listID: .immutable(.id),
        .storeID: .immutable(.id),
        .sectionOrder: .mutable(.order),
        .deleted: .mutable(.bool),
      ]
    case .item:
      [
        .listID: .immutable(.id),
        .name: .mutable(.name(SyncLimits.itemName)),
        .sectionID: .mutable(.optionalID),
        .stores: .mutable(.idSet),
        .note: .mutable(.note),
        .photo: .mutable(.photo),
        .deleted: .mutable(.bool),
      ]
    case .entry:
      [
        .listID: .immutable(.id),
        .checked: .mutable(.bool),
        .addedBy: .mutable(.id),
        .addedAt: .mutable(.integer),
        .deleted: .mutable(.bool),
      ]
    }
  }
}
