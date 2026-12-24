import Foundation
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

// A store's view, whose entries follow the route that earlier trips took through the store.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RouteViewTests {
  enum CheckingOff: CaseIterable {
    case inTheStoresView
    case inAllAtTheStore
    // In the store's view, once the phone is home.
    case afterward
  }

  // Taps teach the order they are made in, however quickly they follow each other. New items come
  // last.
  @Test(arguments: CheckingOff.allCases)
  func aViewFollowsTheRouteOneMemberWalks(checkingOff: CheckingOff) async throws {
    try await withShoppers { alex, _ in
      try await alex.enter(checkingOff == .afterward ? nil : alex.market)
      try await alex.pick(checkingOff == .inAllAtTheStore ? nil : alex.market)
      try alex.shop(["Eggs", "Milk", "Bread"], apart: 0.3)
      try await alex.clearCart()
      try await alex.leave()
      try await alex.pick(nil)

      try alex.add(["Tea", "Bread", "Milk", "Jam", "Eggs"])
      try await alex.expect(["Tea", "Bread", "Milk", "Jam", "Eggs"])
      try await alex.enter(alex.market)
      try await alex.expect(["Eggs", "Milk", "Bread", "Tea", "Jam"])
      // Another store has a route of its own.
      try await alex.enter(alex.bakery)
      try await alex.expect(["Tea", "Bread", "Milk", "Jam", "Eggs"])
    }
  }

  // Taps in All teach nothing while the phone is in no store, or can't say.
  @Test(arguments: [false, true])
  func tapsInAllAwayFromStoresTeachNothing(locationOff: Bool) async throws {
    try await withShoppers { alex, _ in
      if locationOff { alex.declineLocation() } else { try await alex.enter(nil) }
      for _ in 0..<3 {
        try alex.shop(["Eggs", "Milk", "Bread"], apart: 60)
        try await alex.clearCart()
        alex.time.advance(by: 86_400)
      }
      try alex.add(["Bread", "Milk", "Eggs"])
      try await alex.pick(alex.market)
      try await alex.expect(["Bread", "Milk", "Eggs"])
    }
  }

  enum Clearing: CaseIterable {
    case inTheStore
    case inAnotherStore
    case inNoStore
    case onTheOtherPhone
  }

  // A trip teaches the same route wherever Clear Cart is tapped.
  @Test(arguments: Clearing.allCases)
  func clearCartTeachesTheRouteFromAnywhere(clearing: Clearing) async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try alex.shop(["Eggs", "Milk", "Bread"], apart: 0.3)
      try sync(alex.phone, sam.phone)
      switch clearing {
      case .inTheStore: break
      case .inAnotherStore: try await alex.enter(alex.bakery)
      case .inNoStore: try await alex.leave()
      case .onTheOtherPhone: try await sam.enter(sam.bakery)
      }
      try await (clearing == .onTheOtherPhone ? sam : alex).clearCart()
      try sync(alex.phone, sam.phone)
      #expect(try alex.household.purchases().count == 3)

      try alex.add(["Bread", "Milk", "Eggs"])
      try sync(alex.phone, sam.phone)
      for shopper in [alex, sam] {
        try await shopper.enter(shopper.bakery)
        try await shopper.expect(["Bread", "Milk", "Eggs"])
        try await shopper.enter(shopper.market)
        try await shopper.expect(["Eggs", "Milk", "Bread"])
      }
    }
  }

  // Walking together, either member taps each item. Each one's taps follow the walk, and the gaps in
  // them are filled by the other's, though Sam's phone runs a minute and a half ahead.
  @Test func aViewFollowsTheRouteTwoMembersShare() async throws {
    let walk = ["Apples", "Bread", "Cheese", "Dill", "Eggs", "Fish"]
    try await withShoppers { alex, sam in
      sam.time.advance(by: 90)
      try await alex.enter(alex.market)
      try await sam.enter(sam.market)
      for taps in ["ASASAS", "AASASS", "SAASSA", "ASSSAA"] {
        try alex.add(walk)
        try sync(alex.phone, sam.phone)
        for (name, tapper) in zip(walk, taps) {
          try (tapper == "A" ? alex : sam).tap(name)
          for shopper in [alex, sam] { shopper.time.advance(by: 30) }
        }
        try sync(alex.phone, sam.phone)
        try await sam.clearCart()
        for shopper in [alex, sam] { shopper.time.advance(by: 86_400) }
        try sync(alex.phone, sam.phone)
      }
      try alex.add(walk.reversed())
      try sync(alex.phone, sam.phone)
      for shopper in [alex, sam] {
        try await shopper.leave()
        try await shopper.enter(shopper.market)
        try await shopper.expect(walk)
      }
    }
  }

  // Splitting up teaches the order within each member's part, and nothing between the parts.
  @Test func aViewFollowsEachPartOfASplitRoute() async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try await sam.enter(sam.market)
      for _ in 0..<3 {
        try alex.add(["Apples", "Bread", "Cheese", "Dill", "Eggs", "Fish"])
        try sync(alex.phone, sam.phone)
        for (first, second) in [("Apples", "Dill"), ("Bread", "Eggs"), ("Cheese", "Fish")] {
          try alex.tap(first)
          try sam.tap(second)
          for shopper in [alex, sam] { shopper.time.advance(by: 30) }
        }
        try sync(alex.phone, sam.phone)
        try await alex.clearCart()
        for shopper in [alex, sam] { shopper.time.advance(by: 86_400) }
        try sync(alex.phone, sam.phone)
      }
      try alex.add(["Fish", "Eggs", "Cheese", "Bread"])
      try sync(alex.phone, sam.phone)
      for shopper in [alex, sam] {
        try await shopper.leave()
        try await shopper.enter(shopper.market)
        try await shopper.expect(["Eggs", "Fish", "Bread", "Cheese"])
      }
    }
  }

  // An item keeps its place on the route under a new name.
  @Test func aRenamedItemKeepsItsPlace() async throws {
    try await withShoppers { alex, _ in
      try await alex.enter(alex.market)
      try alex.shop(["Eggs", "Milk", "Bread"], apart: 60)
      try await alex.clearCart()
      _ = try alex.household.editItem(RecordID.item(name: "Milk"), name: "Oat Milk")
      try alex.add(["Bread", "Oat Milk", "Eggs"])
      try await alex.expect(["Eggs", "Oat Milk", "Bread"])
      // One renamed on its way through the store keeps the place it was picked up at.
      try alex.tap("Eggs")
      alex.time.advance(by: 60)
      try alex.tap("Oat Milk")
      _ = try alex.household.editItem(RecordID.item(name: "Oat Milk"), name: "Soy Milk")
      alex.time.advance(by: 60)
      try alex.tap("Bread")
      try alex.add(["Tofu"])
      alex.time.advance(by: 60)
      try alex.tap("Tofu")
      try await alex.clearCart()
      try alex.add(["Tofu", "Soy Milk"])
      try await alex.expect(["Soy Milk", "Tofu"])
    }
  }
}

