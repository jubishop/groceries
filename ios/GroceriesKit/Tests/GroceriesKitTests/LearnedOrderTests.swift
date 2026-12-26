import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a view's order learns from trips and drags. Each letter is an item, and a trip names the ones
// picked up, in order, a minute apart.
struct LearnedOrderTests {
  private static let day = 86_400_000
  private static let hour = 3_600_000
  private static let store = uuid("AAAAAAAA-0000-4000-8000-000000000000")

  // Trips a day apart, the first on the day given.
  private static func trips(_ trips: [String], from first: Int = 0) -> [Trip] {
    Trip.trips(
      to: store,
      trips.enumerated().flatMap { index, trip in pickups(trip, at: (first + index) * day) }
    )
  }

  private static func route(_ trips: [String]) -> LearnedOrder {
    LearnedOrder(of: 26, tiers: [Self.trips(trips)])
  }

  private static func route(_ pickups: [Trip.Pickup]) -> LearnedOrder {
    LearnedOrder(of: 26, tiers: [Trip.trips(to: store, pickups)])
  }

  // A drag just before the trip on a day, which left the order given, in a view that had taken up every
  // drag before it.
  private static func drag(_ item: Character, to order: String, before day: Int) -> Drag {
    let time = day * Self.day - hour
    return Drag(
      item: number(item),
      clock: SyncClock(time: time, counter: 0, phone: otherMember),
      order: order.map(number),
      seen: [otherMember: SyncClock(time: time - 1, counter: 0, phone: otherMember)]
    )
  }

  private static func pickups(
    _ items: String,
    at start: Int,
    apart gap: Int = 60_000
  ) -> [Trip.Pickup] {
    items.enumerated()
      .map { index, item in Trip.Pickup(time: start + index * gap, items: [number(item)]) }
  }

  private static func number(_ item: Character) -> Int {
    Int(item.asciiValue ?? 0) - Int(Character("A").asciiValue ?? 0)
  }

  // The order that items given in the order they were added go in, those it doesn't know last.
  private static func order(_ added: String, by route: LearnedOrder) -> String {
    let sorted = route.sorted(added.map(number))
    let known = sorted.compactMap { item in added.first { number($0) == item } }
    return String(known) + added.filter { !route.knows(number($0)) }
  }

  @Test func followsTheTripsAndPutsNewItemsLast() {
    let route = Self.route(["ABCDE"])
    #expect(Self.order("EDCBA", by: route) == "ABCDE")
    #expect(Self.order("XEYA", by: route) == "AEXY")
    #expect(Self.order("YX", by: Self.route([String]())) == "YX")
  }

  // Trips that each pick up a part of the route join into the whole.
  @Test func joinsTripsThroughTheItemsTheyShare() {
    #expect(Self.order("DCBA", by: Self.route(["AC", "BC", "AB", "CD"])) == "ABCD")
    #expect(Self.order("CA", by: Self.route(["AB", "BC"])) == "AC")
  }

  // An odd trip changes nothing, whether it was the first, the last, or between.
  @Test(arguments: 0...3)
  func oneOddTripChangesNothing(position: Int) {
    var trips = Array(repeating: "ABCDEF", count: 3)
    trips.insert("FBDAEC", at: position)
    #expect(Self.order("FEDCBA", by: Self.route(trips)) == "ABCDEF")
  }

  // Two items that met only on an odd trip go by the surer order of the items between them.
  @Test func anOddPairLosesToTheRouteBetweenThem() {
    let route = Self.route(["ABC", "BCD", "ABC", "BCD", "DA"])
    #expect(Self.order("DCBA", by: route) == "ABCD")
  }

  // Items that trips picked up both ways round stay in the order they were added, while the others
  // keep their places.
  @Test func contradictoryTripsLeaveTheOrderAdded() {
    let route = Self.route(["ABC", "BAC"])
    #expect(Self.order("CBA", by: route) == "BAC")
    #expect(Self.order("CAB", by: route) == "ABC")
  }

  // The later trips teach B before C and D before A. The first trip's other pairs are all equally
  // sure, and with those two, each contradicts another.
  @Test(arguments: [("CBAD", "BCDA"), ("ADCB", "DABC")])
  func equallySurePairsInContradictionTeachNothing(added: String, expected: String) {
    let route = Self.route(["CDAB", "BC", "BC", "BC", "DA"])
    #expect(Self.order(added, by: route) == expected)
  }

