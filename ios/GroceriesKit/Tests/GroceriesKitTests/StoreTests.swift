import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

let cornerMarket = StoreAddress(text: "1 Main Street, Springfield", latitude: 40, longitude: -100)

extension Household {
  func stores() throws -> [Store] {
    try store.read(Household.stores)
  }

  func store(named name: String) throws -> Store {
    let stores = try stores()
    guard let store = stores.first(where: { $0.name == name }) else {
      throw Household.Failure.storeMissing
    }
    return store
  }

  // Adds a store with this name and no address, whose view includes items with no store unless
  // `includesItemsWithoutStores` is false.
  @discardableResult
  func addStore(_ name: String, includesItemsWithoutStores: Bool = true) throws -> UUID {
    try addStore(
      StoreDraft(
        name: name,
        address: nil,
        includesItemsWithoutStores: includesItemsWithoutStores
      )
    )
  }

  // Turns a store's Show Items with No Store on or off.
  func setIncludesItemsWithoutStores(_ id: UUID, _ includes: Bool) throws {
    guard let store = try stores().first(where: { $0.id == id }) else {
      throw Household.Failure.storeMissing
    }
    var draft = store.draft
    draft.includesItemsWithoutStores = includes
    try editStore(id, from: store.draft, to: draft)
  }

  // The names of the entries on the list and in the cart, in the view it shows.
  func shown() throws -> (onList: [String], inCart: [String]) {
    let contents = try contents()
    return (contents.onList.map(\.name), contents.inCart.map(\.name))
  }
}

struct StoreEditTests {
  @Test func aNewStoreIncludesItemsWithNoStoreAndWritesItsAddressInOneAction() throws {
    try withHousehold { household, _ in
      let id = try household.addStore(
        StoreDraft(name: " Corner Market ", address: cornerMarket, includesItemsWithoutStores: true)
      )
      let record = try #require(try household.record(.store, id))
      #expect(record.string(.name) == "Corner Market")
      #expect(record.bool(.includesItemsWithoutStores))
      #expect(record.string(.address) == cornerMarket.text)
      #expect(record.number(.latitude) == 40)
      #expect(record.number(.longitude) == -100)
      #expect(Set(record.fields.values.map(\.clock)).count == 1)
      #expect(record.fields[.deleted] == nil)
      let store = try household.store(named: "Corner Market")
      #expect(store.address == cornerMarket)
      #expect(StoreDraft.new.includesItemsWithoutStores)
    }
  }

  @Test func aStoreNeedsNoAddress() throws {
    try withHousehold { household, _ in
      let id = try household.addStore("Corner Market")
      let record = try #require(try household.record(.store, id))
      #expect(record.fields[.address] == nil)
      #expect(try household.store(named: "Corner Market").address == nil)
    }
  }

  @Test func refusesAnEmptyOrLongNameOrALongAddress() throws {
    try withHousehold { household, _ in
      #expect(throws: Household.Failure.invalidName) { try household.addStore(" ") }
      #expect(throws: Household.Failure.invalidName) {
        try household.addStore(String(repeating: "a", count: 61))
      }
      let long = StoreAddress(
        text: String(repeating: "a", count: 301),
        latitude: nil,
        longitude: nil
      )
      #expect(throws: Household.Failure.invalidAddress) {
        try household.addStore(
          StoreDraft(name: "Corner Market", address: long, includesItemsWithoutStores: true)
        )
      }
      let stores = try household.stores()
      #expect(stores.isEmpty)
    }
  }

  // An edit writes only the fields the person changed, so another phone's edit to the others
  // stays, and a changed address writes its text and both coordinates.
  @Test func anEditWritesOnlyWhatChanged() throws {
    try withHousehold { household, time in
      let id = try household.addStore("Market")
      let original = try household.store(named: "Market").draft
      // Another phone renames it later.
      let later = SyncClock(
        time: milliseconds(time.now) + 3_600_000,
        counter: 0,
        phone: otherMember
      )
      try household.receive(record(.store, id, later, [.name: .string("Corner Market")]))
      var draft = original
      draft.address = cornerMarket
      try household.editStore(id, from: original, to: draft)
      var store = try household.store(named: "Corner Market")
      #expect(store.address == cornerMarket)
      let record = try #require(try household.record(.store, id))
      let addressClock = record.fields[.address]?.clock
      #expect(record.fields[.latitude]?.clock == addressClock)
      #expect(record.fields[.longitude]?.clock == addressClock)

      let moved = StoreAddress(text: "2 Main Street, Springfield", latitude: 41, longitude: -101)
      var next = store.draft
      next.address = moved
      next.includesItemsWithoutStores = false
      try household.editStore(id, from: store.draft, to: next)
      store = try household.store(named: "Corner Market")
      #expect(store.address == moved)
      #expect(!store.includesItemsWithoutStores)

      var cleared = store.draft
      cleared.address = nil
      cleared.name = "Corner Grocer"
      try household.editStore(id, from: store.draft, to: cleared)
      let emptied = try #require(try household.record(.store, id))
      #expect(emptied.string(.address) == "")
      #expect(emptied.value(.latitude) == .null)
      #expect(emptied.value(.longitude) == .null)
      #expect(try household.store(named: "Corner Grocer").address == nil)
    }
  }

  @Test func storesShowByName() throws {
    try withHousehold { household, _ in
      for name in ["Valley Grocers", "corner market", "Bakery"] { try household.addStore(name) }
      #expect(try household.stores().map(\.name) == ["Bakery", "corner market", "Valley Grocers"])
    }
  }

  @Test func aDeletedStoreCantBeEditedOrDeletedAgain() throws {
    try withHousehold { household, _ in
      let id = try household.addStore("Corner Market")
      let draft = try household.store(named: "Corner Market").draft
      try household.deleteStore(id)
      #expect(try household.stores().isEmpty)
      #expect(try household.record(.store, id)?.deleted == true)
      var renamed = draft
      renamed.name = "Market"
      #expect(throws: Household.Failure.storeMissing) {
        try household.editStore(id, from: draft, to: renamed)
      }
      #expect(throws: Household.Failure.storeMissing) { try household.deleteStore(id) }
    }
  }
}

