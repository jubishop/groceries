import AppSync
import AppSyncPhone
import CryptoKit
import Foundation
import GRDB
import GroceriesSync

// The orders that the Main List and the stores' views show the list in, learned from the purchases
// and drags this phone holds, so phones that hold the same show the same.
//
// Each store learns from its own trips and the drags in its own view. The Main List learns from the
// drags made in it and from the trips to the stores that are part of it, those that show items with
// no store. Where they disagree, it follows the one the household shops most. In turn, a store that
// is part of the Main List takes from it whatever its own trips and drags leave open, and the place
// of each item dragged there, until a trip shows otherwise.
struct ListOrders {
  // The order of a view's entries, and those that nothing has placed in it, which come last.
  struct Arrangement: Equatable {
    var order: [UUID]
    let unplaced: Set<UUID>
  }

  // How much more than the Main List's store another store's trips must count for the Main List to
  // follow that one.
  static let takeover = 1.5

  // The live items, by the number that trips and drags know each by.
  private let items: [UUID]
  private let numbers: [UUID: Int]
  private let names: [String]
  // The stores that are part of the Main List, each with the items its view shows.
  private let parts: [UUID: Set<Int>]
  // Each store's trips, from first to last.
  private let trips: [UUID: [Trip]]
  // The trips to the stores that are part of the Main List, from first to last, each with the store
  // that the Main List follows once it ends.
  private let partTrips: [(trip: Trip, leader: UUID)]
  // By the store whose view they were made in, or nil for the Main List, from first to last.
  private let drags: [UUID?: [Drag]]
  // When items were on the list.
  private let stays: [Stay]
  private var carries = Carries()
  // What following each trip since the first drag on the Main List found, by a digest of all it
  // depends on, or nil when that is just what the phone keeps already.
  private(set) var newOutcomes: [String: TripOutcome]?
  // The latest drag of each phone, which is what a view that takes them all up has seen.
  let latestDrags: [SyncClock]

  // One stay of an item on the list, in milliseconds since the Unix epoch.
  private struct Stay {
    let item: Int
    // Nil when its purchase recorded no add, as by an earlier build.
    let added: Int?
    // When it was picked up or removed.
    let until: Int
  }

  // What the trips to a store did with the places that drags on the Main List gave items in its
  // view.
  private struct Carries {
    // When a trip picked an item up out of its place on the store's list, by store and item.
    var ended: [UUID: [Int: Int]] = [:]
    // The orders of two items that trips confirmed, by store, with the time each trip ended.
    var confirmed: [UUID: [(lesson: LearnedOrder.Lesson, time: Int)]] = [:]
  }

  // A point in the past to give an order as of.
  private struct Moment {
    // Only the trips that ended before this count.
    var trips = Int.max
    // Only the drags made before this count.
    var drags = Int.max
  }

