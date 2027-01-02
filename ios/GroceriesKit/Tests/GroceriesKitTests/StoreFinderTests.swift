import AppSync
import AppSyncPhone
import CoreLocation
import Foundation
import GRDB
import GroceriesSync
import Observation
import Testing

@testable import GroceriesKit

private let market = townMarket
private let home = townHome

private func north(_ meters: Double) -> Coordinate { townPlace(north: meters) }

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct StoreFinderTests {
  @Test func enteringAStoreShowsItsViewAndLeavingShowsTheMainList() async throws {
    try await withTown { town in
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try await town.move(to: north(-140))
      try town.expectNow(in: town.market, showing: town.market)
      // The far store is another one.
      try await town.move(to: north(2000))
      try town.expectNow(in: town.farm, showing: town.farm)
      try await town.move(to: home)
      try town.expectNow(in: nil, showing: nil)
    }
  }

  // Without the permission for the precise location, the app knows which is missing from the launch
  // on, and neither asks nor looks by itself. It works as soon as the person allows it in the
  // Settings app, whether they come back or the next look is due.
  @Test(arguments: [LocationPermission.notAsked, .declined, .approximate], [false, true])
  func aMissingPermissionShowsUntilItIsAllowed(
    permission: LocationPermission,
    comesBack: Bool
  ) async throws {
    try await withTown(CarriedPhone(.at(market), permission: permission)) { town in
      #expect(town.finder.permission == permission)
      town.finder.open()
      await until { town.waits.rests == 1 }
      #expect(town.finder.permission == permission)
      #expect(town.phone.questions == 0)
      #expect(town.phone.looks == 0)
      try town.expectNow(in: nil, showing: nil)

      town.phone.permission = .allowed
      if comesBack { town.finder.open() } else { town.waits.end(StoreFinder.interval) }
      try await town.expect(in: town.market, showing: town.market)
      #expect(town.finder.permission == .allowed)

      // Taking it away again keeps the view, but the app no longer knows where the phone is.
      town.phone.permission = permission
      town.finder.open()
      await until { town.finder.permission == permission }
      try town.expectNow(in: nil, showing: town.market)
    }
  }

  // The app asks once the person wants that, as after "Allow Once" has lapsed, and takes the answer
  // at once.
  @Test(arguments: [LocationPermission.allowed, .declined, .approximate])
  func askingForTheLocationTakesTheAnswer(answer: LocationPermission) async throws {
    let phone = CarriedPhone(.at(market), permission: .notAsked, answer: answer)
    try await withTown(phone) { town in
      town.finder.open()
      town.finder.askForLocation()
      await until { town.finder.permission == answer }
      #expect(phone.questions == 1)
      if answer == .allowed {
        try await town.expect(in: town.market, showing: town.market)
      } else {
        try town.expectNow(in: nil, showing: nil)
        #expect(phone.looks == 0)
      }
    }
  }

  // A view picked in a store stays, through a launch too, until the phone leaves the store or comes
  // to another.
  @Test func aPickedViewStaysWhileInTheStore() async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      try town.pick(nil)
      try await town.move(to: north(20))
      // The store is known on the Main List too.
      try town.expectNow(in: town.market, showing: nil)

      town.relaunch()
      town.finder.open()
      try await town.expect(in: town.market, showing: nil)

      try town.pick(town.farm)
      try await town.move(to: north(-20))
      try town.expectNow(in: town.market, showing: town.farm)
      try await town.move(to: home)
      try town.expectNow(in: nil, showing: nil)
      try await town.move(to: market)
      try town.pick(nil)
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: nil)
      try await town.move(to: north(2000))
      try town.expectNow(in: town.farm, showing: town.farm)
    }
  }

  // A rough fix can jump out of the store's region and back, or into it from nearby. It undoes no
  // view the person picked.
  @Test(arguments: [75, 100])
  func aRoughFixUndoesNoPickedView(error: Double) async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      for picked in [town.farm, nil] {
        try town.pick(picked)
        try await town.move(to: north(-190 - error), error: error)
        try town.expectNow(in: town.market, showing: picked)
        try await town.move(to: market)
        try town.expectNow(in: town.market, showing: picked)
      }

      try await town.move(to: north(-250))
      try town.pick(town.farm)
      try await town.move(to: north(-160 + error), error: error)
      try town.expectNow(in: nil, showing: town.farm)
      // A good one brings the phone to the store.
      try await town.move(to: north(-60))
      try town.expectNow(in: town.market, showing: town.market)
    }
  }

  // Without a picked view to undo, a rough fix is enough to come to a store.
  @Test func aRoughFixComesToAStore() async throws {
    try await withTown { town in
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try await town.move(to: north(-90), error: 100)
      try town.expectNow(in: town.market, showing: town.market)
    }
  }

  // A view picked before the app has noticed that the phone left a store, or came to one, stays.
  @Test(arguments: [(home, false), (north(2000), true)])
  func aViewPickedRightAfterMovingStays(place: Coordinate, inFarm: Bool) async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      town.phone.place = .at(place)
      try town.pick(town.bakery)
      try await town.expect(in: inFarm ? town.farm : nil, showing: town.bakery)
      try await town.move(to: place)
      #expect(try town.view() == town.bakery)
      try await town.move(to: market)
      try town.expectNow(in: town.bakery, showing: town.bakery)
    }
  }

  // No view changes under the person's finger or right after it, though the app knows the store.
  // Then the list shows where the last look found the phone. A drag counts as a touch, though the system
  // takes the finger's own touches over for it.
  @Test(arguments: [false, true])
  func theViewWaitsWhileTheListIsTouched(dragging: Bool) async throws {
    try await withTown { town in
      let list = ListModel(household: town.household, storeFinder: town.finder)
      @MainActor func setTouching(_ touching: Bool) {
        if dragging, touching {
          list.setTouching(true)
          list.setDragging(true)
          list.setTouching(false)
        } else if dragging {
          list.setDragging(false)
        } else {
          list.setTouching(touching)
        }
      }
      list.start()
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      setTouching(true)
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: nil)
      setTouching(false)
      await until { town.waits.durations.contains(StoreFinder.calm) }
      // Another touch starts the wait over.
      setTouching(true)
      await until { !town.waits.durations.contains(StoreFinder.calm) }
      try town.expectNow(in: town.market, showing: nil)
      setTouching(false)
      await until { town.waits.durations.contains(StoreFinder.calm) }
      try await town.move(to: north(2000))
      try town.expectNow(in: town.farm, showing: nil)
      town.waits.end(StoreFinder.calm)
      await until { list.store?.id == town.farm }

      // A view picked meanwhile stays.
      setTouching(true)
      try await town.move(to: market)
      try town.pick(nil)
      setTouching(false)
      await until { town.waits.durations.contains(StoreFinder.calm) }
      town.waits.end(StoreFinder.calm)
      await until { !town.waits.durations.contains(StoreFinder.calm) }
      for _ in 1...2 { try await town.move(to: market) }
      try town.expectNow(in: town.market, showing: nil)

      // Leaving the app ends the wait.
      setTouching(true)
      town.finder.close()
      town.phone.place = .at(home)
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: town.market)
    }
  }

  @Test func theViewWaitsWhileThePersonTypes() async throws {
    try await withTown { town in
      let list = ListModel(household: town.household, storeFinder: town.finder)
      list.start()
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      list.draft = "Mi"
      await until { town.waits.durations.contains(StoreFinder.calm) }
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: nil)
      town.waits.end(StoreFinder.calm)
      await until { list.store?.id == town.market }
      #expect(list.draft == "Mi")
    }
  }

  // Away from every store, a view picked by hand stays, as when planning a trip.
  @Test func aViewPickedAwayFromStoresStays() async throws {
    try await withTown { town in
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try town.pick(town.farm)
      try await town.move(to: north(4000))
      try town.expectNow(in: nil, showing: town.farm)
    }
  }

  // The phone left the store while the app was closed, so the list shows the Main List as the app
  // opens.
  @Test func leavingWhileTheAppIsClosedShowsTheMainList() async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      town.finder.close()
      try town.expectNow(in: nil, showing: town.market)
      town.phone.place = .at(home)
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
    }
  }

  // A view picked before the app has found the phone stays, wherever that turns out to be.
  @Test(arguments: [(home, false), (north(2000), true)])
  func aViewPickedBeforeThePhoneIsFoundStays(place: Coordinate, inFarm: Bool) async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      town.finder.close()
      town.phone.place = .searching
      town.finder.open()
      try town.pick(town.bakery)
      town.phone.place = .at(place)
      town.finder.open()
      try await town.expect(in: inFarm ? town.farm : nil, showing: town.bakery)
      try await town.move(to: place)
      #expect(try town.view() == town.bakery)
    }
  }

  // The person can leave the app before it has found the phone since they picked a view, whether it
  // hasn't yet or what it found waits for them to leave the list alone. The view stays even so.
  @Test(arguments: [false, true])
  func aViewPickedRightBeforeLeavingTheAppStays(relaunches: Bool) async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      @MainActor func comeBack() {
        town.finder.close()
        if relaunches { town.relaunch() }
        town.phone.place = .at(home)
        town.finder.open()
      }
      town.finder.close()
      town.phone.place = .searching
      town.finder.open()
      try town.pick(town.farm)
      comeBack()
      try await town.expect(in: nil, showing: town.farm)

      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: town.market)
      town.finder.setTouching(true)
      try await town.move(to: home)
      try town.expectNow(in: nil, showing: town.market)
      let rests = town.waits.rests
      try town.pick(town.farm)
      await until { town.waits.rests > rests }
      comeBack()
      try await town.expect(in: nil, showing: town.farm)
    }
  }

  // What a look found can still wait for the person to leave the list alone when they pick a view. It
  // is from before the pick, so a pick made after moving stays even when the next look comes late.
  @Test func aViewPickedWhileAnOlderLookWaitsStays() async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      town.finder.setTouching(true)
      try await town.move(to: north(20))
      town.finder.setTouching(false)
      await until { town.waits.durations.contains(StoreFinder.calm) }
      town.phone.place = .searching
      try town.pick(town.farm)
      await until { town.waits.durations.contains(StoreFinder.timeLimit) }
      town.waits.end(StoreFinder.calm)
      await until { !town.waits.durations.contains(StoreFinder.calm) }
      let rests = town.waits.rests
      town.waits.end(StoreFinder.timeLimit)
      await until { town.waits.rests > rests }
      try await town.move(to: home)
      try town.expectNow(in: nil, showing: town.farm)

      // It still says where the phone was if they leave the app before the next look ends.
      town.finder.setTouching(true)
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: town.farm)
      town.phone.place = .searching
      try town.pick(nil)
      town.finder.close()
      town.phone.place = .at(market)
      town.finder.open()
      try await town.expect(in: town.market, showing: nil)
    }
  }

  // Once the app has found the phone in a store, a view picked there goes when the phone leaves, even
  // if no look has found the phone since, as deep inside the store.
  @Test func aViewPickedInAStoreGoesAfterLeavingTheApp() async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      town.phone.place = .lost
      let rests = town.waits.rests
      try town.pick(town.farm)
      await until { town.waits.rests > rests }
      town.finder.close()
      town.phone.place = .at(home)
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
    }
  }

  // What the last look found is on the list by the time the person comes back, though they were
  // using the list as they left.
  @Test func leavingTheAppEndsTheWait() async throws {
    try await withTown { town in
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      town.finder.setTouching(true)
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: nil)
      town.finder.close()
      try town.expectNow(in: nil, showing: town.market)
    }
  }

  // Where regions overlap, the phone is in the nearer store. Its own store counts as a bit nearer,
  // so a location that wavers between the two, or at the edge, changes nothing.
  @Test func theNearerOfTwoNeighborsWins() async throws {
    try await withTown(CarriedPhone(.at(north(40)))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      // The bakery is 120 meters north of the market.
      try await town.move(to: north(70))
      try town.expectNow(in: town.market, showing: town.market)
      try await town.move(to: north(115))
      try town.expectNow(in: town.bakery, showing: town.bakery)
      try await town.move(to: north(310))
      try town.expectNow(in: town.bakery, showing: town.bakery)
      try await town.move(to: north(330))
      try town.expectNow(in: nil, showing: nil)
      try await town.move(to: north(310))
      try town.expectNow(in: nil, showing: nil)
    }
  }

  // The person knows better than the phone which of two neighbors they are in.
  @Test func aPickedNeighborIsTheStoreThePhoneIsIn() async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      try town.pick(town.bakery)
      try await town.expect(in: town.bakery, showing: town.bakery)
      try await town.move(to: north(-10))
      try town.expectNow(in: town.bakery, showing: town.bakery)
      // Outside its region, the market is the only one left.
      try await town.move(to: north(-90))
      try town.expectNow(in: town.market, showing: town.market)
    }
  }

  // A phone that can't tell where it is changes nothing until it can, and only a missing permission
  // hides the list.
  @Test(arguments: [CarriedPhone.Place.lost, .searching])
  fileprivate func aPhoneThatCannotTellStaysWhereItWas(place: CarriedPhone.Place) async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      town.phone.place = place
      let rests = town.waits.rests
      town.finder.open()
      if case .searching = place {
        await until { town.waits.durations.contains(StoreFinder.timeLimit) }
        town.waits.end(StoreFinder.timeLimit)
      }
      #expect(town.finder.permission == .allowed)
      await until { town.waits.rests > rests }
      #expect(town.finder.permission == .allowed)
      try town.expectNow(in: town.market, showing: town.market)
      try await town.move(to: home)
      try town.expectNow(in: nil, showing: nil)
      #expect(town.finder.permission == .allowed)
    }
  }

  // Core Location can first give the location the last look got, which says nothing about where the
  // phone is now.
  @Test func aLookTakesNoLocationFromTheLastOne() {
    func location(_ age: Duration) -> CLLocation {
      CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 40, longitude: -100),
        altitude: 0,
        horizontalAccuracy: 65,
        verticalAccuracy: -1,
        timestamp: Date(timeIntervalSinceNow: -(age / .seconds(1)))
      )
    }
    #expect(LocationLimits.inAStore.allow(location(.seconds(5))))
    #expect(!LocationLimits.inAStore.allow(location(StoreFinder.interval)))
  }

  // It looks once, then not again until the interval is over, however often the app comes back to
  // the front meanwhile.
  @Test func itRestsBetweenLooks() async throws {
    try await withTown { town in
      town.finder.open()
      await until { town.waits.rests == 1 }
      #expect(town.phone.looks == 1)
      #expect(town.waits.durations == [StoreFinder.interval])
      town.waits.end(StoreFinder.interval)
      await until { town.waits.rests == 2 }
      #expect(town.phone.looks == 2)
      // Coming to the front looks at once, and leaves one rest under way.
      town.finder.open()
      await until { town.waits.rests == 3 && town.waits.durations.count == 1 }
      #expect(town.phone.looks == 3)
      #expect(StoreFinder.interval >= .seconds(10))
    }
  }

  // Looking ends with the finder, which it doesn't keep, whether it rests or waits for the phone.
  @Test(arguments: [CarriedPhone.Place.at(home), .searching])
  fileprivate func lookingEndsWithItsOwner(place: CarriedPhone.Place) async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      try household.choose(.owner)
      try household.addStore(StoreDraft(name: "Market", at: market))
      let phone = CarriedPhone(place)
      let waits = Waits()
      var finder: StoreFinder? = StoreFinder(household: household, location: phone) {
        try await waits.sleep(for: $0)
      }
      weak let kept = finder
      finder?.open()
      let work = try #require(finder?.work)
      await until { waits.durations == [place.wait] }
      finder = nil
      // A look under way holds it until the phone answers or time runs out.
      if case .searching = place { waits.end(StoreFinder.timeLimit) }
      await end(of: work)
      #expect(kept == nil)
      #expect(waits.durations.isEmpty)
      #expect(phone.looks == 1)
    }
  }

  // Leaving the app ends looking at once, whether it rests or waits for the phone, and neither an
  // answer about the location nor a view picked starts it again there.
  @Test(arguments: [CarriedPhone.Place.at(home), .searching])
  fileprivate func lookingEndsInTheBackground(place: CarriedPhone.Place) async throws {
    try await withTown(CarriedPhone(place)) { town in
      town.finder.open()
      let work = try #require(town.finder.work)
      await until { town.waits.durations == [place.wait] }
      town.finder.close()
      await end(of: work)
      #expect(town.waits.durations.isEmpty)
      try town.pick(nil)
      #expect(town.finder.work == nil)
      town.finder.askForLocation()
      await until { town.phone.answers == 1 }
      #expect(town.finder.work == nil)
      #expect(town.phone.looks == 1)
    }
  }

  // The looks that find the phone in a store tell the household so once a day, however many there are,
  // through a launch too. Another member's sighting there isn't this one's.
  @Test func aDayInAStoreIsRecordedOnce() async throws {
    let time = FakeTime()
    try time.wait(until: 10, on: 1)
    let first = milliseconds(time.now)
    try await withTown(time: time.source) { town in
      let member = try town.household.member()
      let phone = try town.household.phone()
      let elsewhere = record(
        .sighting,
        RecordID.sighting(of: otherMember, in: town.market, at: first),
        .zero(phone: otherMember),
        [.storeID: .id(town.market), .memberID: .id(otherMember), .foundAt: .integer(first)]
      )
      try town.household.receive(elsewhere)
      let edits = try town.household.outbox().pendingEdits
      func expect(_ sightings: [(UUID, Int)]) throws {
        let own = try town.household.sightings().filter { $0.id(.memberID) == member }
        let expected = sightings.map { store, time in
          record(
            .sighting,
            RecordID.sighting(of: member, in: store, at: time),
            .zero(phone: phone),
            [.storeID: .id(store), .memberID: .id(member), .foundAt: .integer(time)]
          )
        }
        #expect(Set(own) == Set(expected))
        // Nobody made it, so the app doesn't count it among the edits that wait to sync.
        #expect(try town.household.outbox().pendingEdits == edits)
      }

      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try expect([])
      for _ in 1...3 {
        try await town.move(to: market)
        time.advance(by: 30)
      }
      try expect([(town.market, first)])
      town.relaunch()
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      try expect([(town.market, first)])

      try await town.move(to: home)
      time.advance(by: 3_600)
      let second = milliseconds(time.now)
      try await town.move(to: north(2000))
      try await town.move(to: market)
      try expect([(town.market, first), (town.farm, second)])

      // The next day, none while the phone is in no store or can't tell, though it was last in one.
      try time.wait(until: 9, on: 1)
      for place in [CarriedPhone.Place.lost, .at(home), .lost] {
        town.phone.place = place
        await town.look()
      }
      try expect([(town.market, first), (town.farm, second)])
      let third = milliseconds(time.now)
      try await town.move(to: market)
      try expect([(town.market, first), (town.farm, second), (town.market, third)])
    }
  }

  // The phone knows the store though it can't save that it was there.
  @Test func aSightingThatFailsToSaveKeepsTheStore() async throws {
    try await withTown { town in
      try await town.household.store.writer.write { db in
        try db.execute(sql: "DROP TABLE sighting")
      }
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: town.market)
      #expect(try town.household.lastStay()?.store == town.market)
    }
  }

  // When a look can't settle which store a check-off made before it counts for, the next one does. The
  // person tapped at home an hour before coming to the market, so that isn't the store they left.
  @Test func aCheckOffThatALookFailsToSettleWaitsForTheNext() async throws {
    let time = FakeTime()
    try await withTown(CarriedPhone(.searching), time: time.source) { town in
      let milk = RecordID.item(name: "Milk")
      try town.household.add("Milk")
      town.finder.open()
      try town.finder.moveToCart(milk, viewing: nil)
      town.finder.close()
      time.advance(by: 3_600)
      try await town.household.store.writer.write { db in
        try db.execute(
          sql: """
            CREATE TRIGGER failure BEFORE DELETE ON waitingMove
            BEGIN SELECT RAISE(ABORT, 'failure'); END
            """
        )
      }
      town.phone.place = .at(market)
      town.finder.open()
      await until { town.waits.rests == 1 }
      #expect(town.finder.whereabouts == .unknown)
      try await town.household.store.writer.write { db in
        try db.execute(sql: "DROP TRIGGER failure")
      }
      try await town.move(to: market)
      try town.expectNow(in: town.market, showing: town.market)
      #expect(try town.household.record(.entry, milk)?.cartedIn == nil)
    }
  }

  // While looks can't find the phone, a check-off waits only as long as it can still have been made in
  // a store that one finds. Then it counts for the store the phone was last in, if made in time, so
  // none pile up, through launches too.
  @Test(arguments: [false, true])
  func checkOffsDoNotPileUpWhileThePhoneIsLost(inTime: Bool) async throws {
    let time = FakeTime()
    try await withTown(CarriedPhone(.at(market)), time: time.source) { town in
      let milk = RecordID.item(name: "Milk")
      let eggs = RecordID.item(name: "Eggs")
      try town.household.add("Milk")
      try town.household.add("Eggs")
      func waiting() throws -> [UUID] {
        try town.household.store.read(CartMove.fetchAll).map(\.entry)
      }
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      if !inTime { time.advance(by: 3 * 86_400) }

      town.phone.place = .lost
      town.relaunch()
      town.finder.open()
      await until { town.waits.rests == 2 }
      try town.finder.moveToCart(milk, viewing: nil)
      time.advance(by: 10)
      await town.look()
      #expect(try waiting() == [milk])
      time.advance(by: 1)
      try town.finder.moveToCart(eggs, viewing: nil)
      await town.look()
      #expect(try waiting() == [eggs])
      let expected = inTime ? town.market : nil
      #expect(try town.household.record(.entry, milk)?.cartedIn == expected)
      town.relaunch()
      town.finder.open()
      await until { town.waits.rests == 5 }
      #expect(try waiting() == [eggs])

      // The one that waits still takes the store it was made in, and the other keeps its own.
      try await town.move(to: north(2000))
      try town.expectNow(in: town.farm, showing: town.farm)
      #expect(try waiting().isEmpty)
      #expect(try town.household.record(.entry, eggs)?.cartedIn == town.farm)
      #expect(try town.household.record(.entry, milk)?.cartedIn == expected)
    }
  }

  // Nor do they while the app always leaves the screen before a look ends, as when someone opens it
  // only to check something off. Leaving settles those too old for a later look to place.
  @Test func checkOffsDoNotPileUpWhileLooksAreCutShort() async throws {
    let time = FakeTime()
    try await withTown(CarriedPhone(.at(market)), time: time.source) { town in
      func waiting() throws -> [UUID] {
        try town.household.store.read(CartMove.fetchAll).map(\.entry)
      }
      town.finder.open()
      try await town.expect(in: town.market, showing: town.market)
      town.finder.close()

      town.phone.place = .searching
      var settled: [UUID] = []
      for name in ["Milk", "Eggs", "Bread"] {
        time.advance(by: 3_600)
        try town.household.add(name)
        let entry = RecordID.item(name: name)
        let looks = town.phone.looks
        town.finder.open()
        await until { town.phone.looks > looks }
        try town.finder.moveToCart(entry, viewing: nil)
        time.advance(by: 10)
        town.finder.close()
        #expect(try waiting() == [entry])
        for entry in settled {
          #expect(try town.household.record(.entry, entry)?.cartedIn == town.market)
        }
        settled.append(entry)
      }
    }
  }

  // A store without coordinates is never found, and with no other the app doesn't ask the phone.
  @Test func storesWithoutCoordinatesAreSkipped() async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      for store in [town.market, town.bakery, town.farm] {
        try town.household.deleteStore(store)
      }
      try town.household.addStore("Butcher")
      town.finder.open()
      try await town.expect(in: nil, showing: nil)
      #expect(town.phone.looks == 0)
      #expect(town.finder.permission == .allowed)
      // An address the person adds while they are there counts from the next look.
      let deli = try town.household.addStore(StoreDraft(name: "Deli", at: market))
      try await town.move(to: market)
      try town.expectNow(in: deli, showing: deli)
      try town.household.deleteStore(deli)
      try await town.move(to: market)
      try town.expectNow(in: nil, showing: nil)
    }
  }

  // The app starts finding the store as it comes to the front, and stops in the background.
  @Test func theAppLooksOnlyWhileOpen() async throws {
    try await withTown(CarriedPhone(.at(market))) { town in
      let app = AppModel(
        household: town.household,
        placeSearch: NearbySearch(maps: FakePlaceSearch(), location: town.phone),
        images: try itemImages(town.household),
        feedback: nil,
        onMember: { _ in }
      )
      app.setActive(true)
      await until { app.storeFinder.store == town.market }
      // Something over the app, such as the location question, isn't leaving it.
      app.setActive(false)
      #expect(app.storeFinder.store == town.market)
      app.enterBackground()
      #expect(app.storeFinder.store == nil)
    }
  }
}

extension FakeLocation {
  func preciseFix() async throws -> PhoneFix {
    PhoneFix(coordinate: try await coordinate(), error: 5)
  }
}

extension ListModel {
  // A list on a phone that never finds the store it is in.
  convenience init(household: Household) {
    self.init(
      household: household,
      storeFinder: StoreFinder(household: household, location: FakeLocation(.declined))
    )
  }
}