struct StoreViewTests {
  // Milk is marked with the market, Bread with the bakery, Eggs with both, and Salt with none.
  @discardableResult
  private func stock(_ household: Household) throws -> (market: UUID, bakery: UUID) {
    let market = try household.addStore("Market")
    let bakery = try household.addStore("Bakery", includesItemsWithoutStores: false)
    try household.add("Milk", stores: [market])
    try household.add("Bread", stores: [bakery])
    try household.add("Eggs", stores: [market, bakery])
    try household.add("Salt")
    return (market, bakery)
  }

  // The Main List shows the items with no store, deleted ones aside, and those marked with at least
  // one store whose view includes the items with no store.
  @Test func theMainListLeavesOutItemsOnlyForStoresWhoseSettingIsOff() throws {
    try withHousehold { household, _ in
      let (market, bakery) = try stock(household)
      let closed = try household.addStore("Closed", includesItemsWithoutStores: false)
      try household.add("Jam", stores: [closed])
      #expect(try household.contents().store == nil)
      #expect(try household.shown().onList == ["Eggs", "Milk", "Salt"])
      try household.deleteStore(closed)
      #expect(try household.shown().onList == ["Eggs", "Jam", "Milk", "Salt"])

      // With no store whose setting is on, only the items with no store are left.
      try household.setIncludesItemsWithoutStores(market, false)
      #expect(try household.shown().onList == ["Jam", "Salt"])
      try household.setIncludesItemsWithoutStores(bakery, true)
      #expect(try household.shown().onList == ["Bread", "Eggs", "Jam", "Salt"])

      _ = try household.editItem(RecordID.item(name: "Bread"), stores: [market])
      _ = try household.editItem(RecordID.item(name: "Milk"), stores: [market, bakery])
      #expect(try household.shown().onList == ["Eggs", "Jam", "Milk", "Salt"])
      _ = try household.editItem(RecordID.item(name: "Bread"), stores: [])
      #expect(try household.shown().onList == ["Bread", "Eggs", "Jam", "Milk", "Salt"])
    }
  }

  // The cart and an item's place on the list stay the same there, whatever it leaves out.
  @Test func theMainListShowsTheWholeCart() throws {
    try withHousehold { household, _ in
      try stock(household)
      try household.setInCart(RecordID.item(name: "Bread"), true)
      #expect(try household.shown() == (["Eggs", "Milk", "Salt"], ["Bread"]))
      try household.setInCart(RecordID.item(name: "Bread"), false)
      #expect(try household.shown() == (["Eggs", "Milk", "Salt"], []))
      let bread = try household.contents().remembered.first { $0.name == "Bread" }
      #expect(bread?.placement == .onList)
    }
  }