  init(_ db: Database) throws {
    let allItems = try RecordColumns.fetchAll(.item, in: db)
    let renames = Renames(allItems)
    // Sorted, so phones with the same items number them alike.
    let live = allItems.filter { !$0.deleted }.sorted { $0.id.uuidString < $1.id.uuidString }
    items = live.map(\.id)
    names = live.map { $0.string(.name) }
    let numbers = Dictionary(uniqueKeysWithValues: zip(items, items.indices))
    self.numbers = numbers
    // The items that count the purchases and drags of each item, and how far each does.
    var counting: [UUID: [(item: Int, reach: Reach)]] = [:]
    for (number, item) in live.enumerated() {
      for (source, reach) in renames.sources(of: item.id) {
        counting[source, default: []].append((number, reach))
      }
    }
    func counted(_ id: UUID, at time: Int) -> [Int] {
      (counting[id] ?? []).filter { $0.reach.includes(purchasedAt: time) }.map(\.item)
    }

    let stores = try Household.stores(db)
    var parts: [UUID: Set<Int>] = [:]
    for store in stores where store.includesItemsWithoutStores {
      parts[store.id] = Set(
        live.indices.filter { store.shows(Household.effectiveStores(of: live[$0], among: stores)) }
      )
    }
    self.parts = parts

    var stays: [Stay] = []
    var pickups: [UUID: [Trip.Pickup]] = [:]
    // Only the columns it needs, since a household comes to hold thousands of purchases.
    let sql = "SELECT itemID, boughtAt, boughtIn, addedAt FROM purchase"
    for purchase in try Row.fetchAll(db, sql: sql) {
      guard let itemID = Self.id(purchase["itemID"]), let time: Int = purchase["boughtAt"] else {
        continue
      }
      let items = counted(itemID, at: time)
      for item in items {
        stays.append(Stay(item: item, added: purchase["addedAt"], until: time))
      }
      if let store = Self.id(purchase["boughtIn"]) {
        pickups[store, default: []].append(Trip.Pickup(time: time, items: items))
      }
    }
    for entry in try RecordColumns.fetchAll(.entry, in: db) {
      // One cleared from the cart left a purchase, which tells of the same stay for good.
      guard let item = numbers[entry.id], !entry.deleted || !entry.bool(.checked) else { continue }
      let until = entry.deleted ? entry.fields[.deleted]?.clock.time ?? 0 : .max
      stays.append(Stay(item: item, added: entry.integer(.addedAt) ?? 0, until: until))
    }
    self.stays = stays
    var trips: [UUID: [Trip]] = [:]
    for (store, pickups) in pickups { trips[store] = Trip.trips(to: store, pickups) }
    self.trips = trips
    partTrips = Self.led(parts.keys.flatMap { trips[$0] ?? [] })

    var drags: [UUID?: [Int: Drag]] = [:]
    for record in try RecordColumns.fetchAll(.drag, in: db) {
      guard let itemID = record.id(.itemID), let store = record.fields[.draggedIn]?.value,
        let clock = record.fields[.order]?.clock
      else { continue }
      var view: UUID?
      if case .id(let id) = store { view = id }
      var order: [Int] = []
      for item in record.ids(.order).flatMap({ counted($0, at: clock.time) })
      where !order.contains(item) {
        order.append(item)
      }
      var seen: [UUID: SyncClock] = [:]
      for clock in record.clocks(.seen) { seen[clock.phone] = clock }
      for item in counted(itemID, at: clock.time) where order.contains(item) {
        if let last = drags[view]?[item], last.clock > clock { continue }
        drags[view, default: [:]][item] = Drag(item: item, clock: clock, order: order, seen: seen)
      }
    }
    self.drags = drags.mapValues { $0.values.sorted() }
    latestDrags = try Self.latestDrags(db)
    followTrips(known: try TripOutcome.fetchAll(db))
  }

  private static func id(_ text: String?) -> UUID? {
    guard let text else { return nil }
    return UUID(uuidString: text)
  }

  static func latestDrags(_ db: Database) throws -> [SyncClock] {
    var latest: [UUID: SyncClock] = [:]
    for text in try String.fetchAll(
      db,
      sql: "SELECT \"orderClock\" FROM \"drag\" WHERE \"orderClock\" IS NOT NULL"
    ) {
      guard let clock = SyncClock(text) else { continue }
      latest[clock.phone] = max(clock, latest[clock.phone] ?? clock)
    }
    return latest.values.sorted { $0.phone.uuidString < $1.phone.uuidString }
  }

  // The order that a store's view, or the Main List for nil, shows these entries in as it opens. The
  // Main List's is worked out for the whole list, which the stores that are part of it go by, and
  // leaves out the other entries only then, so the views agree.
  func arrangement(of entries: Set<UUID>, in store: UUID?) -> Arrangement {
    let list = sortedByAddition(
      stays.filter { $0.until == .max }.map { ($0.item, $0.added ?? 0) }
    )
    let shown = list.filter { entries.contains(items[$0]) }
    let view = view(of: shown, in: store, list: list, at: Moment())
    return Arrangement(
      order: view.order.map { items[$0] }.filter(entries.contains),
      unplaced: Set(view.unplaced.map { items[$0] }).intersection(entries)
    )
  }

