import ClipArt
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ArtGuesserTests {
  // An item added while the app is active gets its drawing as a guess that any choice outranks, and
  // the guess isn't one of the edits the app says are waiting.
  @Test func guessesArtForAnItemWhenItIsAdded() async throws {
    try await withGuesser(model: FakeArtModel(products: ["Acme Fizz": "soda"])) {
      household,
      guesser,
      _ throws in
      guesser.setActive(true)
      let id = try household.added("Acme Fizz")
      #expect(try household.contents().onList.map(\.image) == [ItemImage()])
      let edits = try household.outbox().pendingEdits
      await guesser.settled()
      #expect(try household.contents().onList.map(\.image) == [ItemImage(art: "soda")])
      let art = try #require(try household.record(.item, id)?.fields[.art])
      #expect(art.clock == .zero(member: try household.member()))
      #expect(try household.outbox().pendingEdits == edits)
      let sent = try #require(
        try household.read { db in try Outbox.nextBatch(db, through: .max, cursor: nil) }
      )
      #expect(sent.0.record(.item, id)?.string(.art) == "soda")
    }
  }

  @Test func anItemWithoutAConfidentMatchGetsTheGroceryBag() async throws {
    try await withGuesser { household, guesser, _ throws in
      guesser.setActive(true)
      let id = try household.added("Screwdriver")
      await guesser.settled()
      #expect(try household.record(.item, id)?.string(.art) == "grocery-bag")
    }
  }

  // An item the catalog lists needs no model. Any other keeps no art, so it shows the grocery bag,
  // and a phone whose model can pick still guesses for it.
  @Test func withoutAppleIntelligenceItGuessesOnlyForListedNames() async throws {
    let model = FakeArtModel(products: ["Acme Fizz": "soda"], available: false)
    try await withGuesser(model: model) { household, guesser, time throws in
      guesser.setActive(true)
      let milk = try household.added("Milk")
      time.advance(by: 1)
      let fizz = try household.added("Acme Fizz")
      await guesser.settled()
      #expect(try household.record(.item, milk)?.string(.art) == "milk")
      #expect(try household.record(.item, fizz)?.fields[.art] == nil)
      #expect(
        try household.contents().onList.map(\.image) == [ItemImage(art: "milk"), ItemImage()]
      )
      #expect(model.asked.isEmpty)

      // Apple Intelligence finished setting up while the app was away.
      model.set(available: true)
      guesser.setActive(false)
      guesser.setActive(true)
      await guesser.settled()
      #expect(try household.record(.item, fizz)?.string(.art) == "soda")
    }
  }

  // Items from before art existed, or that another phone added, get theirs, those on the list first,
  // the latest added first.
  @Test func guessesForEveryItemWithoutArt() async throws {
    let model = FakeArtModel()
    try await withGuesser(model: model) { household, guesser, time throws in
      let remembered = try household.added("Hinge")
      try household.removeEntry(remembered)
      time.advance(by: 1)
      try household.add("Drill")
      time.advance(by: 1)
      try household.add("Screw")
      let forgotten = try household.added("Nail")
      try household.forgetItem(forgotten)
      guesser.setActive(true)
      await guesser.settled()
      #expect(model.asked == ["Screw", "Drill", "Hinge"])
    }
  }

  // The items the guesser read can have art by the time it picks, such as from its own last guess.
  @Test func asksNothingAboutAnItemThatGotArtAfterTheItemsWereRead() async throws {
    let model = FakeArtModel()
    try await withGuesser(model: model) { household, guesser, _ throws in
      let id = try household.added("Hinge")
      // This reads the items without art, and picks for them only once the test waits.
      guesser.setActive(true)
      try household.guessArt("grocery-bag", for: id)
      await guesser.settled()
      #expect(model.asked.isEmpty)
    }
  }

  @Test func aFailedGuessWaitsUntilTheAppIsNextActive() async throws {
    let model = FakeArtModel(products: ["Acme Fizz": "soda"])
    model.set(failing: true)
    try await withGuesser(model: model) { household, guesser, _ throws in
      guesser.setActive(true)
      let id = try household.added("Acme Fizz")
      try household.add("Milk")
      await guesser.settled()
      // The failure holds up no other item.
      #expect(try household.contents().onList.map(\.image.art) == ["", "milk"])
      #expect(model.asked == ["Acme Fizz"])

      model.set(failing: false)
      guesser.setActive(true)
      await guesser.settled()
      #expect(try household.record(.item, id)?.string(.art) == "soda")
    }
  }

  // Asking about more items would only keep the model limited. An item the catalog lists needs none.
  @Test func leavesALimitedModelAlone() async throws {
    let model = FakeArtModel()
    model.limit(.max)
    try await withGuesser(model: model) { household, guesser, time throws in
      let milk = try household.added("Milk")
      time.advance(by: 1)
      try household.add("Drill")
      time.advance(by: 1)
      try household.add("Screw")
      guesser.setActive(true)
      await guesser.settled()
      #expect(model.asked == ["Screw"])
      #expect(try household.record(.item, milk)?.string(.art) == "milk")

      // Opening the app again doesn't end the wait.
      let oatMilk = try household.added("Oat milk")
      guesser.setActive(false)
      guesser.setActive(true)
      await guesser.settled()
      #expect(model.asked == ["Screw"])
      #expect(try household.record(.item, oatMilk)?.string(.art) == "oat-milk")
    }
  }

  // The app needn't become active again. Each limit in a row brings a longer wait, up to the longest,
  // and only an answer from the model ends the row.
  @Test func goesOnOnceTheModelTakesMoreRequests() async throws {
    let model = FakeArtModel(products: ["Acme Fizz": "soda"])
    let sleeper = ManualSleeper()
    model.limit(5)
    try await withGuesser(model: model, sleeper: sleeper) { household, guesser, _ throws in
      guesser.setActive(true)
      let fizz = try household.added("Acme Fizz")
      _ = await sleeper.requests(1)
      try household.add("Milk")
      await guesser.settled()
      for limits in 1...5 {
        _ = await sleeper.requests(limits)
        sleeper.wake()
      }
      await guesser.rested()
      #expect(try household.record(.item, fizz)?.string(.art) == "soda")
      #expect(model.asked == Array(repeating: "Acme Fizz", count: 6))

      model.limit(1)
      try household.add("Drill")
      let waits = await sleeper.requests(6)
      #expect(waits == [30, 60, 120, 240, 240, 30].map { .seconds($0) })
    }
  }

  // The time the model gives counts only when it is later than the wait would end anyway.
  @Test(arguments: [(600, 600), (5, 30), (-600, 30)])
  func leavesTheModelAloneUntilTheTimeItGives(reset: Int, wait: Int) async throws {
    let model = FakeArtModel(products: ["Acme Fizz": "soda"])
    let sleeper = ManualSleeper()
    try await withGuesser(model: model, sleeper: sleeper) { household, guesser, time throws in
      model.limit(1, until: time.now.addingTimeInterval(TimeInterval(reset)))
      guesser.setActive(true)
      let fizz = try household.added("Acme Fizz")
      #expect(await sleeper.requests(1) == [.seconds(wait)])
      sleeper.wake()
      await guesser.rested()
      #expect(try household.record(.item, fizz)?.string(.art) == "soda")
    }
  }

  @Test func aWaitThatEndsWhileInactiveAsksNothingUntilTheAppIsActive() async throws {
    let model = FakeArtModel(products: ["Acme Fizz": "soda"])
    let sleeper = ManualSleeper()
    model.limit(1)
    try await withGuesser(model: model, sleeper: sleeper) { household, guesser, _ throws in
      guesser.setActive(true)
      let fizz = try household.added("Acme Fizz")
      _ = await sleeper.requests(1)
      guesser.setActive(false)
      sleeper.wake()
      await guesser.rested()
      #expect(model.asked == ["Acme Fizz"])

      guesser.setActive(true)
      await guesser.settled()
      #expect(try household.record(.item, fizz)?.string(.art) == "soda")
    }
  }

  @Test func guessesNothingWhileInactive() async throws {
    let model = FakeArtModel()
    try await withGuesser(model: model) { household, guesser, _ throws in
      guesser.setActive(true)
      guesser.setActive(false)
      let id = try household.added("Milk")
      await guesser.settled()
      #expect(try household.record(.item, id)?.fields[.art] == nil)
    }
  }

  @Test func aGuessNeverReplacesArtTheItemHas() throws {
    try withHousehold { household, _ in
      let id = try household.added("Milk")
      _ = try household.editItem(id, image: ImageEdit(art: "oat-milk"))
      try household.guessArt("milk", for: id)
      #expect(try household.record(.item, id)?.string(.art) == "oat-milk")
      try household.forgetItem(id)
      try household.guessArt("milk", for: id)
      #expect(try household.record(.item, id)?.string(.art) == "oat-milk")
    }
  }

  // Runs `body` with a household and a guesser whose catalog is the app's own, and whose waits end
  // only when the test says.
  // A guess tells how long it took and what it came to, and so does a person's choice in its place.
  @Test func guessesAndThePicksThatReplaceThemAreRecorded() async throws {
    try await withGuesser(model: FakeArtModel(products: ["Acme Fizz": "soda"])) {
      household,
      guesser,
      _ throws in
      guesser.setActive(true)
      let fizz = try household.added("Acme Fizz")
      await guesser.settled()
      let tool = try household.added("Screwdriver")
      await guesser.settled()
      for art in ["milk", "eggs"] { _ = try household.editItem(fizz, image: ImageEdit(art: art)) }

      let guesses = try household.recorded(.artGuess)
      #expect(guesses.map { $0["item"] } == [.id(fizz), .id(tool)])
      #expect(guesses.map { $0["art"]?.text } == ["soda", "grocery-bag"])
      #expect(guesses.map { $0["matched"] } == [.bool(true), .bool(false)])
      #expect(guesses.allSatisfy { $0["took"]?.milliseconds != nil })
      let picks = try household.recorded(.artPick)
      #expect(picks.map { $0["from"]?.text } == ["soda", "milk"])
      #expect(picks.map { $0["to"]?.text } == ["milk", "eggs"])
      #expect(picks.map { $0["wasGuess"] } == [.bool(true), .bool(false)])
    }
  }

  private func withGuesser(
    model: FakeArtModel = FakeArtModel(),
    sleeper: ManualSleeper = ManualSleeper(),
    _ body: @MainActor (Household, ArtGuesser, FakeTime) async throws -> Void
  ) async throws {
    try await withAsyncTemporaryDirectory { directory in
      let time = FakeTime()
      let household = Household(database: try AppDatabase(directory: directory), time: time.source)
      try household.setName("Alex")
      let picker = ArtPicker(catalog: try clipArt(), model: model)
      let guesser = ArtGuesser(household: household, picker: picker) {
        try await sleeper.sleep(for: $0)
      }
      try await body(household, guesser, time)
    }
  }
}

extension ArtGuesser {
  // Returns once the model is no longer left alone and the items that waited for it are settled.
  fileprivate func rested() async {
    await until { self.wait == nil }
    await settled()
  }

  // Returns once no item it can pick for is left in the database. One added a moment ago may be there
  // before the work on it starts.
  fileprivate func settled() async {
    await until {
      guard self.work == nil else { return false }
      do {
        return try self.next() == nil
      } catch {
        Issue.record(error)
        return true
      }
    }
  }
}
