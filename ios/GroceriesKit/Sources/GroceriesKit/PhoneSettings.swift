import Foundation
import GRDB
import GroceriesSync

// Settings only this phone keeps, which never sync: the store whose view the list shows.
enum PhoneSettings {
  // The store whose view the list last showed, or nil for All.
  static func listStore(_ db: Database) throws -> UUID? {
    let sql = "SELECT listStore FROM phoneSettings WHERE id = 1"
    guard let text = try String.fetchOne(db, sql: sql) else { return nil }
    guard let id = UUID(uuidString: text) else {
      throw RecordColumns.Failure.malformedColumn(type: .store, column: "phoneSettings.listStore")
    }
    return id
  }

  static func setListStore(_ id: UUID?, _ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO phoneSettings (id, listStore) VALUES (1, ?)
        ON CONFLICT (id) DO UPDATE SET listStore = excluded.listStore
        """,
      arguments: [id?.uuidString]
    )
  }
}