  // The items that drags have placed in a view, each with the drag's clock: those dragged there, and in
  // a store that is part of the Main List, also those whose drag on the Main List still holds
  // there.
  func dragged(in store: UUID?) -> [(item: UUID, clock: SyncClock)] {
    var dragged = drags[store] ?? []
    if let store, parts[store] != nil { dragged += carried(to: store, at: Moment()) }
    return dragged.map { (items[$0.item], $0.clock) }
  }

  // The trips from first to last, by when they ended, each with the store that the Main List
  // follows from then on: the one whose trips count the most, though another must be well ahead to
  // take over, so alternating between two stores doesn't switch the Main List back and forth.
  private static func led(_ trips: [Trip]) -> [(trip: Trip, leader: UUID)] {
    var counts: [UUID: Double] = [:]
    var leader: UUID?
    var led: [(trip: Trip, leader: UUID)] = []
    let trips = trips.sorted {
      ($0.end, $0.store.uuidString) < ($1.end, $1.store.uuidString)
    }
    for trip in trips {
      counts = counts.mapValues { $0 * LearnedOrder.fading }
      let count = (counts[trip.store] ?? 0) + 1
      counts[trip.store] = count
      let next: UUID
      if let leader, count < takeover * (counts[leader] ?? 0) {
        next = leader
      } else {
        next = trip.store
      }
      leader = next
      led.append((trip, next))
    }
    return led
  }

  // A view's order of some items, and those nothing has placed in it, which come last.
  private struct View {
    let order: [Int]
    let unplaced: [Int]
    let learned: LearnedOrder
  }

  private func view(of shown: [Int], in store: UUID?, list: [Int], at moment: Moment) -> View {
    guard let store else { return mainList(list, at: moment) }
    let trips = (trips[store] ?? []).prefix { $0.end < moment.trips }
    let learned = LearnedOrder(
      of: items.count,
      tiers: [Array(trips)],
      drags: (drags[store] ?? []).filter { $0.clock.time < moment.drags },
      confirmed: (carries.confirmed[store] ?? []).filter { $0.time < moment.trips }.map(\.lesson)
    )
    guard parts[store] != nil else { return Self.view(of: shown, by: learned) }
    let main = mainList(list, at: moment)
    let isShown = Set(shown)
    let carried = carried(to: store, at: moment).filter { isShown.contains($0.item) }
    let moving = Set(carried.map(\.item))
    var order = learned.sorted(main.order.filter(isShown.contains))
    // An item the store's trips and drags say nothing of goes where the Main List has it.
    for (index, item) in main.order.enumerated()
    where isShown.contains(item) && !learned.knows(item) && !moving.contains(item)
      && main.learned.knows(item)
    {
      let isAnchor = { (other: Int) in !moving.contains(other) }
      if !order.place(
        item,
        after: main.order[..<index].reversed().filter(isAnchor),
        orBefore: main.order[(index + 1)...].filter(isAnchor)
      ) {
        order.append(item)
      }
    }
    let unplaced = shown.filter { !learned.knows($0) && !main.learned.knows($0) }
    order += unplaced
    for (item, above, below) in places(of: carried, in: store, at: moment) {
      if order.place(item, after: above, orBefore: below) { continue }
      let index = main.order.firstIndex(of: item) ?? main.order.endIndex
      if !order.place(
        item,
        after: main.order[..<index].reversed(),
        orBefore: main.order[index...].dropFirst()
      ) {
        order.append(item)
      }
    }
    return View(order: order, unplaced: unplaced, learned: learned)
  }

  private func mainList(_ list: [Int], at moment: Moment) -> View {
    let trips = partTrips.prefix { $0.trip.end < moment.trips }
    var tiers: [[Trip]] = []
    if let leader = trips.last?.leader {
      let all = trips.map(\.trip)
      tiers = [all.filter { $0.store == leader }, all.filter { $0.store != leader }]
    }
    let learned = LearnedOrder(
      of: items.count,
      tiers: tiers,
      drags: (drags[nil] ?? []).filter { $0.clock.time < moment.drags }
    ) { trip, dragged in
      guard let ended = carries.ended[trip.store]?[dragged] else { return false }
      return ended <= trip.end
    }
    return Self.view(of: list, by: learned)
  }

