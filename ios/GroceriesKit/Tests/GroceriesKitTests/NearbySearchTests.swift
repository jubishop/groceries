import Foundation
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

private let home = Coordinate(latitude: 40, longitude: -100)

// A place some kilometers north of home.
private func place(_ name: String, north kilometers: Double, address: String? = nil) -> Place {
  let point = north(kilometers)
  return Place(
    name: name,
    address: StoreAddress(
      text: address ?? street(kilometers),
      latitude: point.latitude,
      longitude: point.longitude
    )
  )
}

private func street(_ kilometers: Double) -> String {
  "\(kilometers) North Street"
}

private func north(_ kilometers: Double) -> Coordinate {
  Coordinate(latitude: home.latitude + kilometers / 111, longitude: home.longitude)
}

// The address search's behavior around the person, through the model its screen shows.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NearbySearchTests {
  // The area's places and the wider search's merge into one list, nearest first, with each
  // place once, even when Apple Maps lists it twice a few meters apart.
  @Test func placesFromBothSearchesShowOnceNearestFirst() async {
    let maps = ScriptedPlaceSearch { search in
      if search.center == nil {
        [
          place("Market", north: 20), place("Market", north: 9),
          place("Market", north: 9.01, address: street(9)),
          place("Market", north: 2),
        ]
      } else {
        [place("Market", north: 2), place("Market", north: 1)]
      }
    }
    let picker = await search("market", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.address.text) == [1, 2, 9, 20].map(street))
    #expect(picker.shown.map { ($0.distance ?? 0) / 1000 }.map { $0.rounded() } == [1, 2, 9, 20])
    #expect(
      Set(maps.searches) == [
        .init(query: "market", center: nil), .init(query: "market", center: home),
      ]
    )
    #expect(maps.searches.count == 2)
  }

  // Most of what "PCC" finds is named for the whole chain, so searching for that name finds the
  // stores the short one misses.
  @Test func aNameTheResultsShareIsSearchedToo() async {
    let maps = ScriptedPlaceSearch { search in
      switch (search.query, search.center) {
      case ("PCC", nil):
        [
          place("PCC Community Markets", north: 9), place("PCC Community Markets", north: 8),
          place("Pacific Cable", north: 7),
        ]
      case ("PCC Community Markets", nil):
        [place("PCC Community Markets", north: 9), place("PCC Community Markets", north: 1)]
      default: []
      }
    }
    let picker = await search("PCC", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.address.text) == [1, 8, 9, 7].map(street))
    #expect(maps.searches.count == 3)
  }

  // A name can be typed in part, or without its spaces.
  @Test(arguments: [("community markets", "PCC Community Markets"), ("wholefoods", "Whole Foods")])
  func aPartOfASharedNameSearchesAllOfIt(typed: String, name: String) async {
    let maps = ScriptedPlaceSearch { _ in [place(name, north: 9), place(name, north: 8)] }
    _ = await search(typed, maps, FakeLocation(.declined))
    #expect(
      Set(maps.searches) == [.init(query: typed, center: nil), .init(query: name, center: nil)]
    )
  }

  // A city typed after a chain's name says which of its stores to find. Searching for the name
  // alone would bury them under nearer ones.
  @Test func aNameTypedWithACityFindsTheStoresThereFirst() async {
    let inCity = ["1 Main Street, Springfield", "2 Main Street, Springfield"]
    let maps = ScriptedPlaceSearch { search in
      switch (search.query, search.center) {
      case ("Market Springfield", nil):
        [
          place("Market", north: 30, address: inCity[0]),
          place("Market", north: 31, address: inCity[1]),
        ]
      case ("Market Springfield", _): [place("Market", north: 1)]
      default: [place("Market", north: 2)]
      }
    }
    let picker = await search("Market Springfield", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.address.text) == inCity + [street(1)])
    #expect(maps.searches.count == 2)
  }

  @Test(arguments: [
    // The person typed the name already.
    ["Market", "Market", "Bakery"],
    // Only one place has the name, or no more than half do.
    ["Corner Market"],
    ["Corner Market", "Corner Market", "Bakery", "Valley Grocers"],
  ])
  func aNameFewResultsShareIsNotSearched(names: [String]) async {
    let maps = ScriptedPlaceSearch { _ in
      names.enumerated().map { index, name in place(name, north: Double(index)) }
    }
    let picker = await search(" market", maps, FakeLocation(.declined))
    #expect(maps.searches == [.init(query: "market", center: nil)])
    // Without a center, the places stay as Apple Maps ranks them.
    #expect(picker.shown.map(\.place.name) == names)
  }

  // Apple Maps can offer another chain's store next door, which comes after the ones asked for,
  // however the person spaces the name, and without its accents.
  @Test(arguments: [
    ("trader joes", "Trader Joe\u{2019}s"), ("wholefoods", "Whole Foods"),
    ("cafe", "Corner Caf\u{E9}"),
  ])
  func aPlaceThatIsNotWhatWasTypedComesLast(typed: String, name: String) async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil ? [] : [place("QFC", north: 0.1), place(name, north: 3)]
    }
    let picker = await search(typed, maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.name) == [name, "QFC"])
  }

  // No name or address has some of what a person types, such as a neighborhood. The rest of it
  // still says which places they mean.
  @Test func placesWithMoreOfWhatWasTypedComeFirst() async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil
        ? [place("Market", north: 2), place("Market", north: 3, address: "1 Broadway")]
        : [place("QFC", north: 0.1)]
    }
    let picker = await search("market on broadway", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.address.text) == ["1 Broadway", street(2), street(0.1)])
  }

  // A word typed in part still matches a name, but in an address only the whole word counts: a
  // store on Westlake Avenue is not in West Seattle.
  @Test func aTypedWordDoesNotMatchTheStartOfAnAddressWord() async {
    let maps = ScriptedPlaceSearch { _ in
      [
        place("Market", north: 1, address: "1 Fauntleroy Way, Seattle"),
        place("Market", north: 7, address: "1 Westlake Ave, Seattle"),
      ]
    }
    let picker = await search("mark west seattle", maps, FakeLocation(.allowed, at: home))
    #expect(
      picker.shown.map(\.place.address.text)
        == ["1 Fauntleroy Way, Seattle", "1 Westlake Ave, Seattle"]
    )
  }

  // No address has a neighborhood's name, so only Apple Maps' order says which of a chain's stores
  // are in it, whichever search finishes first. The stores it didn't list come after, nearest
  // first.
  @Test(arguments: ["Market Riverside", "Riverside Market"], [true, false])
  func aNameTypedWithANeighborhoodKeepsAppleMapsOrder(typed: String, slowArea: Bool) async {
    let gate = Gate()
    let maps = ScriptedPlaceSearch { search in
      let inArea = search.center != nil
      if inArea == slowArea { await gate.wait() }
      return (inArea ? [8, 3, 1] : [11, 8, 14]).map { place("Market", north: $0) }
    }
    let picker = model(typed, maps, FakeLocation(.allowed, at: home))
    picker.search()
    await until { !picker.shown.isEmpty }
    await gate.open()
    await picker.task?.value
    #expect(picker.shown.map(\.place.address.text) == [11, 8, 14, 1, 3].map(street))
  }

  // A shopping center can have more of the words typed than the store in it.
  @Test func aPlaceNamedForTheNeighborhoodComesAfterTheStoreThere() async {
    let maps = ScriptedPlaceSearch { _ in
      [
        place("Market", north: 13),
        place("Riverside Village", north: 12, address: "1 Riverside Village Street"),
      ]
    }
    let picker = await search("Market Riverside Village", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.name) == ["Market", "Riverside Village"])
  }

  // No address has these words either, but they don't say where.
  @Test(arguments: [
    "Market near me", "nearest Market", "the Market", "Market grocery store",
    "closest Market to me", "Market close by", "Market around here", "Market stores",
  ])
  func aNameTypedWithWordsThatAreNoAreaListsTheNearestFirst(typed: String) async {
    let maps = ScriptedPlaceSearch { search in
      (search.center == nil ? [8, 11, 1] : [1, 3]).map { place("Market", north: $0) }
    }
    let picker = await search(typed, maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.address.text) == [1, 3, 8, 11].map(street))
  }

  // Addresses shorten "Avenue", so typing it in full doesn't name an area that no address has.
  @Test func aNameTypedWithAStreetInFullListsTheNearestOnItFirst() async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil
        ? [
          place("Market", north: 8, address: "8 Lake Ave"),
          place("Market", north: 2, address: "2 Lake Ave"),
        ]
        : [place("Market", north: 1)]
    }
    let picker = await search("Market Lake Avenue", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.address.text) == ["2 Lake Ave", "8 Lake Ave", street(1)])
  }

  // Some of the places a kind of store finds are named for it, which makes them no better.
  @Test(arguments: [
    ("grocery store", ["Valley Grocery", "QFC", "Safeway", "Corner Store"]),
    ("bakery", ["Valley Bakery", "Hill Bakery", "Sweet Cakes"]),
  ])
  func aKindOfStoreListsTheNearestFirstWhateverTheirNames(
    typed: String,
    names: [String]
  ) async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil
        ? names.enumerated().map { index, name in place(name, north: Double(9 - index)) }
        : [place(names[0], north: 5), place("Whole Foods", north: 0.4), place("PCC", north: 0.1)]
    }
    let picker = await search(typed, maps, FakeLocation(.allowed, at: home))
    let distances = picker.shown.compactMap(\.distance)
    #expect(picker.shown.prefix(2).map(\.place.name) == ["PCC", "Whole Foods"])
    #expect(distances.count == names.count + 3 && distances == distances.sorted())
  }

  // An address can say where a kind of store is, unless the word is only one for the kind, as it
  // is on Market Street.
  @Test func aKindOfStoreTypedWithACityListsThoseThereFirst() async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil
        ? [
          place("Hill Farmers Market", north: 32, address: "1 Main Street, Springfield"),
          place("Lake Market", north: 31, address: "2 Main Street, Springfield"),
          place("Produce Stand", north: 30, address: "3 Main Street, Springfield"),
        ]
        : [
          place("Valley Farmers Market", north: 1),
          place("QFC", north: 2, address: "4 Market Street"),
        ]
    }
    let picker = await search("farmers market springfield", maps, FakeLocation(.allowed, at: home))
    #expect(
      picker.shown.map(\.place.name)
        == ["Produce Stand", "Lake Market", "Hill Farmers Market", "Valley Farmers Market", "QFC"]
    )
  }

  // The stores of some chains each add to its name, so no single name is common.
  @Test func aNameEachStoreAddsToStillComesFirst() async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil
        ? [place("Hilltop Red Apple", north: 5), place("Lake Red Apple Market", north: 9)]
          + [place("North Red Apple", north: 7), place("Red Apple", north: 8)]
        : [place("Hardware", north: 0.1)]
    }
    let picker = await search("red apple", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place.address.text) == [5, 7, 8, 9, 0.1].map(street))
  }

  // The search works around the household's stores while the person answers, and then around them.
  @Test func aLatePermissionSearchesAgainAroundThePerson() async {
    let maps = ScriptedPlaceSearch { search in
      switch search.center {
      case nil: [place("Market", north: 5), place("Market", north: 1)]
      case home: [place("Market", north: 0.5)]
      default: [place("Market", north: 6)]
      }
    }
    let answer = Gate()
    let location = FakeLocation(.notAsked, answer: .allowed, after: answer, at: home)
    let picker = model("market", maps, location, stores: [north(6)])
    picker.search()
    await until { picker.shown.count == 3 }
    #expect(
      picker.shown == [6, 5, 1].map { FoundPlace(place: place("Market", north: $0)) }
    )
    #expect(picker.isSearching)
    await answer.open()
    await picker.task?.value
    #expect(picker.shown.map(\.place.address.text) == [0.5, 1, 5, 6].map(street))
    #expect(picker.shown.allSatisfy { $0.distance != nil })
    #expect(!picker.isSearching)
    // Only the search around the person is new.
    #expect(
      Set(maps.searches.map(\.center)) == [nil, north(6), home] && maps.searches.count == 3
    )
  }

  // Declining leaves the search around the household's stores, with no distances, since the app
  // can't tell how far the person is, and the app never asks again.
  @Test func aDeclinedPermissionSearchesAroundTheStoresAndIsNotAskedAgain() async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil
        ? [place("Market", north: 9), place("Market", north: 2)] : [place("Market", north: 1)]
    }
    let location = FakeLocation(.notAsked, answer: .declined, at: home)
    for _ in 1...2 {
      let picker = model("market", maps, location, stores: [home])
      await picker.askForLocation()
      picker.search()
      await picker.task?.value
      #expect(picker.shown == [1, 2, 9].map { FoundPlace(place: place("Market", north: $0)) })
    }
    #expect(location.questions == 1)
  }

  // The question comes as the screen opens, even before there is anything to search for.
  @Test func openingTheSearchAsksForTheLocationOnce() async {
    let location = FakeLocation(.notAsked, answer: .allowed, at: home)
    let maps = ScriptedPlaceSearch { _ in [] }
    let picker = model("", maps, location)
    await picker.askForLocation()
    #expect(picker.state == .idle)
    #expect(location.questions == 1)
    picker.query = "market"
    picker.search()
    await picker.task?.value
    #expect(location.questions == 1)
    #expect(picker.state == .found([], searching: false))
    #expect(maps.searches.contains(.init(query: "market", center: home)))
  }

  // A phone that can't tell where it is, or takes too long, searches around the stores.
  @Test(arguments: [FakeLocation.Fix.unavailable, .never])
  func aMissingLocationFallsBackToTheStores(fix: FakeLocation.Fix) async {
    let maps = ScriptedPlaceSearch { search in
      search.center == nil ? [place("Market", north: 9)] : [place("Market", north: 1)]
    }
    let location = FakeLocation(.allowed, fix: fix)
    let picker = model("market", maps, location, stores: [home], timeLimit: .milliseconds(20))
    picker.search()
    await picker.task?.value
    #expect(picker.shown == [1, 9].map { FoundPlace(place: place("Market", north: $0)) })
    #expect(Set(maps.searches.map(\.center)) == [nil, home])
  }

  // The search centers on the store in the middle of the others, not one far away.
  @Test func theStoresCenterIgnoresOneFarAway() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      try household.setName("Alex")
      let addresses = [
        ("Bakery", north(1)), ("Cabin", north(900)), ("Market", north(2)), ("Pharmacy", north(4)),
      ]
      for (name, point) in addresses {
        let address = StoreAddress(
          text: name,
          latitude: point.latitude,
          longitude: point.longitude
        )
        try household.addStore(
          StoreDraft(name: name, address: address, includesItemsWithoutStores: true)
        )
      }
      // An address that came without coordinates counts for nothing.
      try household.addStore(
        StoreDraft(
          name: "Deli",
          address: StoreAddress(text: "Deli", latitude: nil, longitude: nil),
          includesItemsWithoutStores: true
        )
      )
      let maps = ScriptedPlaceSearch { _ in [] }
      let form = StoreFormModel(
        household: household,
        placeSearch: .fake(maps),
        storeID: nil
      )
      form.name = "Grocer"
      form.chooseAddress()
      await form.addressSearch?.task?.value
      #expect(Set(maps.searches.map(\.center)) == [nil, north(2)])
    }
  }

  // Each search's places show as soon as it finishes, whichever is slow.
  @Test(arguments: [true, false])
  func aSlowSearchHoldsUpNoOther(slowArea: Bool) async {
    let gate = Gate()
    let maps = ScriptedPlaceSearch { search in
      let inArea = search.center != nil
      if inArea == slowArea { await gate.wait() }
      return [place("Market", north: inArea ? 1 : 2)]
    }
    let picker = model("market", maps, FakeLocation(.allowed, at: home))
    picker.search()
    #expect(picker.state == .searching)
    await until { !picker.shown.isEmpty && (slowArea || picker.shown[0].distance != nil) }
    #expect(picker.shown.map(\.place) == [place("Market", north: slowArea ? 2 : 1)])
    #expect(picker.isSearching)
    await gate.open()
    await picker.task?.value
    #expect(picker.shown.map(\.place) == [1, 2].map { place("Market", north: $0) })
    #expect(!picker.isSearching)
  }

  // A failed search hides nothing the other found.
  @Test(arguments: [true, false])
  func aFailedSearchHidesNoOther(failedArea: Bool) async {
    let maps = ScriptedPlaceSearch { search in
      if (search.center != nil) == failedArea { throw FakePlaceSearch.Unavailable() }
      return [place("Market", north: 1)]
    }
    let picker = await search("market", maps, FakeLocation(.allowed, at: home))
    #expect(picker.shown.map(\.place) == [place("Market", north: 1)])
    #expect(!picker.isSearching)
    #expect(picker.failure == nil)
  }

  // Finding nothing in the area doesn't mean there is nothing, when the wider search failed.
  @Test func aFailedSearchSaysSoWhenNothingWasFound() async {
    let maps = ScriptedPlaceSearch { search in
      if search.center == nil { throw FakePlaceSearch.Unavailable() }
      return []
    }
    let picker = await search("market", maps, FakeLocation(.allowed, at: home))
    #expect(picker.state == .idle)
    #expect(picker.failure == "Apple Maps couldn't search: No connection.")
  }

  // A new search drops what the one it replaces still finds.
  @Test func aNewSearchReplacesTheOneUnderWay() async {
    let gate = Gate()
    let maps = ScriptedPlaceSearch { search in
      if search.query == "market" { await gate.wait() }
      return [place(search.query, north: 1)]
    }
    let picker = model("market", maps, FakeLocation(.declined))
    picker.search()
    let first = picker.task
    picker.query = "bakery"
    picker.search()
    await picker.task?.value
    await gate.open()
    await first?.value
    #expect(picker.shown.map(\.place.name) == ["bakery"])
  }

  private func model(
    _ query: String,
    _ maps: ScriptedPlaceSearch,
    _ location: FakeLocation,
    stores: [Coordinate] = [],
    timeLimit: Duration = .seconds(60)
  ) -> PlaceSearchModel {
    PlaceSearchModel(
      search: NearbySearch(maps: maps, location: location, locationTimeLimit: timeLimit),
      stores: stores,
      query: query,
      onChoose: { _ in }
    )
  }

  // Runs a whole search, with no stores to center on.
  private func search(
    _ query: String,
    _ maps: ScriptedPlaceSearch,
    _ location: FakeLocation
  ) async -> PlaceSearchModel {
    let picker = model(query, maps, location)
    picker.search()
    await picker.task?.value
    return picker
  }
}

