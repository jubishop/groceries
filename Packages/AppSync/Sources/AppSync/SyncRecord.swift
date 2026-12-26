import Foundation

// A field's value. IDs are UUIDs on the phone and server, and uppercase UUID strings on the wire.
// `idsByClock` are IDs, each by the clock of the write that added it, `clocks` are clocks of
// several phones, one each, and `object` is any JSON object, which nothing here interprets.
public enum FieldValue: Hashable, Sendable {
  case null
  case bool(Bool)
  case integer(Int)
  case number(Double)
  case string(String)
  case id(UUID)
  case ids([UUID])
  case idsByClock([SyncClock: UUID])
  case clocks([SyncClock])
  case object([String: JSONValue])

  // A set of IDs, sorted by their uppercase strings as the wire sends it.
  public static func idSet(_ ids: some Sequence<UUID>) -> FieldValue {
    .ids(Set(ids).sorted { $0.uuidString < $1.uuidString })
  }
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

// A record's type and ID, which name it everywhere.
public struct RecordKey: Hashable, Sendable {
  public let type: RecordType
  public let id: UUID

  public init(type: RecordType, id: UUID) {
    self.type = type
    self.id = id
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

  public var key: RecordKey { RecordKey(type: type, id: id) }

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

  // A field's value, or for a field never written, what its type says it then reads as.
  public func value(_ name: FieldName) -> FieldValue {
    fields[name]?.value ?? type.rule(name)?.absent ?? .null
  }
}

// Typed reads of a record's fields, where one that holds another kind of value reads as empty.
extension SyncRecord {
  public func string(_ field: FieldName) -> String {
    guard case .string(let text) = value(field) else { return "" }
    return text
  }

  public func bool(_ field: FieldName) -> Bool {
    guard case .bool(let flag) = value(field) else { return false }
    return flag
  }

  public func integer(_ field: FieldName) -> Int? {
    guard case .integer(let number) = value(field) else { return nil }
    return number
  }

  public func number(_ field: FieldName) -> Double? {
    guard case .number(let number) = value(field) else { return nil }
    return number
  }

  public func id(_ field: FieldName) -> UUID? {
    guard case .id(let id) = value(field) else { return nil }
    return id
  }

  public func ids(_ field: FieldName) -> [UUID] {
    guard case .ids(let ids) = value(field) else { return [] }
    return ids
  }

  public func idsByClock(_ field: FieldName) -> [SyncClock: UUID] {
    guard case .idsByClock(let ids) = value(field) else { return [:] }
    return ids
  }

  public func clocks(_ field: FieldName) -> [SyncClock] {
    guard case .clocks(let clocks) = value(field) else { return [] }
    return clocks
  }

  public var deleted: Bool { bool(.deleted) }

  // The addresses of the photos this record names, in the order of its fields.
  public var photos: [String] {
    type.photoFields.compactMap { field in
      guard case .string(let address)? = fields[field]?.value else { return nil }
      return address
    }
  }
}
