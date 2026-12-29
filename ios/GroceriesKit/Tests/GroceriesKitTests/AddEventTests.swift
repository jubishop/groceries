import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What the app records of items as they are added.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct AddEventTests {
  private func id(_ name: String) -> JSONValue { .id(RecordID.item(name: name)) }

  @Test func anAddTellsHowItWasMadeAndWhatWasSuggested() async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      try household.choose(.owner)
      for name in ["Milk", "Oat Milk", "Milkshake"] {
        try household.add(name)
        try household.removeEntry(RecordID.item(name: name))
      }
      let market = try household.addStore(.new.named("Market"))
      try household.showStore(market)
      let list = ListModel(household: household)
      list.start()

      list.draft = "Mil"
      let shown = list.suggestions
      try #require(shown.map(\.name) == ["Milk", "Milkshake", "Oat Milk"])
      list.add(shown[1])
      list.draft = "Eggs"
      list.add()
      await until { list.contents?.onList.count == 2 }
      list.draft = " milkshake"
      list.add()
      list.draft = "Oat"
      let besides = list.suggestions
      #expect(besides.map(\.name) == ["Oat Milk"])
      list.openDetails()
      let form = try #require(list.details)
      form.name = "Oatmeal"
      form.add()
      #expect(list.failure == nil)

      let events = try household.recorded(.add)
      #expect(events.map { $0["item"] } == ["Milkshake", "Eggs", "Milkshake", "Oatmeal"].map(id))
      #expect(events.map { $0["how"]?.text } == ["suggested", "typed", "typed", "details"])
      #expect(events.map { $0["typed"]?.text } == ["Mil", "Eggs", " milkshake", "Oat"])
      #expect(events.map { $0["picked"] } == [.integer(1), nil, nil, nil])
      #expect(
        events.map { $0["suggestions"] }
          == [.ids(shown.map(\.id)), nil, nil, .ids(besides.map(\.id))]
      )
      #expect(events.map { $0["remembered"] } == [true, false, true, false].map(JSONValue.bool))
      #expect(
        events.map { $0["alreadyOnList"] } == [false, false, true, false].map(JSONValue.bool)
      )
      #expect(events.allSatisfy { $0["view"] == .id(market) })
    }
  }

  // Siri's request gives an event of its own, beside each add's, and so does one that fails, even for
  // naming nothing.
  @Test func whatSiriPassedAndWhatCameOfIt() async throws {
    let offline = ScriptedTransport { _ in throw URLError(.notConnectedToInternet) }
    try await withEngine(transport: offline) {
      @MainActor household, engine, _ throws in
      try raiseMainThread()
      let sync = SyncModel(store: household.store, engine: engine)
      defer { sync.stop() }
      try household.add("Bread")
      let actions = ShortcutActions(launch: try openedLaunch(household, sync))
      _ = try actions.addItems(["milk", "bread"])
      #expect(throws: ShortcutActions.Failure.invalidName) { try actions.addItems(["milk", " "]) }
      #expect(throws: ShortcutActions.Failure.noItems) { try actions.addItems([]) }
      await sync.background?.value
      try raiseMainThread()

      let adds = try household.recorded(.add)
      let siri = try household.recorded(.siri)
      #expect(adds.map { $0["how"]?.text } == ["siri", "siri"])
      #expect(
        siri.map { $0["names"] } == [["milk", "bread"], ["milk", " "], []].map(JSONValue.strings)
      )
      #expect(siri.first?["added"] == .strings(["Milk"]))
      #expect(siri.first?["alreadyOnList"] == .strings(["Bread"]))
      #expect(siri.dropFirst().allSatisfy { $0["added"] == nil })
      let failures: [JSONValue?] = [
        nil, .string("GroceriesKit.Household.Failure 1"),
        .string("GroceriesKit.ShortcutActions.Failure 2"),
      ]
      #expect(siri.map { $0["failure"] } == failures)
    }
  }
}

extension StoreDraft {
  fileprivate func named(_ name: String) -> StoreDraft {
    var draft = self
    draft.name = name
    return draft
  }
}
