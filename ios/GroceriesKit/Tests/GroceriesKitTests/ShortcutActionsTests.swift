import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What Siri does and says, with the sync it starts against a scripted server. The app is never
// active here, as when Siri launches it without showing it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ShortcutActionsTests {
  // Runs `body` with the actions, on a household whose phone `member` uses.
  private func withActions(
    transport: ScriptedTransport = ScriptedTransport(),
    member: Member? = .owner,
    _ body:
      @escaping @MainActor @Sendable (ShortcutActions, Household, SyncModel) async throws ->
      Void
  ) async throws {
    try await withEngine(transport: transport, member: member) {
      @MainActor household, engine, _ throws in
      try raiseMainThread()
      let sync = SyncModel(store: household.store, engine: engine)
      defer { sync.stop() }
      try await body(ShortcutActions(household: household, sync: sync), household, sync)
      await sync.backgroundPush()
    }
  }

  // Returns once the push after an add has ended.
  private func push(of sync: SyncModel) async throws {
    await sync.backgroundPush()
    try raiseMainThread()
  }

  @Test func addsSeveralItemsInTheOrderSaid() async throws {
    try await withActions { actions, household, _ in
      let result = try actions.addItems(["milk", " whole wheat bread ", "Eggs"])
      #expect(result.message == "Added Milk, Whole wheat bread, and Eggs.")
      let contents = try household.contents()
      #expect(contents.onList.map(\.name) == ["Milk", "Whole wheat bread", "Eggs"])
      #expect(contents.onList.map(\.addedBy) == ["Alex", "Alex", "Alex"])
      #expect(contents.remembered.allSatisfy { $0.stores.isEmpty })
      // One request is one edit.
      #expect(try household.outbox().pendingEdits == 1)
    }
  }

  @Test func saysWhichItemsWereAlreadyOnTheList() async throws {
    try await withActions { actions, household, _ in
      try household.add("Bread")
      let first = try actions.addItems(["milk", "eggs", "bread"])
      #expect(first.message == "Added Milk and Eggs. Bread was already on the list.")
      let again = try actions.addItems(["Eggs", "milk"])
      #expect(again.message == "Eggs and Milk were already on the list.")
      #expect(try household.contents().onList.count == 3)
    }
  }

  @Test func addsARepeatedNameOnce() async throws {
    try await withActions { actions, household, _ in
      let result = try actions.addItems(["milk", "Eggs", " MILK "])
      #expect(result == AddedItems(added: ["Milk", "Eggs"], alreadyOnList: []))
      #expect(try household.contents().onList.map(\.name) == ["Milk", "Eggs"])
    }
  }

  // An item the household remembers comes back as it was, from the cart too, whatever store's view
  // the list shows, and one it has forgotten starts fresh.
  @Test func bringsBackRememberedItems() async throws {
    try await withActions { actions, household, _ in
      let market = try household.addStore("Market")
      try household.showStore(market)
      try household.add("half & Half", note: "The small one", stores: [market])
      try household.add("Tea", note: "Green")
      try household.add("Jam", note: "Fig")
      try household.setInCart(RecordID.item(name: "Tea"), true)
      try household.removeEntry(RecordID.item(name: "Half & Half"))
      try household.forgetItem(RecordID.item(name: "Jam"))

      let result = try actions.addItems(["Half & half", "tea", "jam"])
      #expect(result.message == "Added half & Half, Tea, and Jam.")
      let remembered = try household.contents().remembered
      #expect(remembered.allSatisfy { $0.placement == .onList })
      #expect(remembered.map(\.name) == ["half & Half", "Jam", "Tea"])
      #expect(remembered.map(\.note) == ["The small one", "", "Green"])
      #expect(remembered.map(\.stores) == [[market], [], []])
    }
  }

  @Test(arguments: ["  ", String(repeating: "a", count: 101)])
  func addsNothingWhenANameIsInvalid(name: String) async throws {
    try await withActions { actions, household, _ in
      #expect(throws: ShortcutActions.Failure.invalidName) {
        try actions.addItems(["Milk", name, "Eggs"])
      }
      #expect(throws: ShortcutActions.Failure.noItems) { try actions.addItems([]) }
      let remembered = try household.contents().remembered
      #expect(remembered.isEmpty)
    }
  }

  @Test func asksWhoUsesThePhoneFirst() async throws {
    try await withActions(member: nil) { actions, household, sync in
      #expect(throws: ShortcutActions.Failure.noMember) { try actions.addItems(["Milk"]) }
      let failure = ShortcutActions.Failure.noMember.localizedStringResource
      #expect(String(localized: failure) == "Open Groceries and choose who you are first.")
      #expect(sync.background == nil)
      let remembered = try household.contents().remembered
      #expect(remembered.isEmpty)
    }
  }

  @Test func saysWhenTheListCannotOpen() {
    #expect(throws: ShortcutActions.Failure.unopened) {
      try ShortcutActions().addItems(["Milk"])
    }
  }

  @Test func itemsReachTheServerWithoutTheAppBeingOpened() async throws {
    let transport = ScriptedTransport()
    try await withActions(transport: transport) { actions, household, sync in
      _ = try actions.addItems(["Milk", "Eggs"])
      try await push(of: sync)
      let entries = try transport.pushed().filter { $0.type == .entry }
      #expect(entries.map(\.id) == [RecordID.item(name: "Milk"), RecordID.item(name: "Eggs")])
      #expect(try household.outbox().pendingEdits == 0)
    }
  }

  // The answer doesn't wait for the server, and the items do until the phone is back online.
  @Test func addsWhileOffline() async throws {
    let transport = ScriptedTransport { _ in throw URLError(.notConnectedToInternet) }
    try await withActions(transport: transport) { actions, household, sync in
      #expect(try actions.addItems(["Milk"]).message == "Added Milk.")
      try await push(of: sync)
      #expect(sync.status == .offline)
      #expect(try household.contents().onList.map(\.name) == ["Milk"])
      #expect(try household.outbox().pendingEdits == 1)

      let failed = try transport.pushed().count
      transport.answer(ScriptedTransport.accepting)
      _ = try actions.addItems(["Eggs"])
      try await push(of: sync)
      let pushed = try transport.pushed().dropFirst(failed)
      #expect(pushed.filter { $0.type == .entry }.count == 2)
      #expect(try household.outbox().pendingEdits == 0)
    }
  }
}
