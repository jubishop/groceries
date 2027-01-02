import AppSync
import AppSyncPhone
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
// time they did, with the add that had put it on the list.
public struct Purchase: Identifiable, Hashable, Sendable {
  public let id: UUID
  // The name of the member who bought it, or nil for anyone but the two members.
  public let boughtBy: String?
  public let boughtAt: Date
  // Nil when no add was recorded, as by an earlier build.
  public let added: Addition?

  public struct Addition: Hashable, Sendable {
    // The name of the member who added it, or nil for anyone but the two members.
    public let by: String?
    public let at: Date
  }
}

// An item the household remembers. Its note, image, and stores belong to it, so adding it again
// brings them back.
public struct RememberedItem: Identifiable, Hashable, Sendable, Named {
  public let id: UUID
  public let name: String
  public let note: String
  public let image: ItemImage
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
  public let image: ItemImage
  // The name of the member who added it, or nil for anyone but the two members.
  public let addedBy: String?
  public let addedAt: Date
  // Nil while it is on the list.
  public let checkedOff: CheckOff?

  public struct CheckOff: Hashable, Sendable {
    // The name of the member who checked it off, or nil for anyone but the two members.
    public let by: String?
    public let at: Date
    // The store it names, which may be deleted, or nil for none.
    let store: UUID?
  }
}

// The entries in the cart that were checked off for one store, or for none.
public struct CartGroup: Identifiable, Hashable, Sendable {
  // The store's ID, or nil for the entries whose check-offs name no store, or a deleted one.
  public let id: UUID?
  // The store's name or "No Store", or nil when no entry in the cart names a store.
  public let heading: String?
  // In the order they were added.
  public let entries: [Entry]
}

// What the list shows: the entries on it, in the view of the store it shows, the household's cart,
// the items the household remembers, and the household's stores.
public struct ListContents: Equatable, Sendable {
  // In the order they were added, or as `ListModel` shows them, in the view's own order.
  public private(set) var onList: [Entry]
  // The same in every view: by store name, with the entries that name no store last.
  public let cart: [CartGroup]
  public let remembered: [RememberedItem]
  // By name.
  public let stores: [Store]
  // The store whose view the list shows, or nil for the Main List.
  public let store: Store?
  // The latest drag of each phone, so contents change when a view was rearranged.
  let latestDrags: [SyncClock]
  // The clock of the edit that last checked each entry off, or moved it back.
  let checks: [UUID: SyncClock]
  // Every entry whose item the view shows, those in the cart included, in the view's own order once
  // `ListModel` shows them.
  private(set) var order: [UUID]

  // The entries in the cart, as it shows them.
  public var inCart: [Entry] { cart.flatMap(\.entries) }

  // The entries in the cart whose items the view shows, which alone keep its order still.
  var ownInCart: Set<UUID> { Set(inCart.map(\.id)).intersection(order) }

  // Puts the entries on the list in an order that has every entry the view shows.
  mutating func arrange(_ order: [UUID]) {
    self.order = order
    let byID = Dictionary(onList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    onList = order.compactMap { byID[$0] }
  }
}

// Every purchase of an item, newest first: those of its own ID, and those that the items renamed
// into it held when they were renamed.
public struct PurchaseHistory: Equatable, Sendable {
  public let purchases: [Purchase]

