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
        ("Salt", nil), ("Milk", ListModel.Notice.outsideView("Milk", store: "Bakery", .back)),
      ] {
        let entry = try #require(alex.list.contents?.inCart.first { $0.name == name })
        alex.list.setInCart(entry, false)
        #expect(alex.list.notice == notice)
        try await alex.expect(["Salt"])
        #expect(alex.list.notice == notice)
      }
    }
  }

  // What takes away the notice of an entry moved back from the cart.
  enum End: CaseIterable {
    case notTrue, otherView, mainList, typing, adding, checkingOff, movingBack, movingBackAnother
  }

  // The notice of an entry moved back from the cart stays through other changes, and goes once it is no
  // longer true, the view changes, or the person edits the add field or adds, checks off, or moves
  // back an entry. One that the view also leaves out has a notice of its own.
  @Test(arguments: End.allCases)
  func theNoticeOfAnEntryMovedBackGoes(at end: End) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let butcher = try alex.household.addStore("Butcher", includesItemsWithoutStores: false)
      for name in ["Milk", "Eggs"] { try alex.household.add(name, stores: [market]) }
      try alex.add(["Salt", "Rice"])
      try await alex.pick(alex.market)
      for name in ["Milk", "Eggs", "Salt"] { try alex.tap(name) }
      try await alex.pick(alex.bakery)
      @MainActor func moveBack(_ name: String) throws {
        let entry = try #require(alex.list.contents?.inCart.first { $0.name == name })
        alex.list.setInCart(entry, false)
      }
      try moveBack("Milk")
      let notice = ListModel.Notice.outsideView("Milk", store: "Bakery", .back)
      #expect(alex.list.notice == notice)
      #expect(notice.isFromCart)
      try alex.household.add("Jam")
      try await alex.expect(["Rice", "Jam"])
      #expect(alex.list.notice == notice)

      switch end {
      case .notTrue: _ = try alex.household.editItem(Self.milk, stores: [])
      // As when the app finds the phone in another store.
      case .otherView: try alex.household.showStore(butcher)
      case .mainList: try alex.household.showStore(nil)
      case .typing: alex.list.draft = "B"
      case .adding:
        alex.list.openDetails()
        let details = try #require(alex.list.details)
        details.name = "Bread"
        details.add()
      case .checkingOff: try alex.tap("Rice")
      case .movingBack: try moveBack("Salt")
      case .movingBackAnother: try moveBack("Eggs")
      }
      try await alex.showChanges()
      let next = ListModel.Notice.outsideView("Eggs", store: "Bakery", .back)
      #expect(alex.list.notice == (end == .movingBackAnother ? next : nil))
      #expect(alex.list.failure == nil)
    }
  }

  // A notice from adding stays as the person checks off entries and moves them back.
  @Test func aNoticeFromAddingStaysThroughTheCart() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Milk", "Salt"])
      try await alex.expect(["Milk", "Salt"])
      alex.list.draft = "Milk"
      alex.list.add()
      #expect(alex.list.notice?.isFromCart == false)
      try alex.tap("Salt")
      try await alex.showChanges()
      let salt = try #require(alex.list.contents?.inCart.first)
      alex.list.setInCart(salt, false)
      try await alex.showChanges()
      #expect(alex.list.notice == .alreadyOnList("Milk"))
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
