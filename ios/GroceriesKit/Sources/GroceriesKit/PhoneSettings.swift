import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// A store that a look found the phone in, and when.
struct Stay: Equatable {
  let store: UUID
  // Milliseconds since the Unix epoch.
  let time: Int

  // The store that a move into the cart made on the Main List at this time counts for: this one
  // through the end of the next day, then none. People often check off what they bought only after
  // the trip.
  func store(at moveTime: Int, calendar: Calendar = .current) -> UUID? {
    let day = calendar.startOfDay(for: Date(milliseconds: time))
    guard let end = calendar.date(byAdding: .day, value: 2, to: day),
      Date(milliseconds: moveTime) < end
    else { return nil }
    return store
  }
}

// What only this phone keeps, which never syncs: the view the list shows, which store the phone is
// in, and which it was last in.
struct PhoneSettings: Equatable {
  // Whether the person picked the view the list shows, and whether the app has found the phone since.
  enum ViewPick: Int {
    // The app chose it, for the store the phone is in.
    case none
    // The app hasn't found the phone since, so it stays wherever the phone turns out to be.
    case new
    // It stays until the phone leaves the store it is in or comes to another.
    case kept
  }

  // The store whose view the list last showed, or nil for the Main List.
  var listStore: UUID?
  var viewPick = ViewPick.none
  // The store the phone was last found in, or nil for none.
  var atStore: UUID?
  // The last look that found the phone in a store, or nil before the first. Leaving keeps it.
  var lastStay: Stay?

  static func fetch(_ db: Database) throws -> PhoneSettings {
    let sql = """
      SELECT listStore, viewPick, atStore, lastStore, lastStoreAt FROM phoneSettings WHERE id = 1
      """
    var settings = PhoneSettings()
    guard let row = try Row.fetchOne(db, sql: sql) else { return settings }
    settings.listStore = try store(row, "listStore")
    guard let viewPick = ViewPick(rawValue: row["viewPick"]) else {
      throw RecordColumns.Failure.malformedColumn(type: .store, column: "phoneSettings.viewPick")
    }
    settings.viewPick = viewPick
    settings.atStore = try store(row, "atStore")
    if let store = try store(row, "lastStore"), let time: Int = row["lastStoreAt"] {
      settings.lastStay = Stay(store: store, time: time)
    }
    return settings
  }

  func save(_ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO phoneSettings (id, listStore, viewPick, atStore, lastStore, lastStoreAt)
        VALUES (1, ?, ?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET listStore = excluded.listStore,
          viewPick = excluded.viewPick, atStore = excluded.atStore,
          lastStore = excluded.lastStore, lastStoreAt = excluded.lastStoreAt
        """,
      arguments: [
        listStore?.uuidString, viewPick.rawValue, atStore?.uuidString,
        lastStay?.store.uuidString, lastStay?.time,
      ]
    )
  }

  private static func store(_ row: Row, _ column: String) throws -> UUID? {
    guard let text: String = row[column] else { return nil }
    guard let id = UUID(uuidString: text) else {
      throw RecordColumns.Failure.malformedColumn(type: .store, column: "phoneSettings.\(column)")
    }
    return id
  }
}
