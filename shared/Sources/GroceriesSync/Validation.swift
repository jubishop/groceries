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
    guard let id = UUID(uuidString: wire.id) else { throw .invalidID }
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
  // change an immutable field, an item's ID must derive from its name, both as pushed and once
  // merged, a purchase's from its item, member, and time, a drag's from its item and view, a
  // sighting's from its store, member, and time, and an event's from its session and place there. An
  // event also needs every field but its location.
  public func validate(against current: SyncRecord?) throws(RejectionReason) {
    let schema = type.schema
    for (name, field) in fields where schema[name]?.immutable == true {
      if let own = current?.fields[name], own.value != field.value { throw .immutableChanged }
    }
    var merged = current ?? SyncRecord(type: type, id: id)
    merged.merge(fields)
    switch type {
    case .item:
      guard case .string(let name)? = merged.fields[.name]?.value, RecordID.item(name: name) == id
      else { throw .idNotDerived }
      if case .string(let pushed)? = fields[.name]?.value, RecordID.item(name: pushed) != id {
        throw .idNotDerived
      }
    case .purchase:
      guard case .id(let itemID)? = merged.fields[.itemID]?.value,
        case .id(let member)? = merged.fields[.boughtBy]?.value,
        case .integer(let time)? = merged.fields[.boughtAt]?.value,
        RecordID.purchase(itemID: itemID, boughtBy: member, at: time) == id
      else { throw .idNotDerived }
    case .drag:
      var store: UUID?
      switch merged.fields[.draggedIn]?.value {
      case .id(let id): store = id
      case .null: break
      default: throw .idNotDerived
      }
      guard case .id(let itemID)? = merged.fields[.itemID]?.value,
        RecordID.drag(of: itemID, in: store) == id
      else { throw .idNotDerived }
    case .sighting:
      guard case .id(let store)? = merged.fields[.storeID]?.value,
        case .id(let member)? = merged.fields[.memberID]?.value,
        case .integer(let time)? = merged.fields[.foundAt]?.value,
        RecordID.sighting(of: member, in: store, at: time) == id
      else { throw .idNotDerived }
    case .event:
      guard case .id(let session)? = merged.fields[.session]?.value,
        case .integer(let number)? = merged.fields[.number]?.value,
        RecordID.event(in: session, number: number) == id
      else { throw .idNotDerived }
      for name in [FieldName.memberID, .happenedAt, .kind, .payload]
      where merged.fields[name] == nil {
        throw .invalidValue
      }
    case .member, .store, .entry:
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
  // A string of at most that many characters.
  case text(Int)
  case bool
  case integer
  // A number of degrees within the range, or null.
  case coordinate(ClosedRange<Double>)
  case id
  case idOrNull
  // Distinct IDs sorted by their uppercase strings.
  case idSet
  // Distinct IDs in an order of their own.
  case idList
  // An object from distinct clocks to IDs.
  case renames
  // Clocks of distinct members, sorted by those members' uppercase strings.
  case clocks
  // A photo address or null.
  case photo
  // Any JSON object.
  case object

  func read(_ json: JSONValue) -> FieldValue? {
    switch (self, json) {
    case (.name, .string(let text)), (.text, .string(let text)):
      return .string(text)
    case (.bool, .bool(let flag)):
      return .bool(flag)
    case (.integer, .integer(let number)):
      return .integer(number)
    case (.coordinate, .null), (.idOrNull, .null), (.photo, .null):
      return .null
    // JSON writes a whole number of degrees without a fraction, which reads as an integer.
    case (.coordinate, .integer(let number)):
      return .number(Double(number))
    case (.coordinate, .number(let number)):
      return .number(number)
    case (.id, .string(let text)), (.idOrNull, .string(let text)):
      guard let id = UUID(uuidString: text) else { return nil }
      return .id(id)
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
    case (.renames, .object(let members)):
      return Self.renames(members)
    case (.object, .object(let members)):
      return .object(members)
    default:
      return nil
    }
  }

  func allows(_ value: FieldValue) -> Bool {
    switch (self, value) {
    case (.name(let lengths), .string(let text)):
      lengths.contains(Names.trimmed(text).count)
    case (.text(let length), .string(let text)):
      text.count <= length
    case (.coordinate(let degrees), .number(let number)):
      degrees.contains(number)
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

  private static func clocks(_ items: [JSONValue]) -> FieldValue? {
    var clocks: [SyncClock] = []
    for item in items {
      guard case .string(let text) = item, let clock = SyncClock(text) else { return nil }
      if let last = clocks.last, last.member.uuidString >= clock.member.uuidString { return nil }
      clocks.append(clock)
    }
    return .clocks(clocks)
  }

  private static func renames(_ members: [String: JSONValue]) -> FieldValue? {
    var renames: [SyncClock: UUID] = [:]
    for (key, value) in members {
      guard let clock = SyncClock(key), renames[clock] == nil, case .string(let text) = value,
        let id = UUID(uuidString: text)
      else { return nil }
      renames[clock] = id
    }
    return .renames(renames)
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
    case .store:
      [
        .name: .mutable(.name(SyncLimits.storeName)),
        .address: .mutable(.text(SyncLimits.address)),
        .latitude: .mutable(.coordinate(-90...90)),
        .longitude: .mutable(.coordinate(-180...180)),
        .includesItemsWithoutStores: .mutable(.bool),
        .deleted: .mutable(.bool),
      ]
    case .item:
      [
        .name: .mutable(.name(SyncLimits.itemName)),
        .stores: .mutable(.idSet),
        .note: .mutable(.text(SyncLimits.note)),
        // The server takes any key, since a newer build's clip art may hold drawings it doesn't know.
        .art: .mutable(.text(SyncLimits.art)),
        .photo: .mutable(.photo),
        .renamedTo: .mutable(.renames),
        .deleted: .mutable(.bool),
      ]
    case .entry:
      [
        .checked: .mutable(.bool),
        .addedBy: .mutable(.id),
        .addedAt: .mutable(.integer),
        .cartedBy: .mutable(.id),
        .cartedAt: .mutable(.integer),
        .cartedIn: .mutable(.idOrNull),
        .deleted: .mutable(.bool),
      ]
    case .purchase:
      [
        .itemID: .immutable(.id),
        .boughtBy: .immutable(.id),
        .boughtAt: .immutable(.integer),
        // Absent when no store is known, so a copy of the purchase that names one adds it.
        .boughtIn: .immutable(.id),
        // Copied from the entry with its clocks, since two phones that clear one entry can hold
        // different adds of it, of which the later wins.
        .addedBy: .mutable(.id),
        .addedAt: .mutable(.integer),
      ]
    case .drag:
      [
        .itemID: .immutable(.id),
        // Null for All.
        .draggedIn: .immutable(.idOrNull),
        .order: .mutable(.idList),
        .seen: .mutable(.clocks),
      ]
    case .sighting:
      [
        .storeID: .immutable(.id),
        .memberID: .immutable(.id),
        .foundAt: .immutable(.integer),
      ]
    case .event:
      [
        .session: .immutable(.id),
        // Its place in the session.
        .number: .immutable(.integer),
        .memberID: .immutable(.id),
        .happenedAt: .immutable(.integer),
        // The server takes any kind, with any payload, so a new kind needs no server change.
        .kind: .immutable(.text(SyncLimits.eventKind)),
        .payload: .immutable(.object),
        // Where the phone last was, absent before the app has found it.
        .location: .immutable(.object),
      ]
    }
  }
}
