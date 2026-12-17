import Foundation
import GRDB
import GroceriesSync

// The phone's member ID, made when the person first enters a name, and `latest`, the greatest
// clock the phone has made or merged, which it keeps in the same transaction as its records.
struct SyncState: Equatable {
  var memberID: UUID
  var latest: LatestClock

  static func fetch(_ db: Database) throws -> SyncState? {
    guard
      let row = try Row.fetchOne(
        db,
        sql: "SELECT memberID, latestTime, latestCounter FROM syncState WHERE id = 1"
      )
    else { return nil }
    guard let text: String = row["memberID"], let memberID = UUID(uuidString: text) else {
      throw RecordColumns.Failure.malformedColumn(type: .member, column: "syncState.memberID")
    }
    return SyncState(
      memberID: memberID,
      latest: LatestClock(time: row["latestTime"], counter: row["latestCounter"])
    )
  }

  // Saves the member ID and `latest` only, keeping any column a later migration adds, such as
  // sync's cursor, which a replaced row would lose.
  func save(_ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO syncState (id, memberID, latestTime, latestCounter)
        VALUES (1, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET
          memberID = excluded.memberID,
          latestTime = excluded.latestTime,
          latestCounter = excluded.latestCounter
        """,
      arguments: [memberID.uuidString, latest.time, latest.counter]
    )
  }
}