  // A store that moves its shelves around is learned again.
  @Test func recentTripsCountMore() {
    let old = Array(repeating: "AB", count: 20)
    #expect(Self.order("BA", by: Self.route(old + ["BA"])) == "AB")
    #expect(Self.order("AB", by: Self.route(old + Array(repeating: "BA", count: 20))) == "BA")
  }

  // Taps teach their order however quickly they follow each other. Only those at the very same time
  // have none, though they come together on the route.
  @Test(arguments: [(0, "ADCBE"), (1, "ABCDE")])
  func quickTapsTeachTheirOrder(gap: Int, expected: String) {
    let pickups =
      Self.pickups("A", at: 0) + Self.pickups("BCD", at: 60_000, apart: gap)
      + Self.pickups("E", at: 120_000)
    #expect(Self.order("EDCBA", by: Self.route(pickups)) == expected)
  }

  // A forgotten item, which no item counts, leaves the order of the quick taps around it alone.
  @Test func aForgottenItemChangesNoOrder() {
    let forgotten = Trip.Pickup(time: 150, items: [])
    let taps = Self.pickups("AB", at: 0, apart: 300)
    #expect(Self.order("BA", by: Self.route(taps + [forgotten])) == "AB")
  }

  // It still marks a trip, which goes on through it.
  @Test func aForgottenItemKeepsATripTogether() {
    let forgotten = Trip.Pickup(time: 2 * Self.hour, items: [])
    let taps = Self.pickups("AB", at: 0, apart: 4 * Self.hour)
    #expect(Self.order("BA", by: Self.route(taps)) == "BA")
    #expect(Self.order("BA", by: Self.route(taps + [forgotten])) == "AB")
  }

  // A trip goes on until more than two hours pass without a pickup, however long it takes in all.
  // Pickups on separate trips say nothing about each other.
  @Test(arguments: [(2 * hour, "ABC"), (2 * hour + 1, "CBA")])
  func aLongPauseEndsATrip(pause: Int, expected: String) {
    let pickups = Self.pickups("ABC", at: 0, apart: pause)
    #expect(Self.order("CBA", by: Self.route(pickups)) == expected)
  }

  // Phones that hold the same pickups in another order learn the same route.
  @Test func thePickupsOrderDoesNotMatter() {
    var generator = SplitMix64(seed: 58)
    let items = Array("ABCDEFGHIJKLMNOP")
    let pickups = (0..<60)
      .flatMap { trip in
        let picked = items.shuffled(using: &generator).prefix(8)
        return Self.pickups(
          String(trip.isMultiple(of: 10) ? Array(picked) : picked.sorted()),
          at: trip * Self.day
        )
      }
    let route = Self.route(pickups)
    #expect(Self.order("PONMLKJIHGFEDCBA", by: route) == "ABCDEFGHIJKLMNOP")
    for _ in 0..<5 {
      #expect(Self.route(pickups.shuffled(using: &generator)) == route)
    }
  }

  // One drag turns around an order that ten trips set. It still holds after one trip the other way,
  // and a third turns it back.
  @Test(arguments: [(0, "BA"), (1, "BA"), (2, "AB"), (3, "AB")], ["AB", "BA"])
  func aDragOutweighsEarlierTripsUntilLaterOnesDisagree(
    contrary: (trips: Int, order: String),
    added: String
  ) {
    let earlier = Array(repeating: "AB", count: 10)
    let later = Array(repeating: "AB", count: contrary.trips)
    let route = LearnedOrder(
      of: 26,
      tiers: [Self.trips(earlier + later)],
      drags: [Self.drag("B", to: "BA", before: 10)]
    )
    // Two leave the order open, so it is the order added.
    #expect(Self.order(added, by: route) == (contrary.trips == 2 ? added : contrary.order))
  }

  // Surer trips through a third item, which wasn't on the list, don't leave a drag out.
  @Test func tripsThroughAnotherItemDoNotContradictADrag() {
    let route = LearnedOrder(
      of: 26,
      tiers: [Self.trips(Array(repeating: "AXB", count: 10) + ["CD"])],
      drags: [Self.drag("B", to: "BA", before: 10)]
    )
    #expect(Self.order("AB", by: route) == "BA")
  }

