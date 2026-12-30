import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Observation
import Testing

@testable import GroceriesKit

@MainActor
struct ModelTests {
  @Test func appAsksWhoUsesThePhoneUntilSomeoneChooses() throws {
    try withHousehold(member: nil) { household, _ in
      let app = AppModel(
        household: household,
        placeSearch: .fake(),
        images: try itemImages(household),
        feedback: nil,
        onMember: { _ in Issue.record("Nobody has chosen who uses the phone") }
      )
      #expect(app.phase == .choosing)
      let chooser = MemberChooser(household: household)
      #expect(chooser.choices.map(\.name) == ["Alex", "Sam"])
      #expect(chooser.current == nil)
    }
  }

  // Choosing opens the list, and choosing again in Settings changes whom the phone's edits credit.
  @Test(.timeLimit(.minutes(5))) func choosingOpensTheListAndPassesOnTheMembersID() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      var members: [UUID] = []
      let app = AppModel(
        household: household,
        placeSearch: .fake(),
        images: try itemImages(household),
        feedback: nil,
        onMember: { members.append($0) }
      )
      let welcome = MemberChooser(household: household)
      welcome.choose(welcome.choices[1])
      #expect(welcome.current?.name == "Sam")
      await until { app.phase == .chosen }
      #expect(members == [Member.second.id])

