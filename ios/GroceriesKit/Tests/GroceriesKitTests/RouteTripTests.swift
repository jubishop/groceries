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

  // The order holds through a launch during the trip too, whatever synced meanwhile.
  @Test func theOrderHoldsStillThroughALaunch() async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try await sam.enter(sam.market)
      try alex.shop(["Eggs", "Milk", "Bread"], apart: 60)
      try await alex.clearCart()
      try sync(alex.phone, sam.phone)
      try alex.add(["Bread", "Milk", "Eggs", "Jam"])
      try await alex.expect(["Eggs", "Milk", "Bread", "Jam"])
      try alex.tap("Eggs")
      for _ in 0..<3 {
        sam.time.advance(by: 86_400)
        try sam.shop(["Jam", "Bread", "Milk", "Eggs"], apart: 60)
        try await sam.clearCart()
      }
      try alex.household.receive(try sam.household.purchases())
      try await alex.relaunch()
      try await alex.expect(["Milk", "Bread", "Jam"])

      try await alex.clearCart()
      try await alex.expect(["Jam", "Bread", "Milk"])
    }
  }

  // Eggs were never picked up on a trip with the others, so only the order they were added in places
  // them, and no change to another entry may move them past one.
  @Test func anEntryThatComesOrGoesMovesNoOther() async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try alex.shop(["Apples", "Milk", "Bread"], apart: 60)
      try await alex.clearCart()
      alex.time.advance(by: 86_400)
      try alex.shop(["Eggs"], apart: 60)
      try await alex.clearCart()

      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.showChanges()
      alex.list.reopen()
      try await alex.expect(["Eggs", "Milk", "Bread"])
      try alex.tap("Milk")
      try await alex.expect(["Eggs", "Bread"])
      let carted = try #require(alex.list.contents?.inCart.first)
      alex.list.setInCart(carted, false)
      try await alex.expect(["Eggs", "Milk", "Bread"])
      try alex.tap("Milk")
      try await alex.expect(["Eggs", "Bread"])
      try sync(alex.phone, sam.phone)
      try sam.household.clearCart([Self.milk])
      try sync(alex.phone, sam.phone)
      try await alex.expect(["Eggs", "Bread"])
      try alex.add(["Jam", "Apples"])
      try await alex.expect(["Eggs", "Apples", "Bread", "Jam"])
      let apples = try #require(alex.list.contents?.onList.first { $0.name == "Apples" })
      alex.list.remove(apples)
      try await alex.expect(["Eggs", "Bread", "Jam"])
    }
  }

  // Coming back to the app with nothing in the cart opens the view again.
  @Test func comingBackTakesUpWhatHasSynced() async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try await sam.enter(sam.market)
      try alex.add(["Milk", "Eggs"])
      try await alex.expect(["Milk", "Eggs"])
      try sam.shop(["Eggs", "Milk"], apart: 60)
      try await sam.clearCart()
      try alex.household.receive(try sam.household.purchases())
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

  enum Whereabouts: CaseIterable {
    case there
    case inAnotherStore
    case inNoStore
    // The app hasn't found the phone, which is in another store.
    case notFound
  }

  // In a store's view, a tap names that store at once, wherever the phone is, and no later look
  // changes it. The purchase names it too.
  @Test(arguments: Whereabouts.allCases)
  func aTapInAStoresViewNamesThatStore(whereabouts: Whereabouts) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      switch whereabouts {
      case .there: try await alex.enter(alex.market)
      case .inAnotherStore, .notFound: try await alex.enter(alex.bakery)
      case .inNoStore: try await alex.leave()
      }
      try alex.add(["Milk"])
      try await alex.pick(alex.market)
      if whereabouts == .notFound {
        alex.finder.close()
        alex.finder.open()
      }
      switch whereabouts {
      case .there: #expect(alex.finder.whereabouts == .found(market))
      case .inAnotherStore: #expect(alex.finder.whereabouts == .found(bakery))
      case .inNoStore: #expect(alex.finder.whereabouts == .found(nil))
      case .notFound: #expect(alex.finder.whereabouts == .unknown)
      }
      try alex.tap("Milk")
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == market)

      await until { alex.finder.whereabouts != .unknown }
      try await alex.enter(alex.bakery)
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == market)
      try await alex.clearCart()
      #expect(try alex.household.purchases().map { $0.id(.boughtIn) } == [market])
    }
  }

  // In All, a tap names the store the phone is in, or none away from stores, and no later look
  // changes that either.
  @Test(arguments: [false, true])
  func aTapInAllNamesTheStoreThePhoneIsIn(inStore: Bool) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let expected = inStore ? market : nil
      try await alex.enter(inStore ? alex.market : nil)
      try alex.add(["Milk"])
      try await alex.pick(nil)
      try alex.tap("Milk")
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == expected)
      try await alex.enter(alex.bakery)
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == expected)
      try await alex.clearCart()
      #expect(try alex.household.purchases().map { $0.id(.boughtIn) } == [expected])
    }
  }

  enum Finding: CaseIterable {
    case atOnce
    // The person cleared the cart before the app found the phone.
    case afterClearCart
    // The app took so long that they could have tapped on the way to the store.
    case slowly
    // The location was so rough that they could have been outside the store's region at the tap.
    case roughly
    // They tapped at home, put the phone away, and took it out again in the store.
    case afterDrivingThere
    // The app found the phone in the store before the tap too.
    case again
    case againMuchLater
    case inNoStore
  }

  // A tap in All right after opening the app comes before the app has found the phone. It takes the
  // store found next only when it must have been made there.
  @Test(arguments: Finding.allCases)
  func aTapBeforeTheAppFindsThePhoneWaitsForIt(finding: Finding) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.add(["Milk"])
      try await alex.showChanges()
      switch finding {
      case .atOnce, .afterClearCart, .slowly: alex.location.move(to: alex.market)
      case .roughly: alex.location.move(to: alex.market, error: 65)
      case .again, .againMuchLater:
        try await alex.enter(alex.market)
        try await alex.pick(nil)
      case .afterDrivingThere, .inNoStore: break
      }
      alex.finder.close()
      alex.finder.open()
      try alex.tap("Milk")
      let edits = try alex.household.outbox().pendingEdits
      #expect(alex.finder.whereabouts == .unknown)
      switch finding {
      case .atOnce, .roughly: alex.time.advance(by: 9)
      case .afterClearCart: try alex.household.clearCart([Self.milk])
      case .slowly: alex.time.advance(by: 11)
      case .afterDrivingThere, .again, .againMuchLater:
        alex.finder.close()
        alex.time.advance(by: finding == .againMuchLater ? 301 : 240)
        alex.location.move(to: alex.market)
        alex.finder.open()
      case .inNoStore: break
      }
      await until { alex.finder.whereabouts != .unknown }
      if finding == .inNoStore { try await alex.enter(alex.market) }
      #expect(alex.finder.store == market)
      let made = [.atOnce, .afterClearCart, .again].contains(finding)
      let expected = made ? market : nil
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
