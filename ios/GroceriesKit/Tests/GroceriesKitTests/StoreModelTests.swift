import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import MapKit
import Synchronization
import Testing

@testable import GroceriesKit

// A place search the test fills, which records each query and finds the places whose names contain
// it, or fails.
final class FakePlaceSearch: PlaceSearch {
  struct Unavailable: Error, LocalizedError {
    var errorDescription: String? { "No connection." }
  }

  private let found: [Place]
  private let fails: Bool
  private let asked = Mutex<[String]>([])

  init(_ found: [Place] = [], fails: Bool = false) {
    self.found = found
    self.fails = fails
  }

  var queries: [String] { asked.withLock { $0 } }

  func places(matching query: String, around center: Coordinate?) async throws -> [Place] {
    asked.withLock { $0.append(query) }
    if fails { throw Unavailable() }
    return found.filter { $0.name.localizedStandardContains(query) }
  }
}

private let places = [
  Place(name: "Corner Market", address: cornerMarket),
  Place(
    name: "Valley Grocers",
    address: StoreAddress(text: "200 Valley Road, Springfield", latitude: 40.01, longitude: -100)
  ),
]

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct StoreModelTests {
  @Test func storesShowAtOnceByName() throws {
    try withHousehold { household, _ in
      try household.addStore("Valley Grocers")
      try household.addStore("Corner Market")
      let model = StoresModel(household: household, placeSearch: .fake())
      #expect(model.state == .loading)
      model.start()
      #expect(model.state.names == ["Corner Market", "Valley Grocers"])
    }
  }

  // A new store's form starts with its view including items with no store, and choosing an
  // address from the search fills the empty name from the place.
  @Test func aNewStoreTakesItsAddressAndNameFromTheSearch() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      try household.choose(.owner)
      let search = FakePlaceSearch(places)
      let stores = StoresModel(household: household, placeSearch: .fake(search))
      stores.addStore()
      let form = try #require(stores.newStore)
      #expect(form.isNew)
      #expect(form.includesItemsWithoutStores)
      #expect(!form.canSave)

      // With no name yet, the search waits for the person to type.
      form.chooseAddress()
      let picker = try #require(form.addressSearch)
      #expect(picker.state == .idle)
      #expect(!picker.canSearch)
      picker.query = "Market"
      picker.search()
      await end(of: picker.task)
      #expect(search.queries == ["Market"])
      #expect(picker.state == .found([FoundPlace(place: places[0])], searching: false))
      picker.choose(places[0])
      #expect(form.addressSearch == nil)
      #expect(form.name == "Corner Market")
      #expect(form.address == cornerMarket)
      form.includesItemsWithoutStores = false
      #expect(form.canSave)
      form.save()
      #expect(form.state == .done)
      let store = try household.store(named: "Corner Market")
      #expect(store.address == cornerMarket)
      #expect(!store.includesItemsWithoutStores)
    }
  }

  // A store with a name searches for it at once, and choosing a place keeps the name.
  @Test func theSearchStartsWithTheStoresName() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      try household.choose(.owner)
      let id = try household.addStore("Valley")
      let search = FakePlaceSearch(places)
      let form = StoreFormModel(household: household, placeSearch: .fake(search), storeID: id)
      #expect(!form.isNew)
      #expect(!form.canSave)
      form.chooseAddress()
      let picker = try #require(form.addressSearch)
      await end(of: picker.task)
      #expect(search.queries == ["Valley"])
      guard case .found(let found, searching: false) = picker.state else {
        Issue.record("Nothing was found: \(picker.state)")
        return
      }
      picker.choose(try #require(found.first).place)
      #expect(form.name == "Valley")
      #expect(form.address == places[1].address)
      #expect(form.canSave)
      form.save()
      #expect(try household.store(named: "Valley").address == places[1].address)
    }
  }

  @Test func aFailedSearchSaysWhy() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      try household.choose(.owner)
      let form = StoreFormModel(
        household: household,
        placeSearch: .fake(FakePlaceSearch(fails: true)),
        storeID: nil
      )
      form.name = "Corner Market"
      form.chooseAddress()
      let picker = try #require(form.addressSearch)
      await end(of: picker.task)
      #expect(picker.state == .idle)
      #expect(picker.failure == "Apple Maps couldn't search: No connection.")
      #expect(form.address == nil)
    }
  }

  @Test func anExistingStoreSavesOnlyAChangeAndRemovesItsAddress() throws {
    try withHousehold { household, _ in
      let id = try household.addStore(
        StoreDraft(name: "Corner Market", address: cornerMarket, includesItemsWithoutStores: true)
      )
      let form = StoreFormModel(household: household, placeSearch: .fake(), storeID: id)
      #expect(form.name == "Corner Market")
      #expect(form.address == cornerMarket)
      form.name = " Corner Market "
      #expect(!form.canSave)
      form.name = ""
      #expect(!form.canSave)
      form.name = "Corner Grocer"
      // The delete prompt still names the store the household has.
      #expect(form.savedName == "Corner Market")
      form.removeAddress()
      #expect(form.canSave)
      form.save()
      #expect(form.state == .done)
      let store = try household.store(named: "Corner Grocer")
      #expect(store.address == nil)
      #expect(store.includesItemsWithoutStores)
    }
  }

  @Test func deletingAStoreClosesItsForm() throws {
    try withHousehold { household, _ in
      let id = try household.addStore("Corner Market")
      let form = StoreFormModel(household: household, placeSearch: .fake(), storeID: id)
      form.delete()
      #expect(form.state == .done)
      #expect(try household.stores().isEmpty)
      #expect(
        StoreFormModel(household: household, placeSearch: .fake(), storeID: id).state
          == .missing
      )
    }
  }

  // An existing store's form lists the visits there, each with its day and time, and follows new ones
  // while it keeps what the person has changed. A new store's has none.
  @Test func aStoresFormShowsItsVisits() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let time = FakeTime()
      let household = try Household(database: AppDatabase(directory: directory), time: time.source)
      try household.choose(.owner)
      let new = StoreFormModel(household: household, placeSearch: .fake(), storeID: nil)
      new.start()
      #expect(new.visits == nil)

      let id = try household.addStore("Corner Market")
      let form = StoreFormModel(household: household, placeSearch: .fake(), storeID: id)
      #expect(form.visits == nil)
      form.start()
      #expect(form.visits == VisitHistory(visits: []))
      form.name = "Corner Grocer"
      let first = time.now.formatted(.dateTime.hour().minute())
      try household.recordSighting(Stay(store: id, time: milliseconds(time.now)))
      await until { form.visits?.visits.count == 1 }
      try time.wait(until: 9, on: 1)
      try household.recordSighting(Stay(store: id, time: milliseconds(time.now)))
      await until { form.visits?.visits.count == 2 }
      let second = time.now.formatted(.dateTime.hour().minute())
      #expect(form.visits?.visits.map(form.when) == ["Today, \(second)", "Yesterday, \(first)"])
      #expect(form.name == "Corner Grocer")
      #expect(form.canSave)
    }
  }

  // An opened visit is titled with its day, as of now, and the time of its arrival, and follows its
  // items until the store is deleted. Each item has the time it was checked off, with the day too when
  // that isn't the visit's.
  @Test func anOpenedVisitFollowsItsItems() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let time = FakeTime()
      let household = try Household(database: AppDatabase(directory: directory), time: time.source)
      try household.choose(.owner)
      let store = try household.addStore("Corner Market")
      try household.recordSighting(Stay(store: store, time: milliseconds(time.now)))
      let arrivedAt = time.now
      let arrival = arrivedAt.formatted(.dateTime.hour().minute())
      time.advance(by: 600)
      try household.add("Milk")
      let milk = RecordID.item(name: "Milk")
      try household.setInCart(milk, true, in: store)
      try household.clearCart([milk])
      let milkTime = time.now.formatted(.dateTime.hour().minute())
      let day = try #require(try household.visits(to: store).first).day
      let model = VisitModel(household: household, storeID: store, day: day)
      #expect(model.state == .loading)
      model.start()
      #expect(model.items == ["Milk, \(milkTime)"])
      #expect(model.title == "Today, \(arrival)")
      try time.wait(until: 9, on: 1)
      #expect(model.title == "Yesterday, \(arrival)")
      try household.add("Eggs")
      let eggs = RecordID.item(name: "Eggs")
      try household.setInCart(eggs, true, in: store)
      try household.clearCart([eggs])
      let eggsTime = time.now.formatted(.dateTime.hour().minute())
      await until { model.items == ["Milk, \(milkTime)", "Eggs, Today, \(eggsTime)"] }
      _ = try household.editItem(milk, name: "Oat Milk")
      await until { model.items == ["Oat Milk, \(milkTime)", "Eggs, Today, \(eggsTime)"] }
      // The other member's phone was there first, and syncs only now.
      let earlier = arrivedAt.addingTimeInterval(-300)
      try household.see(otherMember, in: store, at: earlier)
      await until {
        model.title == "Yesterday, \(earlier.formatted(.dateTime.hour().minute()))"
      }
      try household.deleteStore(store)
      await until { model.state == .missing }
      #expect(model.failure == nil)
    }
  }

  // Another phone deleted the store while its form was open.
  @Test func savingADeletedStoreSaysItIsMissing() throws {
    try withHousehold { household, _ in
      let id = try household.addStore("Corner Market")
      let form = StoreFormModel(household: household, placeSearch: .fake(), storeID: id)
      try household.deleteStore(id)
      form.name = "Corner Grocer"
      form.save()
      #expect(form.state == .missing)
      #expect(form.failure == nil)
    }
  }

  // The list follows the picked view, adds new items to its store, and says when the view leaves
  // out an item just added.
  @Test func theListShowsAndAddsInTheStoresView() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      try household.choose(.owner)
      let market = try household.addStore("Market", includesItemsWithoutStores: false)
      let bakery = try household.addStore("Bakery")
      try household.add("Bread", stores: [bakery])
      try household.setInCart(RecordID.item(name: "Bread"), true)
      try household.clearCart([RecordID.item(name: "Bread")])
      let model = ListModel(household: household)
      model.start()
      #expect(model.store == nil)
      let marketStore = try household.store(named: "Market")
      model.show(marketStore)
      // The list shows the view once the observation delivers it.
      await until { model.store?.id == market }
      model.draft = "Milk"
      model.add()
      #expect(model.notice == nil)
      #expect(try household.record(.item, RecordID.item(name: "Milk"))?.ids(.stores) == [market])
      #expect(try household.shown().onList == ["Milk"])

      model.draft = "bread"
      model.add()
      #expect(model.notice == .outsideView("Bread", store: "Market", .added))
      #expect(try household.shown().onList == ["Milk"])
      // Adding it again says so too, since the view doesn't show it, unlike an item it shows.
      model.draft = "Bread"
      model.add()
      #expect(model.notice == .outsideView("Bread", store: "Market", .already))
      model.draft = "milk"
      model.add()
      #expect(model.notice == .alreadyOnList("Milk"))
      model.show(nil)
      #expect(model.notice == nil)
      await until { model.store == nil }
      #expect(try household.shown().onList == ["Bread"])
    }
  }

  // On the Main List, adding an item that only some stores' lists show, or moving one back from the
  // cart, names those lists. An item that the Main List shows needs no such note.
  @Test func theMainListSaysWhichStoresListsAnItemWentOn() throws {
    try withHousehold { household, _ in
      let grocers = try household.addStore("Valley Grocers")
      let bakery = try household.addStore("Hilltop Bakery", includesItemsWithoutStores: false)
      let market = try household.addStore("Corner Market", includesItemsWithoutStores: false)
      let old = try household.addStore("Old Market", includesItemsWithoutStores: false)
      let items: [(name: String, stores: Set<UUID>)] = [
        ("Cat food", [market, old]), ("Rolls", [bakery, market]), ("Milk", [grocers, market]),
        ("Salt", []), ("Jam", [old]),
      ]
      for (name, stores) in items {
        try household.add(name, stores: stores)
        try household.removeEntry(RecordID.item(name: name))
      }
      try household.deleteStore(old)
      let model = ListModel(household: household)
      model.start()
      let notes: [(name: String, added: String?, already: String, back: String?)] = [
        (
          "cat food", "Cat food was added to the Corner Market list.",
          "Cat food is already on the Corner Market list.",
          "Cat food is back on the Corner Market list."
        ),
        (
          "Rolls", "Rolls was added to the Corner Market and Hilltop Bakery lists.",
          "Rolls is already on the Corner Market and Hilltop Bakery lists.",
          "Rolls is back on the Corner Market and Hilltop Bakery lists."
        ),
        ("Milk", nil, "Milk is already on the list.", nil),
        ("Salt", nil, "Salt is already on the list.", nil),
        ("Jam", nil, "Jam is already on the list.", nil),
      ]
      for (name, added, already, back) in notes {
        for note in [added, already] {
          model.draft = name
          model.add()
          #expect(model.notice?.text == note)
        }
        model.show(nil)
        #expect(model.notice == nil)
        let id = RecordID.item(name: name)
        try household.setInCart(id, true)
        let entry = try #require(try household.contents().inCart.first { $0.id == id })
        model.setInCart(entry, false)
        #expect(model.notice?.text == back)
      }

      // So does adding a new item with its stores picked.
      model.draft = "Bagels"
      model.openDetails()
      let details = try #require(model.details)
      details.stores = [bakery]
      details.add()
      #expect(model.notice?.text == "Bagels was added to the Hilltop Bakery list.")
      #expect(model.failure == nil)
    }
  }

  // An entry joins the Main List or leaves it as soon as its item's stores change, or a store's
  // setting does, and a note that it went on another list goes once the Main List shows it.
  @Test func anEntryJoinsAndLeavesTheMainListAtOnce() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      let bread = RecordID.item(name: "Bread")
      try alex.add(["Apples", "Bread", "Milk"])
      _ = try alex.household.editItem(bread, stores: [bakery])
      try await alex.expect(["Apples", "Bread", "Milk"])
      try alex.drag("Bread", before: "Apples")
      try await alex.expect(["Bread", "Apples", "Milk"])
      try alex.household.setIncludesItemsWithoutStores(bakery, false)
      try await alex.expect(["Apples", "Milk"])
      alex.list.draft = "Bread"
      alex.list.add()
      let note = ListModel.Notice.onStoreLists("Bread", stores: ["Bakery"], .already)
      #expect(alex.list.notice == note)
      // A change that leaves it off the Main List keeps the note.
      try alex.add(["Salt"])
      try await alex.expect(["Apples", "Milk", "Salt"])
      #expect(alex.list.notice == note)
      // It comes back to where it was dragged.
      try alex.household.setIncludesItemsWithoutStores(bakery, true)
      try await alex.expect(["Bread", "Apples", "Milk", "Salt"])
      #expect(alex.list.notice == nil)

      try alex.household.setIncludesItemsWithoutStores(bakery, false)
      try await alex.expect(["Apples", "Milk", "Salt"])
      _ = try alex.household.editItem(bread, stores: [bakery, market])
      try await alex.expect(["Bread", "Apples", "Milk", "Salt"])
      _ = try alex.household.editItem(bread, stores: [bakery])
      try await alex.expect(["Apples", "Milk", "Salt"])
      _ = try alex.household.editItem(bread, stores: [])
      try await alex.expect(["Bread", "Apples", "Milk", "Salt"])
      #expect(alex.list.failure == nil)
    }
  }

  @Test func aSuggestionAddedInAStoresViewKeepsItsStores() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery", includesItemsWithoutStores: false)
      try household.add("Bread", stores: [bakery])
      try household.setInCart(RecordID.item(name: "Bread"), true)
      try household.clearCart([RecordID.item(name: "Bread")])
      try household.showStore(market)
      let model = ListModel(household: household)
      model.start()
      model.draft = "bre"
      let suggestion = try #require(model.suggestions.first)
      model.add(suggestion)
      #expect(model.notice == .outsideView("Bread", store: "Market", .added))
      #expect(try household.record(.item, RecordID.item(name: "Bread"))?.ids(.stores) == [bakery])
    }
  }

  // The notice that the view leaves an item out goes once that stops being true, as when the
  // person marks the item with the store or its entry moves to the cart.
  @Test func theOutsideViewNoticeGoesOnceItIsNoLongerTrue() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      try household.choose(.owner)
      let market = try household.addStore("Market", includesItemsWithoutStores: false)
      let bakery = try household.addStore("Bakery")
      try household.add("Bread", stores: [bakery])
      try household.add("Rolls", stores: [bakery])
      try household.showStore(market)
      let model = ListModel(household: household)
      model.start()
      model.draft = "Bread"
      model.add()
      #expect(model.notice == .outsideView("Bread", store: "Market", .already))
      // A change that leaves the item outside the view keeps the notice.
      try household.add("Milk", viewing: market)
      await until { model.contents?.onList.map(\.name) == ["Milk"] }
      #expect(model.notice == .outsideView("Bread", store: "Market", .already))
      let details = ItemDetailsModel(household: household, itemID: RecordID.item(name: "Bread"))
      details.stores.insert(market)
      details.save()
      await until { model.contents?.onList.count == 2 }
      #expect(model.notice == nil)

      model.draft = "Rolls"
      model.add()
      #expect(model.notice == .outsideView("Rolls", store: "Market", .already))
      try household.setInCart(RecordID.item(name: "Rolls"), true)
      await until {
        model.contents?.remembered.first { $0.name == "Rolls" }?.placement == .inCart
      }
      #expect(model.notice == nil)
    }
  }

  // The details form starts a new item with the viewed store and a remembered one with its own,
  // follows the name until the person changes the stores, and adds what it shows.
  @Test func detailsShowTheStoresTheyAdd() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      try household.add("Bread", stores: [bakery])
      try household.showStore(market)
      let model = ListModel(household: household)
      model.start()
      model.draft = "Milk"
      model.openDetails()
      let details = try #require(model.details)
      #expect(details.allStores.map(\.name) == ["Bakery", "Market"])
      #expect(details.stores == [market])
      details.name = "Bread"
      #expect(details.stores == [bakery])
      details.name = "Eggs"
      #expect(details.stores == [market])
      details.stores = [market, bakery]
      details.name = "Butter"
      #expect(details.stores == [market, bakery])
      details.add()
      let butter = try #require(try household.record(.item, RecordID.item(name: "Butter")))
      #expect(Set(butter.ids(.stores)) == [market, bakery])
      #expect(butter.fields[.stores]?.clock.time ?? 0 > 0)

      // Left as the form showed it, a new item's store is the view's guess.
      model.draft = "Eggs"
      model.openDetails()
      try #require(model.details).add()
      let eggs = try #require(try household.record(.item, RecordID.item(name: "Eggs")))
      #expect(eggs.fields[.stores]?.clock == .zero(phone: try household.phone()))
    }
  }

  @Test func itemDetailsEditTheItemsStores() throws {
    try withHousehold { household, _ in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk", stores: [market])
      let details = ItemDetailsModel(household: household, itemID: milk)
      #expect(details.allStores.map(\.name) == ["Bakery", "Market"])
      #expect(details.stores == [market])
      details.stores = [bakery]
      details.name = "milk"
      // The forget prompt still names the item the household has.
      #expect(details.savedName == "Milk")
      details.save()
      #expect(details.state == .done)
      #expect(try household.record(.item, milk)?.ids(.stores) == [bakery])
    }
  }

  // Saving other details leaves the stores alone, so another phone's change to them stays.
  @Test func itemDetailsLeaveUnchangedStoresAlone() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market")
      let bakery = try household.addStore("Bakery")
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk", stores: [market])
      let details = ItemDetailsModel(household: household, itemID: milk)
      let clock = SyncClock(time: milliseconds(time.now), counter: 9, phone: otherMember)
      try household.receive(record(.item, milk, clock, [.stores: .ids([bakery])]))
      details.note = "2%"
      details.save()
      #expect(try household.record(.item, milk)?.ids(.stores) == [bakery])
    }
  }

  // Saving the stores alone leaves the name and note alone too, so another phone's change to them,
  // made while the details were open, stays, and a rename carries that note along.
  @Test func itemDetailsLeaveAnUnchangedNameAndNoteAlone() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market")
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      let details = ItemDetailsModel(household: household, itemID: milk)
      let renaming = ItemDetailsModel(household: household, itemID: milk)
      let clock = SyncClock(time: milliseconds(time.now), counter: 9, phone: otherMember)
      try household.receive(
        record(.item, milk, clock, [.name: .string("MILK"), .note: .string("2%")])
      )
      details.stores = [market]
      details.save()
      #expect(details.state == .done)
      let item = try #require(try household.record(.item, milk))
      #expect(item.string(.name) == "MILK")
      #expect(item.string(.note) == "2%")
      #expect(item.ids(.stores) == [market])

      renaming.name = "Oat Milk"
      renaming.save()
      let oat = try #require(try household.record(.item, RecordID.item(name: "Oat Milk")))
      #expect(oat.string(.note) == "2%")
      #expect(oat.ids(.stores) == [market])
    }
  }
}

