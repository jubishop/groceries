import Foundation

// Why the server refused a pushed record. The phone reports it, and retries a missing photo as the
// photo rules say.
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
  // value of the wrong kind, and one outside its kind's limits, in items as in the record itself.
  // `validate` counts the items.
  public init(
    pushed wire: WireRecord,
    in definition: SyncDefinition
  ) throws(RejectionReason) {
    guard let type = definition.type(wire.type) else { throw .unknownType }
    guard let id = UUID(uuidString: wire.id) else { throw .invalidID }
    let fields = try FieldReader(isPushed: true).fields(wire.fields) { type.rule($0)?.kind }
    self.init(type: type, id: id, fields: fields)
  }

  // Reads a record the server sent, or that a database here holds, or nil for a type this build
  // doesn't know. It leaves out the fields this build doesn't know, an item's included, and skips
  // the limits, which a newer server may have raised.
  public init?(
    pulled wire: WireRecord,
    in definition: SyncDefinition
  ) throws(RejectionReason) {
    guard let type = definition.type(wire.type) else { return nil }
    guard let id = UUID(uuidString: wire.id) else { throw .invalidID }
    let fields = try FieldReader(isPushed: false).fields(wire.fields) { type.rule($0)?.kind }
    self.init(type: type, id: id, fields: fields)
  }

  // Checks a pushed record against the server's copy, or nil when it has none. The record may not
  // change an immutable field, nor add items past a field's limit, and must pass its type's own
  // check. A copy that whoever pushed the record can't see takes any number of items: a refusal
  // could send none back, without which the phone can't tell the items it added from those it
  // changed, and would lose both.
  public func validate(
    against current: SyncRecord?,
    isSeen: Bool = true
  ) throws(RejectionReason) {
    for (name, field) in fields where type.rule(name)?.isImmutable == true {
      if let own = current?.fields[name], own.value != field.value { throw .immutableChanged }
    }
    var merged = current ?? SyncRecord(type: type, id: id)
    merged.merge(fields)
    for name in fields.keys where isSeen {
      guard case .items(let most, _)? = type.rule(name)?.kind else { continue }
      // A copy from before a release lowered the limit still takes writes that add none.
      guard merged.items(name).count <= max(most, current?.items(name).count ?? 0) else {
        throw .outsideLimits
      }
    }
    try type.check(PushedRecord(pushed: self, current: current, merged: merged))
  }
}

extension FieldKind {
  // The value that JSON from this phone's own database holds for a field of this kind, without the
  // items' fields that this build doesn't know, or nil when it holds another kind's.
  public func value(stored json: JSONValue) -> FieldValue? {
    do {
      return try FieldReader(isPushed: false).value(json, as: self)
    } catch {
      return nil
    }
  }
}

// Reads the fields of a record, and of the items in it, from JSON.
private struct FieldReader {
  // Whether a phone pushed them to the server, which refuses a field it doesn't know and a value
  // outside its kind's limits. Anything else reading them leaves such a field out, and takes such a
  // value.
  let isPushed: Bool

  func fields(
    _ wire: [String: WireField],
    kind: (FieldName) -> FieldKind?
  ) throws(RejectionReason) -> [FieldName: SyncField] {
    var fields: [FieldName: SyncField] = [:]
    // In order, so a record with several faults always gets the same reason.
    for (key, field) in wire.sorted(by: { $0.key < $1.key }) {
      let name = FieldName(rawValue: key)
      guard let kind = kind(name) else {
        if isPushed { throw .unknownField }
        continue
      }
      guard let clock = SyncClock(field.clock) else { throw .invalidClock }
      fields[name] = SyncField(try value(field.value, as: kind), clock: clock)
    }
    return fields
  }

  func value(_ json: JSONValue, as kind: FieldKind) throws(RejectionReason) -> FieldValue {
    if case .items(_, let kinds) = kind { return .items(try items(json, kinds)) }
    guard let value = kind.read(json) else { throw .invalidValue }
    if isPushed, !kind.allows(value) { throw .outsideLimits }
    return value
  }

  private func items(
    _ json: JSONValue,
    _ kinds: [FieldName: FieldKind]
  ) throws(RejectionReason) -> [UUID: SyncItem] {
    guard case .object(let members) = json else { throw .invalidValue }
    var items: [UUID: SyncItem] = [:]
    for (key, item) in members.sorted(by: { $0.key < $1.key }) {
      guard let id = UUID(uuidString: key), items[id] == nil else { throw .invalidValue }
      switch item {
      case .string(let text):
        guard let clock = SyncClock(text) else { throw .invalidClock }
        items[id] = .removed(clock)
      case .object(let members):
        var wire: [String: WireField] = [:]
        for (name, json) in members {
          guard let field = WireField(json) else { throw .invalidValue }
          wire[name] = field
        }
        items[id] = .held(try fields(wire) { kinds[$0] })
      default:
        throw .invalidValue
      }
    }
    return items
  }
}
