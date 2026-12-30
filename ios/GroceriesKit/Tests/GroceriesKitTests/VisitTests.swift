import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Which days count as visits to a store, who went, and which visit each check-off joins.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct VisitTests {
  // Each day that the app found a phone in the store is a visit, whether or not anything was bought,
  // and lists everyone whose phone it was. A day with only check-offs isn't one.
  @Test func eachDayInTheStoreIsAVisit() async throws {
    try await withShoppers { alex, sam in
      let market = try #require(alex.storeID(alex.market))
      let first = try alex.wait(until: 10, on: 1, with: sam)
      try await alex.enter(alex.market)
      try await sam.enter(sam.market)
      try alex.shop(["Milk"], apart: 60)
      try await alex.clearCart()
      try await alex.leave()
      try await sam.leave()

      let second = try alex.wait(until: 18, on: 3, with: sam)
      try await sam.enter(sam.market)
      try await sam.leave()

      try alex.wait(until: 10, on: 4, with: sam)
      try await alex.pick(alex.market)
      try alex.shop(["Eggs"], apart: 60)
      try await alex.clearCart()
      #expect(try alex.household.purchases().compactMap { $0.id(.boughtIn) } == [market, market])

      try sync(alex.phone, sam.phone)
      for phone in [alex, sam] {
        let visits = try phone.household.visits(to: market)
        #expect(visits.map(\.day) == [second, first].map(Calendar.current.startOfDay))
        #expect(visits.map(\.who) == ["Sam", "Alex and Sam"])
        #expect(visits.map { $0.items.map(\.name) } == [[], ["Milk"]])
        #expect(visits.map(\.itemCount) == ["No items", "1 item"])
      }
    }
  }

  enum Moment: CaseIterable {
    case thatEvening
    case lateTheNextDay
    case theDayAfter
  }

  // Someone opens the app in the store only to read the list, and checks everything off at home. The
  // items join the visit through the end of the next day.
  @Test(arguments: Moment.allCases, [false, true])
  func itemsCheckedOffAtHomeJoinTheVisit(moment: Moment, inTheStoresView: Bool) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.time.wait(until: 10, on: 1)
      try alex.add(["Milk", "Eggs"])
      try await alex.enter(alex.market)
      try await alex.leave()
      switch moment {
      case .thatEvening: try alex.time.wait(until: 21, on: 0)
      case .lateTheNextDay: try alex.wait(untilEndOf: 1)
      case .theDayAfter: try alex.wait(untilEndOf: 1, over: true)
      }
      if inTheStoresView { try await alex.pick(alex.market) }
      for name in ["Milk", "Eggs"] { try alex.tap(name) }
      #expect(try alex.household.visits(to: market).map(\.itemCount) == ["No items"])
      try await alex.clearCart()
      let visits = try alex.household.visits(to: market)
      let expected = moment == .theDayAfter ? [] : ["Eggs", "Milk"]
      #expect(visits.map { $0.items.map(\.name) } == [expected])
    }
  }

  // A check-off joins the last visit before it, though another began later that day.
  @Test func aCheckOffJoinsTheLastVisitBeforeIt() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.time.wait(until: 10, on: 1)
      try await alex.enter(alex.market)
      try alex.shop(["Milk"], apart: 60)
      try await alex.leave()
      try alex.time.wait(until: 9, on: 1)
      try alex.shop(["Eggs"], apart: 60)
      try alex.time.wait(until: 15, on: 0)
      try await alex.enter(alex.market)
      try alex.shop(["Bread"], apart: 60)
      try await alex.clearCart()
      let visits = try alex.household.visits(to: market)
      #expect(visits.map { $0.items.map(\.name) } == [["Bread"], ["Milk", "Eggs"]])
    }
  }

  // A tap can come moments before the app finds the phone, which starts the day's visit. It joins that
  // one even after a visit the day before, whose items it then can't hide among.
  @Test(arguments: [false, true])
  func aCheckOffJustBeforeTheVisitJoinsIt(wentTheDayBefore: Bool) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.time.wait(until: 10, on: 1)
      if wentTheDayBefore {
        try await alex.enter(alex.market)
        try alex.shop(["Milk"], apart: 60)
        try await alex.clearCart()
        alex.finder.close()
        try alex.time.wait(until: 10, on: 1)
      }
      try alex.add(["Milk"])
      alex.location.move(to: alex.market)
      alex.finder.open()
      try alex.tap("Milk")
      #expect(alex.finder.whereabouts == .unknown)
      let tapped = milliseconds(alex.time.now)
      alex.time.advance(by: 2)
      await until { alex.finder.store == market }
      try await alex.clearCart()
      let found = try alex.household.sightings().compactMap { $0.integer(.foundAt) }
      #expect(found.max() == tapped + 2_000)
      let visits = try alex.household.visits(to: market)
      let expected = wentTheDayBefore ? [["Milk"], ["Milk"]] : [["Milk"]]
      #expect(visits.map { $0.items.map(\.name) } == expected)
    }
  }

  // Only the last taps of the member the app then finds were made there. An earlier one, and the other
  // member's, are of what the household bought the day before.
  @Test func otherCheckOffsBeforeTheVisitJoinTheDayBefore() throws {
    try withTwoPhones { alex, sam in
      let market = try alex.household.addStore("Market")
      try alex.time.wait(until: 10, on: 1)
      try alex.household.recordSighting(Stay(store: market, time: milliseconds(alex.time.now)))
      let names = ["Milk", "Bread", "Eggs"]
      let ids = try names.map(alex.add)
      try sync(alex, sam)

      try alex.time.wait(until: 10, on: 1)
      try alex.household.setInCart(ids[0], true, in: market)
      alex.time.advance(by: 1)
      try alex.household.setInCart(ids[1], true, in: market)
      sam.time.advance(by: alex.time.now.timeIntervalSince(sam.time.now) + 60)
      try sam.household.setInCart(ids[2], true, in: market)
      alex.time.advance(by: 300)
      try alex.household.recordSighting(Stay(store: market, time: milliseconds(alex.time.now)))
      try sync(alex, sam)
      try alex.household.clearCart(ids)
      try sync(alex, sam)
      for phone in [alex, sam] {
        let visits = try phone.household.visits(to: market)
        #expect(visits.map { $0.items.map(\.name) } == [["Bread"], ["Milk", "Eggs"]])
      }
    }
  }

  // Someone still in the store after midnight is found there again, which starts the next day's visit.
  // What they checked off before then stays with the day it was bought on.
  @Test func aCheckOffJustBeforeMidnightStaysWithItsOwnDay() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.time.wait(until: 23, on: 1)
      alex.time.advance(by: 3_000)
      try await alex.enter(alex.market)
      try alex.shop(["Milk"], apart: 480)
      try alex.wait(untilEndOf: 0, over: true)
      try await alex.enter(alex.market)
      try alex.shop(["Eggs"], apart: 60)
      try await alex.clearCart()
      #expect(try alex.household.sightings().count == 2)
      let visits = try alex.household.visits(to: market)
      #expect(visits.map { $0.items.map(\.name) } == [["Eggs"], ["Milk"]])
    }
  }

  // Someone at home checks off what the other member bought. Their item joins the visit, but they
  // didn't go.
  @Test func aCheckOffByAMemberWhoWasNotThereAddsOnlyTheItem() async throws {
    try await withShoppers { alex, sam in
      let market = try #require(alex.storeID(alex.market))
      try alex.wait(until: 10, on: 1, with: sam)
      try await alex.enter(alex.market)
      try await sam.leave()
      try await sam.pick(sam.market)
      try sam.shop(["Milk"], apart: 60)
      try await sam.clearCart()
      try sync(alex.phone, sam.phone)
      for phone in [alex, sam] {
        let visits = try phone.household.visits(to: market)
        #expect(visits.map(\.members) == [["Alex"]])
        #expect(visits.map { $0.items.map(\.checkedOffBy) } == [["Sam"]])
      }
    }
  }

  // Two trips on one day are one visit, with the first's arrival. It leaves out what names another
  // store, or none.
  @Test func twoTripsOnOneDayAreOneVisit() async throws {
    try await withShoppers { alex, sam in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      try alex.wait(until: 9, on: 1, with: sam)
      try await sam.leave()
      try sam.shop(["Tea"], apart: 60)
      try await sam.clearCart()
      var arrivals: [Date] = []
      for (hour, store, name) in [
        (10, alex.market, "Milk"), (12, alex.bakery, "Bread"), (17, alex.market, "Eggs"),
      ] {
        try alex.time.wait(until: hour, on: 0)
        arrivals.append(alex.time.now)
        try await alex.enter(store)
        try alex.shop([name], apart: 60)
        try await alex.clearCart()
      }
      try sync(alex.phone, sam.phone)
      #expect(try alex.household.purchases().count == 4)
      let visits = try alex.household.visits(to: market)
      #expect(visits.map { $0.items.map(\.name) } == [["Milk", "Eggs"]])
      #expect(visits.map(\.arrival) == [arrivals[0]])
      let others = try alex.household.visits(to: bakery)
      #expect(others.map { $0.items.map(\.name) } == [["Bread"]])
    }
  }

  // A visit's time is when either member first arrived that day, whichever phone syncs first, though
  // nothing was bought. An earlier arrival leaves it the same visit.
  @Test func aVisitBeginsWhenTheFirstMemberArrives() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market")
      try time.wait(until: 18, on: 1)
      try household.see(try household.member(), in: market, at: time.now)
      let alone = try #require(try household.visits(to: market).first)
      #expect(alone.arrival == time.now)
      let earlier = time.now.addingTimeInterval(-720)
      try household.see(otherMember, in: market, at: earlier)
      let visits = try household.visits(to: market)
      #expect(visits.map(\.arrival) == [earlier])
      #expect(visits.map(\.id) == [alone.id])
      #expect(visits.map(\.itemCount) == ["No items"])
    }
  }

  // A person found there by two of their phones is one person, and a phone of anyone but the two
  // members makes no visit.
  @Test func eachPersonIsNamedOnce() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market")
      for days in [1, 2] {
        try time.wait(until: 12, on: days)
        try household.see(UUID(), in: market, at: time.now)
        guard days == 1 else { continue }
        for member in Member.allCases {
          try household.see(member.id, in: market, at: time.now)
          try household.see(member.id, in: market, at: time.now.addingTimeInterval(60))
        }
      }
      let visits = try household.visits(to: market)
      #expect(visits.map(\.members) == [["Alex", "Sam"]])
      #expect(visits.map(\.who) == ["Alex and Sam"])
    }
  }

  // The lines above the visits say how many there were and the usual number of days between them,
  // whatever the time of day.
  @Test func theHistorySaysHowOftenTheHouseholdWent() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market")
      let member = try household.member()
      func expect(_ timesVisited: String, _ gap: String?) throws {
        let history = try #require(
          try household.store.read { try household.visits(to: market, in: $0) }
        )
        #expect(history.timesVisited == timesVisited)
        #expect(history.typicalGap?.text == gap)
      }
      try expect("Not visited yet", nil)
      try time.wait(until: 8, on: 1)
      try household.see(member, in: market, at: time.now)
      try expect("Visited once", nil)
      try time.wait(until: 20, on: 1)
      try household.see(member, in: market, at: time.now)
      try expect("Visited 2 times", "About every day")
      for days in [7, 9] {
        try time.wait(until: 12, on: days)
        try household.see(member, in: market, at: time.now)
      }
      try expect("Visited 4 times", "About every 7 days")
    }
  }

  // Deleting a store ends its history.
  @Test func aDeletedStoreHasNoHistory() throws {
    try withHousehold { household, time in
      let market = try household.addStore("Market")
      try household.see(try household.member(), in: market, at: time.now)
      try household.deleteStore(market)
      for store in [market, UUID()] {
        #expect(try household.store.read { try household.visits(to: store, in: $0) } == nil)
      }
    }
  }
}

extension Shopper {
  // Moves both shoppers to an hour of the day, on the day this many after today.
  @discardableResult
  fileprivate func wait(until hour: Int, on days: Int, with other: Shopper) throws -> Date {
    try time.wait(until: hour, on: days)
    other.time.advance(by: time.now.timeIntervalSince(other.time.now))
    return time.now
  }
}

extension Household {
  // Merges the record of a member's phone found in a store, as its own phone writes it.
  func see(_ member: UUID, in store: UUID, at date: Date) throws {
    let time = milliseconds(date)
    let sighting = GroceriesKitTests.record(
      .sighting,
      RecordID.sighting(of: member, in: store, at: time),
      .zero(phone: member),
      [.storeID: .id(store), .memberID: .id(member), .foundAt: .integer(time)]
    )
    try receive(sighting)
  }
}
