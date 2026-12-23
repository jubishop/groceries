import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

struct ArtPickerTests {
  @Test func aListedNameNeedsNoModel() async throws {
    let model = FakeArtModel()
    let picks = try await ArtPicker(catalog: try clipArt(), model: model).picks(for: "oat milk")
    #expect(picks.match?.key == "oat-milk")
    #expect(picks.closest.first?.key == "oat-milk")
    #expect(picks.closest.contains { $0.key == "milk" })
    #expect(picks.closest.count == ArtPicker.closestLimit)
    #expect(model.asked.isEmpty)
  }

  // The model says what a brand is, which the catalog lists.
  @Test func aProductTheCatalogListsIsAMatch() async throws {
    let model = FakeArtModel(products: ["Acme Fizz": "soda"])
    let picks = try await ArtPicker(catalog: try clipArt(), model: model).picks(for: "Acme Fizz")
    #expect(picks.match?.key == "soda")
    #expect(picks.closest.first?.key == "soda")
    #expect(model.asked == ["Acme Fizz"])
  }

  // Otherwise it chooses among the few drawings that come closest.
  @Test func theModelChoosesAmongTheClosestDrawings() async throws {
    let model = FakeArtModel(
      products: ["Farm milk": "fresh milk"],
      choices: ["Farm milk": "milk"]
    )
    let picks = try await ArtPicker(catalog: try clipArt(), model: model).picks(for: "Farm milk")
    #expect(picks.match?.key == "milk")
    #expect(model.asked == ["Farm milk", "Farm milk"])
  }

  @Test func withoutAConfidentMatchItStillOffersTheClosest() async throws {
    let model = FakeArtModel(products: ["Milk frother": "milk frother"])
    let picks = try await ArtPicker(catalog: try clipArt(), model: model).picks(for: "Milk frother")
    #expect(picks.match == nil)
    #expect(picks.closest.contains { $0.key == "milk" })
  }

  @Test func nothingCloseIsNoMatch() async throws {
    let model = FakeArtModel()
    let picks = try await ArtPicker(catalog: try clipArt(), model: model).picks(for: "Screwdriver")
    #expect(picks == ArtPicks(match: nil, closest: []))
    #expect(model.asked == ["Screwdriver"])
  }
}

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

  // Runs `body` with a household and a guesser whose catalog is the app's own.
  private func withGuesser(
    model: FakeArtModel = FakeArtModel(),
    _ body: @MainActor (Household, ArtGuesser, FakeTime) async throws -> Void
  ) async throws {
    try await withAsyncTemporaryDirectory { directory in
      let time = FakeTime()
      let household = Household(database: try AppDatabase(directory: directory), time: time.source)
      try household.setName("Alex")
      let picker = ArtPicker(catalog: try clipArt(), model: model)
      try await body(household, ArtGuesser(household: household, picker: picker), time)
    }
  }
}

extension ArtGuesser {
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
