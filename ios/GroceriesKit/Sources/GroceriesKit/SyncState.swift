import Foundation
import GRDB
import GroceriesSync

// This phone's ID, which its clocks carry, who uses it, and `latest`, the greatest clock the phone
// has made or merged, which it keeps in the same transaction as its records. A person has one
// member ID on every phone, but each install of the app has a phone ID of its own, so no two phones
// ever make the same clock.
struct SyncState: Equatable {
  enum Failure: Error, Equatable {
    case malformedPhoneID
  }

  var phoneID: UUID
  // Nil until a person chooses who they are, as on a phone whose earlier build made it a member
  // that isn't one of the two.
  var member: Member?
  var latest: LatestClock

  static func fetch(_ db: Database) throws -> SyncState? {
    guard
      let row = try Row.fetchOne(
        db,
        sql: "SELECT phoneID, memberID, latestTime, latestCounter FROM syncState WHERE id = 1"
      )
    else { return nil }
    guard let text: String = row["phoneID"], let phoneID = UUID(uuidString: text) else {
      throw Failure.malformedPhoneID
    }
    var member: Member?
    if let text: String = row["memberID"], let id = UUID(uuidString: text) {
      member = Member(id: id)
    }
    return SyncState(
      phoneID: phoneID,
      member: member,
      latest: LatestClock(time: row["latestTime"], counter: row["latestCounter"])
    )
  }

  // Saves the phone ID, the member, and `latest` only, keeping any column a later migration adds,
  // such as sync's cursor, which a replaced row would lose.
  func save(_ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO syncState (id, phoneID, memberID, latestTime, latestCounter)
        VALUES (1, ?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET
          phoneID = excluded.phoneID,
          memberID = excluded.memberID,
          latestTime = excluded.latestTime,
          latestCounter = excluded.latestCounter
        """,
      arguments: [phoneID.uuidString, member?.id.uuidString, latest.time, latest.counter]
    )
  }
}

// How far sync has come, which the sync engine keeps in `syncState` beside the member: the pull
// cursor, and whether the phone is reconciling after a feed reset.
struct SyncProgress: Equatable {
  // Opaque to the phone; nil before the first pull and while reconciling.
  var cursor: String?
  var reconciling = false

  // The progress, or nil before the person chooses who they are.
  static func fetch(_ db: Database) throws -> SyncProgress? {
    guard
      let row = try Row.fetchOne(
        db,
        sql: "SELECT cursor, reconciling FROM syncState WHERE id = 1"
      )
    else { return nil }
    return SyncProgress(cursor: row["cursor"], reconciling: row["reconciling"])
  }

  // Saves the progress, keeping the phone ID, the member, and `latest`.
  func save(_ db: Database) throws {
    try db.execute(
      sql: "UPDATE syncState SET cursor = ?, reconciling = ? WHERE id = 1",
      arguments: [cursor, reconciling]
    )
  }
}
