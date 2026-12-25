import ClipArt
import Foundation
import GRDB
import GroceriesSync
import Synchronization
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
      let revision = try clipArt().revision
      #expect(art.clock == .guess(from: revision, member: try household.member()))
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

  // A release with a new set changes every guess, the grocery bag too, and nothing a person chose.
  @Test func picksAgainForEachGuessWhenTheSetChanges() async throws {
    let old = try clipArt(revision: 1, ["milk": ["Milk", "Oat milk"]])
    let new = try clipArt(
      revision: 2,
      ["milk": ["Milk"], "oat-milk": ["Oat milk"], "drills": ["Power drill"]]
    )
    let model = FakeArtModel(products: ["Drill": "power drill"])
    try await withPhone { household, time throws in
      let ids = try ["Oat milk", "Drill", "Milk", "Hinge"].map { try household.added($0) }
      for (id, art) in [(ids[2], "milk"), (ids[3], "grocery-bag")] {
        _ = try household.editItem(id, image: ImageEdit(art: art))
      }
      await launch(household, with: old, model: model)
      #expect(try household.art(ids) == ["milk", "grocery-bag", "milk", "grocery-bag"])
      let chosen = try ids[2...].map { try household.record(.item, $0) }

      let before = try household.recorded(.artGuess).count
      await launch(household, with: new, model: model)
      #expect(try household.art(ids) == ["oat-milk", "drills", "milk", "grocery-bag"])
      #expect(try ids[2...].map { try household.record(.item, $0) } == chosen)
      let guesses = try household.recorded(.artGuess).dropFirst(before)
      let recorded = Dictionary(uniqueKeysWithValues: guesses.map { ($0["art"]?.text, $0) })
      #expect(recorded.count == 2)
      #expect(recorded["oat-milk"]?["from"]?.text == "milk")
      #expect(recorded["drills"]?["from"]?.text == "grocery-bag")
      #expect(guesses.allSatisfy { $0["matched"] == .bool(true) })
    }
  }

  // The guess fit when it was made, unless the set no longer has its drawing. Either way the item
  // counts as picked for, so nothing asks about it again until the set next changes.
  @Test func keepsAGuessThatNothingInTheNewSetReplaces() async throws {
    let old = try clipArt(revision: 1, ["soda": ["Soda", "Acme Fizz"], "hinges": ["Hinge"]])
    let new = try clipArt(revision: 2, ["soda": ["Soda"]])
    let model = FakeArtModel()
    try await withPhone { household, _ throws in
      let ids = try ["Acme Fizz", "Hinge"].map { try household.added($0) }
      await launch(household, with: old, model: model)
      #expect(try household.art(ids) == ["soda", "hinges"])
      #expect(model.asked.isEmpty)

      await launch(household, with: new, model: model)
      #expect(try household.art(ids) == ["soda", "grocery-bag"])
      #expect(Set(model.asked) == ["Acme Fizz", "Hinge"])
      let last = try household.recorded(.artGuess).suffix(2)
      #expect(last.allSatisfy { $0["matched"] == .bool(false) })

      let (asked, items) = (model.asked, try ids.map { try household.record(.item, $0) })
      await launch(household, with: new, model: model)
      #expect(model.asked == asked)
      #expect(try ids.map { try household.record(.item, $0) } == items)
    }
  }

  // As on a phone that hasn't updated, once the other phone's picks arrive.
  @Test func anOlderSetLeavesANewerOnesGuessAlone() async throws {
    let old = try clipArt(revision: 1, ["milk": ["Milk", "Oat milk"]])
    let new = try clipArt(revision: 2, ["oat-milk": ["Oat milk"]])
    try await withPhone { household, _ throws in
      let id = try household.added("Oat milk")
      await launch(household, with: new)
      let item = try household.record(.item, id)
      #expect(item?.string(.art) == "oat-milk")
      await launch(household, with: old)
      #expect(try household.record(.item, id) == item)
    }
  }

  // Guesses from an older set still show something, so items with no art go before them.
  @Test func picksForItemsWithoutArtBeforeOlderGuesses() async throws {
    let model = FakeArtModel()
    try await withPhone { household, time throws in
      try household.add("Drill")
      await launch(household, with: try clipArt(revision: 1, [:]), model: model)
      time.advance(by: 1)
      try household.removeEntry(try household.added("Screw"))
      await launch(household, with: try clipArt(revision: 2, [:]), model: model)
      #expect(model.asked == ["Drill", "Screw", "Drill"])
    }
  }

  // A new set can write a guess for every item at once, even while the person uses the list, whose
  // contents are read again within each write.
  @Test func readsTheListAgainOffTheMainThread() async throws {
    try await withGuesser { household, guesser, _ throws in
      for name in ["Milk", "Eggs", "Bread"] { try household.add(name) }
      let readsOnMain = ReadsOnMain()
      let list = household.observe(
        { db in
          readsOnMain.add(Thread.isMainThread)
          return try Household.contents(db)
        },
        onError: { Issue.record($0) },
        onChange: { _ in }
      )
      // The list reads its contents at once as it opens.
      #expect(readsOnMain.take().first == true)
      guesser.setActive(true)
      await guesser.settled()
      list.cancel()
      let reads = readsOnMain.take()
      #expect(reads.count >= 3)
      #expect(!reads.contains(true))
      #expect(try household.recorded(.artGuess).count == 3)
    }
  }

  // Without the model, only what the new set lists changes, and the rest waits with its old guess.
  @Test func withoutAppleIntelligenceItPicksAgainOnlyForListedNames() async throws {
    let old = try clipArt(revision: 1, ["milk": ["Milk", "Oat milk"], "soda": ["Acme Fizz"]])
    let new = try clipArt(revision: 2, ["oat-milk": ["Oat milk"], "colas": ["Cola"]])
    let model = FakeArtModel(products: ["Acme Fizz": "cola"], available: false)
    try await withPhone { household, _ throws in
      let ids = try ["Oat milk", "Acme Fizz"].map { try household.added($0) }
      await launch(household, with: old, model: model)
      await launch(household, with: new, model: model)
      #expect(try household.art(ids) == ["oat-milk", "soda"])
      #expect(model.asked.isEmpty)

      model.set(available: true)
      await launch(household, with: new, model: model)
      #expect(try household.art(ids) == ["oat-milk", "colas"])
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

  // Opens a build with this set, and leaves it once it has picked for every item it can.
  private func launch(
    _ household: Household,
    with catalog: ClipArtCatalog,
    model: FakeArtModel = FakeArtModel()
  ) async {
    let picker = ArtPicker(catalog: catalog, model: model)
    let guesser = ArtGuesser(household: household, picker: picker)
    guesser.setActive(true)
    await guesser.settled()
    guesser.setActive(false)
  }

  // Runs `body` with a household and a guesser whose catalog is the app's own, and whose waits end
  // only when the test says.
  private func withGuesser(
    model: FakeArtModel = FakeArtModel(),
    sleeper: ManualSleeper = ManualSleeper(),
    _ body: @MainActor (Household, ArtGuesser, FakeTime) async throws -> Void
  ) async throws {
    try await withPhone { household, time throws in
      let picker = ArtPicker(catalog: try clipArt(), model: model)
      let guesser = ArtGuesser(household: household, picker: picker) {
        try await sleeper.sleep(for: $0)
      }
      try await body(household, guesser, time)
    }
  }

  private func withPhone(
    _ body: @MainActor (Household, FakeTime) async throws -> Void
  ) async throws {
    try await withAsyncTemporaryDirectory { directory in
      let time = FakeTime()
      let household = Household(database: try AppDatabase(directory: directory), time: time.source)
      try household.setName("Alex")
      try await body(household, time)
    }
  }
}

// Whether each read of the list was on the main thread.
private final class ReadsOnMain: Sendable {
  private let reads = Mutex<[Bool]>([])

  func add(_ onMain: Bool) { reads.withLock { $0.append(onMain) } }

  func take() -> [Bool] {
    reads.withLock { reads in
      defer { reads = [] }
      return reads
    }
  }
}

extension Household {
  // Each item's stored drawing.
  fileprivate func art(_ items: [UUID]) throws -> [String?] {
    try items.map { try record(.item, $0)?.string(.art) }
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