  private static func view(of items: [Int], by learned: LearnedOrder) -> View {
    let unplaced = items.filter { !learned.knows($0) }
    return View(order: learned.sorted(items) + unplaced, unplaced: unplaced, learned: learned)
  }

  // The drags on the Main List whose places a store that is part of it keeps: those that no trip
  // there has ended, and no later drag in its own view has replaced.
  private func carried(to store: UUID, at moment: Moment) -> [Drag] {
    let own = (drags[store] ?? []).filter { $0.clock.time < moment.drags }
    return (drags[nil] ?? [])
      .filter { drag in
        if drag.clock.time >= moment.drags { return false }
        if let ended = carries.ended[store]?[drag.item], ended < moment.trips { return false }
        return !own.contains { $0.item == drag.item && $0.clock > drag.clock }
      }
  }

  // Where a store's view puts the items that drags on the Main List placed, in the order to put
  // them there: right after the item each was put under, or where a later drag in the store's view
  // showed it.
  private func places(
    of carried: [Drag],
    in store: UUID,
    at moment: Moment
  ) -> [(item: Int, above: [Int], below: [Int])] {
    let own = (drags[store] ?? []).filter { $0.clock.time < moment.drags }
    var places: [(clock: SyncClock, index: Int, item: Int, above: [Int], below: [Int])] = []
    for drag in carried {
      let shown = own.last { $0.reflects(drag.clock) && $0.order.contains(drag.item) }
      if let shown, let index = shown.order.firstIndex(of: drag.item) {
        let above = Array(shown.order[..<index].reversed())
        let below = Array(shown.order[(index + 1)...])
        places.append((shown.clock, index, drag.item, above, below))
      } else {
        let index = drag.order.firstIndex(of: drag.item) ?? 0
        places.append((drag.clock, index, drag.item, Array(drag.order[..<index].suffix(1)), []))
      }
    }
    return places.sorted { ($0.clock, $0.index) < ($1.clock, $1.index) }
      .map { ($0.item, $0.above, $0.below) }
  }

  // Follows each trip to a store that is part of the Main List, and keeps what it did with the
  // drags on the Main List before it. A trip's outcome depends only on what came before its end, so
  // one already known stands while none of that has changed.
  private mutating func followTrips(known: [String: TripOutcome]) {
    let dragged = drags[nil] ?? []
    let clocks = Dictionary(uniqueKeysWithValues: dragged.map { ($0.item, $0.clock) })
    var waiting: [(drag: Drag, store: UUID?)] = dragged.map { ($0, nil) }
    for store in parts.keys { waiting += (drags[store] ?? []).map { ($0, store) } }
    waiting.sort { $0.drag > $1.drag }
    var digest = Digest(items)
    var outcomes: [String: TripOutcome] = [:]
    for (trip, _) in partTrips {
      digest.add(trip)
      while let next = waiting.last, next.drag.clock.time < trip.end {
        digest.add(next.drag, in: next.store)
        waiting.removeLast()
      }
      guard let first = dragged.first, trip.end > first.clock.time else { continue }
      let active = dragged.filter { carries.ended[trip.store]?[$0.item] == nil }
      let replaced = active.filter { drag in
        (drags[trip.store] ?? []).contains { $0.item == drag.item && $0.clock > drag.clock }
      }
      let shows = parts[trip.store] ?? []
      var inputs = digest
      for stay in stayed(from: trip.start, to: trip.end, on: trip) {
        inputs.add(stay.item)
        inputs.add(names[stay.item])
        inputs.add([stay.start, stay.until, shows.contains(stay.item) ? 1 : 0])
      }
      for drag in replaced { inputs.add(drag.item) }
      let key = inputs.description
      let outcome =
        known[key] ?? follow(trip, active, replaced: Set(replaced.map(\.item)))
      outcomes[key] = outcome
      digest.add(outcome)
      for id in outcome.ended {
        guard let item = numbers[id] else { continue }
        carries.ended[trip.store, default: [:]][item] = trip.end
      }
      for pair in outcome.confirmed {
        guard let first = numbers[pair.first], let second = numbers[pair.second],
          let item = numbers[pair.dragged], let clock = clocks[item]
        else { continue }
        let lesson = LearnedOrder.Lesson(
          first: first,
          second: second,
          dragged: item,
          clock: clock,
          source: .trip
        )
        carries.confirmed[trip.store, default: []].append((lesson, trip.end))
      }
    }
    if outcomes != known { newOutcomes = outcomes }
  }

