import AppSync
import Foundation
import GRDB

// How a record type's table holds its records, and the reads of them that an app builds its own on.
// Each field is in a value column named for it, with a clock column beside it. A null clock means
// the field was never written. IDs are uppercase UUID strings, booleans are 0 or 1, and arrays,
// objects, and items are JSON, items as the wire sends them, each of their fields with its clock.
public enum RecordColumns {
  public enum Failure: Error, Equatable {
    case malformedColumn(type: RecordType, column: String)
    case wrongValue(type: RecordType, field: FieldName)
  }

  public static func fetch(
    _ type: RecordType,
    id: UUID,
    in db: Database
  ) throws -> SyncRecord? {
    let sql = "SELECT * FROM \(quotedTable(type)) WHERE id = ?"
    guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.uuidString]) else { return nil }
    return try record(type, from: row)
  }

  public static func fetchAll(_ type: RecordType, in db: Database) throws -> [SyncRecord] {
    let sql = "SELECT * FROM \(quotedTable(type))"
    return try Row.fetchAll(db, sql: sql).map { try record(type, from: $0) }
  }

  // The records of a type whose field holds this ID.
  public static func fetchAll(
    _ type: RecordType,
    where field: FieldName,
    is id: UUID,
    in db: Database
  ) throws -> [SyncRecord] {
    try fetchAll(type, where: field, isAmong: [id], in: db)
  }

  // The records of a type whose field holds one of these IDs.
  public static func fetchAll(
    _ type: RecordType,
    where field: FieldName,
    isAmong ids: some Collection<UUID>,
    in db: Database
  ) throws -> [SyncRecord] {
    guard !ids.isEmpty else { return [] }
    let marks = Array(repeating: "?", count: ids.count).joined(separator: ", ")
    let sql = """
      SELECT * FROM \(quotedTable(type))
      WHERE \(field.rawValue.quotedDatabaseIdentifier) IN (\(marks))
      """
    let arguments = StatementArguments(ids.map(\.uuidString))
    return try Row.fetchAll(db, sql: sql, arguments: arguments).map { try record(type, from: $0) }
  }

  // Merges a write, or a whole record, into its table with the shared merge rule, and returns what
  // changed, or nil when nothing did.
  @discardableResult
  static func merge(_ write: SyncRecord, in db: Database) throws -> SyncRecord? {
    let held = try fetch(write.type, id: write.id, in: db)
    var record = held ?? SyncRecord(type: write.type, id: write.id)
    guard record.merge(write.fields) else { return nil }
    try save(record, in: db)
    let changes = record.changes(since: held)
    // A late write to a removed item changes nothing but its field's clock.
    return changes.fields.isEmpty ? nil : changes
  }

  // Leaves the phone's copy of a record with no items but those in `current`, the server's copy, and
  // in `rest`, the writes it is yet to take, and merges in their other fields. It makes no copy of a
  // record that neither the phone nor the server's answer has.
  static func replaceItems(
    of key: RecordKey,
    with current: SyncRecord?,
    and rest: SyncRecord,
    in db: Database
  ) throws {
    guard var record = try fetch(key.type, id: key.id, in: db) ?? current else { return }
    for (field, kind) in fields(key.type) {
      if case .items = kind { record.fields[field] = nil }
    }
    if let current { record.merge(current.fields) }
    record.merge(rest.fields)
    try save(record, in: db)
  }

  static func delete(_ key: RecordKey, in db: Database) throws {
    try db.execute(
      sql: "DELETE FROM \(quotedTable(key.type)) WHERE id = ?",
      arguments: [key.id.uuidString]
    )
  }

  static func deleteAll(_ type: RecordType, in db: Database) throws {
    try db.execute(sql: "DELETE FROM \(quotedTable(type))")
  }

  static func save(_ record: SyncRecord, in db: Database) throws {
    var columns = ["id"]
    var values: [(any DatabaseValueConvertible)?] = [record.id.uuidString]
    for (field, kind) in fields(record.type) {
      columns += [field.rawValue, clock(field)]
      guard let written = record.fields[field] else {
        values += [nil, nil]
        continue
      }
      guard let value = try stored(written.value, as: kind) else {
        throw Failure.wrongValue(type: record.type, field: field)
      }
      values += [value, written.clock.description]
    }
    let names = columns.map(\.quotedDatabaseIdentifier).joined(separator: ", ")
    let marks = Array(repeating: "?", count: columns.count).joined(separator: ", ")
    try db.execute(
      sql: """
        INSERT OR REPLACE INTO \(quotedTable(record.type)) (\(names))
        VALUES (\(marks))
        """,
      arguments: StatementArguments(values)
    )
  }

  static func table(_ type: RecordType) -> String { type.rawValue }

  static func quotedTable(_ type: RecordType) -> String { table(type).quotedDatabaseIdentifier }

  static func clock(_ field: FieldName) -> String { field.rawValue + "Clock" }

  static func fields(_ type: RecordType) -> [(name: FieldName, kind: FieldKind)] {
    type.fieldNames.compactMap { name in type.rule(name).map { (name, $0.kind) } }
  }

  // How a kind's column is declared.
  static func column(_ kind: FieldKind) -> SyncTables.Column {
    switch kind {
    case .name, .text, .digits, .id, .member, .idSet, .idList, .idsByClock, .clocks, .photo,
      .object, .items:
      .text
    case .bool, .integer: .integer
    case .number: .number
    case .dateOrTime: .dateOrTime
    case .optional(let kind): column(kind)
    }
  }

  private static func record(_ type: RecordType, from row: Row) throws -> SyncRecord {
    guard let text: String = row["id"], let id = UUID(uuidString: text) else {
      throw Failure.malformedColumn(type: type, column: "id")
    }
    var record = SyncRecord(type: type, id: id)
    for (field, kind) in fields(type) {
      let clockColumn = clock(field)
      guard let clockText: String = row[clockColumn] else { continue }
      guard let clock = SyncClock(clockText) else {
        throw Failure.malformedColumn(type: type, column: clockColumn)
      }
      guard let value = try value(row[field.rawValue], as: kind) else {
        throw Failure.malformedColumn(type: type, column: field.rawValue)
      }
      record.fields[field] = SyncField(value, clock: clock)
    }
    return record
  }

  // The column's contents for a field's value, or nil for a value of the wrong kind.
  private static func stored(_ value: FieldValue, as kind: FieldKind) throws -> DatabaseValue? {
    switch (kind, value) {
    case (.optional, .null):
      .null
    case (.optional(let kind), _):
      try stored(value, as: kind)
    case (.name, .string(let text)), (.text, .string(let text)), (.digits, .string(let text)),
      (.photo, .string(let text)), (.dateOrTime, .string(let text)):
      text.databaseValue
    case (.bool, .bool(let flag)):
      flag.databaseValue
    case (.integer, .integer(let number)), (.dateOrTime, .integer(let number)):
      number.databaseValue
    case (.number, .number(let number)):
      number.databaseValue
    case (.id, .id(let id)), (.member, .id(let id)):
      id.uuidString.databaseValue
    case (.idSet, .ids(let ids)), (.idList, .ids(let ids)):
      try json(ids.map(\.uuidString))
    case (.idsByClock, .idsByClock(let ids)):
      try json(
        Dictionary(uniqueKeysWithValues: ids.map { ($0.key.description, $0.value.uuidString) })
      )
    case (.clocks, .clocks(let clocks)):
      try json(clocks.map(\.description))
    case (.object, .object(let members)):
      try json(members)
    case (.items, .items):
      try items(value, as: kind)
    default:
      nil
    }
  }

  // An items column's contents, or nil when reading them back would lose a field that the kind lacks
  // or one that holds another kind's value.
  private static func items(_ value: FieldValue, as kind: FieldKind) throws -> DatabaseValue? {
    let members = JSONValue(value)
    return kind.value(stored: members) == value ? try json(members) : nil
  }

  private static func json(_ value: some Encodable) throws -> DatabaseValue {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self).databaseValue
  }

  // A field's value from its column, or nil when the column doesn't hold one of its kind.
  private static func value(_ stored: DatabaseValue, as kind: FieldKind) throws -> FieldValue? {
    switch (kind, stored.storage) {
    case (.optional, .null):
      return .null
    case (.optional(let kind), _):
      return try value(stored, as: kind)
    case (.name, .string(let text)), (.text, .string(let text)), (.digits, .string(let text)),
      (.photo, .string(let text)), (.dateOrTime, .string(let text)):
      return .string(text)
    case (.bool, .int64(let number)):
      return .bool(number != 0)
    case (.integer, .int64(let number)), (.dateOrTime, .int64(let number)):
      return .integer(Int(number))
    case (.number, .double(let number)):
      return .number(number)
    case (.id, .string(let text)), (.member, .string(let text)):
      return UUID(uuidString: text).map(FieldValue.id)
    case (.idSet, .string(let text)), (.idList, .string(let text)):
      let texts = try decode([String].self, text)
      let ids = texts.compactMap(UUID.init(uuidString:))
      return ids.count == texts.count ? .ids(ids) : nil
    case (.idsByClock, .string(let text)):
      var ids: [SyncClock: UUID] = [:]
      for (key, value) in try decode([String: String].self, text) {
        guard let clock = SyncClock(key), let id = UUID(uuidString: value) else { return nil }
        ids[clock] = id
      }
      return .idsByClock(ids)
    case (.clocks, .string(let text)):
      let texts = try decode([String].self, text)
      let clocks = texts.compactMap(SyncClock.init)
      return clocks.count == texts.count ? .clocks(clocks) : nil
    case (.object, .string(let text)):
      return .object(try decode([String: JSONValue].self, text))
    case (.items, .string(let text)):
      return kind.value(stored: try decode(JSONValue.self, text))
    default:
      return nil
    }
  }

  private static func decode<Value: Decodable>(_ type: Value.Type, _ text: String) throws -> Value {
    try JSONDecoder().decode(type, from: Data(text.utf8))
  }
}