  // Nor does a later trip through it turn the drag around before three have.
  @Test(arguments: [(0, "BA"), (1, "BA"), (3, "AB")])
  func aLaterTripThroughAnotherItemCountsOnce(contrary: (trips: Int, order: String)) {
    let trips = Self.trips(Array(repeating: "AXB", count: 10 + contrary.trips))
    let drag = Self.drag("B", to: "BA", before: 10)
    let route = LearnedOrder(of: 26, tiers: [trips], drags: [drag])
    #expect(Self.order("AB", by: route) == contrary.order)
    #expect(Self.order("BA", by: route) == contrary.order)
  }

  // Nor does one that says how the items around the dragged one go, which nothing had placed.
  @Test(arguments: [(1, "ACB"), (3, "BAC")])
  func aLaterTripAroundADraggedItemCountsOnce(contrary: (trips: Int, order: String)) {
    let trips = Self.trips(Array(repeating: "BAC", count: contrary.trips))
    let route = LearnedOrder(of: 26, tiers: [trips], drags: [Self.drag("C", to: "ACB", before: 0)])
    #expect(Self.order("ABC", by: route) == contrary.order)
  }

  // The items that nothing else places stay where they were when one was dragged, though others are
  // picked up in between.
  @Test func aDragKeepsTheOrderOfTheItemsAroundIt() {
    let drag = Self.drag("A", to: "EDACB", before: 0)
    let route = LearnedOrder(of: 26, tiers: [Self.trips(["DE"])], drags: [drag])
    #expect(Self.order("ABCDE", by: route) == "DEACB")
  }

  // Trips turn around the items on either side of one that was dragged between them only once three have
  // picked that one up, whatever they say of it.
  @Test(arguments: [("BA", "ACB"), ("BAC", "BAC"), ("BC", "BAC"), ("AC", "BAC"), ("C", "BAC")])
  func aDragHoldsTheItemsAroundItApart(trip: String, expected: String) {
    let drag = Self.drag("C", to: "ACB", before: 0)
    let trips = Self.trips(Array(repeating: "BA", count: 3) + Array(repeating: trip, count: 3))
    let route = LearnedOrder(of: 26, tiers: [trips], drags: [drag])
    #expect(Self.order("ABC", by: route) == expected)
  }

  // Once three trips have picked the dragged item up, even just where it was put, trips without it
  // reorder the items on either side. Until then, no number of them does.
  @Test(arguments: [(0, "ACB"), (2, "ACB"), (3, "BAC")])
  func tripsReorderTheItemsAroundADraggedOne(pickups: Int, expected: String) {
    let drag = Self.drag("C", to: "ACB", before: 0)
    let trips = Self.trips(
      Array(repeating: "ACB", count: pickups) + Array(repeating: "BA", count: 10)
    )
    let route = LearnedOrder(of: 26, tiers: [trips], drags: [drag])
    #expect(Self.order("ABC", by: route) == expected)
  }

  // Three trips turn a drag around for the items they picked up, though it stands for another that it
  // was dragged past, which trips had put first.
  @Test func tripsWithoutAnItemTurnADragAroundForTheRest() {
    let earlier = Array(repeating: ["AC", "BC"], count: 5).flatMap(\.self)
    let trips = Self.trips(earlier + Array(repeating: "BC", count: 3))
    let route = LearnedOrder(of: 26, tiers: [trips], drags: [Self.drag("C", to: "CAB", before: 10)])
    #expect(Self.order("BC", by: route) == "BC")
    #expect(Self.order("AC", by: route) == "CA")
  }

  // Three also turn it around where earlier trips are sure that the item they leave out comes before the
  // rest, which takes the dragged one past that too.
  @Test(arguments: [(1, "CAB"), (2, "CAB"), (3, "ABC")])
  func tripsWithoutAnItemTurnADragAroundForIt(contrary: (trips: Int, order: String)) {
    let earlier = Array(repeating: "ABC", count: 10)
    let trips = Self.trips(earlier + Array(repeating: "BC", count: contrary.trips))
    let route = LearnedOrder(of: 26, tiers: [trips], drags: [Self.drag("C", to: "CAB", before: 10)])
    #expect(Self.order("ABC", by: route) == contrary.order)
  }

