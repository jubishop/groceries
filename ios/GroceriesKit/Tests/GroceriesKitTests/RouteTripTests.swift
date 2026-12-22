import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a trip records for the route, and when a store's view takes the route up.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RouteTripTests {
  private static let milk = RecordID.item(name: "Milk")

  // The order holds still while the person shops, whatever is tapped or synced, and follows what the
  // phone has learned meanwhile once the cart is cleared.
  @Test func theOrderHoldsStillDuringATrip() async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try alex.shop(["Eggs", "Milk", "Bread"], apart: 60)
      try await alex.clearCart()
      try sync(alex.phone, sam.phone)
      try await sam.enter(sam.market)
      try alex.add(["Bread", "Jam", "Milk", "Eggs"])
      try await alex.expect(["Eggs", "Milk", "Bread", "Jam"])

      // Sam's phone sends the trips it held back, which went the other way.
      for _ in 0..<3 {
        sam.time.advance(by: 86_400)
        try sam.shop(["Jam", "Bread", "Milk", "Eggs"], apart: 60)
        try await sam.clearCart()
      }
      try alex.household.receive(try sam.household.purchases())
      try alex.tap("Milk")
      try await alex.expect(["Eggs", "Bread", "Jam"])
      alex.list.reopen()
      try await alex.expect(["Eggs", "Bread", "Jam"])
      alex.list.show(nil)
      try await alex.expect(["Bread", "Jam", "Eggs"])
      alex.list.show(try #require(alex.list.contents?.stores.first { $0.name == "Market" }))
      try await alex.expect(["Eggs", "Bread", "Jam"])

      try await alex.clearCart()
      try await alex.expect(["Jam", "Bread", "Eggs"])
    }
  }

  // Coming back to the app with nothing in the cart opens the view again.
  @Test func comingBackTakesUpWhatHasSynced() async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try await sam.enter(sam.market)
      try sam.shop(["Eggs", "Milk"], apart: 60)
      try await sam.clearCart()
      try alex.household.receive(try sam.household.purchases())
      try alex.add(["Milk", "Eggs"])
      try await alex.expect(["Milk", "Eggs"])
      alex.list.reopen()
      try await alex.expect(["Eggs", "Milk"])
    }
  }

  // A tap records the store on the entry, and Clear cart on the purchase. Moving the entry back
  // clears it.
  @Test func aTapInAStoreRecordsItUntilMovedBack() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try await alex.enter(alex.market)
      try alex.add(["Milk"])
      try alex.tap("Milk")
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == market)
      try await alex.showChanges()
      let carted = try #require(alex.list.contents?.inCart.first)
      alex.list.setInCart(carted, false)
      #expect(try alex.household.record(.entry, Self.milk)?.value(.cartedIn) == .null)
      try await alex.leave()
      try alex.tap("Milk")
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == nil)
      try await alex.clearCart()
      #expect(try alex.household.purchases().map { $0.fields[.boughtIn] } == [nil])

      try await alex.enter(alex.market)
      alex.time.advance(by: 60)
      try alex.add(["Milk"])
      try alex.tap("Milk")
      try await alex.leave()
      try await alex.clearCart()
      let stores = try alex.household.purchases().compactMap { $0.id(.boughtIn) }
      #expect(stores == [market])
    }
  }

  enum Finding: CaseIterable {
    case inTime
    // The person put the phone away before the app found it, and took it out again soon.
    case afterLeavingTheApp
    // They cleared the cart before the app found the phone.
    case afterClearCart
    case tooLate
    case inNoStore
  }

  // A tap right after opening the app comes before the app has found the phone.
  @Test(arguments: Finding.allCases)
  func aTapBeforeTheAppFindsThePhoneWaitsForIt(finding: Finding) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.add(["Milk"])
      try await alex.showChanges()
      if finding != .inNoStore { alex.location.move(to: alex.market) }
      alex.finder.open()
      try alex.tap("Milk")
      let edits = try alex.household.outbox().pendingEdits
      #expect(alex.finder.whereabouts == .unknown)
      switch finding {
      case .inTime, .inNoStore: break
      case .afterLeavingTheApp:
        alex.finder.close()
        alex.time.advance(by: 240)
        alex.finder.open()
      case .afterClearCart: try alex.household.clearCart([Self.milk])
      case .tooLate: alex.time.advance(by: 301)
      }
      await until { alex.finder.whereabouts != .unknown }
      if finding == .inNoStore { try await alex.enter(alex.market) }
      let expected = [.tooLate, .inNoStore].contains(finding) ? nil : market
      if finding == .afterClearCart {
        #expect(try alex.household.purchases().map { $0.id(.boughtIn) } == [expected])
      } else {
        #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == expected)
        // Filling the store in isn't one of the person's edits.
        #expect(try alex.household.outbox().pendingEdits == edits)
        try alex.household.clearCart([Self.milk])
        #expect(try alex.household.purchases().map { $0.id(.boughtIn) } == [expected])
      }
    }
  }

  // A move by an older build leaves the store of an earlier move behind, which must not count as its
  // own.
  @Test func anOlderBuildsMoveHasNoStore() async throws {
    try await withShoppers { alex, _ in
      try await alex.enter(alex.market)
      try alex.add(["Milk"])
      try alex.tap("Milk")
      let clock = SyncClock(
        time: milliseconds(alex.time.now) + 60_000,
        counter: 0,
        member: otherMember
      )
      try alex.household.receive(
        record(
          .entry,
          Self.milk,
          clock,
          [.checked: .bool(true), .cartedBy: .id(otherMember), .cartedAt: .integer(clock.time)]
        )
      )
      #expect(try alex.household.record(.entry, Self.milk)?.id(.cartedIn) != nil)
      try alex.household.clearCart([Self.milk])
      #expect(try alex.household.purchases().map { $0.fields[.boughtIn] } == [nil])
    }
  }

  // A deleted store's purchases stay, and nothing shows its route.
  @Test func aDeletedStoresRouteIsIgnored() async throws {
    try await withShoppers { alex, _ in
      try await alex.enter(alex.market)
      try alex.shop(["Eggs", "Milk"], apart: 60)
      try await alex.clearCart()
      try alex.add(["Milk", "Eggs"])
      try await alex.expect(["Eggs", "Milk"])
      try alex.household.deleteStore(try #require(alex.storeID(alex.market)))
      try await alex.expect(["Milk", "Eggs"])
      #expect(try alex.household.purchases().count == 2)
    }
  }
}