  // A store's view shows the entries on the list whose item has the store, and those with no store only
  // when its setting includes them. The cart is the same in every view.
  @Test func aStoresViewShowsItsItemsAndItemsWithNoStoreWhenItsSettingSays() throws {
    try withHousehold { household, _ in
      let (market, bakery) = try stock(household)
      try household.setInCart(RecordID.item(name: "Milk"), true)
      try household.showStore(market)
      #expect(try household.contents().store?.name == "Market")
      #expect(try household.shown() == (["Eggs", "Salt"], ["Milk"]))
      try household.showStore(bakery)
      #expect(try household.shown() == (["Bread", "Eggs"], ["Milk"]))

      // Turning the setting over changes the view both ways.
      try household.setIncludesItemsWithoutStores(bakery, true)
      #expect(try household.shown() == (["Bread", "Eggs", "Salt"], ["Milk"]))
      try household.setIncludesItemsWithoutStores(market, false)
      try household.showStore(market)
      #expect(try household.shown() == (["Eggs"], ["Milk"]))
    }
  }

  // A view leaves entries out without changing where the item is, so suggestions and adding
  // again still know it is on the list.
  @Test func aViewKeepsEveryItemsPlacement() throws {
    try withHousehold { household, _ in
      let (_, bakery) = try stock(household)
      try household.showStore(bakery)
      let contents = try household.contents()
      #expect(contents.remembered.map(\.placement).allSatisfy { $0 == .onList })
      #expect(try household.add("milk") == .alreadyOnList(name: "Milk"))
    }
  }

  @Test func thePhoneRemembersTheViewAndFallsBackToTheMainListWhenItsStoreIsDeleted() throws {
    try withTemporaryDirectory { directory in
      let time = FakeTime()
      let household = try Household(database: AppDatabase(directory: directory), time: time.source)
      try household.choose(.owner)
      let market = try household.addStore("Market")
      try household.showStore(market)
      let reopened = try Household(database: AppDatabase(directory: directory), time: time.source)
      #expect(try reopened.contents().store?.id == market)
      // The view is this phone's own: it writes no record and no clock.
      #expect(try reopened.syncState() == household.syncState())
      try reopened.deleteStore(market)
      #expect(try reopened.contents().store == nil)
      try reopened.showStore(nil)
      #expect(try reopened.contents().store == nil)
    }
  }

  // Deleting a store removes it from every item: those left with no store show on the Main List and
  // in the views of stores that include items with no store.
  @Test func deletingAStoreRemovesItFromEveryItem() throws {
    try withHousehold { household, _ in
      let (market, bakery) = try stock(household)
      try household.deleteStore(market)
      #expect(try household.shown().onList == ["Milk", "Salt"])
      let milk = try #require(try household.contents().remembered.first { $0.name == "Milk" })
      #expect(milk.stores.isEmpty)
      try household.showStore(bakery)
      #expect(try household.shown().onList == ["Bread", "Eggs"])
      let other = try household.addStore("Corner Market")
      try household.showStore(other)
      #expect(try household.shown().onList == ["Milk", "Salt"])
    }
  }

  // A store this phone hasn't seen, or a deleted one marked on another phone during the delete,
  // counts as no store.
  @Test func anUnknownStoreCountsAsNone() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market", includesItemsWithoutStores: false)
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      let unknown = uuid("6C000000-0000-4000-8000-0000000000D0")
      let clock = SyncClock(
        time: milliseconds(time.now) + 3_600_000,
        counter: 0,
        phone: otherMember
      )
      try household.receive(record(.item, milk, clock, [.stores: .ids([unknown])]))
      #expect(try household.contents().remembered.first?.stores == [])
      try household.showStore(market)
      #expect(try household.shown().onList == [])
      let corner = try household.addStore("Corner Market")
      try household.showStore(corner)
      #expect(try household.shown().onList == ["Milk"])
    }
  }
}

struct StoreTaggingTests {
  // A new item added in a store's view is marked with the store as a guess, at the zero clock, so
  // stores another phone gave the item win.
  @Test func aNewItemAddedInAStoresViewIsMarkedWithItAsAGuess() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market", includesItemsWithoutStores: false)
      try household.showStore(market)
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk", viewing: market)
      let item = try #require(try household.record(.item, milk))
      let phone = try household.phone()
      #expect(item.fields[.stores] == SyncField(.ids([market]), clock: .zero(phone: phone)))
      #expect(try household.shown().onList == ["Milk"])