// Where a phone is, which the test moves, or nil when its person doesn't give the location.
final class MovedLocation: PhoneLocation {
  private struct Unavailable: Error {}

  private let place = Mutex<PhoneFix?>(nil)

  func move(to coordinate: Coordinate?, error: Double = 5) {
    place.withLock { $0 = coordinate.map { PhoneFix(coordinate: $0, error: error) } }
  }

  var permission: LocationPermission { place.withLock { $0 } == nil ? .declined : .allowed }

  func requestPermission() async {}

  func coordinate() async throws -> Coordinate { try await preciseFix().coordinate }

  func preciseFix() async throws -> PhoneFix {
    guard let fix = place.withLock({ $0 }) else { throw Unavailable() }
    return fix
  }
}

// A member with a phone, which finds the store it is in, and its list.
@MainActor
final class Shopper {
  let phone: TestPhone
  let location = MovedLocation()
  private(set) var finder: StoreFinder
  private(set) var list: ListModel
  let market = Coordinate(latitude: 40, longitude: -100)
  let bakery = Coordinate(latitude: 41, longitude: -100)
  private let home = Coordinate(latitude: 42, longitude: -100)

  var household: Household { phone.household }
  var time: FakeTime { phone.time }

  init(_ phone: TestPhone) throws {
    self.phone = phone
    location.move(to: home)
    finder = StoreFinder(household: phone.household, location: location)
    list = ListModel(household: phone.household, storeFinder: finder)
    list.start()
  }