extension ListModel {
  var contents: ListContents? {
    guard case .shown(let contents) = state else { return nil }
    return contents
  }
}

extension StoresModel.State {
  var names: [String] {
    guard case .shown(let stores) = self else { return [] }
    return stores.map(\.name)
  }
}

struct PlaceSearchTests {
  // Apple Maps takes an area as a hint unless it is required, and then searches for a kind of store
  // miss the nearest ones.
  @Test func mapsHasToSearchTheAreaAroundACenter() {
    let center = Coordinate(latitude: 40, longitude: -100)
    let around = MapsPlaceSearch.request(matching: "grocery store", around: center)
    #expect(around.regionPriority == .required)
    #expect(abs(around.region.center.latitude - 40) < 0.001)
    #expect(abs(around.region.center.longitude + 100) < 0.001)
    #expect(abs(around.region.span.latitudeDelta * 111 - 20) < 0.5)
    let anywhere = MapsPlaceSearch.request(matching: "grocery store", around: nil)
    #expect(anywhere.regionPriority == .default)
    #expect(anywhere.naturalLanguageQuery == "grocery store")
  }

  @Test func samplePlacesMatchANameOrAddress() async throws {
    let search = SamplePlaceSearch()
    #expect(
      try await search.places(matching: " market", around: nil).map(\.name) == ["Corner Market"]
    )
    #expect(try await search.places(matching: "Springfield", around: nil).count == 2)
    #expect(try await search.places(matching: "Nowhere", around: nil).isEmpty)
  }

  @Test func devSearchesSamplePlacesAroundASampleLocationWhenAsked() {
    let environment = ["GROCERIES_SAMPLE_PLACES": "1"]
    let sample = TestLaunch(environment: environment, variant: .dev).placeSearch
    #expect(sample.maps is SamplePlaceSearch)
    #expect(sample.location is SampleLocation)
    for launch in [
      TestLaunch(environment: [:], variant: .dev),
      TestLaunch(environment: environment, variant: .release),
    ] {
      #expect(launch.placeSearch.maps is MapsPlaceSearch)
      #expect(launch.placeSearch.location is SystemLocation)
    }
  }
}

extension VisitModel {
  // The items shown, each with when it was checked off, or nil while there are none to show.
  fileprivate var items: [String]? {
    guard case .shown(let visit) = state else { return nil }
    return visit.items.map { "\($0.name), \(when($0, in: visit))" }
  }
}
