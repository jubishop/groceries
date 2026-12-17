import Foundation
import GroceriesSync
import Observation
import Testing

@testable import GroceriesKit

@MainActor
struct ModelTests {
  @Test func appAsksForANameUntilOneIsEntered() throws {
    try withHousehold(named: false) { household, _ in
      let app = AppModel(household: household)
      #expect(app.phase == .naming)
      let name = NameModel(household: household)
      #expect(!name.canSave)
      name.draft = "  "
      #expect(!name.canSave)
      name.draft = "Alex"
      #expect(name.save())
      let saved = try household.memberName()
      #expect(saved == "Alex")
    }
  }

  @Test func settingsSavesOnlyAChangedName() throws {
    try withHousehold { household, _ in
      let name = NameModel(household: household, current: "Alex")
      #expect(!name.canSave)
      name.draft = " Alex "
      #expect(!name.canSave)
      name.draft = "Sam"
      #expect(name.save())
      #expect(!name.canSave)
      let saved = try household.memberName()
      #expect(saved == "Sam")
    }
  }

  @Test func listShowsItsContentsAtOnce() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.add("Milk", to: listID)
      let model = ListModel(household: household, listID: listID)
      #expect(model.state == .loading)
      model.start()
      guard case .shown(let contents) = model.state else {
        Issue.record("The list isn't shown: \(model.state)")
        return
      }
      #expect(contents.onList.map(\.name) == ["Milk"])
    }
  }

  @Test func addingSaysWhenAnItemIsAlreadyOnTheList() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let model = ListModel(household: household, listID: listID)
      model.draft = "Milk"
      model.add()
      #expect(model.draft == "")
      #expect(model.notice == nil)
      model.draft = "milk"
      model.add()
      #expect(model.notice == .alreadyOnList("Milk"))
      model.draft = "E"
      #expect(model.notice == nil)
    }
  }

  @Test func suggestsRememberedItemsThatStartWithThenContainTheDraft() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      for name in ["Oat Milk", "Milk", "Mint", "Eggs", "Milkshake"] {
        try household.add(name, to: listID)
      }
      let milkshake = RecordID.item(listID: listID, name: "Milkshake")
      let mint = RecordID.item(listID: listID, name: "Mint")
      for id in [milkshake, mint] { try household.setInCart(id, true) }
      try household.clearCart([mint])
      let model = ListModel(household: household, listID: listID)
      model.start()
      model.draft = " MIL"
      // Milk and Oat Milk are on the list already.
      #expect(model.suggestions.map(\.name) == ["Milkshake"])
      try household.forgetItem(RecordID.item(listID: listID, name: "Oat Milk"))
      try household.setInCart(RecordID.item(listID: listID, name: "Milk"), true)
      try household.add("Almond Milk", to: listID)
      try household.setInCart(RecordID.item(listID: listID, name: "Almond Milk"), true)
      let later = ListModel(household: household, listID: listID)
      later.start()
      later.draft = "mi"
      #expect(later.suggestions.map(\.name) == ["Milk", "Milkshake", "Mint", "Almond Milk"])
      later.draft = ""
      #expect(later.suggestions.isEmpty)
    }
  }

  @Test func suggestsAtMostFive() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      var ids: [UUID] = []
      for number in 1...7 {
        guard case .added(let id) = try household.add("Item \(number)", to: listID) else {
          Issue.record("Item \(number) wasn't added")
          return
        }
        ids.append(id)
      }
      for id in ids { try household.setInCart(id, true) }
      let model = ListModel(household: household, listID: listID)
      model.start()
      model.draft = "item"
      #expect(model.suggestions.count == ListModel.suggestionLimit)
    }
  }

  @Test(.timeLimit(.minutes(1))) func clearCartClearsWhatTheCartShows() async throws {
    let time = FakeTime()
    try await withAsyncTemporaryDirectory { directory in
      let household = Household(database: try AppDatabase(directory: directory), time: time.source)
      try household.setName("Alex")
      let listID = try household.createList(named: "Weekly")
      try household.add("Milk", to: listID)
      try household.add("Eggs", to: listID)
      let model = ListModel(household: household, listID: listID)
      model.start()
      guard case .shown(let contents) = model.state,
        let milk = contents.onList.first(where: { $0.name == "Milk" })
      else {
        Issue.record("The list isn't shown")
        return
      }
      model.setInCart(milk, true)
      // The cart shows the change once the observation delivers it.
      await until {
        guard case .shown(let contents) = model.state else { return false }
        return !contents.inCart.isEmpty
      }
      model.clearCart()
      let cleared = try #require(try household.contents(of: listID))
      #expect(cleared.inCart.isEmpty)
      #expect(cleared.onList.map(\.name) == ["Eggs"])
    }
  }

  @Test func editorWaitsToMergeIntoAnotherRememberedItem() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.add("Milk", to: listID)
      try household.add("Eggs", to: listID)
      let editor = ItemEditorModel(
        household: household,
        itemID: RecordID.item(listID: listID, name: "Milk")
      )
      #expect(editor.name == "Milk")
      editor.name = "Eggs"
      editor.save()
      #expect(editor.pendingMerge == "Eggs")
      #expect(editor.state == .editing)
      editor.save(merging: true)
      #expect(editor.state == .done)
      #expect(try household.contents(of: listID)?.remembered.map(\.name) == ["Eggs"])
    }
  }

  @Test func editorOfAForgottenItemIsMissing() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.add("Milk", to: listID)
      let id = RecordID.item(listID: listID, name: "Milk")
      try household.forgetItem(id)
      #expect(ItemEditorModel(household: household, itemID: id).state == .missing)
    }
  }

  @Test func deletedListShowsAsDeleted() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.deleteList(listID)
      let model = ListModel(household: household, listID: listID)
      model.start()
      #expect(model.state == .deleted)
      let remembered = RememberedItemsModel(household: household, listID: listID)
      remembered.start()
      #expect(remembered.state == .deleted)
    }
  }
}

// Waits until `condition` holds, checking it again each time what it read changes.
@MainActor
func until(_ condition: @escaping @MainActor () -> Bool) async {
  while !condition() {
    await withCheckedContinuation { continuation in
      withObservationTracking {
        _ = condition()
      } onChange: {
        continuation.resume()
      }
    }
  }
}

struct AddedDayTests {
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
    return calendar
  }()

  private func date(_ text: String) throws -> Date {
    try Date(text, strategy: .iso8601)
  }

  @Test func readsTodayYesterdayThenADate() throws {
    let now = try date("2026-12-16T00:30:00-08:00")
    #expect(AddedDay(try date("2026-12-16T00:00:00-08:00"), now: now, calendar: calendar) == .today)
    #expect(
      AddedDay(try date("2026-12-15T23:59:00-08:00"), now: now, calendar: calendar) == .yesterday
    )
    let earlier = try date("2026-12-14T23:59:00-08:00")
    #expect(AddedDay(earlier, now: now, calendar: calendar) == .thisYear(earlier))
    let lastYear = try date("2025-12-31T12:00:00-08:00")
    #expect(AddedDay(lastYear, now: now, calendar: calendar) == .otherYear(lastYear))
  }
}