extension PlaceSearchModel {
  fileprivate var shown: [FoundPlace] {
    guard case .found(let places, _) = state else { return [] }
    return places
  }

  fileprivate var isSearching: Bool {
    switch state {
    case .searching: true
    case .found(_, let searching): searching
    case .idle: false
    }
  }
}

extension NearbySearch {
  // A search of made-up places by a phone that doesn't give its location.
  static func fake(_ maps: any PlaceSearch = FakePlaceSearch()) -> NearbySearch {
    NearbySearch(maps: maps, location: FakeLocation(.declined))
  }
}

// A place search the test answers, which records what was asked.
final class ScriptedPlaceSearch: PlaceSearch {
  struct Search: Hashable {
    let query: String
    let center: Coordinate?
  }

  private let answer: @Sendable (Search) async throws -> [Place]
  private let asked = Mutex<[Search]>([])

  init(_ answer: @escaping @Sendable (Search) async throws -> [Place]) {
    self.answer = answer
  }

  var searches: [Search] { asked.withLock { $0 } }

  func places(matching query: String, around center: Coordinate?) async throws -> [Place] {
    let search = Search(query: query, center: center)
    asked.withLock { $0.append(search) }
    return try await answer(search)
  }
}

// A phone's location the test sets, which counts how often the person was asked for it.
final class FakeLocation: PhoneLocation {
  enum Fix: Sendable {
    case at(Coordinate)
    case unavailable
    // The phone keeps looking until the app gives up.
    case never
  }

