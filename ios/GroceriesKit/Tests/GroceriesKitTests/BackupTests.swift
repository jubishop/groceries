import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// iPhone backups and phone-to-phone transfers copy the app's database, and with it the phone's ID.
struct BackupTests {
  // The phone set up from the backup goes on as the first one was, but with an ID of its own.
  @Test func aPhoneSetUpFromAnothersBackupGetsAnIDOfItsOwn() throws {
    try withTemporaryDirectory { directory in
      let (here, there) = (directory.appending(path: "phone"), directory.appending(path: "copy"))
      let copyDevice = UUID()
      let time = FakeTime()
      let phone = try Household(database: AppDatabase(directory: here), time: time.source)
      try phone.choose(.second)
      let (milk, eggs) = (try phone.added("Milk"), try phone.added("Eggs"))
      let market = try phone.addStore("Market")
      try phone.showStore(market)
      try phone.drag(eggs, in: market, showing: [eggs, milk])
      try phone.store.writer.write { db in
        try db.execute(sql: "UPDATE syncState SET cursor = 'feed:7'")
      }
      phone.events.record(.listShown)
      let before = try #require(try phone.syncState())
      let held = try phone.everythingButThePhone()
      for table in ["entry", "drag", "outbox", "viewOrder", "waitingEvent"] {
        #expect(held[table]?.isEmpty == false, "\(table)")
      }

      try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
      let backup = try DatabaseQueue(
        path: there.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      )
      try phone.store.writer.backup(to: backup)
      try backup.close()

      func launchCopy() throws -> Household {
        try Household(
          database: AppDatabase(directory: there),
          device: copyDevice,
          time: time.source
        )
      }
      let copy = try launchCopy()
      let state = try #require(try copy.syncState())
      #expect(state.phoneID != before.phoneID)
      #expect(state.member == Member.second.id)
      #expect(state.latest == before.latest)
      #expect(try copy.everythingButThePhone() == held)

      // Each phone keeps its ID from then on, and its edits carry it.
      #expect(try launchCopy().phone() == state.phoneID)
      let reopened = try Household(database: AppDatabase(directory: here), time: time.source)
      #expect(try reopened.syncState() == before)
      for household in [copy, phone] {
        let bread = try household.added("Bread")
        let entry = try #require(try household.record(.entry, bread))
        #expect(entry.fields[.addedBy]?.clock.phone == (try household.phone()))
      }
    }
  }
}

extension Household {
  // Every row the phone holds, by table, but for its ID and the device that was made on.
  fileprivate func everythingButThePhone() throws -> [String: [Row]] {
    // A write waits its turn behind the events recorded so far.
    try store.writer.write { db in
      let tables = try String.fetchAll(
        db,
        sql: "SELECT name FROM sqlite_master WHERE type = 'table'"
      )
      var rows: [String: [Row]] = [:]
      for table in tables {
        let columns = try db.columns(in: table).map(\.name)
          .filter { table != "syncState" || !["phoneID", "deviceID"].contains($0) }
          .map(\.quotedDatabaseIdentifier)
        rows[table] = try Row.fetchAll(
          db,
          sql: "SELECT \(columns.joined(separator: ", ")) FROM \(table.quotedDatabaseIdentifier)"
        )
      }
      return rows
    }
  }
}