  // Compares a trip with the order the store's view showed, for the items whose drags on the Main
  // List still held there. One picked up out of its place ends its drag, while two picked up in
  // their places teach the store's own route their order, unless a later drag there has `replaced`
  // the one on the Main List.
  private func follow(_ trip: Trip, _ dragged: [Drag], replaced: Set<Int>) -> TripOutcome {
    let all = (drags[nil] ?? []) + (drags[trip.store] ?? [])
    let start = stayed(at: trip.start, on: trip)
    // The store's views during the trip, by how many drags had been made, and for an item added during
    // it, when another was picked up.
    var views: [[Int]: [Int]] = [:]
    var outcome = TripOutcome()
    for drag in dragged {
      guard let time = trip.time(of: drag.item), time > drag.clock.time else { continue }
      var isEnded = false
      for pickup in trip.pickups where pickup.time != time && pickup.time > drag.clock.time {
        let moment = Moment(trips: trip.start, drags: min(time, pickup.time))
        for other in pickup.items {
          var key = [all.count { $0.clock.time < moment.drags }]
          var list = start
          if !start.contains(drag.item) || !start.contains(other) {
            key.append(moment.drags)
            list = stayed(at: moment.drags, on: trip)
          }
          let shown = views[key] ?? shown(list, on: trip, at: moment)
          views[key] = shown
          guard let index = shown.firstIndex(of: drag.item),
            let otherIndex = shown.firstIndex(of: other)
          else { continue }
          let isFirst = time < pickup.time
          if isFirst != (index < otherIndex) {
            isEnded = true
          } else if !replaced.contains(drag.item) {
            outcome.confirmed.append(
              TripOutcome.Pair(
                first: items[isFirst ? drag.item : other],
                second: items[isFirst ? other : drag.item],
                dragged: items[drag.item]
              )
            )
          }
        }
      }
      if isEnded { outcome.ended.append(items[drag.item]) }
    }
    return outcome
  }

  private func shown(_ list: [Int], on trip: Trip, at moment: Moment) -> [Int] {
    let picked = Set(trip.pickups.flatMap(\.items))
    let shows = parts[trip.store] ?? []
    let shown = list.filter { shows.contains($0) || picked.contains($0) }
    return view(of: shown, in: trip.store, list: list, at: moment).order
  }

  // The items that were on the list at a time during a trip, or already in the cart from it, in the
  // order they were added.
  private func stayed(at time: Int, on trip: Trip) -> [Int] {
    var added: [Int: Int] = [:]
    for stay in stayed(from: time, to: time, on: trip) {
      added[stay.item] = max(stay.start, added[stay.item] ?? stay.start)
    }
    return sortedByAddition(added.map { ($0.key, $0.value) })
  }

  // The stays on the list that reached into part of a trip, or that the trip ended, by item, then from
  // first to last.
  private func stayed(
    from start: Int,
    to end: Int,
    on trip: Trip
  ) -> [(item: Int, start: Int, until: Int)] {
    stays.compactMap { stay in
      let isPickup =
        stay.until >= trip.start && stay.until <= trip.end
        && trip.time(of: stay.item) == stay.until
      guard stay.until >= start || isPickup,
        let added = stay.added ?? (isPickup ? trip.start : nil),
        added <= end
      else { return nil }
      return (stay.item, added, min(stay.until, trip.end + 1))
    }
    .sorted { ($0.item, $0.start, $0.until) < ($1.item, $1.start, $1.until) }
  }