  // Opens the app at a store, or for nil, at none.
  func enter(_ store: Coordinate?) async throws {
    finder.close()
    location.move(to: store ?? home)
    finder.open()
    await until { [finder] in finder.whereabouts != .unknown }
    #expect(finder.store == store.flatMap(storeID))
    try await showChanges()
  }

  func leave() async throws { try await enter(nil) }

  // Picks the view of a store, or for nil, All.
  func pick(_ store: Coordinate?) async throws {
    try finder.show(store.flatMap(storeID))
    try await showChanges()
  }

  // Closes the app and starts it again, where the phone is.
  func relaunch() async throws {
    finder.close()
    finder = StoreFinder(household: household, location: location)
    list = ListModel(household: household, storeFinder: finder)
    list.start()
    finder.open()
    await until { [finder] in finder.whereabouts != .unknown }
    try await showChanges()
  }

  func declineLocation() {
    finder.close()
    location.move(to: nil)
    finder.open()
  }

  func storeID(_ place: Coordinate) -> UUID? {
    do {
      return try household.contents().stores.first { $0.address?.coordinate == place }?.id
    } catch {
      Issue.record(error)
      return nil
    }
  }

  // Adds items a second apart, so their order is the one they are named in.
  func add(_ names: [String]) throws {
    for name in names {
      time.advance(by: 1)
      try household.add(name)
    }
  }

  func tap(_ name: String) throws {
    let id = RecordID.item(name: name)
    let entry = try #require(try household.contents().onList.first { $0.id == id }, "\(name)")
    list.setInCart(entry, true)
    #expect(list.failure == nil)
  }

  // Clears the cart the list shows.
  func clearCart() async throws {
    try await showChanges()
    list.clearCart()
    #expect(list.failure == nil)
  }

  // Waits until the list shows what the phone holds.
  func showChanges() async throws {
    let held = try household.contents()
    await until { [list] in
      guard let shown = list.contents else { return false }
      return shown.store == held.store && shown.inCart == held.inCart
        && Set(shown.onList) == Set(held.onList)
    }
  }

  // Adds items the list lacks, then taps each into the cart, some seconds after the last.
  func shop(_ names: [String], apart seconds: TimeInterval) throws {
    try add(names.reversed())
    for name in names {
      time.advance(by: seconds)
      try tap(name)
    }
  }

  // Checks the names on the list, in order.
  func expect(
    _ names: [String],
    at sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    try await showChanges()
    #expect(list.names == names, sourceLocation: sourceLocation)
  }
}

extension ListModel {
  var names: [String] { contents?.onList.map(\.name) ?? [] }
}

// Runs `body` with Alex and Sam, whose phones hold the same two stores, a market and a bakery.
@MainActor
func withShoppers(
  _ body: @MainActor (Shopper, Shopper) async throws -> Void
) async throws {
  try await withAsyncTemporaryDirectory { directory in
    var phones: [TestPhone] = []
    for name in ["Alex", "Sam"] {
      let time = FakeTime()
      let database = try AppDatabase(directory: directory.appending(path: name))
      let household = Household(database: database, time: time.source)
      try household.setName(name)
      phones.append(TestPhone(household, time))
    }
    let alex = try Shopper(phones[0])
    let sam = try Shopper(phones[1])
    for (name, place) in [("Market", alex.market), ("Bakery", alex.bakery)] {
      let address = StoreAddress(
        text: "\(name) Street",
        latitude: place.latitude,
        longitude: place.longitude
      )
      try alex.household.addStore(
        StoreDraft(name: name, address: address, includesItemsWithoutStores: true)
      )
    }
    try sync(alex.phone, sam.phone)
    try await body(alex, sam)
    for shopper in [alex, sam] { shopper.finder.close() }
  }
}
