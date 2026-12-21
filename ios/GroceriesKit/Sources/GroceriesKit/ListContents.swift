import Foundation
import GRDB
import GroceriesSync

// An item's place on the list: an entry on the list, an entry in the cart, or no entry.
public enum Placement: Hashable, Sendable {
  case onList
  case inCart
  case remembered
}

// One purchase of an item, which Clear cart records for whoever moved it into the cart, at the
// time they did.
public struct Purchase: Identifiable, Hashable, Sendable {
  public let id: UUID
  // The current name of the member who bought it, or nil for a member this phone doesn't know.
  public let boughtBy: String?
  public let boughtAt: Date
}

// An item the household remembers. Its note, photo, and stores belong to it, so adding it again
// brings them back.
public struct RememberedItem: Identifiable, Hashable, Sendable, Named {
  public let id: UUID
  public let name: String
  public let note: String
  // The stores that carry it, leaving out deleted ones.
  public let stores: Set<UUID>
  public let placement: Placement
  public let timesBought: Int
  public let lastPurchase: Purchase?
}

// An item's entry on the list.
public struct Entry: Identifiable, Hashable, Sendable, Named {
  // The entry's ID, which is its item's.
  public let id: UUID
  public let name: String
  public let note: String
  // The current name of the member who added it, or nil for a member this phone doesn't know.
  public let addedBy: String?
  public let addedAt: Date
}

// What the list shows: the entries on it and those in the cart, in the view of the store it shows,
// the items the household remembers, and the household's stores.
public struct ListContents: Equatable, Sendable {
  public let onList: [Entry]
  public let inCart: [Entry]
  public let remembered: [RememberedItem]
  // By name.
  public let stores: [Store]
  // The store whose view the list shows, or nil for All, which shows every entry.
  public let store: Store?
}

// Every purchase of an item, newest first: those of its own ID and of the items renamed into it.
public struct PurchaseHistory: Equatable, Sendable {
  public let purchases: [Purchase]

  public var typicalGap: PurchaseGap? { PurchaseGap(purchases.map(\.boughtAt)) }
}

