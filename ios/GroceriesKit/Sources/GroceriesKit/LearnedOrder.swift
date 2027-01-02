import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync

// The order a view's items usually go in, learned from the order the household's members moved them
// into the cart, and from the drags that rearranged the view. It goes by the times their phones
// recorded, whoever moved each item. Items are numbers below a size, as `ListOrders` counts them.
struct LearnedOrder: Equatable, Sendable {
  // What a drag says of two items, one of them the one dragged.
  struct Lesson: Equatable, Sendable {
    enum Source: Equatable, Sendable {
      // The drag was made in this view, and left them this far apart.
      case drag(distance: Int)
      // So was this one, but before the view had taken up the last drag of the other item, as when each
      // phone dragged one offline. So it showed that item where it no longer was, and what else either
      // drag says comes first.
      case outdatedDrag
      // The drag was made on the Main List, and a trip to the store then picked them up in this
      // order.
      case trip
    }

    let first: Int
    let second: Int
    let dragged: Int
    // The drag's clock.
    let clock: SyncClock
    let source: Source
  }

  // How much a trip counts compared with the next one.
  static let fading = 0.96
  // The share of its trips, each counted by that much, that an order of two items needs.
  static let usual = 0.6
  // How many trips a drag counts as.
  static let dragCount = 2.0
  // How many trips have to pick a dragged item up before its drag no longer comes first.
  static let dragHold = 3

  private let known: [Bool]
  private let order: Precedence

  // Learns from trips, in tiers of which each only fills in what those before it leave open, from
  // drags in the view, and from what trips confirmed of the drags made on the Main List. A trip
  // that takes two items against a drag counts against it only where `counts` says so.
  //
  // A drag sets aside what earlier trips say of the dragged item and each item the view showed. Those
  // pairs go the way that the drag and the trips since leave them. They come first, the latest drag's
  // before the rest, until `dragHold` trips since have picked the dragged item up, so neither trips
  // through a third item nor other drags keep the latest drag from holding. The trips' own pairs
  // follow, surest first, each unless it contradicts what came before. A drag's pairs that no longer
  // come first settle among them, so trips correct the order around the dragged item too. One whose
  // other item was dragged later goes by the trips since, or else only fills in what is left, so an
  // earlier drag can't undo a later one either. Nor can trips that don't count against a drag undo it
  // through a third item, since what only they say of the dragged item then fills in after the rest.
  init(
    of size: Int,
    tiers: [[Trip]],
    drags: [Drag] = [],
    confirmed: [Lesson] = [],
    counts: (Trip, _ dragged: Int) -> Bool = { _, _ in true }
  ) {
    let drags = drags.sorted()
    let lessons = Lessons(of: size, drags, confirmed)
    let evidence = tiers.map { Evidence($0, of: size, against: lessons, counts) }
    var known = Array(repeating: false, count: size)
    for item in evidence.flatMap(\.items) { known[item] = true }
    for item in drags.flatMap(\.order) { known[item] = true }
    for lesson in confirmed {
      known[lesson.first] = true
      known[lesson.second] = true
    }
    self.known = known

    var order = Precedence(size: size)
    // Until another trip, the last drag's whole order stands, so sorting again changes nothing.
    if let last = drags.last,
      !tiers.joined().contains(where: { $0.end > last.clock.time })
    {
      order.fill(last, whole: true, lessons)
    }

    // Which pairs each tier's own say of was weighed against a lesson, by their items' numbers.
    var weighed = Array(
      repeating: Array(repeating: false, count: size * size),
      count: tiers.count
    )
    // The pairs of lessons that don't come first, by the tier that decides them: those that settle among
    // its recent pairs, and among its older ones.
    var recent: [[Pair]] = Array(repeating: [], count: tiers.count)
    var older = recent
    // What all lessons say, the latest drag's first. One that contradicts a later drag's never comes
    // first, though the later one may not either, or it would undo a drag that trips have confirmed.
    var taught = order
    for lesson in lessons.latestFirst {
      // The first tier decides, unless it says nothing of one of the items.
      let tier =
        evidence.firstIndex { $0.has(lesson.first) && $0.has(lesson.second) } ?? evidence.count - 1
      var lead = Self.dragCount
      var isFirst = true
      if tier >= 0 {
        let trips = tiers[tier].count { $0.end > lesson.clock.time }
        lead = evidence[tier].lead(of: lesson, countingAs: lead * pow(Self.fading, Double(trips)))
        isFirst = evidence[tier].pickups(since: lesson) < Self.dragHold
        weighed[tier][min(lesson.first, lesson.second) * size + max(lesson.first, lesson.second)] =
          true
      }
      if lead == 0 { continue }
      let pair =
        lead > 0
        ? Pair(first: lesson.first, second: lesson.second, lead: lead)
        : Pair(first: lesson.second, second: lesson.first, lead: -lead)
      taught.settle(pair.first, before: pair.second)
      if isFirst, taught.puts(pair.first, before: pair.second) {
        order.settle(pair.first, before: pair.second)
      } else if tier >= 0 {
        if !lessons.isBeforeDrag(lesson) {
          recent[tier].append(pair)
        } else if let pair = evidence[tier].recentPair(pair.first, before: pair.second) {
          recent[tier].append(pair)
        } else {
          older[tier].append(pair)
        }
      }
    }
    for (tier, evidence) in evidence.enumerated() {
      let (counted, followed) = evidence.recentPairs(leavingOut: weighed[tier])
      order.settle(counted, with: recent[tier])
      order.settle(followed, with: [])
      order.settle(evidence.olderPairs(leavingOut: weighed[tier]), with: older[tier])
    }
    // What a drag's order shows of the other items keeps those that nothing else places.
    for drag in drags.reversed() { order.fill(drag, whole: false, lessons) }
    self.order = order
  }

