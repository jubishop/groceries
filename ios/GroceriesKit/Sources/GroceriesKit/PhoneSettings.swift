import Foundation
import GRDB
import GroceriesSync

// What only this phone keeps, which never syncs: the view the list shows, and which store the phone
// is in while the person has the app find it.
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

  // The store whose view the list last showed, or nil for All.
  var listStore: UUID?
  var viewPick = ViewPick.none
  // Whether the app finds the store the phone is in, to show its view.
  var findsStore = false
  // The store the phone was last found in, or nil for none.
  var atStore: UUID?

  static func fetch(_ db: Database) throws -> PhoneSettings {
    let sql = "SELECT listStore, viewPick, findsStore, atStore FROM phoneSettings WHERE id = 1"
    var settings = PhoneSettings()
    guard let row = try Row.fetchOne(db, sql: sql) else { return settings }
    settings.listStore = try store(row, "listStore")
    guard let viewPick = ViewPick(rawValue: row["viewPick"]) else {
      throw RecordColumns.Failure.malformedColumn(type: .store, column: "phoneSettings.viewPick")
    }
    settings.viewPick = viewPick
    settings.findsStore = row["findsStore"]
    settings.atStore = try store(row, "atStore")
    return settings
  }

  func save(_ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO phoneSettings (id, listStore, viewPick, findsStore, atStore)
        VALUES (1, ?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET listStore = excluded.listStore,
          viewPick = excluded.viewPick, findsStore = excluded.findsStore,
          atStore = excluded.atStore
        """,
      arguments: [listStore?.uuidString, viewPick.rawValue, findsStore, atStore?.uuidString]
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
