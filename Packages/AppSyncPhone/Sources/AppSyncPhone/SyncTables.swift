import AppSync
import Foundation
import GRDB

// What an app's migrations make for sync. The app owns its database and registers every migration
// in its own DatabaseMigrator, in one order with those of its own tables, and none of these reads
// the app's current definition: a shipped migration never changes, while the definition does. A
// PhoneStore checks that the tables it opens on match the definition.
public enum SyncTables {
  // How a field's column is declared.
  public enum Column: String, Sendable {
    // Text, digits, IDs, photos, items, and lists and objects of any kind.
    case text = "TEXT"
    // Booleans, as 0 or 1, and whole numbers.
    case integer = "INTEGER"
    case number = "REAL"
    // A dateOrTime, whose column keeps a date's text and a time's number apart.
    case dateOrTime = ""
  }

  // Makes the tables that every app has: `syncState`, with the phone's ID and `latest` clock, who
  // uses it, and how far sync has come; `outbox`, the writes that wait for a push, numbered by the
  // edit that made them; and `photo`, each a JPEG by its address, with whether it has reached the
  // server.
  public static func create(in db: Database) throws {
    try db.execute(
      sql: """
        CREATE TABLE "syncState" (
          "id" INTEGER PRIMARY KEY NOT NULL CHECK ("id" = 1),
          "phoneID" TEXT NOT NULL,
          "memberID" TEXT,
          "latestTime" INTEGER NOT NULL,
          "latestCounter" INTEGER NOT NULL,
          "cursor" TEXT,
          "reconciling" INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE "outbox" (
          "seq" INTEGER PRIMARY KEY AUTOINCREMENT,
          "edit" INTEGER NOT NULL,
          "record" TEXT NOT NULL,
          "photo" TEXT
        );
        CREATE TABLE "photo" (
          "address" TEXT PRIMARY KEY NOT NULL,
          "jpeg" BLOB NOT NULL,
          "uploaded" INTEGER NOT NULL
        );
        """
    )
  }

  // Adds to `syncState` the device that the phone's ID was made on, by which `PhoneStore` tells a
  // copy of another phone's database. Every app calls it once after `create`, which shipped without
  // it: in the same migration if no build has shipped that yet, and otherwise in a new one.
  public static func addDevice(in db: Database) throws {
    try db.execute(sql: "ALTER TABLE \"syncState\" ADD COLUMN \"deviceID\" TEXT")
  }

  // Makes a record type's table, named for the type, with a value column and a clock column for
  // each field.
  public static func createRecords(
    of type: String,
    _ fields: KeyValuePairs<String, Column>,
    in db: Database
  ) throws {
    let columns = ["\"id\" TEXT PRIMARY KEY NOT NULL"] + fields.flatMap(Self.columns)
    try db.execute(
      sql: "CREATE TABLE \(type.quotedDatabaseIdentifier) (\(columns.joined(separator: ", ")))"
    )
  }

  // Adds fields to a record type's table. Earlier builds skipped these fields in what they pulled,
  // so follow it with `reconcile` when phones may already have pulled them.
  public static func addFields(
    _ fields: KeyValuePairs<String, Column>,
    to type: String,
    in db: Database
  ) throws {
    for column in fields.flatMap(Self.columns) {
      try db.execute(
        sql: "ALTER TABLE \(type.quotedDatabaseIdentifier) ADD COLUMN \(column)"
      )
    }
  }

  // Has the phone push every record it holds and then pull every one again, once, which brings a
  // new type's or field's values that earlier builds skipped. A new field of the items in a field
  // needs only this, since it has no column of its own.
  public static func reconcile(in db: Database) throws {
    try db.execute(sql: "UPDATE \"syncState\" SET \"cursor\" = NULL, \"reconciling\" = 1")
  }

  private static func columns(_ field: String, _ column: Column) -> [String] {
    [
      "\(field.quotedDatabaseIdentifier) \(column.rawValue)",
      "\("\(field)Clock".quotedDatabaseIdentifier) TEXT",
    ]
  }

  // Throws unless the database holds what sync needs for the definition's records.
  static func check(_ definition: SyncDefinition, in db: Database) throws {
    let shared = [
      (
        "syncState",
        [
          "phoneID", "memberID", "latestTime", "latestCounter", "cursor", "reconciling", "deviceID",
        ]
      ),
      ("outbox", ["seq", "edit", "record", "photo"]),
      ("photo", ["address", "jpeg", "uploaded"]),
    ]
    for (table, columns) in shared {
      let held = try columnTypes(of: table, in: db)
      for column in columns where held[column] == nil {
        throw SyncTablesMismatch(table: table, column: column)
      }
    }
    for type in definition.typesInFeeds {
      let table = RecordColumns.table(type)
      let held = try columnTypes(of: table, in: db)
      guard held["id"] != nil else { throw SyncTablesMismatch(table: table, column: "id") }
      for (field, kind) in RecordColumns.fields(type) {
        let clock = RecordColumns.clock(field)
        guard held[clock] != nil else { throw SyncTablesMismatch(table: table, column: clock) }
        guard held[field.rawValue] == RecordColumns.column(kind).rawValue else {
          throw SyncTablesMismatch(table: table, column: field.rawValue)
        }
      }
    }
  }

  private static func columnTypes(of table: String, in db: Database) throws -> [String: String] {
    guard try db.tableExists(table) else { return [:] }
    return Dictionary(
      uniqueKeysWithValues: try db.columns(in: table).map { ($0.name, $0.type) }
    )
  }
}

// A table that the app's migrations left without a column that sync needs, or with one of another
// type.
public struct SyncTablesMismatch: Error, Hashable {
  public let table: String
  public let column: String
}
