import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Which store a tap on the Main List counts for once the phone has left one.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LastStoreTests {
  private static let milk = RecordID.item(name: "Milk")

  enum Moment: CaseIterable {
    case rightAway
    case lateThatDay
    case lateTheNextDay
    case theDayAfter
  }

  // A tap on the Main List counts for the store the phone was last in through the end of the next
  // day, even if the app closes meanwhile. The list is back on the Main List, and the purchase
  // names the store too.
  @Test(arguments: Moment.allCases, [false, true])
  func aTapOnTheMainListCountsForTheStoreJustLeft(moment: Moment, relaunches: Bool) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      #expect(alex.list.contents?.store?.id == market)
      try await alex.leave()
      #expect(alex.list.contents?.store == nil)
      switch moment {
      case .rightAway: break
      case .lateThatDay: try alex.wait(untilEndOf: 0)
      case .lateTheNextDay: try alex.wait(untilEndOf: 1)
      case .theDayAfter: try alex.wait(untilEndOf: 1, over: true)
      }
      if relaunches { try await alex.relaunch() }
      #expect(alex.finder.whereabouts == .found(nil))
      #expect(alex.list.contents?.store == nil)

      try alex.tap("Milk")
      let expected = moment == .theDayAfter ? nil : market
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == expected)
      try await alex.clearCart()
      #expect(try alex.household.purchases().map { $0.id(.boughtIn) } == [expected])
    }
  }

  // The next day ends by the calendar, though the clocks went back and made it an hour longer.
  @Test func theTimeEndsWithTheNextDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    func time(_ text: String) throws -> Int { milliseconds(try Date(text, strategy: .iso8601)) }
    let stay = Stay(store: UUID(), time: try time("2026-10-31T18:00:00-07:00"))
    let late = try time("2026-11-01T23:59:59-08:00")
    #expect(stay.store(at: late, calendar: calendar) == stay.store)
    #expect(stay.store(at: late + 1000, calendar: calendar) == nil)
  }

  // The time runs from the last look that found the phone in the store, not the first.
  @Test func anotherLookInTheStoreExtendsTheTime() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      try alex.wait(untilEndOf: 1)
      try await alex.enter(alex.market)
      try await alex.leave()
      try alex.wait(untilEndOf: 1)
      try alex.tap("Milk")
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == market)
    }
  }

  // Coming to another store ends the time for the one before for good, even once the other is
  // deleted.
  @Test(arguments: [false, true])
  func onlyTheLastStoreCounts(deleted: Bool) async throws {
    try await withShoppers { alex, _ in
      let bakery = try #require(alex.storeID(alex.bakery))
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      try await alex.enter(alex.bakery)
      try await alex.leave()
      if deleted { try alex.household.deleteStore(bakery) }
      try alex.tap("Milk")
      let expected = deleted ? nil : bakery
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == expected)
    }
  }

  // A tap in a store's view names that store, even just after leaving another. It isn't a visit, so
  // a tap on the Main List still counts for the store left.
  @Test func aStoresViewWinsOverTheStoreJustLeft() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      try alex.add(["Milk", "Eggs"])
      try await alex.enter(alex.market)
      try await alex.leave()
      try await alex.pick(alex.bakery)
      try alex.tap("Milk")
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == bakery)
      try await alex.pick(nil)
      try alex.tap("Eggs")
      let eggs = RecordID.item(name: "Eggs")
      #expect(try alex.household.record(.entry, eggs)?.cartedIn == market)
    }
  }

  // Each phone goes by its own visits.
  @Test func anotherMembersVisitDoesNotCount() async throws {
    try await withShoppers { alex, sam in
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      try await alex.leave()
      try sync(alex.phone, sam.phone)
      try await sam.leave()
      try sam.tap("Milk")
      #expect(try sam.household.record(.entry, Self.milk)?.cartedIn == nil)
    }
  }

  enum Look: CaseIterable {
    case inNoStore
    case inAnotherStoreAtOnce
    // So much later that they could have tapped before coming there.
    case inAnotherStoreLater
    // The person took the permission for the location away.
    case notAllowed
  }

  // A tap on the Main List before the app has found the phone counts for the store just left,
  // unless it must have been made in the one found next. What matters is when the tap was made, not
  // the look.
  @Test(arguments: Look.allCases, [false, true])
  func aTapBeforeTheAppFindsThePhoneCountsForTheStoreJustLeft(
    look: Look,
    inTime: Bool
  ) async throws {
    try await expectTheStoreOfATap(before: look, inTime: inTime, relaunches: false)
  }

  // It counts for the same store when iOS ends the app before the look, which comes only once the
  // person opens the app again.
  @Test(arguments: Look.allCases, [false, true])
  func aTapThatWaitsForALookOutlastsTheApp(look: Look, inTime: Bool) async throws {
    try await expectTheStoreOfATap(before: look, inTime: inTime, relaunches: true)
  }

  private func expectTheStoreOfATap(
    before look: Look,
    inTime: Bool,
    relaunches: Bool
  ) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      try await alex.leave()
      try alex.wait(untilEndOf: 1, over: !inTime)
      alex.finder.close()
      alex.finder.open()
      try alex.tap("Milk")
      #expect(alex.finder.whereabouts == .unknown)
      if relaunches { alex.startAgain() }
      switch look {
      case .inNoStore: alex.time.advance(by: relaunches ? 7 * 86_400 : 11)
      case .inAnotherStoreAtOnce: alex.location.move(to: alex.bakery)
      case .inAnotherStoreLater:
        alex.time.advance(by: 11)
        alex.location.move(to: alex.bakery)
      case .notAllowed: alex.location.move(to: nil)
      }
      if look == .notAllowed {
        await until { alex.finder.permission == .declined }
      } else {
        await until { alex.finder.whereabouts != .unknown }
      }
      let expected = look == .inAnotherStoreAtOnce ? bakery : inTime ? market : nil
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == expected)
      // The look settled it, so no later one changes it.
      alex.location.move(to: alex.bakery)
      for _ in 1...2 { try await alex.relaunch() }
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == expected)
      try await alex.clearCart()
      #expect(try alex.household.purchases().map { $0.id(.boughtIn) } == [expected])
    }
  }

  // A purchase keeps its buyer and still gets its store when someone corrects who uses the phone
  // while the tap waits.
  @Test func aTapThatWaitsOutlastsAChangeOfWhoUsesThePhone() async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      try await alex.leave()
      alex.finder.close()
      alex.finder.open()
      try alex.tap("Milk")
      try alex.household.clearCart([Self.milk])
      try alex.household.choose(.second)
      alex.time.advance(by: 11)
      await until { alex.finder.whereabouts != .unknown }
      let purchase = try #require(try alex.household.purchases().first)
      #expect(purchase.id(.boughtBy) == Member.owner.id)
      #expect(purchase.id(.boughtIn) == market)
    }
  }

  enum Change: CaseIterable {
    case movedBack
    // Moved back, then into the cart again once the time for the store just left had ended.
    case madeAgainTooLate
    // Moved back, then into the cart again in the view of another store.
    case madeAgainInAStoresView
    // Cleared from the cart, then added and made again once the time had ended.
    case boughtThenMadeAgainTooLate
  }

  // A tap undone or made again before iOS ends the app gives its store to nothing but its own
  // purchase.
  @Test(arguments: Change.allCases)
  func aTapReplacedBeforeTheAppEndsNamesOnlyItsPurchase(change: Change) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      let bakery = try #require(alex.storeID(alex.bakery))
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      try await alex.leave()
      try alex.wait(untilEndOf: 1)
      alex.finder.close()
      alex.finder.open()
      try alex.tap("Milk")
      if change == .boughtThenMadeAgainTooLate {
        try alex.household.clearCart([Self.milk])
        try alex.add(["Milk"])
      } else {
        try alex.household.setInCart(Self.milk, false)
      }
      alex.time.advance(by: 2)
      switch change {
      case .movedBack: break
      case .madeAgainTooLate, .boughtThenMadeAgainTooLate: try alex.tap("Milk")
      case .madeAgainInAStoresView: try alex.finder.moveToCart(Self.milk, viewing: bakery)
      }
      #expect(alex.finder.whereabouts == .unknown)
      try await alex.relaunch()

      let entry = try #require(try alex.household.record(.entry, Self.milk))
      #expect(entry.bool(.checked) == (change != .movedBack))
      #expect(entry.cartedIn == (change == .madeAgainInAStoresView ? bakery : nil))
      let bought = change == .boughtThenMadeAgainTooLate ? [market] : []
      #expect(try alex.household.purchases().map { $0.id(.boughtIn) } == bought)
    }
  }

  enum Deletion: CaseIterable {
    case inTheStore
    case afterLeaving
    // The app hasn't found the phone since it left.
    case beforeTheLook
  }

  // Nothing names a store once it is deleted.
  @Test(arguments: Deletion.allCases)
  func aDeletedStoreIsNamedByNone(deletion: Deletion) async throws {
    try await withShoppers { alex, _ in
      let market = try #require(alex.storeID(alex.market))
      try alex.add(["Milk"])
      try await alex.enter(alex.market)
      switch deletion {
      case .inTheStore: try await alex.pick(nil)
      case .afterLeaving: try await alex.leave()
      case .beforeTheLook:
        try await alex.leave()
        alex.finder.close()
        alex.finder.open()
        try alex.tap("Milk")
      }
      try alex.household.deleteStore(market)
      if deletion == .beforeTheLook {
        await until { alex.finder.whereabouts != .unknown }
      } else {
        try alex.tap("Milk")
      }
      #expect(try alex.household.record(.entry, Self.milk)?.cartedIn == nil)
    }
  }
}

extension Shopper {
  // Waits until a second before the end of a day, by the phone's calendar, or a second after it. The
  // day is this many after today.
  func wait(untilEndOf days: Int, over: Bool = false) throws {
    try time.wait(until: 0, on: days + 1)
    time.advance(by: over ? 1 : -1)
  }
}
