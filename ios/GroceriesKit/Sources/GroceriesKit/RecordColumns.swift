import Foundation
import GRDB
import GroceriesSync

// How a record type's table holds its records: each field in a value column named for it and a
// clock column beside it. A null clock means the field was never written. IDs are uppercase UUID
// strings, booleans are 0 or 1, arrays of IDs or clocks are JSON arrays of them, and renames are JSON
// objects from clocks to IDs.
enum RecordColumns {
  enum Kind {
    case text
    case textOrNull
    case bool
    case integer
    case numberOrNull
    case id
    case idOrNull
    case ids
    case renames
    case clocks
  }

  enum Failure: Error, Equatable {
    case malformedColumn(type: RecordType, column: String)
    case wrongValue(type: RecordType, field: FieldName)
  }

  static func table(_ type: RecordType) -> String { type.rawValue }

  static func clock(_ field: FieldName) -> String { field.rawValue + "Clock" }

  // The fields of each record type, as the shared package's schema defines them.
  static func fields(_ type: RecordType) -> KeyValuePairs<FieldName, Kind> {
    switch type {
    case .member:
      [.name: .text]
    case .store:
      [
        .name: .text, .address: .text, .latitude: .numberOrNull, .longitude: .numberOrNull,
        .includesItemsWithoutStores: .bool, .deleted: .bool,
      ]
    case .item:
      [
        .name: .text, .stores: .ids, .note: .text, .art: .text, .photo: .textOrNull,
        .renamedTo: .renames, .deleted: .bool,
      ]
    case .entry:
      [
        .checked: .bool, .addedBy: .id, .addedAt: .integer, .cartedBy: .id, .cartedAt: .integer,
        .cartedIn: .idOrNull, .deleted: .bool,
      ]
    case .purchase:
      [
        .itemID: .id, .boughtBy: .id, .boughtAt: .integer, .boughtIn: .id, .addedBy: .id,
        .addedAt: .integer,
      ]
    case .drag:
      [.itemID: .id, .draggedIn: .idOrNull, .order: .ids, .seen: .clocks]
    case .sighting:
      [.storeID: .id, .memberID: .id, .foundAt: .integer]
    case .event:
      // The phone keeps no events once they are sent.
      [:]
    }
  }

