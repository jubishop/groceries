import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// The phone's local database, which keeps the household's list so the app works offline. The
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

  static var migrator: DatabaseMigrator {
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
          CREATE TABLE "store" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "name" TEXT, "nameClock" TEXT,
            "address" TEXT, "addressClock" TEXT,
            "latitude" REAL, "latitudeClock" TEXT,
            "longitude" REAL, "longitudeClock" TEXT,
            "includesItemsWithoutStores" INTEGER, "includesItemsWithoutStoresClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE TABLE "item" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "name" TEXT, "nameClock" TEXT,
            "stores" TEXT, "storesClock" TEXT,
            "note" TEXT, "noteClock" TEXT,
            "photo" TEXT, "photoClock" TEXT,
            "renamedTo" TEXT, "renamedToClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE TABLE "entry" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "checked" INTEGER, "checkedClock" TEXT,
            "addedBy" TEXT, "addedByClock" TEXT,
            "addedAt" INTEGER, "addedAtClock" TEXT,
            "cartedBy" TEXT, "cartedByClock" TEXT,
            "cartedAt" INTEGER, "cartedAtClock" TEXT,
            "deleted" INTEGER, "deletedClock" TEXT
          );
          CREATE TABLE "purchase" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "itemID" TEXT, "itemIDClock" TEXT,
            "boughtBy" TEXT, "boughtByClock" TEXT,
            "boughtAt" INTEGER, "boughtAtClock" TEXT
          );
          CREATE INDEX "purchase_itemID" ON "purchase"("itemID");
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
    // `phoneSettings` holds what only this phone keeps, which never syncs: the store whose view
    // the list shows, or null for the Main List.
    migrator.registerMigration("phoneSettings") { db in
      try db.execute(
        sql: """
          CREATE TABLE "phoneSettings" (
            "id" INTEGER PRIMARY KEY NOT NULL CHECK ("id" = 1),
            "listStore" TEXT
          );
          """
      )
    }
    // An item's clip art, and `photo`, the photos this phone holds, each a JPEG by its address, with
    // whether it has reached the server. An outbox write that sets an item's photo names it in
    // `photo` too, and waits until it has. Earlier builds skipped the art they pulled, so the phone
    // reconciles once, which pulls every record again.
    migrator.registerMigration("itemImages") { db in
      try db.execute(
        sql: """
          ALTER TABLE "item" ADD COLUMN "art" TEXT;
          ALTER TABLE "item" ADD COLUMN "artClock" TEXT;
          CREATE TABLE "photo" (
            "address" TEXT PRIMARY KEY NOT NULL,
            "jpeg" BLOB NOT NULL,
            "uploaded" INTEGER NOT NULL
          );
          ALTER TABLE "outbox" ADD COLUMN "photo" TEXT;
          UPDATE "syncState" SET "cursor" = NULL, "reconciling" = 1;
          """
      )
    }
    // Finding the store the phone is in, which `phoneSettings` holds too: whether the person turned
    // it on, the store it last found, and whether the person picked the view the list shows.
    migrator.registerMigration("storeFinding") { db in
      try db.execute(
        sql: """
          ALTER TABLE "phoneSettings" ADD COLUMN "viewPick" INTEGER NOT NULL DEFAULT 0;
          ALTER TABLE "phoneSettings" ADD COLUMN "findsStore" INTEGER NOT NULL DEFAULT 0;
          ALTER TABLE "phoneSettings" ADD COLUMN "atStore" TEXT;
          """
      )
    }
    // The store an entry was moved into the cart in, and the one a purchase was made in. Earlier
    // builds skipped both in what they pulled, so the phone reconciles once, which pulls every record
    // again. `viewOrder` holds the order each store's view last showed its entries in, a JSON array of
    // their IDs, which never syncs.
    migrator.registerMigration("storeRoutes") { db in
      try db.execute(
        sql: """
          ALTER TABLE "entry" ADD COLUMN "cartedIn" TEXT;
          ALTER TABLE "entry" ADD COLUMN "cartedInClock" TEXT;
          ALTER TABLE "purchase" ADD COLUMN "boughtIn" TEXT;
          ALTER TABLE "purchase" ADD COLUMN "boughtInClock" TEXT;
          CREATE TABLE "viewOrder" (
            "store" TEXT PRIMARY KEY NOT NULL,
            "entries" TEXT NOT NULL
          );
          UPDATE "syncState" SET "cursor" = NULL, "reconciling" = 1;
          """
      )
    }
    // Finding the store the phone is in is always on, whatever the person chose before.
    migrator.registerMigration("alwaysFindingStore") { db in
      try db.execute(sql: "ALTER TABLE \"phoneSettings\" DROP COLUMN \"findsStore\"")
    }
    // Who added the item a purchase is of, and when. An item's cleared entry still holds the add of
    // its latest purchase, unless the item was added again since, which unchecks the entry. Earlier
    // builds skipped both fields in what they pulled, so the phone reconciles once, which pushes what
    // this fills in and pulls every record again.
    migrator.registerMigration("purchaseAdds") { db in
      try db.execute(
        sql: """
          ALTER TABLE "purchase" ADD COLUMN "addedBy" TEXT;
          ALTER TABLE "purchase" ADD COLUMN "addedByClock" TEXT;
          ALTER TABLE "purchase" ADD COLUMN "addedAt" INTEGER;
          ALTER TABLE "purchase" ADD COLUMN "addedAtClock" TEXT;
          UPDATE "purchase" SET
            "addedBy" = "entry"."addedBy", "addedByClock" = "entry"."addedByClock",
            "addedAt" = "entry"."addedAt", "addedAtClock" = "entry"."addedAtClock"
          FROM "entry"
          WHERE "entry"."id" = "purchase"."itemID" AND "entry"."checked" = 1
            AND "entry"."cartedBy" = "purchase"."boughtBy"
            AND "entry"."cartedAt" = "purchase"."boughtAt";
          UPDATE "syncState" SET "cursor" = NULL, "reconciling" = 1;
          """
      )
    }
    // The store the phone was last in, which `phoneSettings` holds too, and when a look last found it
    // there, in milliseconds since the Unix epoch.
    migrator.registerMigration("lastStore") { db in
      try db.execute(
        sql: """
          ALTER TABLE "phoneSettings" ADD COLUMN "lastStore" TEXT;
          ALTER TABLE "phoneSettings" ADD COLUMN "lastStoreAt" INTEGER;
          """
      )
    }
    // The drags that rearranged the Main List and the stores' views. Earlier builds skipped them in
    // what they pulled, so the phone reconciles once, which pulls every record again. `viewOrder`
    // holds the Main List's order too, under `all`, and the latest drag of each member that a view
    // had taken up, a JSON array of their clocks. `tripOutcome` holds what following each trip
    // found of the drags on the Main List, as JSON, by a digest of what it depended on, which this
    // phone can always work out again.
    migrator.registerMigration("drags") { db in
      try db.execute(
        sql: """
          CREATE TABLE "drag" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "itemID" TEXT, "itemIDClock" TEXT,
            "draggedIn" TEXT, "draggedInClock" TEXT,
            "order" TEXT, "orderClock" TEXT,
            "seen" TEXT, "seenClock" TEXT
          );
          ALTER TABLE "viewOrder" ADD COLUMN "drags" TEXT NOT NULL DEFAULT '[]';
          CREATE TABLE "tripOutcome" (
            "digest" TEXT PRIMARY KEY NOT NULL,
            "outcome" TEXT NOT NULL
          );
          UPDATE "syncState" SET "cursor" = NULL, "reconciling" = 1;
          """
      )
    }
    // The stores that members' phones were found in. Earlier builds skipped them in what they pulled,
    // so the phone reconciles once, which pushes what this fills in and pulls every record again.
    migrator.registerMigration("sightings") { db in
      try db.execute(
        sql: """
          CREATE TABLE "sighting" (
            "id" TEXT PRIMARY KEY NOT NULL,
            "storeID" TEXT, "storeIDClock" TEXT,
            "memberID" TEXT, "memberIDClock" TEXT,
            "foundAt" INTEGER, "foundAtClock" TEXT
          );
          UPDATE "syncState" SET "cursor" = NULL, "reconciling" = 1;
          """
      )
      try fillInSightings(db)
    }
    // The moves into the cart that wait for the app to find the phone, each with its clock and its time
    // in milliseconds since the Unix epoch, which never sync.
    migrator.registerMigration("waitingMoves") { db in
      try db.execute(
        sql: """
          CREATE TABLE "waitingMove" (
            "clock" TEXT PRIMARY KEY NOT NULL,
            "entry" TEXT NOT NULL,
            "time" INTEGER NOT NULL
          );
          """
      )
    }
    // What happened in the app, which waits to be sent. `time` is in milliseconds since the Unix
    // epoch, and `location` and `payload` are JSON objects.
    migrator.registerMigration("waitingEvents") { db in
      try db.execute(
        sql: """
          CREATE TABLE "waitingEvent" (
            "seq" INTEGER PRIMARY KEY AUTOINCREMENT,
            "session" TEXT NOT NULL,
            "number" INTEGER NOT NULL,
            "time" INTEGER NOT NULL,
            "kind" TEXT NOT NULL,
            "location" TEXT,
            "payload" TEXT NOT NULL
          );
          """
      )
    }
    // The household has two fixed members, whose names the app holds, so no record names one, and
    // nothing registers. A phone's clocks keep the ID they had, which was its member's, as the
    // phone's own. One whose member isn't either of the two asks who uses it.
    migrator.registerMigration("fixedMembers") { db in
      try db.execute(
        sql: """
          DELETE FROM "outbox" WHERE json_extract("record", '$.type') = 'member';
          DROP TABLE "member";
          ALTER TABLE "syncState" DROP COLUMN "registered";
          ALTER TABLE "syncState" RENAME COLUMN "memberID" TO "phoneID";
          ALTER TABLE "syncState" ADD COLUMN "memberID" TEXT;
          UPDATE "syncState" SET "memberID" = "phoneID" WHERE "phoneID" IN (
            '23B9A925-4D93-47F0-A6FA-EDB7C9D762DA', 'F446543C-FBF8-41CB-BEC2-94E20C140F98'
          );
          """
      )
    }
    // The device that the phone's ID was made on, so that a phone set up from another's backup takes
    // an ID of its own. Nothing recorded it on a phone that updates, whose copy may share its ID, so
    // that phone takes a new one too, once.
    migrator.registerMigration("phoneDevice") { db in try SyncTables.addDevice(in: db) }
    return migrator
  }

  // Fills in this phone's own earlier trips. Before phones recorded where they were found, a check-off
  // named a store because the phone was in it, so the member's first one in a store each day tells of a
  // sighting then. Another member's phone fills in its own, since only it knows which it made there.
  private static func fillInSightings(_ db: Database) throws {
    let checkOffs = try Row.fetchAll(
      db,
      sql: """
        SELECT "memberID", "boughtIn", "boughtAt" FROM "purchase"
        JOIN "syncState" ON "boughtBy" = "memberID"
        WHERE "boughtIn" IS NOT NULL AND "boughtAt" IS NOT NULL ORDER BY "boughtAt"
        """
    )
    // The days filled in for each store.
    var days: [UUID: Set<Date>] = [:]
    for checkOff in checkOffs {
      let time: Int = checkOff["boughtAt"]
      let day = Calendar.current.startOfDay(for: Date(milliseconds: time))
      guard let store = UUID(uuidString: checkOff["boughtIn"]),
        let member = UUID(uuidString: checkOff["memberID"])
      else { throw RecordColumns.Failure.malformedColumn(type: .purchase, column: "boughtIn") }
      guard days[store, default: []].insert(day).inserted else { continue }
      try db.execute(
        sql: """
          INSERT INTO "sighting" ("id", "storeID", "storeIDClock", "memberID", "memberIDClock",
            "foundAt", "foundAtClock")
          VALUES (:id, :store, :zero, :member, :zero, :time, :zero)
          """,
        arguments: [
          "id": RecordID.sighting(of: member, in: store, at: time).uuidString,
          "store": store.uuidString, "member": member.uuidString, "time": time,
          "zero": SyncClock.zero(phone: member).description,
        ]
      )
    }
  }
}
