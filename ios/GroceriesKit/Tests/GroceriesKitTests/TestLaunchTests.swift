import AppSync
import AppSyncPhone
import ClipArt
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

struct TestLaunchTests {
  private let environment = [
    "GROCERIES_FRESH_DATA": "1", "GROCERIES_NOW": "1765931234567",
    "GROCERIES_FAKE_SERVER": "offline", "GROCERIES_SAMPLE_IMAGES": "1",
    "GROCERIES_FAKE_FEEDBACK": "1", "GROCERIES_LOCKED": "1", "GROCERIES_CHECKED_WAIT": "600",
  ]

  @Test func devReadsTheEnvironment() {
    let launch = TestLaunch(environment: environment, variant: .dev)
    #expect(launch.freshData)
    #expect(launch.isLocked)
    #expect(launch.checkedWait == .seconds(600))
    #expect(launch.now == Date(timeIntervalSince1970: 1_765_931_234.567))
    #expect(launch.time.now() == Date(timeIntervalSince1970: 1_765_931_234.567))
    #expect(launch.fakeServer == .offline)
    #expect(launch.transport is FakeServerTransport)
    #expect(launch.artModel is SampleArtModel)
    #expect(launch.samplePicture != nil)
    #expect(launch.feedback(nil) is FakeFeedbackSender)
  }

  @Test func devSyncsOverTheNetworkWithoutAKnownFakeServer() {
    for environment in [[:], ["GROCERIES_FAKE_SERVER": "flaky"]] {
      let launch = TestLaunch(environment: environment, variant: .dev)
      #expect(launch.fakeServer == nil)
      #expect(launch.transport is URLSessionTransport)
      #expect(launch.artModel is OnDeviceArtModel)
      #expect(launch.samplePicture == nil)
    }
  }

  @MainActor
  @Test func devTakesItsSampleLocation() async throws {
    let places: [String?: Coordinate?] = [
      nil: Coordinate(latitude: 40.008, longitude: -100),
      "40.01,-100": Coordinate(latitude: 40.01, longitude: -100),
      "lost": nil,
    ]
    for (text, place) in places {
      let location = sampleLocation(text)
      #expect(location.permission == .allowed)
      if let place {
        #expect(try await location.coordinate() == place)
        #expect(try await location.preciseFix().coordinate == place)
      } else {
        await #expect(throws: SampleLocation.Unavailable.self) { try await location.preciseFix() }
      }
    }
  }

  // Only a person who has never been asked can answer the app's question.
  @MainActor
  @Test func devTakesItsSamplePermission() async throws {
    let permissions: [(String, LocationPermission, asked: LocationPermission)] = [
      ("not-asked", .notAsked, asked: .allowed), ("declined", .declined, asked: .declined),
      ("approximate", .approximate, asked: .approximate),
    ]
    for (text, permission, answer) in permissions {
      let location = sampleLocation(text)
      #expect(location.permission == permission)
      await location.requestPermission()
      #expect(location.permission == answer)
    }
  }

  private func sampleLocation(_ text: String?) -> any PhoneLocation {
    var environment = ["GROCERIES_SAMPLE_PLACES": "1"]
    environment["GROCERIES_SAMPLE_LOCATION"] = text
    return TestLaunch(environment: environment, variant: .dev).location
  }

  // Everything the app's screenshots show is there, as of any time.
  @Test(.timeLimit(.minutes(5)))
  func theShowcaseFillsEveryScreen() async throws {
    let environment = [
      "GROCERIES_FAKE_SERVER": "showcase", "GROCERIES_NOW": String(milliseconds(FakeTime().now)),
    ]
    let launch = TestLaunch(environment: environment, variant: .dev)
    try await withEngine(transport: launch.transport) { household, engine, reporter in
      #expect(await engine.sync() == .synced)
      #expect(await engine.movePhoto(.download) == .moved)
      #expect(reporter.reported.isEmpty)

      // This week's list, in the order that the trips to Valley Grocers taught, in All and there.
      let route = [
        "Bananas", "Avocados", "Spinach", "Coffee", "Chicken breast", "Greek yogurt", "Milk",
        "Eggs", "Pasta", "Frozen berries", "Dish soap",
      ]
      let all = try household.arranged(household.contents(), opening: true)
      let elsewhere = ["Sourdough", "Cat food", "Toothpaste", "Batteries"]
      #expect(all.onList.map(\.name) == route + elsewhere)
      #expect(Set(all.onList.map(\.addedBy)) == ["Alex", "Sam"])
      #expect(all.stores.map(\.name) == ["Corner Market", "Hilltop Bakery", "Valley Grocers"])
      let valley = try #require(all.stores.last)
      try household.showStore(valley.id)
      let store = try household.arranged(household.contents(), opening: true)
      #expect(store.onList.map(\.name) == route)
      try household.showStore(try #require(all.stores.first).id)
      let corner = try household.arranged(household.contents(), opening: true)
      #expect(corner.onList.map(\.name) == ["Cat food", "Toothpaste", "Batteries", "Milk"])

      let catalog = try clipArt()
      for item in all.remembered {
        #expect(catalog.drawing(item.image.art).key == item.image.art, "\(item.name)")
        #expect(item.timesBought > 0, "\(item.name)")
      }
      #expect(all.remembered.filter { $0.image.photo != nil }.map(\.name) == ["Coffee"])
      let milk = try #require(try household.history(of: RecordID.item(name: "Milk")))
      #expect(milk.purchases.count == 13)
      #expect(milk.typicalGap == .days(7))
      let visits = try household.visits(to: valley.id)
      #expect(visits.count == 13)
      #expect(visits.first?.who == "Alex and Sam")
      #expect(visits.allSatisfy { $0.items.count >= 5 })
    }
  }

  @Test func onlyDevCanTurnAnimationsOff() {
    let still = ["GROCERIES_ANIMATIONS": "0"]
    #expect(!TestLaunch(environment: still, variant: .dev).animates)
    #expect(TestLaunch(environment: [:], variant: .dev).animates)
    #expect(TestLaunch(environment: still, variant: .release).animates)
  }

  @Test func releaseIgnoresIt() {
    let launch = TestLaunch(environment: environment, variant: .release)
    #expect(!launch.freshData)
    #expect(!launch.isLocked)
    #expect(launch.checkedWait == nil)
    #expect(launch.artModel is OnDeviceArtModel)
    #expect(launch.samplePicture == nil)
    #expect(launch.now == nil)
    #expect(launch.fakeServer == nil)
    #expect(launch.feedback(nil) == nil)
  }

  @Test func freshDataEmptiesTheDatabase() throws {
    try withTemporaryDirectory { directory in
      let kept = TestLaunch(environment: [:], variant: .dev)
      let fresh = TestLaunch(environment: environment, variant: .dev)
      let first = try Household(database: kept.openDatabase(in: directory), time: .system)
      try first.choose(.owner)
      let again = try Household(database: kept.openDatabase(in: directory), time: .system)
      #expect(try again.memberName() == "Alex")
      let emptied = try Household(database: fresh.openDatabase(in: directory), time: .system)
      #expect(try emptied.memberName() == nil)
    }
  }
}
