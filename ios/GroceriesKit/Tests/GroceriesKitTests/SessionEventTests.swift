import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What the app records of sessions, screens, forms, and the errors it shows.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SessionEventTests {
  private func app(_ household: Household) throws -> AppModel {
    AppModel(
      household: household,
      placeSearch: .fake(),
      images: try itemImages(household),
      feedback: nil,
      traits: { ["build": .string("7"), "textSize": .string("XL")] },
      onMember: { _ in }
    )
  }

  // A session lasts from the app coming to the front until it does so again, and its events count up.
  @Test func eachReturnToTheFrontBeginsASession() throws {
    try withHousehold { household, _ in
      for name in ["Milk", "Eggs", "Bread"] { try household.add(name) }
      try household.setInCart(RecordID.item(name: "Eggs"), true)
      try household.forgetItem(RecordID.item(name: "Bread"))
      try household.forgetEvents()
      let app = try app(household)
      app.setActive(true)
      // Something over the app, such as the location question, isn't leaving it.
      app.setActive(false)
      app.setActive(true)
      app.enterBackground()
      app.setActive(false)
      app.setActive(true)

      let events = try household.recorded()
      let sessions = events.filter { ["launch", "open", "leave"].contains($0.kind) }
      try #require(sessions.map(\.kind) == ["launch", "open", "leave", "open"])
      for event in sessions {
        #expect(event["onList"] == .integer(1))
        #expect(event["inCart"] == .integer(1))
      }
      for event in sessions where event.kind != "leave" {
        #expect(event["build"]?.text == "7")
        #expect(event["textSize"]?.text == "XL")
      }
      #expect(sessions[1]["locationPermission"]?.text == "declined")
      #expect(sessions[2]["took"]?.milliseconds != nil)
      #expect(sessions[1].session == sessions[2].session)
      #expect(sessions[3].session != sessions[2].session)
      #expect(sessions[3].number == 1)
      for session in Set(events.map(\.session)) {
        let numbers = events.filter { $0.session == session }.map(\.number)
        #expect(numbers == Array((numbers.first ?? 0)..<(numbers.first ?? 0) + numbers.count))
      }
      app.enterBackground()
    }
  }

  // The time from launch to the list is recorded once, however often the list changes.
  @Test func theFirstListTellsHowLongItTook() throws {
    try withHousehold { household, _ in
      let list = ListModel(household: household)
      list.start()
      list.draft = "Milk"
      list.add()
      list.reopen()
      let events = try household.recorded(.listShown)
      #expect(events.count == 1)
      let took = try #require(events.first?["sinceLaunch"]?.milliseconds)
      #expect(took > 0)
    }
  }

  // A screen that another covers stays open until the person leaves it, even when they go straight back
  // past it.
  @Test func screensOpenAndCloseWithWhatTheirFormsCameTo() throws {
    try withHousehold { household, _ in
      let screens = household.screens
      let store = UUID()
      let ids = (0..<4).map { _ in UUID() }
      var path = [ids[1], ids[2], ids[3]]
      screens.appeared(ids[0], .list)
      screens.appeared(ids[1], .stores, isOpen: { path.contains(ids[1]) })
      screens.appeared(
        ids[2],
        .store,
        showing: store,
        isOpen: { path.contains(ids[2]) },
        outcome: { FormOutcome(.saved, ["name": true, "address": false]) }
      )
      screens.disappeared(ids[1])
      screens.appeared(ids[3], .visit, isOpen: { path.contains(ids[3]) })
      screens.disappeared(ids[2])
      #expect(try household.recorded(.screenLeft).isEmpty)
      // Back to the store, which opens nothing.
      path = [ids[1], ids[2]]
      screens.appeared(ids[2], .store)
      screens.disappeared(ids[3])
      path = []
      screens.disappeared(ids[2])
      _ = screens.describe(Household.Failure.missing)

      let opened = try household.recorded(.screenOpened)
      #expect(opened.map { $0["screen"]?.text } == ["list", "stores", "store", "visit"])
      let left = try household.recorded(.screenLeft)
      try #require(left.map { $0["screen"]?.text } == ["visit", "store", "stores"])
      #expect(left[1]["subject"] == .id(store))
      #expect(left.map { $0["result"]?.text } == [nil, "saved", nil])
      #expect(left[1]["changed"] == .strings(["name"]))
      #expect(left.allSatisfy { $0["took"]?.milliseconds != nil })
      let error = try #require(try household.recorded(.error).first)
      #expect(error["domain"]?.text == "GroceriesKit.Household.Failure")
      #expect(error["screen"]?.text == "list")
    }
  }

  @Test func formsTellHowTheyWereLeftAndWhatChanged() throws {
    try withHousehold { household, _ in
      let store = try household.addStore(StoreDraft(name: "Market", at: townMarket))
      try household.add("Milk")
      let milk = RecordID.item(name: "Milk")

      let form = StoreFormModel(household: household, placeSearch: .fake(), storeID: store)
      #expect(form.outcome == FormOutcome(.closed, [:]))
      form.name = "Corner Market"
      form.removeAddress()
      #expect(form.outcome == FormOutcome(.closed, ["name": true, "address": true]))
      form.save()
      #expect(form.outcome == FormOutcome(.saved, ["name": true, "address": true]))
      let deleted = StoreFormModel(household: household, placeSearch: .fake(), storeID: store)
      deleted.delete()
      #expect(deleted.outcome == FormOutcome(.deleted, [:]))

      let details = ItemDetailsModel(household: household, itemID: milk)
      details.note = "2%"
      details.image.removePhoto()
      #expect(details.outcome == FormOutcome(.closed, ["note": true]))
      details.save()
      #expect(details.outcome == FormOutcome(.saved, ["note": true]))
      let forgotten = ItemDetailsModel(household: household, itemID: milk)
      forgotten.forget()
      #expect(forgotten.outcome == FormOutcome(.deleted, [:]))

      let list = ListModel(household: household)
      list.start()
      list.draft = "Egg"
      list.openDetails()
      let add = try #require(list.details)
      add.name = "Eggs"
      #expect(add.outcome == FormOutcome(.closed, ["name": true]))
      add.add()
      #expect(add.outcome == FormOutcome(.saved, ["name": true]))
    }
  }

  @Test func aFailedEditTellsItsErrorAndScreen() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      household.screens.appeared(UUID(), .list)
      let list = ListModel(household: household)
      list.start()
      list.draft = "Milk"
      list.add()
      #expect(list.failure == Household.Failure.noMember.localizedDescription)
      let error = try #require(try household.recorded(.error).first)
      let shown = Household.Failure.noMember as NSError
      #expect(
        error.details == [
          "domain": .string(shown.domain), "code": .integer(shown.code), "screen": .string("list"),
        ]
      )
    }
  }

  // An address search tells what was typed and how many places it found, then which was picked.
  @Test func anAddressSearchTellsWhatWasPicked() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      let places = ["Corner Market", "Market Hall"]
        .map { name in
          Place(
            name: name,
            address: StoreAddress(text: "\(name) Street", latitude: 40, longitude: -100)
          )
        }
      let form = StoreFormModel(
        household: household,
        placeSearch: .fake(FakePlaceSearch(places)),
        storeID: nil
      )
      form.name = " Market "
      form.chooseAddress()
      let search = try #require(form.addressSearch)
      await end(of: search.task)
      search.query = "Hall"
      search.search()
      await end(of: search.task)
      search.query = "Hal"
      let place = try #require(places.last)
      search.choose(place)

      let failing = StoreFormModel(
        household: household,
        placeSearch: .fake(FakePlaceSearch(fails: true)),
        storeID: nil
      )
      failing.name = "Market"
      failing.chooseAddress()
      let failed = try #require(failing.addressSearch)
      await end(of: failed.task)
      #expect(failed.failure != nil)

      let searches = try household.recorded(.addressSearch)
      #expect(searches.map { $0["typed"]?.text } == ["Market", "Hall", "Market"])
      #expect(searches.map { $0["found"] } == [.integer(2), .integer(1), .integer(0)])
      #expect(searches.map { $0["failure"] == nil } == [true, true, false])
      let pick = try #require(try household.recorded(.addressPick).first)
      #expect(
        pick.details == ["typed": .string("Hall"), "found": .integer(1), "rank": .integer(0)]
      )
      #expect(try household.recorded(.error).count == 1)
    }
  }
}
