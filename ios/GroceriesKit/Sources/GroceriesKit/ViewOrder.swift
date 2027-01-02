import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// The order the Main List or a store's view last showed its entries in, those of its items in the
// cart included, and which drags it had taken up. Only this phone keeps it, in the database, so a
// view holds still through a trip even if the app is closed.
struct ViewOrder: Equatable {
  var entries: [UUID]
  // The latest drag of each phone that the view had taken up.
  var drags: [SyncClock]

  // Whether the view had taken up the drag with this clock.
  private func hasTaken(_ clock: SyncClock) -> Bool {
    drags.contains { $0.phone == clock.phone && $0 >= clock }
  }

  // `store` is nil for the Main List.
  static func fetch(_ store: UUID?, _ db: Database) throws -> ViewOrder? {
    let sql = "SELECT entries, drags FROM viewOrder WHERE store = ?"
    guard let row = try Row.fetchOne(db, sql: sql, arguments: [key(store)]) else { return nil }
    let entries: String = row["entries"]
    let drags: String = row["drags"]
    let decoder = JSONDecoder()
    return ViewOrder(
      entries: try decoder.decode([UUID].self, from: Data(entries.utf8)),
      drags: try decoder.decode([String].self, from: Data(drags.utf8)).compactMap(SyncClock.init)
    )
  }

  func save(_ store: UUID?, _ db: Database) throws {
    let encoder = JSONEncoder()
    try db.execute(
      sql: """
        INSERT INTO viewOrder (store, entries, drags) VALUES (?, ?, ?)
        ON CONFLICT (store) DO UPDATE SET entries = excluded.entries, drags = excluded.drags
        """,
      arguments: [
        Self.key(store), String(decoding: try encoder.encode(entries), as: UTF8.self),
        String(decoding: try encoder.encode(drags.map(\.description)), as: UTF8.self),
      ]
    )
  }

  // Has every view take its order up again.
  static func deleteAll(_ db: Database) throws {
    try db.execute(sql: "DELETE FROM viewOrder")
  }

  // The Main List's stays `all`, its first name, which phones hold.
  private static func key(_ store: UUID?) -> String { store?.uuidString ?? "all" }

  // Takes up the drags made since, and the entries that weren't there, without moving any others.
  // Each goes next to the entry it follows as the view would open now.
  fileprivate mutating func follow(
    _ arrangement: ListOrders.Arrangement,
    dragged: [(item: UUID, clock: SyncClock)]
  ) {
    let kept = Set(entries)
    let moved = Set(dragged.filter { !hasTaken($0.clock) }.map(\.item))
    let moving = arrangement.order.filter { !kept.contains($0) || moved.contains($0) }
    entries.removeAll(where: moving.contains)
    for entry in moving {
      let index = arrangement.order.firstIndex(of: entry) ?? 0
      if arrangement.unplaced.contains(entry)
        || !entries.place(
          entry,
          after: arrangement.order[..<index].reversed(),
          orBefore: arrangement.order[(index + 1)...]
        )
      {
        entries.append(entry)
      }
    }
  }
}