  // An earlier drag that trips have confirmed doesn't keep a later one from holding.
  @Test func aLaterDragHoldsAgainstAnEarlierOne() {
    let earlier = Self.drag("D", to: "ADB", before: 0)
    let later = Self.drag("B", to: "BA", before: 5)
    for contrary in 0...1 {
      let trips = Self.trips(Array(repeating: "ADB", count: 5 + contrary))
      let route = LearnedOrder(of: 26, tiers: [trips], drags: [earlier, later])
      #expect(Self.order("AB", by: route) == "BA")
    }
  }

  // Nor does one whose item no trip has picked up since, once trips have confirmed the later one.
  @Test func aConfirmedDragHoldsAgainstAnEarlierOne() {
    let earlier = Self.drag("C", to: "ACB", before: 0)
    let later = Self.drag("B", to: "BA", before: 1)
    for count in 0...5 {
      let trips = Self.trips(Array(repeating: "BA", count: count), from: 1)
      let route = LearnedOrder(of: 26, tiers: [trips], drags: [earlier, later])
      #expect(Self.order("AB", by: route) == "BA")
    }
  }

  // Nor does one that trips confirmed before the later one, however often trips pick up the later one's
  // item since without the other. Trips since that order them through the earlier one's item do count.
  @Test(arguments: [
    ([], "BA"), (["B", "B", "B"], "BA"), (["B", "B", "B", "B", "B", "B"], "BA"),
    (["AD", "DB", "AD", "DB", "AD", "DB"], "AB"),
  ])
  func anEarlierDragConfirmedBeforeDoesNotUndoALaterOne(since: [String], expected: String) {
    let earlier = Self.drag("D", to: "ADB", before: 0)
    for confirming in 1...5 {
      let later = Self.drag("B", to: "BA", before: confirming)
      let trips = Self.trips(Array(repeating: "ADB", count: confirming) + since)
      let route = LearnedOrder(of: 26, tiers: [trips], drags: [earlier, later])
      #expect(Self.order("AB", by: route) == expected)
      #expect(Self.order("BA", by: route) == expected)
    }
  }

  // Whatever came before a drag, one trip that goes the old way through every item leaves the dragged
  // one where it was put among the items shown, and three put it back.
  @Test func aDragHoldsForOneContraryTripAndTurnsAroundAfterThree() throws {
    var generator = SplitMix64(seed: 132)
    let items = Array("ABCDEFGHIJ")
    for _ in 0..<200 {
      var trips: [Trip] = []
      var drags: [Character: Drag] = [:]
      for day in 0..<8 {
        let picked = items.shuffled(using: &generator)
          .prefix(Int.random(in: 2...8, using: &generator))
        trips += Self.trips([String(picked)], from: day)
        let before = LearnedOrder(of: 26, tiers: [trips], drags: Array(drags.values))
        let walk = Self.order(String(items), by: before)
        let shown = Array(walk.filter { _ in Bool.random(using: &generator) })
        guard shown.count > 1, let item = shown.randomElement(using: &generator) else { continue }
        var left = shown.filter { $0 != item }
        left.insert(item, at: Int.random(in: 0...left.count, using: &generator))
        drags[item] = Self.drag(item, to: String(left), before: day + 1)
        for (count, expected) in [(1, left), (3, shown)] {
          let contrary = Self.trips(Array(repeating: walk, count: count), from: day + 1)
          let after = LearnedOrder(of: 26, tiers: [trips + contrary], drags: Array(drags.values))
          let order = Array(Self.order(String(items), by: after)).filter(shown.contains)
          #expect(order.prefix { $0 != item }.sorted() == expected.prefix { $0 != item }.sorted())
        }
      }
    }
  }