      let bakery = try household.addStore("Bakery")
      let clock = SyncClock(time: 1, counter: 0, phone: otherMember)
      try household.receive(record(.item, milk, clock, [.stores: .ids([bakery])]))
      #expect(try household.record(.item, milk)?.ids(.stores) == [bakery])
    }
  }

  @Test func aRememberedItemKeepsItsOwnStores() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      let bread = RecordID.item(name: "Bread")
      try household.add("Bread", stores: [bakery])
      try household.setInCart(bread, true)
      try household.clearCart([bread])
      try household.add("Salt")
      try household.setInCart(RecordID.item(name: "Salt"), true)
      try household.clearCart([RecordID.item(name: "Salt")])
      try household.add("bread", viewing: market)
      try household.add("Salt", viewing: market)
      #expect(try household.record(.item, bread)?.ids(.stores) == [bakery])
      #expect(try household.record(.item, RecordID.item(name: "Salt"))?.ids(.stores) == [])
    }
  }

  // Forgetting an item clears its stores, so adding it again in a store's view starts it fresh
  // with that store.
  @Test func aForgottenItemAddedInAStoresViewStartsFreshWithIt() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk", stores: [bakery])
      try household.forgetItem(milk)
      try household.add("Milk", viewing: market)
      let item = try #require(try household.record(.item, milk))
      #expect(item.ids(.stores) == [market])
      #expect(item.fields[.stores]?.clock.time ?? 0 > 0)
    }
  }

  @Test func onTheMainListANewItemGetsNoStore() throws {
    try withHousehold { household, _ in
      try household.addStore("Market")
      try household.add("Milk")
      #expect(try household.record(.item, RecordID.item(name: "Milk"))?.fields[.stores] == nil)
    }
  }

  @Test func aDeletedStoresViewMarksNothing() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      try household.deleteStore(market)
      try household.add("Milk", viewing: market)
      #expect(try household.record(.item, RecordID.item(name: "Milk"))?.fields[.stores] == nil)
    }
  }

  // Stores chosen in the details form are the person's edit, which overrides the view's store and
  // takes a real clock, even for an item already on the list.
  @Test func storesGivenWithAnAddAreTheItems() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk", stores: [bakery, market], viewing: market)
      let item = try #require(try household.record(.item, milk))
      #expect(Set(item.ids(.stores)) == [market, bakery])
      #expect(item.fields[.stores]?.clock.time ?? 0 > 0)
      #expect(try household.add("milk", stores: [bakery]) == .alreadyOnList(name: "Milk"))
      #expect(try household.record(.item, milk)?.ids(.stores) == [bakery])
    }
  }

  // Turning the view's store off for an item never seen is the person's edit too, so another
  // phone's guess, made in that store's view, doesn't bring the store back.
  @Test func choosingNoStoresForANewItemOutranksAnotherPhonesGuess() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let eggs = RecordID.item(name: "Eggs")
      try household.add("Eggs", stores: [], viewing: market)
      let guess = SyncClock.zero(phone: otherMember)
      try household.receive(record(.item, eggs, guess, [.stores: .ids([market])]))
      #expect(try household.record(.item, eggs)?.ids(.stores) == [])
      #expect(try household.contents().remembered.first?.stores == [])
    }
  }

  @Test func editingAnItemSetsItsStoresAndKeepsOnesThisPhoneDoesntKnow() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk", stores: [market])
      let unknown = uuid("6C000000-0000-4000-8000-0000000000D0")
      let clock = SyncClock(time: milliseconds(time.now), counter: 9, phone: otherMember)
      try household.receive(record(.item, milk, clock, [.stores: .idSet([market, unknown])]))
      _ = try household.editItem(milk, name: "Milk", note: "", stores: [bakery])
      #expect(Set(try household.record(.item, milk)?.ids(.stores) ?? []) == [bakery, unknown])
      #expect(try household.contents().remembered.first?.stores == [bakery])
      // Leaving the stores out keeps them.
      _ = try household.editItem(milk, name: "Milk", note: "2%")
      #expect(try household.contents().remembered.first?.stores == [bakery])
    }
  }

  @Test func aRenameCarriesTheEditedStores() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      try household.add("Milk", stores: [market])
      let oat = RecordID.item(name: "Oat Milk")
      let outcome = try household.editItem(
        RecordID.item(name: "Milk"),
        name: "Oat Milk",
        note: "",
        stores: [bakery]
      )
      #expect(outcome == .saved(oat))
      #expect(try household.record(.item, oat)?.ids(.stores) == [bakery])
      _ = try household.editItem(oat, name: "Barista Milk", note: "")
      let barista = RecordID.item(name: "Barista Milk")
      #expect(try household.record(.item, barista)?.ids(.stores) == [bakery])
    }
  }
}