extension Household {
  // The list's contents. An entry counts only while it and its item are live, and entries show in
  // the order they were added. A store's view shows only the entries its store shows; an item's
  // place on the list stays the same in every view.
  static func contents(_ db: Database) throws -> ListContents {
    let stores = try stores(db)
    let store = try listStore(db, among: stores)
    let allItems = try RecordColumns.fetchAll(.item, in: db)
    let renames = Renames(allItems)
    let items = allItems.filter { !$0.deleted }
    let entries = try RecordColumns.fetchAll(.entry, in: db).filter { !$0.deleted }
    let entriesByID = Dictionary(
      entries.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let names = try memberNames(db)
    var purchases: [UUID: [SyncRecord]] = [:]
    for purchase in try RecordColumns.fetchAll(.purchase, in: db) {
      guard let itemID = purchase.id(.itemID) else { continue }
      purchases[itemID, default: []].append(purchase)
    }
    var onList: [Entry] = []
    var inCart: [Entry] = []
    var remembered: [RememberedItem] = []
    for item in items {
      var placement = Placement.remembered
      let itemStores = effectiveStores(of: item, among: stores)
      let shown = store?.shows(itemStores) ?? true
      if let record = entriesByID[item.id] {
        var addedBy: String?
        if let member = record.id(.addedBy) { addedBy = names[member] }
        let entry = Entry(
          id: item.id,
          name: item.string(.name),
          note: item.string(.note),
          addedBy: addedBy,
          addedAt: date(record.integer(.addedAt) ?? 0)
        )
        if record.bool(.checked) {
          placement = .inCart
          if shown { inCart.append(entry) }
        } else {
          placement = .onList
          if shown { onList.append(entry) }
        }
      }
      let history = history(
        renames.historyIDs(of: item.id).flatMap { purchases[$0] ?? [] },
        names: names
      )
      remembered.append(
        RememberedItem(
          id: item.id,
          name: item.string(.name),
          note: item.string(.note),
          stores: itemStores,
          placement: placement,
          timesBought: history.purchases.count,
          lastPurchase: history.purchases.first
        )
      )
    }
    return ListContents(
      onList: onList.sorted(by: byAddition),
      inCart: inCart.sorted(by: byAddition),
      remembered: remembered.sorted(by: byName),
      stores: stores,
      store: store
    )
  }

  // The remembered item, or nil when it is forgotten or unknown.
  static func item(_ id: UUID, in db: Database) throws -> RememberedItem? {
    try contents(db).remembered.first { $0.id == id }
  }

  // The item's purchase history, or nil when it is forgotten or unknown.
  static func history(of id: UUID, in db: Database) throws -> PurchaseHistory? {
    guard let item = try RecordColumns.fetch(.item, id: id, in: db), !item.deleted else {
      return nil
    }
    let renames = Renames(try RecordColumns.fetchAll(.item, in: db))
    let purchases = try RecordColumns.purchases(of: renames.historyIDs(of: item.id), in: db)
    return history(purchases, names: try memberNames(db))
  }

  // An item's history from the purchases of its history IDs. One move into the cart is one buy, so
  // purchases with the same member and time count once, though a rename racing Clear cart records
  // that buy under both the old item and the new.
  private static func history(_ records: [SyncRecord], names: [UUID: String]) -> PurchaseHistory {
    let newestFirst = records.sorted { lhs, rhs in
      let left = lhs.integer(.boughtAt) ?? 0
      let right = rhs.integer(.boughtAt) ?? 0
      if left != right { return left > right }
      return lhs.id.uuidString < rhs.id.uuidString
    }
    var buys = Set<Buy>()
    let unique = newestFirst.filter { record in
      buys.insert(Buy(member: record.id(.boughtBy), time: record.integer(.boughtAt))).inserted
    }
    let purchases = unique.map { record in
      var boughtBy: String?
      if let member = record.id(.boughtBy) { boughtBy = names[member] }
      return Purchase(
        id: record.id,
        boughtBy: boughtBy,
        boughtAt: date(record.integer(.boughtAt) ?? 0)
      )
    }
    return PurchaseHistory(purchases: purchases)
  }

  private static func memberNames(_ db: Database) throws -> [UUID: String] {
    var names: [UUID: String] = [:]
    for member in try RecordColumns.fetchAll(.member, in: db) {
      names[member.id] = member.string(.name)
    }
    return names
  }

  // A time in milliseconds since the Unix epoch, as records hold it.
  private static func date(_ milliseconds: Int) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
  }

  private static func byAddition(_ lhs: Entry, _ rhs: Entry) -> Bool {
    if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
    return byName(lhs, rhs)
  }
}

// One move of an item into the cart: who moved it, and when.
private struct Buy: Hashable {
  let member: UUID?
  let time: Int?
}

// The links that renames leave, from each item to the items renamed into it, as each old item's
// `renamedTo` names the items it moved to.
private struct Renames {
  private var sources: [UUID: [UUID]] = [:]

  init(_ items: [SyncRecord]) {
    for item in items {
      for target in item.ids(.renamedTo) { sources[target, default: []].append(item.id) }
    }
  }

  // The IDs whose purchases are the item's: its own, and those of every item renamed into it,
  // directly or through earlier renames.
  func historyIDs(of id: UUID) -> Set<UUID> {
    var ids: Set<UUID> = [id]
    var pending = [id]
    while let next = pending.popLast() {
      for source in sources[next] ?? [] where ids.insert(source).inserted {
        pending.append(source)
      }
    }
    return ids
  }
}

// Orders by name as people read it, then by ID, so equal names keep one order.
func byName<Value: Identifiable<UUID>>(_ lhs: Value, _ rhs: Value) -> Bool
where Value: Named {
  switch lhs.name.localizedStandardCompare(rhs.name) {
  case .orderedAscending: true
  case .orderedDescending: false
  case .orderedSame: lhs.id.uuidString < rhs.id.uuidString
  }
}

protocol Named {
  var name: String { get }
}
