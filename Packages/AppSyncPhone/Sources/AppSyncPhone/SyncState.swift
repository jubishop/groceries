import AppSync
import Foundation
import GRDB

// This phone's ID, which its clocks carry, who uses it, and `latest`, the greatest clock the phone
// has made or merged, which it keeps in the same transaction as its records. A person has one
// member ID on every phone, but each install of the app has a phone ID of its own, so no two phones
// ever make the same clock. The database holds the only copy of the phone's ID, and everything
// reads it there in the transaction that uses it, so replacing it there replaces it everywhere, as
// `PhoneStore` does when it opens a copy of another phone's database.
public struct SyncState: Equatable, Sendable {
  enum Failure: Error, Equatable {
    case malformedPhoneID
  }

  public internal(set) var phoneID: UUID
  // The device that the phone ID was made on, as iOS identifies it to the app's vendor, or nil when
  // nothing recorded it. It never leaves the database.
  var device: UUID?
  // Nil until a person chooses who they are.
  public internal(set) var member: UUID?
  public internal(set) var latest: LatestClock

  // Nil before anyone chooses who uses the phone.
  public static func fetch(_ db: Database) throws -> SyncState? {
    guard
      let row = try Row.fetchOne(
        db,
        sql: """
          SELECT phoneID, deviceID, memberID, latestTime, latestCounter FROM syncState
          WHERE id = 1
          """
      )
    else { return nil }
    guard let text: String = row["phoneID"], let phoneID = UUID(uuidString: text) else {
      throw Failure.malformedPhoneID
    }
    let device: String? = row["deviceID"]
    let member: String? = row["memberID"]
    return SyncState(
      phoneID: phoneID,
      device: device.flatMap(UUID.init(uuidString:)),
      member: member.flatMap(UUID.init(uuidString:)),
      latest: LatestClock(time: row["latestTime"], counter: row["latestCounter"])
    )
  }

  // Whether another phone may have the phone ID, since it was made on another device or nothing
  // recorded where. Without a device to compare, that waits: a new ID each time would add up, as
  // records can name every phone there was.
  func needsNewPhoneID(on device: UUID?) -> Bool {
    device != nil && self.device != device
  }

  // Gives the phone a new ID, unless another opening of the database just did.
  static func renewPhoneID(on device: UUID?, in db: Database) throws {
    guard var state = try fetch(db), state.needsNewPhoneID(on: device) else { return }
    state.phoneID = UUID()
    state.device = device
    try state.save(db)
  }

  // Saves the phone ID, its device, the member, and `latest` only, keeping the other columns, such
  // as sync's cursor, which a replaced row would lose.
  func save(_ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO syncState (id, phoneID, deviceID, memberID, latestTime, latestCounter)
        VALUES (1, ?, ?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET
          phoneID = excluded.phoneID,
          deviceID = excluded.deviceID,
          memberID = excluded.memberID,
          latestTime = excluded.latestTime,
          latestCounter = excluded.latestCounter
        """,
      arguments: [
        phoneID.uuidString, device?.uuidString, member?.uuidString, latest.time, latest.counter,
      ]
    )
  }
}

// How far sync has come, which the sync engine keeps in `syncState` beside the member: the pull
// cursor, and whether the phone is reconciling, as after a feed reset, or a push that no pull has
// followed to give it a cursor.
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
