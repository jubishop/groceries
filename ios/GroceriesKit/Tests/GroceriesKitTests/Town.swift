import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Observation
import Testing

@testable import GroceriesKit

let townMarket = Coordinate(latitude: 40, longitude: -100)
let townHome = townPlace(north: 5000)

// A place some meters north of the market.
func townPlace(north meters: Double) -> Coordinate {
  Coordinate(
    latitude: townMarket.latitude + meters / 111_195,
    longitude: townMarket.longitude
  )
}

// A phone the test carries around, whose person answers the location question as it says. It counts
// how often the person was asked, and how often the app looked for the phone.
@MainActor
@Observable
final class CarriedPhone: nonisolated PhoneLocation {
  enum Place {
    case at(Coordinate, error: Double = 5)
    // The phone can't tell.
    case lost
    // The phone keeps looking until the app gives up.
    case searching

    // What the finder waits for once it has looked for a phone here.
    var wait: Duration {
      if case .searching = self { StoreFinder.timeLimit } else { StoreFinder.interval }
    }
  }

  private struct Lost: Error {}

  var place: Place
  var permission: LocationPermission
  private(set) var questions = 0
  private(set) var answers = 0
  private(set) var looks = 0
  private let answer: LocationPermission

  init(
    _ place: Place = .at(townHome),
    permission: LocationPermission = .allowed,
    answer: LocationPermission = .declined
  ) {
    self.place = place
    self.permission = permission
    self.answer = answer
  }

  @MainActor func requestPermission() async {
    if permission == .notAsked {
      questions += 1
      permission = answer
    }
    answers += 1
  }

  @MainActor func coordinate() async throws -> Coordinate {
    Issue.record("Finding a store needs the precise location")
    throw Lost()
  }

  @MainActor func preciseFix() async throws -> PhoneFix {
    looks += 1
    switch place {
    case .at(let coordinate, let error): return PhoneFix(coordinate: coordinate, error: error)
    case .lost: throw Lost()
    case .searching:
      try await Task.sleep(for: .seconds(3600))
      throw Lost()
    }
  }
}

// A model's waits, which end only when the test says or their task is cancelled.
@MainActor
@Observable
final class Waits {
  private struct Wait {
    let duration: Duration
    let end: AsyncStream<Void>.Continuation
  }

  private var underWay: [UUID: Wait] = [:]
  // How many waits have begun.
  private(set) var begun = 0
  // How many waits between looks have begun, each of which a finished look came before.
  private(set) var rests = 0

  var durations: [Duration] { underWay.values.map(\.duration) }

  func sleep(for duration: Duration) async throws {
    try Task.checkCancellation()
    let id = UUID()
    let (ended, end) = AsyncStream.makeStream(of: Void.self)
    underWay[id] = Wait(duration: duration, end: end)
    begun += 1
    if duration == StoreFinder.interval { rests += 1 }
    for await _ in ended {}
    underWay[id] = nil
    try Task.checkCancellation()
  }

  func end(_ duration: Duration) {
    for wait in underWay.values where wait.duration == duration { wait.end.finish() }
  }
}

// A phone and its list in a town with a market, a bakery 120 meters north of it, and a farm 2
// kilometers north.
@MainActor
final class Town {
  let household: Household
  let phone: CarriedPhone
  let market: UUID
  let bakery: UUID
  let farm: UUID
  let waits = Waits()
  private(set) var finder: StoreFinder

  init(_ household: Household, _ phone: CarriedPhone) throws {
    self.household = household
    self.phone = phone
    market = try household.addStore(StoreDraft(name: "Market", at: townMarket))
    bakery = try household.addStore(StoreDraft(name: "Bakery", at: townPlace(north: 120)))
    farm = try household.addStore(StoreDraft(name: "Farm", at: townPlace(north: 2000)))
    finder = Self.finder(household, phone, waits)
  }

  // Launches the app on the same phone again.
  func relaunch() {
    finder.close()
    finder = Self.finder(household, phone, waits)
  }

  private static func finder(
    _ household: Household,
    _ phone: CarriedPhone,
    _ waits: Waits
  ) -> StoreFinder {
    StoreFinder(household: household, location: phone) { try await waits.sleep(for: $0) }
  }

  // Picks a view as the person does.
  func pick(_ store: UUID?) throws { try finder.show(store) }

  func view() throws -> UUID? { try household.contents().store?.id }

  // Carries the phone somewhere, and waits until the app has looked for it there.
  func move(to place: Coordinate, error: Double = 5) async throws {
    phone.place = .at(place, error: error)
    await look()
  }

  // Waits until the app has looked for the phone again.
  func look() async {
    let rests = waits.rests
    waits.end(StoreFinder.interval)
    await until { [waits] in waits.rests > rests }
  }

  func expect(
    in store: UUID?,
    showing view: UUID?,
    at sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    await until { [finder] in finder.whereabouts == .found(store) }
    try expectNow(in: store, showing: view, at: sourceLocation)
  }

  func expectNow(
    in store: UUID?,
    showing view: UUID?,
    at sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    #expect(finder.store == store, sourceLocation: sourceLocation)
    #expect(try self.view() == view, sourceLocation: sourceLocation)
  }
}

@MainActor
func withTown(
  _ phone: CarriedPhone? = nil,
  time: TimeSource = .system,
  _ body: @MainActor (Town) async throws -> Void
) async throws {
  try await withAsyncTemporaryDirectory { directory in
    let household = try Household(database: AppDatabase(directory: directory), time: time)
    try household.choose(.owner)
    let town = try Town(household, phone ?? CarriedPhone())
    try await body(town)
    town.finder.close()
  }
}

extension StoreDraft {
  init(name: String, at coordinate: Coordinate) {
    self.init(
      name: name,
      address: StoreAddress(
        text: "\(name) Street",
        latitude: coordinate.latitude,
        longitude: coordinate.longitude
      ),
      includesItemsWithoutStores: true
    )
  }
}
