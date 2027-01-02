import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// The household's one cart, which every view shows and clears whole.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct CartTests {
  private static let bread = RecordID.item(name: "Bread")
  private static let milk = RecordID.item(name: "Milk")
  private static let salt = RecordID.item(name: "Salt")

  enum View: CaseIterable {
    case all, market, bakery, butcher
  }

  // Milk bought at the market, Bread at the bakery, and Salt nowhere known show in every view, and each
  // purchase keeps its own store, wherever the cart is cleared.
  @Test(arguments: View.allCases)
  func everyViewShowsAndClearsTheWholeCart(clearing: View) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      let butcher = try alex.household.addStore("Butcher", includesItemsWithoutStores: false)
      let views: [View: UUID] = [.market: market, .bakery: bakery, .butcher: butcher]
      try alex.household.add("Milk", stores: [market])
      try alex.household.add("Bread", stores: [bakery])
      try alex.household.add("Salt")
      try await alex.leave()
      try alex.tap("Salt")
      try await alex.pick(alex.market)
      try alex.tap("Milk")
      try await alex.pick(alex.bakery)
      try alex.tap("Bread")

      for view in View.allCases {
        try alex.household.showStore(views[view])
        try await alex.showChanges()
        #expect(Set(alex.list.contents?.inCart.map(\.name) ?? []) == ["Bread", "Milk", "Salt"])
      }
      try alex.household.showStore(views[clearing])
      try await alex.clearCart()
      #expect(try alex.household.contents().inCart.isEmpty)
      let purchases = try alex.household.purchases()
      #expect(purchases.count == 3)
      for (item, store) in [(Self.milk, market), (Self.bread, bakery), (Self.salt, nil)] {
        let purchase = try #require(purchases.first { $0.id(.itemID) == item })
        #expect(purchase.id(.boughtIn) == store)
      }
    }
  }

  // An entry in the cart holds still the order of the views that show its item, and no other's.
  @Test(arguments: [false, true])
  func onlyItsOwnItemsInTheCartHoldAViewsOrder(ownItem: Bool) async throws {
    try await withShoppers { alex, sam in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      for name in ["Eggs", "Milk", "Jam"] {
        alex.time.advance(by: 1)
        try alex.household.add(name, stores: [market])
      }
      try alex.household.add("Bread", stores: [bakery])
      try sync(alex.phone, sam.phone)
      try await alex.enter(alex.market)
      try await alex.expect(["Eggs", "Milk", "Jam"])
      if ownItem { try alex.tap("Jam") }
      try await alex.pick(alex.bakery)
      try alex.tap("Bread")

      // Sam's phone sends a trip that went the other way.
      try await sam.enter(sam.market)
      try sam.shop(["Jam", "Milk", "Eggs"], apart: 60)
      try await sam.clearCart()
      try alex.household.receive(try sam.household.purchases())
      try await alex.pick(alex.market)
      try await alex.expect(ownItem ? ["Eggs", "Milk"] : ["Jam", "Milk", "Eggs"])
      let kept = try alex.household.store.read { db in try ViewOrder.fetch(market, db) }
      #expect(kept?.entries.contains(Self.bread) == false)
    }
  }

  // Moving an entry back to a list that the view doesn't show says so, and one that it shows doesn't.
  @Test func movingBackAnEntryTheViewLeavesOutSaysSo() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.household.add("Milk", stores: [market])
      try alex.household.add("Salt")
      try await alex.pick(alex.market)
      for name in ["Milk", "Salt"] { try alex.tap(name) }
      try await alex.pick(alex.bakery)
      for (name, notice) in [
        ("Salt", nil), ("Milk", ListModel.Notice.outsideView("Milk", store: "Bakery")),
      ] {
        let entry = try #require(alex.list.contents?.inCart.first { $0.name == name })
        alex.list.setInCart(entry, false)
        #expect(alex.list.notice == notice)
        try await alex.expect(["Salt"])
        #expect(alex.list.notice == notice)
      }
    }
  }

  // Each store's name heads what was checked off for it, by name, in the order it was added. What names
  // no store, or a deleted one, comes last, and with nothing else has no heading.
  @Test func theCartIsGroupedByTheStoreEachCheckOffNames() throws {
    try withHousehold { household, time in
      func checkOff(_ name: String, in store: UUID?) throws {
        time.advance(by: 1)
        try household.add(name)
        try household.setInCart(RecordID.item(name: name), true, in: store)
      }
      try checkOff("Salt", in: nil)
      #expect(try household.cart() == ["Salt"])
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      #expect(try household.cart() == ["Salt"])
      try checkOff("Milk", in: market)
      #expect(try household.cart() == ["Market: Milk", "No Store: Salt"])
      try checkOff("Bread", in: bakery)
      try checkOff("Eggs", in: market)
      try checkOff("Apples", in: market)
      #expect(
        try household.cart() == ["Bakery: Bread", "Market: Milk, Eggs, Apples", "No Store: Salt"]
      )
      try household.deleteStore(market)
      #expect(try household.cart() == ["Bakery: Bread", "No Store: Salt, Milk, Eggs, Apples"])
      for name in ["Salt", "Milk", "Eggs", "Apples"] {
        try household.removeEntry(RecordID.item(name: name))
      }
      #expect(try household.cart() == ["Bakery: Bread"])
      try household.deleteStore(bakery)
      #expect(try household.cart() == ["Bread"])
    }
  }

  // A check-off made on the Main List before the app finds the phone names no store until it does,
  // then moves to that store's group.
  @Test func aCheckOffMovesToItsStoreOnceThatIsSettled() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Milk", "Bread"])
      try await alex.pick(alex.bakery)
      try alex.tap("Bread")
      try await alex.pick(nil)
      alex.location.move(to: alex.market)
      alex.finder.close()
      alex.finder.open()
      try alex.tap("Milk")
      #expect(alex.finder.whereabouts == .unknown)
      #expect(try alex.household.cart() == ["Bakery: Bread", "No Store: Milk"])
      await until { alex.finder.whereabouts != .unknown }
      #expect(try alex.household.cart() == ["Bakery: Bread", "Market: Milk"])
      try await alex.showChanges()

      // What an entry's move back says of its place counts the groups as the cart shows them.
      let milk = try #require(alex.list.contents?.inCart.last)
      alex.list.setInCart(milk, false)
      let back = try #require(try alex.household.recorded(.moveBack).first)
      #expect(back["item"] == .id(Self.milk))
      #expect(back["place"] == .integer(1))
    }
  }
}

extension Household {
  // What the cart shows: each group's heading, if any, and its entries.
  fileprivate func cart() throws -> [String] {
    try contents().cart
      .map { group in
        let names = group.entries.map(\.name).joined(separator: ", ")
        guard let heading = group.heading else { return names }
        return "\(heading): \(names)"
      }
  }
}
