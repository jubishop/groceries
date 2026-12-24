import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a route learns from trips. Each letter is an item, and a trip names the ones picked up, in
// order, a minute apart.
struct StoreRouteTests {
  private static let day = 86_400_000
  private static let hour = 3_600_000

  // Trips a day apart.
  private static func route(_ trips: [String]) -> StoreRoute {
    StoreRoute(
      trips.enumerated().flatMap { index, trip in pickups(trip, at: index * day) }
    )
  }

  private static func pickups(
    _ items: String,
    at start: Int,
    apart gap: Int = 60_000
  ) -> [StoreRoute.Pickup] {
    items.enumerated()
      .map { index, item in StoreRoute.Pickup(time: start + index * gap, items: [id(item)]) }
  }

  private static func id(_ item: Character) -> UUID { RecordID.item(name: String(item)) }

  // The order the route puts entries in, given the order they were added.
  private static func order(_ added: String, by route: StoreRoute) -> String {
    let entries = added.enumerated()
      .map { index, item in
        Entry(
          id: id(item),
          name: String(item),
          note: "",
          image: ItemImage(),
          addedBy: nil,
          addedAt: Date(timeIntervalSince1970: Double(index))
        )
      }
    return route.sorted(entries.shuffled()).map(\.name).joined()
  }

  @Test func followsTheTripsAndPutsNewItemsLast() {
    let route = Self.route(["ABCDE"])
    #expect(Self.order("EDCBA", by: route) == "ABCDE")
    #expect(Self.order("XEYA", by: route) == "AEXY")
    #expect(Self.order("YX", by: Self.route([])) == "YX")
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
    #expect(Self.order("EDCBA", by: StoreRoute(pickups)) == expected)
  }

  // A forgotten item, which no item counts, leaves the order of the quick taps around it alone.
  @Test func aForgottenItemChangesNoOrder() {
    let forgotten = StoreRoute.Pickup(time: 150, items: [])
    let taps = Self.pickups("AB", at: 0, apart: 300)
    #expect(Self.order("BA", by: StoreRoute(taps + [forgotten])) == "AB")
  }

  // It still marks a trip, which goes on through it.
  @Test func aForgottenItemKeepsATripTogether() {
    let forgotten = StoreRoute.Pickup(time: 2 * Self.hour, items: [])
    let taps = Self.pickups("AB", at: 0, apart: 4 * Self.hour)
    #expect(Self.order("BA", by: StoreRoute(taps)) == "BA")
    #expect(Self.order("BA", by: StoreRoute(taps + [forgotten])) == "AB")
  }

  // A trip goes on until more than two hours pass without a pickup, however long it takes in all.
  // Pickups on separate trips say nothing about each other.
  @Test(arguments: [(2 * hour, "ABC"), (2 * hour + 1, "CBA")])
  func aLongPauseEndsATrip(pause: Int, expected: String) {
    let pickups = Self.pickups("ABC", at: 0, apart: pause)
    #expect(Self.order("CBA", by: StoreRoute(pickups)) == expected)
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
    let route = StoreRoute(pickups)
    #expect(Self.order("PONMLKJIHGFEDCBA", by: route) == "ABCDEFGHIJKLMNOP")
    for _ in 0..<5 {
      #expect(StoreRoute(pickups.shuffled(using: &generator)) == route)
    }
  }
}