      let settings = MemberChooser(household: household)
      #expect(settings.current == settings.choices[1])
      settings.choose(settings.choices[0])
      #expect(settings.current == settings.choices[0])
      #expect(settings.failure == nil)
      #expect(try household.memberName() == "Alex")
      #expect(app.phase == .chosen)
    }
  }

  // An updated phone that one of the two already uses opens its list without a question.
  @Test func aPhoneWithAMemberOpensItsList() throws {
    try withHousehold { household, _ in
      var members: [UUID] = []
      let app = AppModel(
        household: household,
        placeSearch: .fake(),
        images: try itemImages(household),
        feedback: nil,
        onMember: { members.append($0) }
      )
      #expect(app.phase == .chosen)
      #expect(members == [Member.owner.id])
    }
  }

  @Test func listShowsItsContentsAtOnce() throws {
    try withHousehold { household, _ in
      try household.add("Milk")
      let model = ListModel(household: household)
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
      let model = ListModel(household: household)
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

  // Suggestions match anywhere in the name, leave out what is already on the list, and rank the
  // most often bought first, then by name.
  @Test func suggestsRememberedItemsByHowOftenTheyWereBought() throws {
    try withHousehold { household, time in
      for (name, purchases) in [("Oat Milk", 1), ("Milk", 3), ("Mint", 0), ("Milkshake", 1)] {
        for _ in 0..<purchases {
          try household.add(name)
          try household.setInCart(RecordID.item(name: name), true)
          try household.clearCart([RecordID.item(name: name)])
          time.advance(by: 60)
        }
      }
      try household.add("Mint")
      try household.forgetItem(RecordID.item(name: "Mint"))
      try household.add("Eggs")
      try household.add("Almond Milk")
      let model = ListModel(household: household)
      model.start()
      model.draft = " MIL"
      #expect(model.suggestions.map(\.name) == ["Milk", "Milkshake", "Oat Milk"])
      try household.setInCart(RecordID.item(name: "Almond Milk"), true)
      try household.add("Mint")
      try household.add("Milk")
      let later = ListModel(household: household)
      later.start()
      later.draft = "mi"
      #expect(later.suggestions.map(\.name) == ["Milkshake", "Oat Milk", "Almond Milk"])
      later.draft = ""
      #expect(later.suggestions.isEmpty)
    }
  }

  @Test func suggestsAtMostFive() throws {
    try withHousehold { household, _ in
      for number in 1...7 {
        guard case .added(let id) = try household.add("Item \(number)") else {
          Issue.record("Item \(number) wasn't added")
          return
        }
        try household.setInCart(id, true)
      }
      let model = ListModel(household: household)
      model.start()
      model.draft = "item"
      #expect(model.suggestions.count == ListModel.suggestionLimit)
    }
  }

  @Test(.timeLimit(.minutes(5))) func clearCartClearsWhatTheCartShows() async throws {
    let time = FakeTime()
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: time.source)
      try household.choose(.owner)
      try household.add("Milk")
      try household.add("Eggs")
      let model = ListModel(household: household)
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
      let cleared = try household.contents()
      #expect(cleared.inCart.isEmpty)
      #expect(cleared.onList.map(\.name) == ["Eggs"])
      #expect(try household.history(of: milk.id)?.purchases.count == 1)
    }
  }

  // A notice that an item is already on the list goes once it no longer is, as when the person
  // then removes it.
  @Test(.timeLimit(.minutes(5))) func removingAnEntryClearsANoticeAboutIt() async throws {
    let time = FakeTime()
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: time.source)
      try household.choose(.owner)
      try household.add("Milk")
      try household.add("Eggs")
      let model = ListModel(household: household)
      model.start()
      model.draft = "milk"
      model.add()
      #expect(model.notice == .alreadyOnList("Milk"))
      guard case .shown(let contents) = model.state,
        let milk = contents.onList.first(where: { $0.name == "Milk" }),
        let eggs = contents.onList.first(where: { $0.name == "Eggs" })
      else {
        Issue.record("The list isn't shown")
        return
      }
      model.remove(eggs)
      await until { model.onList == ["Milk"] }
      #expect(model.notice == .alreadyOnList("Milk"))
      model.remove(milk)
      await until { model.onList == [] }
      #expect(model.notice == nil)
      #expect(model.failure == nil)
    }
  }

  // The details button opens a form for the draft, which adds the item with its note and closes.
  @Test func detailsAddAnItemWithItsNote() throws {
    try withHousehold { household, _ in
      let model = ListModel(household: household)
      model.draft = " Milk"
      model.openDetails()
      let details = try #require(model.details)
      #expect(details.name == " Milk")
      #expect(details.note == "")
      details.name = ""
      #expect(!details.canAdd)
      details.name = "Milk"
      details.note = "2%"
      #expect(details.canAdd)
      details.add()
      #expect(model.details == nil)
      #expect(model.draft == "")
      #expect(try household.contents().onList.map(\.note) == ["2%"])

      model.draft = "MILK"
      model.openDetails()
      let again = try #require(model.details)
      #expect(again.note == "2%")
      again.add()
      #expect(model.notice == .alreadyOnList("Milk"))
    }
  }

  // A remembered item keeps its note unless the details form changes it, even when the form's name
  // changes to another remembered item.
  @Test func detailsChangeANoteOnlyWhenEdited() throws {
    try withHousehold { household, _ in
      try household.add("Milk", note: "2%")
      try household.add("Eggs", note: "Dozen")
      let model = ListModel(household: household)
      model.draft = "Milk"
      model.openDetails()
      let details = try #require(model.details)
      details.name = "Eggs"
      #expect(details.note == "Dozen")
      details.add()
      // Both were added at once, so they show by name.
      #expect(try household.contents().onList.map(\.note) == ["Dozen", "2%"])
      model.draft = "Eggs"
      model.openDetails()
      let edit = try #require(model.details)
      edit.note = ""
      edit.add()
      #expect(try household.contents().onList.map(\.note) == ["", "2%"])
    }
  }

  // While the note is unedited, it follows the form's name, so the form adds the note it shows.
  @Test func detailsShowTheNoteTheyAdd() throws {
    try withHousehold { household, _ in
      try household.add("Milk", note: "2%")
      let model = ListModel(household: household)
      model.draft = "Milk"
      model.openDetails()
      let details = try #require(model.details)
      #expect(details.note == "2%")
      details.name = "Oat Milk"
      #expect(details.note == "")
      details.name = "Milk"
      #expect(details.note == "2%")
      details.note = "Skim"
      details.name = "Oat Milk"
      #expect(details.note == "Skim")
      details.add()
      let added = try household.contents().onList.first { $0.name == "Oat Milk" }
      #expect(added?.note == "Skim")
    }
  }

  @Test func detailsWaitToMergeIntoAnotherRememberedItem() throws {
    try withHousehold { household, _ in
      try household.add("Milk")
      try household.add("Eggs")
      let details = ItemDetailsModel(household: household, itemID: RecordID.item(name: "Milk"))
      #expect(details.name == "Milk")
      details.name = "Eggs"
      details.save()
      #expect(details.pendingMerge == "Eggs")
      #expect(details.state == .editing)
      details.save(merging: true)
      #expect(details.state == .done)
      #expect(try household.contents().remembered.map(\.name) == ["Eggs"])
    }
  }

  @Test func detailsOfAForgottenItemAreMissing() throws {
    try withHousehold { household, _ in
      try household.add("Milk")
      let id = RecordID.item(name: "Milk")
      try household.forgetItem(id)
      #expect(ItemDetailsModel(household: household, itemID: id).state == .missing)
    }
  }

  @Test func detailsShowThePurchaseHistory() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      let details = ItemDetailsModel(household: household, itemID: milk)
      details.start()
      #expect(details.history == PurchaseHistory(purchases: []))
      #expect(details.timesBought == "Not bought yet")
      #expect(details.history?.typicalGap == nil)
      let first = time.now
      try household.setInCart(milk, true)
      try household.clearCart([milk])
      let once = ItemDetailsModel(household: household, itemID: milk)
      once.start()
      #expect(once.timesBought == "Bought once")
      time.advance(by: 9 * 86_400)
      try household.add("Milk")
      try household.setInCart(milk, true)
      try household.clearCart([milk])
      let twice = ItemDetailsModel(household: household, itemID: milk)
      twice.start()
      #expect(twice.timesBought == "Bought 2 times")
      #expect(twice.history?.typicalGap?.text == "About every 9 days")
      let purchases = try #require(twice.history?.purchases)
      try #require(purchases.map(\.boughtAt) == [time.now, first])
      #expect(purchases.map(\.boughtBy) == ["Alex", "Alex"])
      let now = time.now.formatted(.dateTime.hour().minute())
      #expect(
        twice.lines(of: purchases[0]) == [
          PurchaseLine(text: "Added by Alex", when: "Today, \(now)"),
          PurchaseLine(text: "Checked off by Alex", when: now),
        ]
      )
    }
  }

  @Test func rememberedItemsSayWhenEachWasLastBoughtAndByWhom() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      try household.add("Eggs")
      try household.setInCart(milk, true)
      try household.clearCart([milk])
      let model = RememberedItemsModel(household: household)
      model.start()
      guard case .shown(let items) = model.state else {
        Issue.record("The items aren't shown: \(model.state)")
        return
      }
      #expect(items.map(\.name) == ["Eggs", "Milk"])
      #expect(items.map(model.lastBought) == [nil, "Last bought today by Alex"])
      time.advance(by: 86_400)
      #expect(items.map(model.lastBought) == [nil, "Last bought yesterday by Alex"])
    }
  }
}