  // Whether any trip or drag has placed the item.
  func knows(_ item: Int) -> Bool { known[item] }

  // The items it knows, in their order. Those whose order it doesn't know stay in the order given.
  func sorted(_ items: [Int]) -> [Int] {
    var waiting = items.filter(knows)
    var sorted: [Int] = []
    while let next = waiting.firstIndex(where: { candidate in
      !waiting.contains { order.puts($0, before: candidate) }
    }) {
      sorted.append(waiting.remove(at: next))
    }
    return sorted
  }
}

// The order of two items that trips usually took, by how much more they did than the other.
private struct Pair {
  let first: Int
  let second: Int
  let lead: Double
}

// What drags say of each two items: the last drag that showed both.
private struct Lessons {
  // The clock of each item's last drag.
  private var dragged: [SyncClock?]
  private var lessons: [LearnedOrder.Lesson?]
  private let size: Int

  // `drags` are from first to last.
  init(of size: Int, _ drags: [Drag], _ confirmed: [LearnedOrder.Lesson]) {
    self.size = size
    dragged = Array(repeating: nil, count: size)
    lessons = Array(repeating: nil, count: size * size)
    for drag in drags {
      dragged[drag.item] = drag.clock
      guard let position = drag.order.firstIndex(of: drag.item) else { continue }
      for (index, item) in drag.order.enumerated() where item != drag.item {
        lessons[key(item, drag.item)] = LearnedOrder.Lesson(
          first: index < position ? item : drag.item,
          second: index < position ? drag.item : item,
          dragged: drag.item,
          clock: drag.clock,
          source: isOutdated(item, in: drag)
            ? .outdatedDrag : .drag(distance: abs(index - position))
        )
      }
    }
    for lesson in confirmed {
      dragged[lesson.dragged] = max(lesson.clock, dragged[lesson.dragged] ?? lesson.clock)
      if let last = self[lesson.first, lesson.second], last.clock > lesson.clock { continue }
      lessons[key(lesson.first, lesson.second)] = lesson
    }
  }

  func isDragged(_ item: Int) -> Bool { dragged[item] != nil }

  // Whether a pickup came after the item was last dragged.
  func isSinceDrag(of item: Int, _ time: Int) -> Bool {
    guard let clock = dragged[item] else { return true }
    return time > clock.time
  }

  // Whether one of a lesson's items was dragged since, in a view that didn't show the other.
  func isBeforeDrag(_ lesson: LearnedOrder.Lesson) -> Bool {
    (dragged[lesson.first] ?? lesson.clock) > lesson.clock
      || (dragged[lesson.second] ?? lesson.clock) > lesson.clock
  }

  // Whether the item was dragged since a drag showed it.
  func isOutdated(_ item: Int, in drag: Drag) -> Bool {
    guard let clock = dragged[item] else { return false }
    return !drag.reflects(clock)
  }

  // The latest drag's first, and of one drag's, the nearest items'. Outdated ones come after the rest.
  var latestFirst: [LearnedOrder.Lesson] {
    lessons.compactMap(\.self)
      .sorted { lhs, rhs in
        let isOutdated = lhs.source == .outdatedDrag
        if isOutdated != (rhs.source == .outdatedDrag) { return !isOutdated }
        if lhs.clock != rhs.clock { return lhs.clock > rhs.clock }
        if case .drag(let left) = lhs.source, case .drag(let right) = rhs.source, left != right {
          return left < right
        }
        return (lhs.first, lhs.second) < (rhs.first, rhs.second)
      }
  }