  // As `Household.byAddition` sorts entries.
  private func sortedByAddition(_ items: [(item: Int, added: Int)]) -> [Int] {
    items.sorted { lhs, rhs in
      if lhs.added != rhs.added { return lhs.added < rhs.added }
      return switch names[lhs.item].localizedStandardCompare(names[rhs.item]) {
      case .orderedAscending: true
      case .orderedDescending: false
      case .orderedSame: lhs.item < rhs.item
      }
    }
    .map(\.item)
  }
}

// What following a trip to a store found of the drags on the Main List that held there. The phone
// keeps it, so that opening a view follows only the trips since.
struct TripOutcome: Codable, Equatable {
  struct Pair: Codable, Equatable {
    let first: UUID
    let second: UUID
    let dragged: UUID
  }

  // The items whose drags it ended.
  var ended: [UUID] = []
  // The orders of two items that it picked up as the view showed them.
  var confirmed: [Pair] = []

  static func fetchAll(_ db: Database) throws -> [String: TripOutcome] {
    var outcomes: [String: TripOutcome] = [:]
    for row in try Row.fetchAll(db, sql: "SELECT digest, outcome FROM tripOutcome") {
      let outcome: String = row["outcome"]
      outcomes[row["digest"]] = try JSONDecoder().decode(Self.self, from: Data(outcome.utf8))
    }
    return outcomes
  }

  static func save(_ outcomes: [String: TripOutcome], _ db: Database) throws {
    let saved = try fetchAll(db)
    for digest in saved.keys where outcomes[digest] == nil {
      try db.execute(sql: "DELETE FROM tripOutcome WHERE digest = ?", arguments: [digest])
    }
    for (digest, outcome) in outcomes where saved[digest] == nil {
      let text = String(decoding: try JSONEncoder().encode(outcome), as: UTF8.self)
      try db.execute(
        sql: "INSERT INTO tripOutcome (digest, outcome) VALUES (?, ?)",
        arguments: [digest, text]
      )
    }
  }
}

// A digest of what a trip's outcome depends on, by the IDs of the items rather than their numbers,
// which change as items come and go.
private struct Digest {
  private let items: [Data]
  private var hash = SHA256()

  // Goes up with any change to how trips are followed or orders learned, so none that an earlier build
  // kept stands.
  private static let version = 2

  init(_ items: [UUID]) {
    self.items = items.map { Data($0.uuidString.utf8) }
    add([Self.version])
  }

  mutating func add(_ item: Int) { hash.update(data: items[item]) }

  mutating func add(_ text: String) { hash.update(data: Data("\(text.utf8.count) \(text)".utf8)) }

  mutating func add(_ outcome: TripOutcome) {
    add("ended \(outcome.ended)")
    add("confirmed \(outcome.confirmed.map { [$0.first, $0.second, $0.dragged] })")
  }

  mutating func add(_ numbers: [Int]) {
    hash.update(data: Data(";\(numbers)".utf8))
  }

  mutating func add(_ trip: Trip) {
    hash.update(data: Data("trip \(trip.store)".utf8))
    for pickup in trip.pickups {
      add([pickup.time])
      for item in pickup.items { add(item) }
    }
  }

  mutating func add(_ drag: Drag, in store: UUID?) {
    let seen = drag.seen.values.map(\.description).sorted()
    hash.update(data: Data("drag \(store?.uuidString ?? "") \(drag.clock) \(seen)".utf8))
    add(drag.item)
    for item in drag.order { add(item) }
  }

  var description: String {
    hash.finalize().map { String($0, radix: 16) }.joined(separator: ".")
  }
}

extension Array where Element: Equatable {
  // Moves an element to just after the first of `above` that is here, or else just before the first
  // of `below`. When none is, it takes the element out and returns false.
  mutating func place(
    _ element: Element,
    after above: some Sequence<Element>,
    orBefore below: some Sequence<Element>
  ) -> Bool {
    removeAll { $0 == element }
    for other in above {
      guard let index = firstIndex(of: other) else { continue }
      insert(element, at: index + 1)
      return true
    }
    for other in below {
      guard let index = firstIndex(of: other) else { continue }
      insert(element, at: index)
      return true
    }
    return false
  }
}
