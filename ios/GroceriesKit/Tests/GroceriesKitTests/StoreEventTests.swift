import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// What the app records of finding the store the phone is in.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct StoreEventTests {
  @Test func eachLookTellsWhatItFoundOrHowItFailed() async throws {
    try await withTown(time: FakeTime().source) { town in
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try await town.move(to: townMarket)
      town.phone.place = .lost
      await town.look()
      town.phone.place = .searching
      town.waits.end(StoreFinder.interval)
      await until { town.phone.looks == 4 }
      let work = town.finder.work
      town.finder.close()
      await end(of: work)

      let looks = try town.household.recorded(.look)
      try #require(looks.map { $0["store"] } == [nil, .id(town.market), nil, nil])
      for look in looks {
        let took = try #require(look["took"]?.milliseconds)
        #expect(took >= 0)
      }
      let failures = looks.map { $0["failure"]?.text }
      #expect(failures[..<2] == [nil, nil])
      #expect(failures[2]?.contains("Lost") == true)
      #expect(failures[3]?.contains("CancellationError") == true)
      // A look's own event holds the location it got.
      #expect(looks[1].location?["latitude"] == .integer(40))
      #expect(looks[1].location?["age"] == .integer(0))
      // Recording asked for no location of its own.
      #expect(town.phone.looks == looks.count)
    }
  }

  // The location is the one the last look got, however long ago, and none comes before the first.
  @Test func eventsHoldWhereTheLastLookFoundThePhone() async throws {
    let time = FakeTime()
    try await withTown(CarriedPhone(.searching), time: time.source) { town in
      town.household.events.record(.addressPick)
      town.finder.open()
      await until { town.phone.looks == 1 }
      town.household.events.record(.addressPick)
      town.waits.end(StoreFinder.timeLimit)
      await until { town.waits.rests == 1 }
      try await town.move(to: Coordinate(latitude: 40.123_456_78, longitude: -100.2), error: 12.4)
      time.advance(by: 4)
      town.household.events.record(.addressPick)
      town.phone.place = .lost
      await town.look()
      time.advance(by: 60)
      town.household.events.record(.addressPick)

      let looks = town.phone.looks
      let events = try town.household.recorded(.addressPick)
      func location(age: Int) -> [String: JSONValue] {
        [
          "latitude": .number(40.123_457), "longitude": .number(-100.2), "accuracy": .integer(12),
          "age": .integer(age),
        ]
      }
      #expect(
        events.map(\.location) == [nil, nil, location(age: 4_000), location(age: 64_000)]
      )
      #expect(events.last?.time == milliseconds(time.now))
      #expect(town.phone.looks == looks)
    }
  }

  @Test func comingAndLeavingAndTheViewsTheyShow() async throws {
    try await withTown { town in
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try await town.move(to: townMarket)
      try await town.move(to: townMarket)
      // The next launch finds the phone where the last one left it.
      town.relaunch()
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      try town.pick(town.farm)
      try await town.move(to: townMarket)
      try await town.move(to: townHome)

      let moves = try town.household.recorded(.whereabouts)
      #expect(moves.map { $0["from"] } == [nil, .id(town.market)])
      #expect(moves.map { $0["to"] } == [.id(town.market), nil])
      let views = try town.household.recorded(.view)
      #expect(views.map { $0["why"]?.text } == ["arrived", "picked", "left"])
      #expect(views.map { $0["from"] } == [nil, .id(town.market), .id(town.farm)])
      #expect(views.map { $0["to"] } == [.id(town.market), .id(town.farm), nil])
      #expect(views.map { $0["waited"] } == [.integer(0), nil, .integer(0)])
    }
  }

  // iOS often ends the app between stores, so a launch's first look tells of a move since the last one.
  @Test func movesWhileTheAppWasClosedAreRecorded() async throws {
    try await withTown { town in
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      for place in [townMarket, townHome] {
        town.phone.place = .at(place)
        town.relaunch()
        town.finder.open()
        let store = place == townMarket ? town.market : nil
        try await town.expect(in: store, showing: store)
      }

      let moves = try town.household.recorded(.whereabouts)
      #expect(moves.map { $0["from"] } == [nil, .id(town.market)])
      #expect(moves.map { $0["to"] } == [.id(town.market), nil])
    }
  }

  // The phone comes to the store while someone uses the list, and the view changes once they stop.
  @Test func aViewHeldBackTellsForHowLong() async throws {
    let time = FakeTime()
    try await withTown(time: time.source) { town in
      let list = ListModel(household: town.household, storeFinder: town.finder)
      list.start()
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      town.finder.setTouching(true)
      try await town.move(to: townMarket)
      time.advance(by: 30)
      try await town.move(to: townMarket)
      time.advance(by: 12)
      #expect(try town.household.recorded(.view).isEmpty)
      #expect(try town.household.recorded(.whereabouts).count == 1)
      town.finder.setTouching(false)
      await until { town.waits.durations.contains(StoreFinder.calm) }
      time.advance(by: 5)
      town.waits.end(StoreFinder.calm)
      await until { list.store?.id == town.market }
      let views = try town.household.recorded(.view)
      #expect(views.map { $0["waited"] } == [.integer(47_000)])
    }
  }

  @Test func aChangedPermissionIsRecorded() async throws {
    let phone = CarriedPhone(permission: .notAsked, answer: .allowed)
    try await withTown(phone) { town in
      town.finder.open()
      town.finder.askForLocation()
      try await town.expect(in: nil, showing: nil)
      phone.permission = .declined
      await town.look()
      let changes = try town.household.recorded(.permission)
      #expect(changes.map { $0["from"]?.text } == ["notAsked", "allowed"])
      #expect(changes.map { $0["to"]?.text } == ["allowed", "declined"])
    }
  }
}

extension JSONValue {
  // A string's text, or nil for any other value.
  var text: String? {
    guard case .string(let text) = self else { return nil }
    return text
  }

  // A time in milliseconds, which decodes as a whole number when it is one.
  var milliseconds: Double? {
    switch self {
    case .integer(let whole): Double(whole)
    case .number(let number): number
    default: nil
    }
  }
}
