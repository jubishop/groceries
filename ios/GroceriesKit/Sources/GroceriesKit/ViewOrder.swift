import Foundation
import GRDB
import GroceriesSync

// The order each store's view last showed its entries in, those in the cart included. Only this phone
// keeps it, in the database, so a view holds still through a trip even if the app is closed.
enum ViewOrder {
  static func fetch(_ store: UUID, _ db: Database) throws -> [UUID]? {
    let sql = "SELECT entries FROM viewOrder WHERE store = ?"
    guard let text = try String.fetchOne(db, sql: sql, arguments: [store.uuidString]) else {
      return nil
    }
    return try JSONDecoder().decode([UUID].self, from: Data(text.utf8))
  }

  static func save(_ entries: [UUID], of store: UUID, _ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO viewOrder (store, entries) VALUES (?, ?)
        ON CONFLICT (store) DO UPDATE SET entries = excluded.entries
        """,
      arguments: [
        store.uuidString, String(decoding: try JSONEncoder().encode(entries), as: UTF8.self),
      ]
    )
  }

  // Has every view take its route up again.
  static func deleteAll(_ db: Database) throws {
    try db.execute(sql: "DELETE FROM viewOrder")
  }
}

extension Household {
  // The entries on the list in the order a store's view shows them, which it keeps for the next time.
  // Those it showed last time stay in that order, whatever else comes or goes, and each new one joins
  // them where the route puts it. `afresh` puts them all in the route's order instead.
  func arranged(_ contents: ListContents, in store: UUID, afresh: Bool) throws -> [Entry] {
    let entries = contents.onList + contents.inCart
    let last = try read { db in try ViewOrder.fetch(store, db) }
    var order: [Entry] = []
    var new = entries
    if let last, !afresh {
      let kept = Set(last)
      let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      order = last.compactMap { byID[$0] }
      new.removeAll { kept.contains($0.id) }
    }
    if !new.isEmpty {
      let route = try read { db in try Self.route(through: store, db) }
      let sorted = route.sorted(new)
      if order.isEmpty {
        order = sorted
      } else {
        for entry in sorted { route.insert(entry, into: &order) }
      }
    }
    let ids = order.map(\.id)
    if ids != last { try database.writer.write { db in try ViewOrder.save(ids, of: store, db) } }
    let onList = Set(contents.onList.map(\.id))
    return order.filter { onList.contains($0.id) }
  }
}