  struct Unavailable: Error {}

  private struct State {
    var permission: LocationPermission
    var questions = 0
  }

  private let state: Mutex<State>
  private let answer: LocationPermission
  private let answered: Gate?
  private let fix: Fix

  init(
    _ permission: LocationPermission,
    answer: LocationPermission = .declined,
    after answered: Gate? = nil,
    fix: Fix = .unavailable
  ) {
    state = Mutex(State(permission: permission))
    self.answer = answer
    self.answered = answered
    self.fix = fix
  }

  convenience init(
    _ permission: LocationPermission,
    answer: LocationPermission = .declined,
    after answered: Gate? = nil,
    at coordinate: Coordinate
  ) {
    self.init(permission, answer: answer, after: answered, fix: .at(coordinate))
  }

  var questions: Int { state.withLock { $0.questions } }

  func permission() async -> LocationPermission {
    state.withLock { $0.permission }
  }

  func requestPermission() async -> LocationPermission {
    let asks = state.withLock { state in
      guard state.permission == .notAsked else { return false }
      state.questions += 1
      return true
    }
    if asks {
      await answered?.wait()
      state.withLock { $0.permission = answer }
    }
    return await permission()
  }

  func coordinate() async throws -> Coordinate {
    guard await permission() == .allowed else { throw Unavailable() }
    switch fix {
    case .at(let coordinate): return coordinate
    case .unavailable: throw Unavailable()
    case .never:
      try await Task.sleep(for: .seconds(3600))
      throw Unavailable()
    }
  }
}

// Holds whoever waits on it until the test opens it.
actor Gate {
  private var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    isOpen = true
    for continuation in waiting { continuation.resume() }
    waiting = []
  }
}
