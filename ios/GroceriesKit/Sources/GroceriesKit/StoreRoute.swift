import Foundation
import GRDB
import GroceriesSync

// The order the household usually picks items up in one store, learned from when its members moved
// them into the cart there. It compares two items only when one member picked both up on one trip, so
// two phones' clocks decide nothing between items, only which of two trips came later.
struct StoreRoute: Equatable, Sendable {
  // One move into the cart in the store, of the items that count its purchase: none once they are
  // forgotten, and more than one when a renamed item's old name came back.
  struct Pickup {
    let member: UUID
    // Milliseconds since the Unix epoch.
    let time: Int
    let items: [UUID]
  }

  // Pickups that follow each other within this long, in milliseconds, are at one place in the store,
  // and say nothing about the order there.
  static let samePlace = 2_000
  // The longest one trip goes without a pickup, in milliseconds.
  static let longestPause = 4 * 60 * 60 * 1000
  // How much a trip counts compared with one that began after it ended.
  static let fading = 0.96
  // The share of its trips, each counted by that much, that an order of two items needs.
  static let usual = 0.6

  // Where `order` holds each item that has been picked up in the store.
  private let indexes: [UUID: Int]
  private let order: Precedence

  init(_ pickups: [Pickup]) {
    // Sorted, so phones with the same pickups add the same numbers in the same order, and get the
    // same sums.
    let items = Set(pickups.flatMap(\.items)).sorted { $0.uuidString < $1.uuidString }
    let indexes = Dictionary(uniqueKeysWithValues: zip(items, items.indices))
    self.indexes = indexes
    let trips = Self.trips(pickups)
    // How much the trips that picked up one item before another count, by the first's index, then
    // the second's.
    var counts = Array(repeating: 0.0, count: items.count * items.count)
    for trip in trips {
      let later = trips.count { $0.start > trip.end }
      let count = pow(Self.fading, Double(later))
      let places = trip.places.map { $0.compactMap { indexes[$0] } }
      for (index, place) in places.enumerated() {
        for next in places[(index + 1)...].joined() {
          for item in place { counts[item * items.count + next] += count }
        }
      }
    }
    order = Self.order(of: items.count, counts)
  }

  // Puts entries in the route's order. Those whose order it doesn't know stay in the order they were
  // added, and those never picked up in the store come after the rest.
  func sorted(_ entries: [Entry]) -> [Entry] {
    let added = entries.sorted(by: Household.byAddition)
    var waiting: [(entry: Entry, index: Int)] = []
    for entry in added {
      if let index = indexes[entry.id] { waiting.append((entry, index)) }
    }
    var sorted: [Entry] = []
    while let next = waiting.firstIndex(where: { candidate in
      !waiting.contains { order.puts($0.index, before: candidate.index) }
    }) {
      sorted.append(waiting.remove(at: next).entry)
    }
    return sorted + added.filter { indexes[$0.id] == nil }
  }

  // Puts an entry among others without moving them: before the first that the route puts after it, or
  // else after those that have been picked up in the store. One that never has comes last.
  func insert(_ entry: Entry, into entries: inout [Entry]) {
    guard let index = indexes[entry.id] else {
      entries.append(entry)
      return
    }
    let next = entries.firstIndex { other in
      guard let other = indexes[other.id] else { return false }
      return order.puts(index, before: other)
    }
    if let next {
      entries.insert(entry, at: next)
    } else if let last = entries.lastIndex(where: { indexes[$0.id] != nil }) {
      entries.insert(entry, at: last + 1)
    } else {
      entries.insert(entry, at: 0)
    }
  }

  // One member's pickups, without a long pause between them.
  private struct Trip {
    let start: Int
    let end: Int
    // The items picked up at each place, in the order the member came to them. An item is only at the
    // first place it was picked up.
    let places: [Set<UUID>]
  }