extension Household {
  // The contents with their entries in the order their view shows them, which it keeps for the next
  // time. As the view opens with none of its items in the cart, it takes its order up afresh. Otherwise
  // the entries it showed last time stay in that order, whatever else comes or goes, except for the
  // items dragged since: the Main List shows those at once, and a store's view as it opens.
  func arranged(_ contents: ListContents, opening: Bool) throws -> ListContents {
    let store = contents.store?.id
    let ids = Set(contents.order)
    let last = try self.store.read { db in try ViewOrder.fetch(store, db) }
    let takesDrags = opening || store == nil
    var order = last ?? ViewOrder(entries: [], drags: [])
    var outcomes: [String: TripOutcome]?
    var sorting: EventDetails?
    order.entries.removeAll { !ids.contains($0) }
    let isHeld = last != nil && !(opening && contents.ownInCart.isEmpty)
    if !isHeld || order.entries.count < ids.count
      || (takesDrags && order.drags != contents.latestDrags)
    {
      let watch = Stopwatch()
      let shown = order.entries
      let orders = try self.store.read(ListOrders.init)
      outcomes = orders.newOutcomes
      let arrangement = orders.arrangement(of: ids, in: store)
      if isHeld {
        order.follow(arrangement, dragged: takesDrags ? orders.dragged(in: store) : [])
      } else {
        order.entries = arrangement.order
      }
      if takesDrags || !isHeld { order.drags = orders.latestDrags }
      // One that another edit has taken off the list since shows until the contents say so.
      order.entries += ids.subtracting(order.entries)
      let isNew = order.entries != shown
      sorting = [
        "view": store.map(JSONValue.id), "afresh": .bool(!isHeld), "took": watch.elapsed,
        "count": .integer(order.entries.count), "items": isNew ? .ids(order.entries) : nil,
      ]
    }
    if order != last || outcomes != nil {
      try self.store.writer.write { [order, outcomes, sorting] db in
        try order.save(store, db)
        if let outcomes { try TripOutcome.save(outcomes, db) }
        // Recorded on its own, it would hold this write up.
        if let sorting { events.write(.order, sorting, in: db) }
      }
    } else if let sorting {
      events.record(.order, sorting)
    }
    var arranged = contents
    arranged.arrange(order.entries)
    return arranged
  }

  // Moves an entry on the list to where the person dragged it in a view, the Main List for nil, and
  // records the drag, which teaches the view the order it shows now. `order` has every entry it
  // shows on the list. One already gone from the list, as when another phone cleared it, stays
  // gone.
  func drag(
    _ id: UUID,
    in store: UUID?,
    showing order: [UUID],
    from place: Int? = nil,
    by way: DragWay = .drag
  ) throws {
    try edit { edit in
      guard let entry = try Self.liveEntry(id, edit), !entry.bool(.checked),
        let index = order.firstIndex(of: id)
      else { return }
      var view = try ViewOrder.fetch(store, edit.db) ?? ViewOrder(entries: order, drags: [])
      let drag = RecordID.drag(of: id, in: store)
      var draggedIn = FieldValue.null
      if let store { draggedIn = .id(store) }
      edit.write(.drag, drag, [.itemID: .id(id), .draggedIn: draggedIn], clock: edit.zero)
      edit.write(.drag, drag, [.order: .ids(order), .seen: .clocks(view.drags)])
      if !view.entries.place(
        id,
        after: order[..<index].reversed(),
        orBefore: order[(index + 1)...]
      ) {
        view.entries = order
      }
      view.drags.removeAll { $0.phone == edit.phone }
      view.drags.append(edit.clock)
      view.drags.sort { $0.phone.uuidString < $1.phone.uuidString }
      try view.save(store, edit.db)
      edit.record(
        .drag,
        Self.dragDetails(id, in: store, from: place, to: index, of: order.count, by: way)
      )
    }
  }

  // Records a drag that ended where it began, which moves and teaches nothing.
  func dragEndedWhereItBegan(_ id: UUID, in store: UUID?, at place: Int, of count: Int) {
    events.record(
      .drag,
      Self.dragDetails(id, in: store, from: place, to: place, of: count, by: .drag)
    )
  }

  private static func dragDetails(
    _ id: UUID,
    in store: UUID?,
    from: Int?,
    to: Int,
    of count: Int,
    by way: DragWay
  ) -> EventDetails {
    [
      "item": .id(id), "view": store.map(JSONValue.id), "from": from.map(JSONValue.integer),
      "to": .integer(to), "count": .integer(count), "by": .string(way.rawValue),
    ]
  }
}

// How a person moved an entry on the list: by dragging it, or as VoiceOver offers.
enum DragWay: String {
  case drag, up, down, toTop, toBottom
}
