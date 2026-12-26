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
  // value of the wrong kind, and one outside its kind's limits.
  public init(
    pushed wire: WireRecord,
    in definition: SyncDefinition
  ) throws(RejectionReason) {
    guard let type = definition.type(wire.type) else { throw .unknownType }
    guard let id = UUID(uuidString: wire.id) else { throw .invalidID }
    var fields: [FieldName: SyncField] = [:]
    // In order, so a record with several faults always gets the same reason.
    for (key, field) in wire.fields.sorted(by: { $0.key < $1.key }) {
      let name = FieldName(rawValue: key)
      guard let rule = type.rule(name) else { throw .unknownField }
      let read = try Self.read(field, as: rule.kind)
      guard rule.kind.allows(read.value) else { throw .outsideLimits }
      fields[name] = read
    }
    self.init(type: type, id: id, fields: fields)
  }

  // Reads a record the server sent, or that a database here holds, or nil for a type this build
  // doesn't know. It leaves out the fields this build doesn't know, and skips the limits, which a
  // newer server may have raised.
  public init?(
    pulled wire: WireRecord,
    in definition: SyncDefinition
  ) throws(RejectionReason) {
    guard let type = definition.type(wire.type) else { return nil }
    guard let id = UUID(uuidString: wire.id) else { throw .invalidID }
    var fields: [FieldName: SyncField] = [:]
    for (key, field) in wire.fields.sorted(by: { $0.key < $1.key }) {
      let name = FieldName(rawValue: key)
      guard let rule = type.rule(name) else { continue }
      fields[name] = try Self.read(field, as: rule.kind)
    }
    self.init(type: type, id: id, fields: fields)
  }

  // Checks a pushed record against the server's copy, or nil when it has none. The record may not
  // change an immutable field, and must pass its type's own check.
  public func validate(against current: SyncRecord?) throws(RejectionReason) {
    for (name, field) in fields where type.rule(name)?.isImmutable == true {
      if let own = current?.fields[name], own.value != field.value { throw .immutableChanged }
    }
    var merged = current ?? SyncRecord(type: type, id: id)
    merged.merge(fields)
    try type.check(PushedRecord(pushed: self, current: current, merged: merged))
  }

  private static func read(
    _ wire: WireField,
    as kind: FieldKind
  ) throws(RejectionReason) -> SyncField {
    guard let clock = SyncClock(wire.clock) else { throw .invalidClock }
    guard let value = kind.read(wire.value) else { throw .invalidValue }
    return SyncField(value, clock: clock)
  }
}