  private static func trips(_ pickups: [Pickup]) -> [Trip] {
    var trips: [Trip] = []
    let members = Dictionary(grouping: pickups, by: \.member)
      .sorted { $0.key.uuidString < $1.key.uuidString }
    for (_, pickups) in members {
      let sorted = pickups.sorted { $0.time < $1.time }
      for trip in sorted.split(pausesOver: longestPause) {
        guard let start = trip.first?.time, let end = trip.last?.time else { continue }
        var seen: Set<UUID> = []
        let places = trip.split(pausesOver: samePlace)
          .map { place in
            let new = Set(place.flatMap(\.items)).subtracting(seen)
            seen.formUnion(new)
            return new
          }
        trips.append(Trip(start: start, end: end, places: places))
      }
    }
    return trips
  }

  // The order that the trips usually took. It takes pairs of items from the surest to the least sure,
  // and leaves out each that contradicts the surer ones, or that contradicts others just as sure.
  private static func order(of size: Int, _ counts: [Double]) -> Precedence {
    var pairs: [(first: Int, second: Int, lead: Double)] = []
    for one in 0..<size {
      for other in (one + 1)..<size {
        let before = counts[one * size + other]
        let after = counts[other * size + one]
        guard before + after > 0, max(before, after) >= usual * (before + after) else { continue }
        pairs.append(
          before > after ? (one, other, before - after) : (other, one, after - before)
        )
      }
    }
    pairs.sort { $0.lead > $1.lead }
    var order = Precedence(size: size)
    var rest = pairs[...]
    while let lead = rest.first?.lead {
      let equals = rest.prefix { $0.lead == lead }
      rest = rest.dropFirst(equals.count)
      let new = equals.filter {
        !order.puts($0.first, before: $0.second) && !order.puts($0.second, before: $0.first)
      }
      var all = order
      for pair in new { all.put(pair.first, before: pair.second) }
      for pair in new where !all.puts(pair.second, before: pair.first) {
        order.put(pair.first, before: pair.second)
      }
    }
    return order
  }
}

extension [StoreRoute.Pickup] {
  // Splits pickups in the order of their times wherever one follows the last by more than `pause`.
  fileprivate func split(pausesOver pause: Int) -> [[StoreRoute.Pickup]] {
    var parts: [[StoreRoute.Pickup]] = []
    for pickup in self {
      if let last = parts.last?.last, pickup.time - last.time <= pause {
        parts[parts.count - 1].append(pickup)
      } else {
        parts.append([pickup])
      }
    }
    return parts
  }
}

// Which things come before which others, directly or through more things between them.
private struct Precedence: Equatable, Sendable {
  private let size: Int
  // How many words hold a bit for each thing.
  private let width: Int
  // A row of words for each thing, whose bits are the things it comes before.
  private var rows: [UInt64]

  init(size: Int) {
    self.size = size
    width = (size + 63) / 64
    rows = Array(repeating: 0, count: size * width)
  }

  func puts(_ first: Int, before second: Int) -> Bool {
    rows[first * width + second / 64] & (1 << (second % 64)) != 0
  }

  mutating func put(_ first: Int, before second: Int) {
    guard !puts(first, before: second) else { return }
    var added = Array(rows[(second * width)..<((second + 1) * width)])
    added[second / 64] |= 1 << (second % 64)
    for thing in 0..<size where thing == first || puts(thing, before: first) {
      for word in 0..<width { rows[thing * width + word] |= added[word] }
    }
  }
}

extension Household {
  // The route through a store, from the purchases this phone holds that name it. A renamed item
  // counts the pickups its history holds.
  static func route(through store: UUID, _ db: Database) throws -> StoreRoute {
    let items = try RecordColumns.fetchAll(.item, in: db)
    let renames = Renames(items)
    // The items that count purchases of each item, and how far each does.
    var counting: [UUID: [(item: UUID, reach: Reach)]] = [:]
    for item in items where !item.deleted {
      for (source, reach) in renames.sources(of: item.id) {
        counting[source, default: []].append((item.id, reach))
      }
    }
    var pickups: [StoreRoute.Pickup] = []
    for purchase in try RecordColumns.purchases(in: store, db) {
      guard let itemID = purchase.id(.itemID), let member = purchase.id(.boughtBy),
        let time = purchase.integer(.boughtAt)
      else { continue }
      let items = (counting[itemID] ?? []).filter { $0.reach.includes(purchasedAt: time) }
      pickups.append(StoreRoute.Pickup(member: member, time: time, items: items.map(\.item)))
    }
    return StoreRoute(pickups)
  }
}
