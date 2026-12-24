import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a route learns from trips. Each letter is an item, and a trip names the ones a member picked
// up, in order, a minute apart.
struct StoreRouteTests {
  private static let day = 86_400_000
  private static let hour = 3_600_000

  // One member's trips, a day apart.
  private static func route(_ trips: [String]) -> StoreRoute {
    StoreRoute(
      trips.enumerated().flatMap { index, trip in pickups(trip, at: index * day) }
    )
  }

  private static func pickups(
    _ items: String,
    at start: Int,
    apart gap: Int = 60_000,
    by member: UUID = otherMember
  ) -> [StoreRoute.Pickup] {
    items.enumerated()
      .map { index, item in
        StoreRoute.Pickup(member: member, time: start + index * gap, items: [id(item)])
      }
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

  // Three shared trips at once count the same, and lead in a circle.
  @Test func aCircleOfEquallySurePairsLeavesTheOrderAdded() {
    let members = [memberID(1), memberID(2), memberID(3)]
    let pickups = zip(["ABD", "BCD", "CAD"], members)
      .flatMap { trip, member in Self.pickups(trip, at: 0, by: member) }
    let route = StoreRoute(pickups)
    for added in ["DABC", "DBCA", "DCBA"] {
      #expect(Self.order(added, by: route) == added.dropFirst() + "D")
    }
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
    let forgotten = StoreRoute.Pickup(member: otherMember, time: 150, items: [])
    let taps = Self.pickups("AB", at: 0, apart: 300)
    #expect(Self.order("BA", by: StoreRoute(taps + [forgotten])) == "AB")
  }

  // It still marks a trip, which goes on through it.
  @Test func aForgottenItemKeepsATripTogether() {
    let forgotten = StoreRoute.Pickup(member: otherMember, time: 3 * Self.hour, items: [])
    let taps = Self.pickups("AB", at: 0, apart: 6 * Self.hour)
    #expect(Self.order("BA", by: StoreRoute(taps)) == "BA")
    #expect(Self.order("BA", by: StoreRoute(taps + [forgotten])) == "AB")
  }

  // Pickups hours apart are two trips, which say nothing about each other.
  @Test(arguments: [(3, "AB"), (5, "BA")])
  func aLongPauseEndsATrip(hours: Int, expected: String) {
    let pickups = Self.pickups("AB", at: 0, apart: hours * Self.hour)
    #expect(Self.order("BA", by: StoreRoute(pickups)) == expected)
  }

  // Two members' taps are never compared, whatever their times say.
  @Test func twoMembersTapsAreNotCompared() {
    let pickups =
      Self.pickups("AC", at: 0, by: memberID(1)) + Self.pickups("BD", at: 30_000, by: memberID(2))
    let route = StoreRoute(pickups)
    #expect(Self.order("DCBA", by: route) == "BDAC")
    #expect(Self.order("CDAB", by: route) == "ACBD")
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
          at: trip / 2 * Self.day,
          by: memberID(1 + trip % 2)
        )
      }
    let route = StoreRoute(pickups)
    #expect(Self.order("PONMLKJIHGFEDCBA", by: route) == "ABCDEFGHIJKLMNOP")
    for _ in 0..<5 {
      #expect(StoreRoute(pickups.shuffled(using: &generator)) == route)
    }
  }
}

private func memberID(_ number: Int) -> UUID {
  uuid("5E000000-0000-4000-8000-00000000000\(number)")
}