  public var typicalGap: PurchaseGap? { PurchaseGap(purchases.map(\.boughtAt)) }
}

extension Household {
  // The list's contents. An entry counts only while it and its item are live, and entries are in the
  // order they were added. The Main List and each store's view show only some of the entries on the
  // list, by their items' stores; the cart and an item's place on the list stay the same in all.
  func contents(_ db: Database) throws -> ListContents {
    let stores = try Self.stores(db)
    let store = try Self.listStore(db, among: stores)
    let allItems = try RecordColumns.fetchAll(.item, in: db)
    let renames = Renames(allItems)
    let items = allItems.filter { !$0.deleted }
    let entries = try RecordColumns.fetchAll(.entry, in: db).filter { !$0.deleted }
    let entriesByID = Dictionary(
      entries.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let photos = try HeldPhotos.addresses(db)
    var purchases: [UUID: [SyncRecord]] = [:]
    for purchase in try RecordColumns.fetchAll(.purchase, in: db) {
      guard let itemID = purchase.id(.itemID) else { continue }
      purchases[itemID, default: []].append(purchase)
    }
    var onList: [Entry] = []
    var inCart: [Entry] = []
    var remembered: [RememberedItem] = []
    var checks: [UUID: SyncClock] = [:]
    var shownInView: Set<UUID> = []
    for item in items {
      var placement = Placement.remembered
      let itemStores = Self.effectiveStores(of: item, among: stores)
      let shown = store?.shows(itemStores) ?? stores.mainListShows(itemStores)
      let image = ItemImage(item, holding: photos)
      if let record = entriesByID[item.id] {
        var checkedOff: Entry.CheckOff?
        if record.bool(.checked), let time = record.integer(.cartedAt) {
          checkedOff = Entry.CheckOff(
            by: names.name(record.id(.cartedBy)),
            at: Date(milliseconds: time),
            store: record.cartedIn
          )
        }
        let entry = Entry(
          id: item.id,
          name: item.string(.name),
          note: item.string(.note),
          image: image,
          addedBy: names.name(record.id(.addedBy)),
          addedAt: Date(milliseconds: record.integer(.addedAt) ?? 0),
          checkedOff: checkedOff
        )
        if record.bool(.checked) {
          placement = .inCart
          inCart.append(entry)
        } else {
          placement = .onList
          if shown { onList.append(entry) }
        }
        if shown { shownInView.insert(item.id) }
        checks[item.id] = record.fields[.checked]?.clock
      }
      let sources = renames.sources(of: item.id)
      let history = history(sources.keys.flatMap { purchases[$0] ?? [] }, from: sources)
      remembered.append(
        RememberedItem(
          id: item.id,
          name: item.string(.name),
          note: item.string(.note),
          image: image,
          stores: itemStores,
          placement: placement,
          timesBought: history.purchases.count,
          lastPurchase: history.purchases.first
        )
      )
    }
    onList.sort(by: Self.byAddition)
    inCart.sort(by: Self.byAddition)
    return ListContents(
      onList: onList,
      cart: Self.groups(inCart, among: stores),
      remembered: remembered.sorted(by: byName),
      stores: stores,
      store: store,
      latestDrags: try ListOrders.latestDrags(db),
      checks: checks,
      order: (onList + inCart).map(\.id).filter(shownInView.contains)
    )
  }

  // The entries in the cart by the store that each one's check-off names, in the order of `stores`.
  private static func groups(_ inCart: [Entry], among stores: [Store]) -> [CartGroup] {
    let live = Set(stores.map(\.id))
    let byStore = Dictionary(grouping: inCart) { entry -> UUID? in
      guard let store = entry.checkedOff?.store, live.contains(store) else { return nil }
      return store
    }
    var groups: [CartGroup] = []
    for store in stores {
      guard let entries = byStore[store.id] else { continue }
      groups.append(CartGroup(id: store.id, heading: store.name, entries: entries))
    }
    if let others = byStore[nil] {
      let heading = groups.isEmpty ? nil : "No Store"
      groups.append(CartGroup(id: nil, heading: heading, entries: others))
    }
    return groups
  }

  // The remembered item, or nil when it is forgotten or unknown.
  func item(_ id: UUID, in db: Database) throws -> RememberedItem? {
    try contents(db).remembered.first { $0.id == id }
  }

  // The item's purchase history, or nil when it is forgotten or unknown.
  func history(of id: UUID, in db: Database) throws -> PurchaseHistory? {
    guard let item = try RecordColumns.fetch(.item, id: id, in: db), !item.deleted else {
      return nil
    }
    let sources = Renames(try RecordColumns.fetchAll(.item, in: db)).sources(of: item.id)
    let purchases = try RecordColumns.fetchAll(
      .purchase,
      where: .itemID,
      isAmong: sources.keys,
      in: db
    )
    return history(purchases, from: sources)
  }

  // An item's history from the purchases of its sources, leaving out those past each source's
  // reach. One move into the cart is one buy, so purchases with the same member and time count
  // once, though a rename racing Clear cart records that buy under both the old item and the new. Its
  // add is the later of theirs by its own time, since the rename gave the add it moved a new clock.
  private func history(
    _ records: [SyncRecord],
    from sources: [UUID: Reach]
  ) -> PurchaseHistory {
    let counted = records.filter { record in
      guard let itemID = record.id(.itemID), let reach = sources[itemID] else { return false }
      return reach.includes(purchasedAt: record.integer(.boughtAt) ?? 0)
    }
    let newestFirst = counted.sorted { lhs, rhs in
      let left = lhs.integer(.boughtAt) ?? 0
      let right = rhs.integer(.boughtAt) ?? 0
      if left != right { return left > right }
      return lhs.id.uuidString < rhs.id.uuidString
    }
    var unique: [SyncRecord] = []
    var buys = Set<Buy>()
    var adds: [Buy: Add] = [:]
    for record in newestFirst {
      let buy = Buy(record)
      if buys.insert(buy).inserted { unique.append(record) }
      if let add = Add(record), add.time > adds[buy]?.time ?? .min { adds[buy] = add }
    }
    let purchases = unique.map { record in
      let buy = Buy(record)
      var added: Purchase.Addition?
      if let add = adds[buy] {
        added = Purchase.Addition(by: names.name(add.member), at: Date(milliseconds: add.time))
      }
      return Purchase(
        id: record.id,
        boughtBy: names.name(buy.member),
        boughtAt: Date(milliseconds: buy.time ?? 0),
        added: added
      )
    }
    return PurchaseHistory(purchases: purchases)
  }

  static func byAddition(_ lhs: Entry, _ rhs: Entry) -> Bool {
    if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
    return byName(lhs, rhs)
  }
}

// One move of an item into the cart: who moved it, and when.
private struct Buy: Hashable {
  let member: UUID?
  let time: Int?