  subscript(one: Int, other: Int) -> LearnedOrder.Lesson? { lessons[key(one, other)] }

  private func key(_ one: Int, _ other: Int) -> Int { min(one, other) * size + max(one, other) }
}

// How much the trips of a tier that picked up one item before another count.
private struct Evidence {
  // The items the trips picked up.
  let items: [Int]
  private let size: Int
  private let met: [Bool]
  // By the first's number, then the second's: from trips since both were last dragged, and from
  // earlier ones. Of two items that a lesson is about, only those since its drag count.
  private var recent: [Double]
  private var older: [Double]
  // How much of `recent` comes from trips that don't count against the drag of one of the two, once it no
  // longer comes first.
  private var followed: [Double]
  // When each item was picked up, by its number, on the trips that would count against its drag.
  private let pickups: [[Int]]

  init(
    _ trips: [Trip],
    of size: Int,
    against lessons: Lessons,
    _ counts: (Trip, _ dragged: Int) -> Bool
  ) {
    self.size = size
    var met = Array(repeating: false, count: size)
    var recent = Array(repeating: 0.0, count: size * size)
    var older = recent
    var followed = recent
    var pickups: [[Int]] = Array(repeating: [], count: size)
    for trip in trips {
      for pickup in trip.pickups {
        for item in pickup.items where counts(trip, item) { pickups[item].append(pickup.time) }
      }
    }
    // The items whose drags no longer come first.
    let settling = pickups.indices.filter { item in
      lessons.isDragged(item)
        && pickups[item].count { lessons.isSinceDrag(of: item, $0) } >= LearnedOrder.dragHold
    }
    for (later, trip) in trips.reversed().enumerated() {
      let count = pow(LearnedOrder.fading, Double(later))
      var isFollowed = Array(repeating: false, count: size)
      for item in settling where !counts(trip, item) { isFollowed[item] = true }
      for (index, pickup) in trip.pickups.enumerated() {
        for item in pickup.items {
          met[item] = true
          for next in trip.pickups[(index + 1)...] {
            for other in next.items {
              let lesson = lessons[item, other]
              if let lesson {
                if next.time <= lesson.clock.time { continue }
                if lesson.first == other, lesson.source != .trip, !counts(trip, lesson.dragged) {
                  continue
                }
              }
              if lessons.isSinceDrag(of: item, next.time)
                && lessons.isSinceDrag(of: other, next.time)
              {
                recent[item * size + other] += count
                // One that agrees with a lesson does count for its drag.
                if isFollowed[item] && lesson?.dragged != item
                  || isFollowed[other] && lesson?.dragged != other
                {
                  followed[item * size + other] += count
                }
              } else {
                older[item * size + other] += count
              }
            }
          }
        }
      }
    }
    self.met = met
    self.recent = recent
    self.older = older
    self.followed = followed
    self.pickups = pickups
    items = met.indices.filter { met[$0] }
  }

  func has(_ item: Int) -> Bool { met[item] }

  // How many trips have picked the dragged item up since the drag that a lesson comes from.
  func pickups(since lesson: LearnedOrder.Lesson) -> Int {
    pickups[lesson.dragged].count { $0 > lesson.clock.time }
  }

  // Those as sure as the trips that count against the drags of their items make them, and those that
  // only the other trips make sure.
  func recentPairs(leavingOut weighed: [Bool]) -> (counted: [Pair], followed: [Pair]) {
    var result: (counted: [Pair], followed: [Pair]) = ([], [])
    for pair in pairs(recent, leavingOut: weighed) {
      let lead = pair.lead - followed[pair.first * size + pair.second]
      if lead > 0 {
        result.counted.append(Pair(first: pair.first, second: pair.second, lead: lead))
      } else {
        result.followed.append(pair)
      }
    }
    return result
  }

  func olderPairs(leavingOut weighed: [Bool]) -> [Pair] { pairs(older, leavingOut: weighed) }

  // Two items in the order given, as sure as the trips since both were last dragged make it, or nil when
  // none of those that count against the later drag went that way.
  func recentPair(_ first: Int, before second: Int) -> Pair? {
    let count = recent[first * size + second] - followed[first * size + second]
    return count > 0 ? Pair(first: first, second: second, lead: count) : nil
  }