  // However many trips have followed the list since a drag, one odd trip doesn't undo it, and trips that
  // all go against it turn it around by the third.
  @Test func aDragHoldsForOneOddTripAmongOthers() {
    var generator = SplitMix64(seed: 135)
    let items = Array("ABCDEF")
    for _ in 0..<500 {
      func some(_ count: ClosedRange<Int>, with needed: String = "") -> [Character] {
        let picked = items.shuffled(using: &generator)
          .prefix(Int.random(in: count, using: &generator))
        return Set(picked).union(needed).sorted().shuffled(using: &generator)
      }
      let walk = items.shuffled(using: &generator)
      func walked(_ picked: [Character]) -> String { String(walk.filter(picked.contains)) }
      var trips: [String] = []
      for _ in 0..<Int.random(in: 0...6, using: &generator) { trips.append(walked(some(2...6))) }
      let day = trips.count
      var shown = Array(Self.order(String(some(2...6)), by: Self.route(trips)))
      let item = shown.remove(at: Int.random(in: shown.indices, using: &generator))
      shown.insert(item, at: Int.random(in: 0...shown.count, using: &generator))
      let drag = Self.drag(item, to: String(shown), before: day)
      // The order the dragged item and another go in, whichever was added first.
      func orders(with other: Character, after trips: [String]) -> Set<String> {
        let route = LearnedOrder(of: 26, tiers: [Self.trips(trips)], drags: [drag])
        return Set(["\(item)\(other)", "\(other)\(item)"].map { Self.order($0, by: route) })
      }
      var followed = trips
      for _ in 0..<Int.random(in: 0...5, using: &generator) {
        let route = LearnedOrder(of: 26, tiers: [Self.trips(followed)], drags: [drag])
        followed.append(Self.order(String(some(1...3)), by: route))
      }
      let odd = String(some(2...6, with: String(item)))
      let contrary = (0..<3).map { _ in some(0...3) }
      for other in shown where other != item {
        let pair = [item, other]
        let dragged = String(shown.filter(pair.contains))
        if orders(with: other, after: followed) == [dragged] {
          #expect(orders(with: other, after: followed + [odd]) == [dragged])
        }
        if walked(pair) != dragged {
          let turned = trips + contrary.map { walked($0 + pair) }
          #expect(orders(with: other, after: turned) == [walked(pair)])
        }
      }
    }
  }

  // Sorting again right after a drag gives the order it left, whatever came before it.
  @Test func sortingAgainAfterADragChangesNothing() {
    var generator = SplitMix64(seed: 117)
    let items = Array("ABCDEFGHIJ")
    for _ in 0..<200 {
      var trips: [Trip] = []
      var drags: [Character: Drag] = [:]
      for day in 0..<8 {
        let picked = items.shuffled(using: &generator)
          .prefix(Int.random(in: 2...8, using: &generator))
        trips += Self.trips([String(picked)], from: day)
        guard Bool.random(using: &generator) else { continue }
        let added = items.shuffled(using: &generator).prefix(6)
        let before = LearnedOrder(of: 26, tiers: [trips], drags: Array(drags.values))
        var shown = Array(Self.order(String(added), by: before))
        let item = shown.remove(at: Int.random(in: 0..<6, using: &generator))
        shown.insert(item, at: Int.random(in: 0...5, using: &generator))
        drags[item] = Self.drag(item, to: String(shown), before: day + 1)
        let after = LearnedOrder(of: 26, tiers: [trips], drags: Array(drags.values))
        #expect(Self.order(String(added), by: after) == String(shown))
      }
    }
  }

  // Where neither of two phones had seen the other's drag, both items keep the places they were given
  // among the rest, though the later drag showed the first item where it had been.
  @Test func dragsMadeApartBothHold() {
    let first = Self.drag("D", to: "ADBC", before: 1)
    let second = Drag(
      item: Self.number("A"),
      clock: SyncClock(time: first.clock.time + 1, counter: 0, phone: Self.store),
      order: "BCAD".map(Self.number),
      seen: [:]
    )
    let route = LearnedOrder(of: 26, tiers: [], drags: [first, second])
    #expect(Self.order("ABCD", by: route) == "DBCA")
  }

  // Later tiers fill in only what the first leaves open.
  @Test func otherTripsFillInWhatTheFirstLeaveOpen() {
    let others = Self.trips(["CBA", "CBA", "CBA"])
    let route = LearnedOrder(of: 26, tiers: [Self.trips(["AB"], from: 5), others])
    #expect(Self.order("ABC", by: route) == "CAB")
  }
}
