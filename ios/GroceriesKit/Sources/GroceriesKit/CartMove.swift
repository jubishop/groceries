import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// A move of an entry into the cart, made on the Main List by this phone, that waits for a look to
// find the phone, which tells the store it counts for. Only this phone keeps it, in the database,
// so it still waits after iOS ends the app.
struct CartMove: Equatable {
  let entry: UUID
  let clock: SyncClock
  // Milliseconds since the Unix epoch, as `cartedAt` holds.
  let time: Int

  // The moves that wait, oldest first.
  static func fetchAll(_ db: Database) throws -> [CartMove] {
    let sql = "SELECT clock, entry, time FROM waitingMove ORDER BY time"
    return try Row.fetchAll(db, sql: sql)
      .map { row in
        guard let clock = SyncClock(row["clock"]) else {
          throw RecordColumns.Failure.malformedColumn(type: .entry, column: "waitingMove.clock")
        }
        guard let entry = UUID(uuidString: row["entry"]) else {
          throw RecordColumns.Failure.malformedColumn(type: .entry, column: "waitingMove.entry")
        }
        return CartMove(entry: entry, clock: clock, time: row["time"])
      }
  }

  func save(_ db: Database) throws {
    try db.execute(
      sql: "INSERT INTO waitingMove (clock, entry, time) VALUES (?, ?, ?)",
      arguments: [clock.description, entry.uuidString, time]
    )
  }

  func delete(_ db: Database) throws {
    try db.execute(
      sql: "DELETE FROM waitingMove WHERE clock = ?",
      arguments: [clock.description]
    )
  }
}