  // How sure a lesson is among the trips since, when its drag counts as `count`: below zero when they
  // turned it around, and zero when they leave it open. It is as sure as all that speaks for the way it
  // goes now, whatever speaks against that. So one odd trip through other items is less sure than the
  // drag it contradicts, and the trips that turn a drag around are surer than what else it says.
  func lead(of lesson: LearnedOrder.Lesson, countingAs count: Double) -> Double {
    let forward = lesson.first * size + lesson.second
    let backward = lesson.second * size + lesson.first
    let before = recent[forward] + older[forward] + count
    let after = recent[backward] + older[backward]
    let lead = Self.lead(before, after)
    if lead == 0 { return 0 }
    return lead > 0 ? before : -after
  }

  private func pairs(_ counts: [Double], leavingOut weighed: [Bool]) -> [Pair] {
    var pairs: [Pair] = []
    for (index, one) in items.enumerated() {
      for other in items[(index + 1)...] where !weighed[one * size + other] {
        let lead = Self.lead(counts[one * size + other], counts[other * size + one])
        if lead > 0 { pairs.append(Pair(first: one, second: other, lead: lead)) }
        if lead < 0 { pairs.append(Pair(first: other, second: one, lead: -lead)) }
      }
    }
    return pairs
  }

  private static func lead(_ before: Double, _ after: Double) -> Double {
    max(before, after) >= LearnedOrder.usual * (before + after) ? before - after : 0
  }
}

// Which items come before which others, directly or through more items between them.
private struct Precedence: Equatable, Sendable {
  private let size: Int
  // How many words hold a bit for each item.
  private let width: Int
  // A row of words for each item, whose bits are the items it comes before.
  private var rows: [UInt64]

  init(size: Int) {
    self.size = size
    width = (size + 63) / 64
    rows = Array(repeating: 0, count: size * width)
  }

  func puts(_ first: Int, before second: Int) -> Bool {
    rows[first * width + second / 64] & (1 << (second % 64)) != 0
  }

  // Puts an item before another unless they already have an order.
  mutating func settle(_ first: Int, before second: Int) {
    if !puts(second, before: first) { put(first, before: second) }
  }

  // Takes the trips' own pairs from the surest to the least sure, with those of lessons among them.
  mutating func settle(_ pairs: [Pair], with taught: [Pair]) {
    var pairs = pairs.sorted { $0.lead > $1.lead }[...]
    // One at a time, since those of a drag are often as sure as each other, and contradict each other
    // once trips have reordered the items around it.
    for pair in taught.sorted(by: { $0.lead > $1.lead }) {
      let surer = pairs.prefix { $0.lead > pair.lead }
      settle(surer)
      settle(pair.first, before: pair.second)
      pairs = pairs.dropFirst(surer.count)
    }
    settle(pairs)
  }

  // Takes sorted pairs, leaving out each that contradicts the surer ones, or that contradicts others
  // just as sure.
  private mutating func settle(_ pairs: ArraySlice<Pair>) {
    var index = pairs.startIndex
    var new: [Pair] = []
    while index < pairs.endIndex {
      let lead = pairs[index].lead
      new.removeAll(keepingCapacity: true)
      while index < pairs.endIndex, pairs[index].lead == lead {
        let pair = pairs[index]
        if !puts(pair.first, before: pair.second), !puts(pair.second, before: pair.first) {
          new.append(pair)
        }
        index += 1
      }
      if new.count < 2 {
        for pair in new { put(pair.first, before: pair.second) }
        continue
      }
      var all = self
      for pair in new { all.put(pair.first, before: pair.second) }
      for pair in new where !all.puts(pair.second, before: pair.first) {
        put(pair.first, before: pair.second)
      }
    }
  }

  // Fills in the order a drag showed, the nearest items first. The `whole` order leaves out the items
  // dragged since the drag showed them. The rest of it leaves out the dragged item, and any two that a
  // drag it doesn't reflect has placed.
  mutating func fill(_ drag: Drag, whole: Bool, _ lessons: Lessons) {
    for distance in drag.order.indices.dropFirst() {
      for (first, second) in zip(drag.order, drag.order.dropFirst(distance)) {
        if whole {
          if lessons.isOutdated(first, in: drag) || lessons.isOutdated(second, in: drag) {
            continue
          }
        } else {
          if first == drag.item || second == drag.item { continue }
          if let lesson = lessons[first, second], !drag.reflects(lesson.clock) { continue }
        }
        settle(first, before: second)
      }
    }
  }

  private mutating func put(_ first: Int, before second: Int) {
    guard !puts(first, before: second) else { return }
    // An item already before `second` is before whatever follows that, too. The row of `second` doesn't
    // change, since it doesn't come before `first`.
    for item in 0..<size
    where (item == first || puts(item, before: first)) && !puts(item, before: second) {
      for word in 0..<width { rows[item * width + word] |= rows[second * width + word] }
      rows[item * width + second / 64] |= 1 << (second % 64)
    }
  }
}
