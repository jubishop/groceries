import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What the app records of the list: what goes into the cart and comes back, drags, removals, clears,
// and the order each view shows.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct ListEventTests {
  private static let milk = RecordID.item(name: "Milk")

  enum CheckingOff: CaseIterable {
    // The view of a store the phone isn't in.
    case inAStoresView
    case onTheMainListInTheStore
    case onTheMainListAfterLeaving
    case onTheMainListBeforeThePhoneWasFound
    case withNoStore
  }

  // A check-off's event tells which rule named its store.
  @Test(arguments: CheckingOff.allCases)
  func aCheckOffTellsWhatNamedItsStore(checkingOff: CheckingOff) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      try alex.add(["Eggs", "Milk", "Bread"])
      if checkingOff != .withNoStore { try await alex.enter(alex.market) }
      switch checkingOff {
      case .inAStoresView: try await alex.pick(alex.bakery)
      case .onTheMainListInTheStore: try await alex.pick(nil)
      case .onTheMainListAfterLeaving, .withNoStore: try await alex.leave()
      case .onTheMainListBeforeThePhoneWasFound:
        try await alex.leave()
        alex.finder.close()
        alex.finder.open()
      }
      try await alex.showChanges()
      try alex.tap("Milk")

      let events = try alex.household.recorded(.checkOff)
      let event = try #require(events.first)
      #expect(events.count == 1)
      let (rule, store): (String, UUID?) =
        switch checkingOff {
        case .inAStoresView: ("view", bakery)
        case .onTheMainListInTheStore: ("inStore", market)
        case .onTheMainListAfterLeaving: ("lastStore", market)
        case .onTheMainListBeforeThePhoneWasFound: ("waiting", nil)
        case .withNoStore: ("none", nil)
        }
      #expect(event["rule"]?.text == rule)
      #expect(event["store"] == store.map(JSONValue.id))
      #expect(event["item"] == .id(Self.milk))
      #expect(event["view"] == (checkingOff == .inAStoresView ? .id(bakery) : nil))
      #expect(event["place"] == .integer(1))
      #expect(event["count"] == .integer(3))
      #expect(event.time == milliseconds(alex.time.now))
    }
  }

  enum Settling: CaseIterable {
    // The next look finds the phone deep in another store at once.
    case inTheStoreFound
    case inTheStoreLeft
    case inNone
    // Clear cart recorded the purchase before the look.
    case afterClearCart
    case afterMovingBack
  }

  // A waiting check-off's event says that it waited, and another says what came of it.
  @Test(arguments: Settling.allCases)
  func aWaitingCheckOffTellsWhatCameOfIt(settling: Settling) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      try alex.add(["Milk"])
      if settling != .inNone { try await alex.enter(alex.market) }
      try await alex.leave()
      alex.finder.close()
      alex.finder.open()
      let tapped = milliseconds(alex.time.now)
      try alex.tap("Milk")
      switch settling {
      case .inTheStoreFound: alex.location.move(to: alex.bakery)
      case .inTheStoreLeft, .inNone: alex.time.advance(by: 2)
      case .afterClearCart: try alex.household.clearCart([Self.milk])
      case .afterMovingBack: try alex.household.setInCart(Self.milk, false)
      }
      #expect(try alex.household.recorded(.checkOffSettled).isEmpty)
      await until { alex.finder.whereabouts != .unknown }

      let events = try alex.household.recorded(.checkOffSettled)
      let event = try #require(events.first)
      #expect(events.count == 1)
      #expect(event["item"] == .id(Self.milk))
      #expect(event["madeAt"] == .integer(tapped))
      #expect(event["waited"] == .integer(milliseconds(alex.time.now) - tapped))
      let (rule, store, takers): (String, UUID?, [String]) =
        switch settling {
        case .inTheStoreFound: ("inStore", bakery, ["entry"])
        case .inTheStoreLeft: ("lastStore", market, ["entry"])
        case .inNone: ("none", nil, [])
        case .afterClearCart: ("lastStore", market, ["entry", "purchase"])
        case .afterMovingBack: ("lastStore", market, [])
        }
      #expect(event["rule"]?.text == rule)
      #expect(event["store"] == store.map(JSONValue.id))
      #expect(event["takenBy"] == .strings(takers))
      let checkOff = try #require(try alex.household.recorded(.checkOff).first)
      #expect(checkOff["rule"]?.text == "waiting")
    }
  }

  @Test func movingBackRemovingAndClearing() async throws {
    try await withShoppers { alex, _ in
      try await alex.leave()
      try alex.add(["Eggs", "Milk", "Bread", "Jam"])
      try await alex.showChanges()
      for name in ["Milk", "Bread"] { try alex.tap(name) }
      try await alex.showChanges()
      let carted = try #require(alex.list.contents?.inCart)
      alex.list.setInCart(try #require(carted.last), false)
      try await alex.showChanges()
      let listed = try #require(alex.list.contents?.onList)
      alex.list.remove(try #require(listed.first { $0.name == "Jam" }))
      try await alex.clearCart()
      try alex.tap("Bread")
      try await alex.showChanges()
      alex.list.remove(try #require(alex.list.contents?.inCart.first))
      #expect(alex.list.failure == nil)

      func id(_ name: String) -> JSONValue { .id(RecordID.item(name: name)) }
      let back = try #require(try alex.household.recorded(.moveBack).first)
      #expect(back.details == ["item": id("Bread"), "place": .integer(1), "count": .integer(2)])
      let removals = try alex.household.recorded(.remove)
      #expect(removals.map { $0["item"] } == [id("Jam"), id("Bread")])
      #expect(removals.map { $0["inCart"] } == [.bool(false), .bool(true)])
      #expect(removals.map { $0["count"] } == [.integer(3), .integer(1)])
      let clear = try #require(try alex.household.recorded(.clearCart).first)
      #expect(
        clear.details == [
          "cleared": .array([id("Milk")]), "left": .array([id("Eggs"), id("Bread")]),
        ]
      )
    }
  }

  // An item dragged twice, as without signal, gives an event each time, though its record keeps only
  // the last.
  @Test func eachDragTellsWhereItWentAndHow() async throws {
    try await withShoppers { alex, _ in
      try await alex.leave()
      try alex.add(["Eggs", "Milk", "Bread"])
      try await alex.pick(alex.market)
      try alex.drag("Bread", before: "Eggs")
      try alex.drag("Bread", before: "Milk")
      // Let go where it began, which moves nothing.
      alex.list.setDragging(true, RecordID.item(name: "Bread"))
      alex.list.setDragging(false)
      let bread = try #require(alex.list.contents?.onList.first { $0.name == "Bread" })
      alex.list.move(bread, .down)
      alex.list.move(bread, .toTop)

      let events = try alex.household.recorded(.drag)
      #expect(events.map { $0["from"] } == [2, 0, 1, 1, 2].map(JSONValue.integer))
      #expect(events.map { $0["to"] } == [0, 1, 1, 2, 0].map(JSONValue.integer))
      #expect(events.map { $0["by"]?.text } == ["drag", "drag", "drag", "down", "toTop"])
      for event in events {
        #expect(event["item"] == .id(bread.id))
        #expect(event["view"] == alex.storeID(alex.market).map(JSONValue.id))
        #expect(event["count"] == .integer(3))
      }
      let drags = try alex.household.store.read { db in try RecordColumns.fetchAll(.drag, in: db) }
      #expect(drags.count == 1)
    }
  }

  // A view's order is recorded as it sorts into another, not as entries leave it.
  @Test func aViewsOrderIsRecordedWhenItSorts() async throws {
    try await withShoppers { alex, _ in
      try await alex.enter(alex.market)
      let market = try #require(alex.storeID(alex.market))
      try alex.shop(["Eggs", "Milk", "Bread"], apart: 60)
      try await alex.clearCart()
      try await alex.leave()
      try alex.household.forgetEvents()

      func ids(_ names: [String]) -> JSONValue { .ids(names.map { RecordID.item(name: $0) }) }
      try alex.add(["Bread", "Milk"])
      try await alex.showChanges()
      try await alex.pick(alex.market)
      let sorted = try alex.household.recorded(.order).filter { $0["view"] == .id(market) }
      #expect(sorted.compactMap { $0["items"] } == [ids(["Milk", "Bread"])])
      try alex.tap("Milk")
      try await alex.showChanges()
      try await alex.pick(nil)
      try await alex.pick(alex.market)
      let later = try alex.household.recorded(.order).filter { $0["view"] == .id(market) }
      #expect(later.compactMap { $0["items"] }.count == 1)
      for event in later {
        let took = try #require(event["took"]?.milliseconds)
        #expect(took >= 0)
      }
    }
  }
}