extension ListModel {
  // The names of the entries the list shows, or nil while it is loading.
  fileprivate var onList: [String]? {
    guard case .shown(let contents) = state else { return nil }
    return contents.onList.map(\.name)
  }
}

// Waits until `condition` holds, checking it again each time what it read changes. It ends too once
// the test's time limit cancels it, so a test that fails doesn't leave its process running.
@MainActor
func until(_ condition: @escaping @MainActor () -> Bool) async {
  while !condition(), !Task.isCancelled {
    let (changes, change) = AsyncStream.makeStream(of: Void.self)
    withObservationTracking {
      _ = condition()
    } onChange: {
      change.finish()
    }
    for await _ in changes {}
  }
}

// Waits until `work` has ended, or the test's time limit is over, even if `work` goes on.
@MainActor
func end(of work: Task<Void, Never>?) async {
  let (ended, end) = AsyncStream.makeStream(of: Void.self)
  Task {
    await work?.value
    end.finish()
  }
  for await _ in ended {}
}

struct RelativeDayTests {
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
    let today = RelativeDay(try date("2026-12-16T00:00:00-08:00"), now: now, calendar: calendar)
    #expect(today == .today)
    #expect(
      RelativeDay(try date("2026-12-15T23:59:00-08:00"), now: now, calendar: calendar)
        == .yesterday
    )
    let earlier = try date("2026-12-14T23:59:00-08:00")
    #expect(RelativeDay(earlier, now: now, calendar: calendar) == .thisYear(earlier))
    let lastYear = try date("2025-12-31T12:00:00-08:00")
    #expect(RelativeDay(lastYear, now: now, calendar: calendar) == .otherYear(lastYear))
  }

  @Test func lowercasesTodayAndYesterdayInASentence() throws {
    #expect(RelativeDay.today.text() == "Today")
    #expect(RelativeDay.today.inSentence == "today")
    #expect(RelativeDay.yesterday.inSentence == "yesterday")
    let earlier = try date("2026-12-14T12:00:00-08:00")
    #expect(RelativeDay.thisYear(earlier).inSentence == RelativeDay.thisYear(earlier).text())
  }
}
