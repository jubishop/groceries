import Foundation
import GRDB

// The phone's local database, which keeps the household's lists so the app works offline. The
// schema changes only through migrations that `migrator` registers in order: once a build that
// ran a migration ships, that migration never changes.
public struct AppDatabase: Sendable {
  let writer: any DatabaseWriter

  // Opens the database in `directory`, creating the directory and the database as needed, and
  // migrates it to the current schema.
  public init(directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
    let pool = try DatabasePool(path: path)
    try Self.migrator.migrate(pool)
    writer = pool
  }

  private static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    // A table per record type, named for it, with a value column and a clock column per field, as
    // `RecordColumns` reads and writes them. A field never written has a null clock. `syncState`
    // holds the phone's member ID and `latest` clock once the person enters a name.
    migrator.registerMigration("records") { db in
      try db.execute(
        sql: """
          CREATE TABLE "member" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "name" TEXT, "nameClock" TEXT
          );
          CREATE TABLE "household" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "listOrder" TEXT, "listOrderClock" TEXT
          );
          CREATE TABLE "list" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "name" TEXT, "nameClock" TEXT,
            "sectionOrder" TEXT, "sectionOrderClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE TABLE "section" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "listID" TEXT, "listIDClock" TEXT,
            "name" TEXT, "nameClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE INDEX "section_listID" ON "section"("listID");
          CREATE TABLE "store" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "name" TEXT, "nameClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE TABLE "storeOrder" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "listID" TEXT, "listIDClock" TEXT,
            "storeID" TEXT, "storeIDClock" TEXT,
            "sectionOrder" TEXT, "sectionOrderClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE INDEX "storeOrder_listID" ON "storeOrder"("listID");
          CREATE TABLE "item" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "listID" TEXT, "listIDClock" TEXT,
            "name" TEXT, "nameClock" TEXT,
            "sectionID" TEXT, "sectionIDClock" TEXT,
            "stores" TEXT, "storesClock" TEXT,
            "note" TEXT, "noteClock" TEXT,
            "photo" TEXT, "photoClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE INDEX "item_listID" ON "item"("listID");
          CREATE TABLE "entry" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "listID" TEXT, "listIDClock" TEXT,
            "checked" INTEGER, "checkedClock" TEXT,
            "addedBy" TEXT, "addedByClock" TEXT,
            "addedAt" INTEGER, "addedAtClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE INDEX "entry_listID" ON "entry"("listID");
          CREATE TABLE "syncState" (
            "id" INTEGER PRIMARY KEY NOT NULL CHECK ("id" = 1),
            "memberID" TEXT NOT NULL,
            "latestTime" INTEGER NOT NULL,
            "latestCounter" INTEGER NOT NULL
          );
          """
      )
    }
    // Sync's state beside the member ID: whether the member is registered, the pull cursor, and
    // whether the phone is reconciling after a feed reset. `outbox` holds local writes until a
    // push reaches the server, numbered by the edit that made them.
    migrator.registerMigration("sync") { db in
      try db.execute(
        sql: """
          ALTER TABLE "syncState" ADD COLUMN "registered" INTEGER NOT NULL DEFAULT 0;
          ALTER TABLE "syncState" ADD COLUMN "cursor" TEXT;
          ALTER TABLE "syncState" ADD COLUMN "reconciling" INTEGER NOT NULL DEFAULT 0;
          CREATE TABLE "outbox" (
            "seq" INTEGER PRIMARY KEY AUTOINCREMENT,
            "edit" INTEGER NOT NULL,
            "record" TEXT NOT NULL
          );
          """
      )
    }
    return migrator
  }
}