  static func fetch(_ type: RecordType, id: UUID, in db: Database) throws -> SyncRecord? {
    let sql = "SELECT * FROM \(table(type).quotedDatabaseIdentifier) WHERE id = ?"
    guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.uuidString]) else { return nil }
    return try record(type, from: row)
  }

  static func fetchAll(_ type: RecordType, in db: Database) throws -> [SyncRecord] {
    let sql = "SELECT * FROM \(table(type).quotedDatabaseIdentifier)"
    return try Row.fetchAll(db, sql: sql).map { try record(type, from: $0) }
  }

  // The records of a type whose field holds this ID, such as the purchases made in a store.
  static func fetchAll(
    _ type: RecordType,
    where field: FieldName,
    is id: UUID,
    in db: Database
  ) throws -> [SyncRecord] {
    let sql = """
      SELECT * FROM \(table(type).quotedDatabaseIdentifier)
      WHERE \(field.rawValue.quotedDatabaseIdentifier) = ?
      """
    return try Row.fetchAll(db, sql: sql, arguments: [id.uuidString])
      .map {
        try record(type, from: $0)
      }
  }

  // The purchases of the items with these IDs.
  static func purchases(of itemIDs: some Collection<UUID>, in db: Database) throws -> [SyncRecord] {
    guard !itemIDs.isEmpty else { return [] }
    let marks = Array(repeating: "?", count: itemIDs.count).joined(separator: ", ")
    let sql = "SELECT * FROM \"purchase\" WHERE itemID IN (\(marks))"
    let arguments = StatementArguments(itemIDs.map(\.uuidString))
    return try Row.fetchAll(db, sql: sql, arguments: arguments)
      .map {
        try record(.purchase, from: $0)
      }
  }

  // Merges a write, or a whole record, into its table with the shared merge rule, and returns the
  // fields that changed, or nil when none did.
  @discardableResult
  static func merge(_ write: SyncRecord, in db: Database) throws -> SyncRecord? {
    let held =
      try fetch(write.type, id: write.id, in: db) ?? SyncRecord(type: write.type, id: write.id)
    var record = held
    guard record.merge(write.fields) else { return nil }
    try save(record, in: db)
    // A clock names a single write, so a field with the clock it had is as it was.
    record.fields = record.fields.filter { name, field in
      held.fields[name]?.clock != field.clock
    }
    return record
  }

  static func delete(_ type: RecordType, id: UUID, in db: Database) throws {
    try db.execute(
      sql: "DELETE FROM \(table(type).quotedDatabaseIdentifier) WHERE id = ?",
      arguments: [id.uuidString]
    )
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
        INSERT OR REPLACE INTO \(table(record.type).quotedDatabaseIdentifier) (\(names))
        VALUES (\(marks))
        """,
      arguments: StatementArguments(values)
    )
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
  private static func stored(
    _ value: FieldValue,
    as kind: Kind
  ) throws -> DatabaseValue? {
    switch (kind, value) {
    case (.text, .string(let text)), (.textOrNull, .string(let text)):
      text.databaseValue
    case (.textOrNull, .null), (.numberOrNull, .null), (.idOrNull, .null):
      .null
    case (.bool, .bool(let flag)):
      flag.databaseValue
    case (.integer, .integer(let number)):
      number.databaseValue
    case (.numberOrNull, .number(let number)):
      number.databaseValue
    case (.id, .id(let id)), (.idOrNull, .id(let id)):
      id.uuidString.databaseValue
    case (.ids, .ids(let ids)):
      String(decoding: try JSONEncoder().encode(ids.map(\.uuidString)), as: UTF8.self)
        .databaseValue
    case (.renames, .renames(let renames)):
      String(decoding: try JSONEncoder().encode(texts(renames)), as: UTF8.self).databaseValue
    case (.clocks, .clocks(let clocks)):
      String(decoding: try JSONEncoder().encode(clocks.map(\.description)), as: UTF8.self)
        .databaseValue
    default:
      nil
    }
  }

  // A field's value from its column, or nil when the column doesn't hold one of its kind.
  private static func value(_ stored: DatabaseValue, as kind: Kind) throws -> FieldValue? {
    switch (kind, stored.storage) {
    case (.text, .string(let text)), (.textOrNull, .string(let text)):
      return .string(text)
    case (.textOrNull, .null), (.numberOrNull, .null), (.idOrNull, .null):
      return .null
    case (.bool, .int64(let number)):
      return .bool(number != 0)
    case (.integer, .int64(let number)):
      return .integer(Int(number))
    case (.numberOrNull, .double(let number)):
      return .number(number)
    case (.id, .string(let text)), (.idOrNull, .string(let text)):
      guard let id = UUID(uuidString: text) else { return nil }
      return .id(id)
    case (.ids, .string(let text)):
      let strings = try JSONDecoder().decode([String].self, from: Data(text.utf8))
      var ids: [UUID] = []
      for string in strings {
        guard let id = UUID(uuidString: string) else { return nil }
        ids.append(id)
      }
      return .ids(ids)
    case (.renames, .string(let text)):
      return renames(try JSONDecoder().decode([String: String].self, from: Data(text.utf8)))
    case (.clocks, .string(let text)):
      let strings = try JSONDecoder().decode([String].self, from: Data(text.utf8))
      var clocks: [SyncClock] = []
      for string in strings {
        guard let clock = SyncClock(string) else { return nil }
        clocks.append(clock)
      }
      return .clocks(clocks)
    default:
      return nil
    }
  }

  private static func texts(_ renames: [SyncClock: UUID]) -> [String: String] {
    var texts: [String: String] = [:]
    for (clock, id) in renames { texts[clock.description] = id.uuidString }
    return texts
  }

  private static func renames(_ texts: [String: String]) -> FieldValue? {
    var renames: [SyncClock: UUID] = [:]
    for (key, text) in texts {
      guard let clock = SyncClock(key), let id = UUID(uuidString: text) else { return nil }
      renames[clock] = id
    }
    return .renames(renames)
  }
}
