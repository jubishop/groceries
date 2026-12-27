import Foundation

// A field's value. IDs are UUIDs on the phone and server, and uppercase UUID strings on the wire.
// `idsByClock` are IDs, each by the clock of the write that added it, `clocks` are clocks of
// several phones, one each, `object` is any JSON object, which nothing here interprets, and `items`
// are items by their IDs, those removed included.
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
  case items([UUID: SyncItem])

  // A set of IDs, sorted by their uppercase strings as the wire sends it.
  public static func idSet(_ ids: some Sequence<UUID>) -> FieldValue {
    .ids(Set(ids).sorted { $0.uuidString < $1.uuidString })
  }
}

// A field's value and the clock of the write that set it. In a field of items, each write has set
// only a part, which keeps its own clock inside, and the field's is that of the latest write to it.
public struct SyncField: Hashable, Sendable {
  public var value: FieldValue
  public var clock: SyncClock

  // A field of items never has an earlier clock than one inside it, whatever `clock` says, so
  // whoever looks for the greatest clock need not look inside.
  public init(_ value: FieldValue, clock: SyncClock) {
    self.value = value
    self.clock = clock
    if case .items(let items) = value, let latest = items.values.compactMap(\.latest).max() {
      self.clock = max(clock, latest)
    }
  }

  // A field of only these items, with the greatest clock in them, or nil when they have none.
  private init?(_ items: [UUID: SyncItem]) {
    guard let latest = items.values.compactMap(\.latest).max() else { return nil }
    self.init(.items(items), clock: latest)
  }

  // Merges another copy of this field, or a write to it, and returns whether anything changed. The
  // later clock's value wins, but items merge one by one, whichever copy has the later clock.
  mutating func merge(_ incoming: SyncField) -> Bool {
    guard case .items(var items) = value, case .items(let others) = incoming.value else {
      guard incoming.clock > clock else { return false }
      self = incoming
      return true
    }
    var changed = incoming.clock > clock
    for (id, other) in others {
      if var item = items[id] {
        guard item.merge(other) else { continue }
        items[id] = item
      } else {
        items[id] = other
      }
      changed = true
    }
    self = SyncField(.items(items), clock: max(clock, incoming.clock))
    return changed
  }

  // What this field holds that `earlier`, a copy of it from before a merge, doesn't, or nil for
  // nothing. A clock names a single write, so a value with the clock it had is as it was.
  func changes(since earlier: SyncField?) -> SyncField? {
    guard let earlier else { return self }
    guard case .items(let items) = value, case .items(let before) = earlier.value else {
      return clock == earlier.clock ? nil : self
    }
    var changed: [UUID: SyncItem] = [:]
    for (id, item) in items { changed[id] = item.changes(since: before[id]) }
    return SyncField(changed)
  }

  // This write to a field without the items it adds to `current`, or nil when it does nothing else.
  // It keeps its clock, even one that only an item it leaves out had.
  func withoutItems(addedTo current: SyncField?) -> SyncField? {
    guard case .items(let items) = value else { return self }
    var held: [UUID: SyncItem] = [:]
    if case .items(let items)? = current?.value { held = items }
    let kept = items.filter { id, item in item.isRemoved || held[id] != nil }
    return kept.isEmpty && !items.isEmpty ? nil : SyncField(.items(kept), clock: clock)
  }

  // What of this field the writes with these clocks set, or nil for nothing.
  func writes(where isIncluded: (SyncClock) -> Bool) -> SyncField? {
    guard case .items(let items) = value else { return isIncluded(clock) ? self : nil }
    return SyncField(items.compactMapValues { $0.writes(where: isIncluded) })
  }
}

// The fields of a record or of an item.
extension [FieldName: SyncField] {
  // The shared merge rule, for fields of a copy of the same thing, whole or as a write. For each
  // incoming field, it keeps the incoming value when there is no clock for that field yet or the
  // incoming clock is later. Otherwise the value here stays, including when the clocks are equal,
  // since a clock names a single write. Within a field of items, the rule holds for each field of
  // each item instead. It returns whether anything changed.
  mutating func merge(_ incoming: Self) -> Bool {
    var changed = false
    for (name, field) in incoming {
      if var own = self[name] {
        guard own.merge(field) else { continue }
        self[name] = own
      } else {
        self[name] = field
      }
      changed = true
    }
    return changed
  }

  func changes(since earlier: Self) -> Self {
    var changed: Self = [:]
    for (name, field) in self { changed[name] = field.changes(since: earlier[name]) }
    return changed
  }

  func writes(where isIncluded: (SyncClock) -> Bool) -> Self {
    compactMapValues { $0.writes(where: isIncluded) }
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

// A typed set of fields under a UUID, whole or, as a write, only the fields it sets, and of a field
// of items, only the items and their fields that it sets. A field never written has no entry in
// `fields`.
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

  // Merges fields of a copy of this record by the shared merge rule, and returns whether anything
  // changed.
  @discardableResult
  public mutating func merge(_ incoming: [FieldName: SyncField]) -> Bool {
    fields.merge(incoming)
  }

  // Only what this record holds that `earlier`, a copy of it from before a merge, doesn't: the
  // fields that changed, and of a field of items, the items and their fields that did.
  public func changes(since earlier: SyncRecord?) -> SyncRecord {
    SyncRecord(type: type, id: id, fields: fields.changes(since: earlier?.fields ?? [:]))
  }

  // Only what the writes with these clocks set: whole fields, and of a field of items, the items
  // and their fields.
  public func writes(where isIncluded: (SyncClock) -> Bool) -> SyncRecord {
    SyncRecord(type: type, id: id, fields: fields.writes(where: isIncluded))
  }

  // This write without the items it adds to `current`, the server's copy, or nil when it has none:
  // all of it that no limit on how many items a field holds can refuse.
  public func withoutItems(addedTo current: SyncRecord?) -> SyncRecord {
    var rest = self
    for (name, field) in fields {
      rest.fields[name] = field.withoutItems(addedTo: current?.fields[name])
    }
    return rest
  }

  // A field's value, or for a field never written, what its type says it then reads as.
  public func value(_ name: FieldName) -> FieldValue {
    fields[name]?.value ?? type.rule(name)?.absent ?? .null
  }
}

// What has fields: a record, or an item of a field that holds items.
public protocol FieldHolder {
  func value(_ name: FieldName) -> FieldValue
}

// Typed reads of fields, where one that holds another kind of value reads as empty.
extension FieldHolder {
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
}

extension SyncRecord: FieldHolder {
  // The items a field holds, by their IDs, without those removed. They have no order of their own,
  // so an app that shows them in one sorts them by a field.
  public func items(_ field: FieldName) -> [UUID: SyncItem] {
    guard case .items(let items) = value(field) else { return [:] }
    return items.filter { !$0.value.isRemoved }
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