  init(_ purchase: SyncRecord) {
    member = purchase.id(.boughtBy)
    time = purchase.integer(.boughtAt)
  }
}

// The add that put a purchase's item on the list: who added it, and when.
private struct Add {
  let member: UUID
  let time: Int

  // The purchase's add, or nil when it recorded none.
  init?(_ purchase: SyncRecord) {
    guard let member = purchase.id(.addedBy), let time = purchase.integer(.addedAt) else {
      return nil
    }
    self.member = member
    self.time = time
  }
}

// How much of an item's purchases a history counts: those up to a rename, or all of them, which
// ranks above any rename.
enum Reach: Comparable {
  case upTo(SyncClock)
  case whole

  // A purchase has the time of its move into the cart, whose clock is no earlier than that, so a
  // phone that had seen the move renames with a clock no earlier either.
  func includes(purchasedAt time: Int) -> Bool {
    switch self {
    case .upTo(let clock): time <= clock.time
    case .whole: true
    }
  }
}

// The links that renames leave, from each item to the items renamed into it, which each old item's
// `renamedTo` holds.
struct Renames {
  private struct Link {
    let source: UUID
    let target: UUID
    let clock: SyncClock
    // Whether the source hasn't come back since this rename, as its `deleted` still holds the
    // rename's write. A phone that missed the rename may still record purchases of the source,
    // which then count toward the item it moved to.
    let current: Bool
  }

  // By the item each leads to.
  private var links: [UUID: [Link]] = [:]
  // By the item each leads from, the earliest first.
  private var moves: [UUID: [Link]] = [:]

  init(_ items: [SyncRecord]) {
    for item in items {
      for (clock, target) in item.idsByClock(.renamedTo).sorted(by: { $0.key < $1.key }) {
        let current = item.fields[.deleted] == SyncField(.bool(true), clock: clock)
        let link = Link(source: item.id, target: target, clock: clock, current: current)
        links[target, default: []].append(link)
        moves[item.id, default: []].append(link)
      }
    }
  }

  // The items whose purchases count toward an item, and how far each one's do: all of its own, and
  // for each item renamed into it, directly or through earlier renames, what that item's history
  // held at the rename. An item reached in more than one way counts by the furthest reach.
  func sources(of id: UUID) -> [UUID: Reach] {
    var sources: [UUID: Reach] = [id: .whole]
    var pending = [id]
    while let next = pending.popLast() {
      guard let reach = sources[next] else { continue }
      for link in links[next] ?? [] where .upTo(link.clock) < reach {
        let carried = link.current ? reach : .upTo(link.clock)
        if let known = sources[link.source], known >= carried { continue }
        sources[link.source] = carried
        pending.append(link.source)
      }
    }
    return sources
  }

  // The one item that a purchase of `id` is of now: where the first rename since moved it, and each
  // later one from there. Its history holds the purchase, though others' can too, as that of an old name
  // added again.
  func present(_ id: UUID, boughtAt time: Int) -> UUID {
    var present = id
    var last: SyncClock?
    while let move = moves[present]?
      .first(where: { move in
        if let last, move.clock <= last { return false }
        return move.current || Reach.upTo(move.clock).includes(purchasedAt: time)
      })
    {
      present = move.target
      last = move.clock
    }
    return present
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
