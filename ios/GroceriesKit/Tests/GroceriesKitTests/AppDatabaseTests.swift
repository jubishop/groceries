import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

struct AppDatabaseTests {
  @Test func keepsWhatItSavesAcrossLaunches() throws {
    try withTemporaryDirectory { directory in
      // The app's folder for it doesn't exist on first launch.
      let location = directory.appending(path: "Database")
      do {
        let database = try AppDatabase(directory: location)
        try database.writer.write { db in
          try db.execute(sql: "CREATE TABLE probe (value TEXT NOT NULL)")
          try db.execute(sql: "INSERT INTO probe (value) VALUES (?)", arguments: ["saved"])
        }
      }
      let reopened = try AppDatabase(directory: location)
      let value = try reopened.writer.read { db in
        try String.fetchOne(db, sql: "SELECT value FROM probe")
      }
      #expect(value == "saved")
    }
  }

  // An earlier build skipped the art it pulled, so a phone that updates pulls every record again,
  // after pushing its own copy, and keeps its list and waiting edits.
  @Test func updatingToItemImagesReconcilesOnce() throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      let member = UUID()
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "phoneSettings")
        try old.write { db in
          try db.execute(
            sql: """
              INSERT INTO syncState (id, memberID, latestTime, latestCounter, registered, cursor)
              VALUES (1, ?, 5, 0, 1, 'feed:7');
              """,
            arguments: [member.uuidString]
          )
          try db.execute(
            sql: "INSERT INTO item (id, name, nameClock) VALUES (?, 'Milk', ?)",
            arguments: [
              RecordID.item(name: "Milk").uuidString,
              SyncClock(time: 5, counter: 0, member: member).description,
            ]
          )
          try db.execute(sql: "INSERT INTO outbox (edit, record) VALUES (1, '{}')")
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      #expect(
        try household.progress() == SyncProgress(registered: true, cursor: nil, reconciling: true)
      )
      #expect(try household.contents().remembered.map(\.name) == ["Milk"])
      #expect(try household.contents().remembered.map(\.image) == [ItemImage()])
      #expect(try household.outbox().pendingEdits == 1)
    }
  }

  // A phone that updates keeps the view its list shows.
  @Test func updatingToStoreFindingKeepsTheView() throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      let store = UUID()
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "itemImages")
        try old.write { db in
          try db.execute(
            sql: "INSERT INTO phoneSettings (id, listStore) VALUES (1, ?)",
            arguments: [store.uuidString]
          )
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      #expect(try household.read(PhoneSettings.fetch) == PhoneSettings(listStore: store))
    }
  }

  // An earlier build skipped the stores it pulled, so a phone that updates pulls every record again,
  // after pushing its own copy. What is in its cart has no store.
  @Test func updatingToStoreRoutesReconcilesOnce() throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      let member = UUID()
      let milk = RecordID.item(name: "Milk")
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "storeFinding")
        let clock = SyncClock(time: 5, counter: 0, member: member).description
        try old.write { db in
          try db.execute(
            sql: """
              INSERT INTO syncState (id, memberID, latestTime, latestCounter, registered, cursor)
              VALUES (1, :member, 5, 0, 1, 'feed:7');
              INSERT INTO item (id, name, nameClock, deleted, deletedClock)
              VALUES (:milk, 'Milk', :clock, 0, :clock);
              INSERT INTO entry (id, checked, checkedClock, cartedBy, cartedByClock, cartedAt,
                cartedAtClock, deleted, deletedClock)
              VALUES (:milk, 1, :clock, :member, :clock, 5, :clock, 0, :clock);
              """,
            arguments: ["member": member.uuidString, "milk": milk.uuidString, "clock": clock]
          )
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      #expect(
        try household.progress() == SyncProgress(registered: true, cursor: nil, reconciling: true)
      )
      #expect(try household.contents().inCart.map(\.name) == ["Milk"])
      try household.clearCart([milk])
      #expect(try household.purchases().map { $0.fields[.boughtIn] } == [nil])
    }
  }

  // An earlier build found the phone's store only once the person turned that on. A phone that updates
  // finds it either way, and keeps the view its list shows until then.
  @MainActor
  @Test(.timeLimit(.minutes(1)), arguments: [false, true])
  func updatingFindsTheStoreEvenIfItWasOff(wasOn: Bool) async throws {
    try await withAsyncTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "storeRoutes")
        try await old.write { db in
          try db.execute(
            sql: "INSERT INTO phoneSettings (id, viewPick, findsStore) VALUES (1, 2, ?)",
            arguments: [wasOn]
          )
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      try household.setName("Alex")
      let place = Coordinate(latitude: 40, longitude: -100)
      let market = try household.addStore(
        StoreDraft(
          name: "Market",
          address: StoreAddress(
            text: "1 Main Street",
            latitude: place.latitude,
            longitude: place.longitude
          ),
          includesItemsWithoutStores: true
        )
      )
      #expect(try household.contents().store == nil)
      let finder = StoreFinder(household: household, location: FakeLocation(.allowed, at: place))
      finder.open()
      await until { finder.store == market }
      finder.close()
      #expect(finder.store == nil)
      #expect(try household.contents().store?.id == market)
    }
  }

  // An earlier build skipped the drags it pulled, so a phone that updates pulls every record again. A
  // trip under way goes on as its view showed it.
  @Test func updatingToDragsReconcilesOnceAndKeepsAView() throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      let member = UUID()
      let store = UUID()
      let names = ["Apples", "Bread", "Milk"]
      let ids = names.map { RecordID.item(name: $0) }
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "lastStore")
        let clock = SyncClock(time: 5, counter: 0, member: member).description
        try old.write { db in
          try db.execute(
            sql: """
              INSERT INTO syncState (id, memberID, latestTime, latestCounter, registered, cursor)
              VALUES (1, :member, 5, 0, 1, 'feed:7');
              INSERT INTO phoneSettings (id, viewPick, listStore) VALUES (1, 0, :store);
              INSERT INTO store (id, name, nameClock, includesItemsWithoutStores,
                includesItemsWithoutStoresClock)
              VALUES (:store, 'Market', :clock, 1, :clock);
              INSERT INTO viewOrder (store, entries) VALUES (:store, :entries);
              """,
            arguments: [
              "member": member.uuidString, "store": store.uuidString, "clock": clock,
              "entries": String(
                decoding: try JSONEncoder().encode([ids[2], ids[0], ids[1]]),
                as: UTF8.self
              ),
            ]
          )
          for (index, (name, id)) in zip(names, ids).enumerated() {
            try db.execute(
              sql: """
                INSERT INTO item (id, name, nameClock) VALUES (:id, :name, :clock);
                INSERT INTO entry (id, checked, checkedClock, addedAt, addedAtClock)
                VALUES (:id, :checked, :clock, :added, :clock);
                """,
              arguments: [
                "id": id.uuidString, "name": name, "clock": clock, "checked": name == "Apples",
                "added": index,
              ]
            )
          }
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      #expect(
        try household.progress() == SyncProgress(registered: true, cursor: nil, reconciling: true)
      )
      let shown = try household.arranged(try household.contents(), opening: true)
      #expect(shown.map(\.name) == ["Milk", "Bread"])
    }
  }

  // A phone that updates keeps its view and the store it was found in. Nothing tells when that was, so
  // its next look starts the time that check-offs in All count for the store.
  @Test func updatingToTheLastStoreKeepsThePhonesSettings() throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      let store = UUID()
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "purchaseAdds")
        try old.write { db in
          try db.execute(
            sql: "INSERT INTO phoneSettings (id, listStore, viewPick, atStore) VALUES (1, ?, 2, ?)",
            arguments: [store.uuidString, store.uuidString]
          )
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      let kept = PhoneSettings(listStore: store, viewPick: .kept, atStore: store)
      #expect(try household.read(PhoneSettings.fetch) == kept)
    }
  }

  // An earlier build recorded no sightings, so a phone that updates takes one from its member's first
  // check-off in each store each day, and pushes them and pulls every record again. It leaves out what
  // the other member checked off, whose own phone knows, and what named no store.
  @Test func updatingFillsInThisMembersEarlierTrips() throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      let member = UUID()
      let (market, bakery) = (UUID(), UUID())
      let time = FakeTime()
      func hour(_ hour: Int, on days: Int) throws -> Int {
        try time.wait(until: hour, on: days)
        return milliseconds(time.now)
      }
      let (morning, evening) = (try hour(9, on: 1), try hour(18, on: 0))
      let (late, nextDay) = (try hour(23, on: 0), try hour(1, on: 1))
      let checkOffs: [(UUID, UUID?, Int)] = [
        (member, market, evening), (member, market, morning), (member, market, nextDay),
        (member, bakery, late), (member, nil, late + 1), (otherMember, market, morning - 1),
        (otherMember, bakery, nextDay),
      ]
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "drags")
        try old.write { db in
          try db.execute(
            sql: """
              INSERT INTO syncState (id, memberID, latestTime, latestCounter, registered, cursor)
              VALUES (1, ?, 5, 0, 1, 'feed:7');
              """,
            arguments: [member.uuidString]
          )
          for (buyer, store, time) in checkOffs {
            let milk = RecordID.item(name: "Milk")
            let zero = SyncClock.zero(member: buyer).description
            try db.execute(
              sql: """
                INSERT INTO purchase (id, itemID, itemIDClock, boughtBy, boughtByClock, boughtAt,
                  boughtAtClock, boughtIn, boughtInClock)
                VALUES (:id, :milk, :zero, :buyer, :zero, :time, :zero, :store, :storeClock)
                """,
              arguments: [
                "id": RecordID.purchase(itemID: milk, boughtBy: buyer, at: time).uuidString,
                "milk": milk.uuidString, "zero": zero, "buyer": buyer.uuidString, "time": time,
                "store": store?.uuidString, "storeClock": store == nil ? nil : zero,
              ]
            )
          }
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      #expect(
        try household.progress() == SyncProgress(registered: true, cursor: nil, reconciling: true)
      )
      let expected = [(market, morning), (market, nextDay), (bakery, late)]
        .map { store, time in
          record(
            .sighting,
            RecordID.sighting(of: member, in: store, at: time),
            .zero(member: member),
            [.storeID: .id(store), .memberID: .id(member), .foundAt: .integer(time)]
          )
        }
      #expect(Set(try household.sightings()) == Set(expected))
    }
  }

  // The migration's tables are frozen SQL, so a field added to the record columns without a
  // migration fails here rather than on a phone.
  @Test func hasATableForEachRecordTypeWithItsColumns() throws {
    try withTemporaryDirectory { directory in
      let database = try AppDatabase(directory: directory)
      try database.writer.read { db in
        for type in RecordType.allCases {
          let columns = try db.columns(in: RecordColumns.table(type)).map(\.name)
          var expected = ["id"]
          for (field, _) in RecordColumns.fields(type) {
            expected += [field.rawValue, RecordColumns.clock(field)]
          }
          #expect(Set(columns) == Set(expected), "\(type)")
        }
      }
    }
  }
}
