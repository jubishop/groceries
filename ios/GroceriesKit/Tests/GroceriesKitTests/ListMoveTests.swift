import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Moving entries in the list, and what its views show meanwhile.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct ListMoveTests {
  // The case that matters most: a new item starts at the bottom of the Main List, and someone drags
  // it to where it belongs. It holds that place through the first trip with it, while others are
  // checked off, the one it was put under among them, and while the app closes and opens again.
  // Then the store's route knows it.
  @Test func aNewItemHoldsItsPlaceThroughTheFirstTrip() async throws {
    try await withShoppers { alex, sam in
      try await alex.enter(alex.market)
      try alex.shop(["Eggs", "Milk", "Bread", "Jam"], apart: 60)
      try await alex.clearCart()
      try await alex.leave()
      alex.time.advance(by: 86_400)
      try alex.add(["Jam", "Milk", "Eggs", "Bread", "Tofu"])
      try await alex.expect(["Eggs", "Milk", "Bread", "Jam", "Tofu"])
      try alex.drag("Tofu", before: "Bread")
      try await alex.expect(["Eggs", "Milk", "Tofu", "Bread", "Jam"])

      try await alex.enter(alex.market)
      try await alex.expect(["Eggs", "Milk", "Tofu", "Bread", "Jam"])
      for (name, rest) in [
        ("Eggs", ["Milk", "Tofu", "Bread", "Jam"]), ("Milk", ["Tofu", "Bread", "Jam"]),
      ] {
        alex.time.advance(by: 60)
        try alex.tap(name)
        try await alex.expect(rest)
        try await alex.relaunch()
        try await alex.expect(rest)
      }
      for name in ["Tofu", "Bread", "Jam"] {
        alex.time.advance(by: 60)
        try alex.tap(name)
      }
      try await alex.clearCart()

      // Sam's phone never had the drag's view, and learns the place from the trip alone.
      let trip = try alex.household.purchases()
      for name in ["Bread", "Tofu", "Milk"] {
        sam.time.advance(by: 1)
        try sam.household.add(name)
      }
      try sam.household.receive(trip)
      try await sam.enter(sam.market)
      try await sam.expect(["Milk", "Tofu", "Bread"])
    }
  }

  // The Main List holds still during a trip too. It takes its order up as it opens with nothing in
  // the cart, and an entry that comes back to the list returns to its place.
  @Test func theMainListHoldsStillDuringATrip() async throws {
    try await withShoppers { alex, sam in
      try sync(alex.phone, sam.phone)
      try alex.add(["Bread", "Eggs", "Milk"])
      try await alex.expect(["Bread", "Eggs", "Milk"])
      try alex.tap("Eggs")
      try await sam.enter(sam.market)
      try sam.shop(["Milk", "Jam", "Eggs", "Bread"], apart: 60)
      try await sam.clearCart()
      try alex.household.receive(try sam.household.purchases())
      try alex.add(["Jam"])
      try await alex.expect(["Bread", "Milk", "Jam"])
      alex.list.reopen()
      try await alex.expect(["Bread", "Milk", "Jam"])
      try await alex.relaunch()
      try await alex.expect(["Bread", "Milk", "Jam"])
      let carted = try #require(alex.list.contents?.inCart.first)
      alex.list.setInCart(carted, false)
      try await alex.expect(["Bread", "Eggs", "Milk", "Jam"])
      alex.list.reopen()
      try await alex.expect(["Milk", "Jam", "Eggs", "Bread"])
    }
  }

  // The Main List shows the other phone's drag at once, moving nothing else, even during a trip. A
  // store's view takes it up the next time it opens, which returning to the app counts as.
  @Test func anotherPhonesDragShowsOnTheMainListAtOnceAndInAStoreAsItOpens() async throws {
    try await withShoppers { alex, sam in
      try alex.add(["Bread", "Eggs", "Jam", "Milk"])
      try sync(alex.phone, sam.phone)
      try await sam.expect(["Bread", "Eggs", "Jam", "Milk"])
      try alex.tap("Eggs")
      try await alex.expect(["Bread", "Jam", "Milk"])
      try sam.drag("Milk", before: "Bread")
      try alex.phone.sync(with: sam.phone)
      try await alex.expectSoon(["Milk", "Bread", "Jam"])

      try await alex.pick(alex.market)
      try await alex.expect(["Milk", "Bread", "Jam"])
      sam.time.advance(by: 60)
      try sam.drag("Jam", before: "Milk")
      try alex.phone.sync(with: sam.phone)
      await until { alex.list.contents?.latestDrags.last?.time == milliseconds(sam.time.now) }
      try await alex.expect(["Milk", "Bread", "Jam"])
      alex.list.reopen()
      try await alex.expect(["Jam", "Milk", "Bread"])
    }
  }

  // While an entry is dragged, nothing that syncs changes the list under it. Letting go shows it.
  @Test(arguments: [false, true])
  func theListHoldsStillWhileAnEntryIsDragged(dropping: Bool) async throws {
    try await withShoppers { alex, sam in
      try alex.add(["Bread", "Eggs", "Milk"])
      try sync(alex.phone, sam.phone)
      try await alex.expect(["Bread", "Eggs", "Milk"])
      alex.list.setDragging(true)
      sam.time.advance(by: 1)
      try sam.household.add("Jam")
      try sam.household.removeEntry(RecordID.item(name: "Bread"))
      try alex.phone.sync(with: sam.phone)
      try await settle()
      #expect(alex.list.names == ["Bread", "Eggs", "Milk"])
      if dropping {
        try alex.drag("Milk", before: "Bread")
        #expect(alex.list.names == ["Milk", "Bread", "Eggs"])
        try await settle()
        #expect(alex.list.names == ["Milk", "Bread", "Eggs"])
      }
      alex.list.setDragging(false)
      try await alex.expectSoon(dropping ? ["Milk", "Eggs", "Jam"] : ["Eggs", "Milk", "Jam"])
      #expect(alex.list.failure == nil)
    }
  }

  // Dropping an entry that another phone took off the list meanwhile leaves it off.
  @Test func droppingAnEntryThatIsGoneChangesNothing() async throws {
    try await withShoppers { alex, sam in
      try alex.add(["Bread", "Eggs", "Milk"])
      try sync(alex.phone, sam.phone)
      try await alex.expect(["Bread", "Eggs", "Milk"])
      alex.list.setDragging(true)
      try sam.household.removeEntry(RecordID.item(name: "Milk"))
      try alex.phone.sync(with: sam.phone)
      try alex.drag("Milk", before: "Bread")
      alex.list.setDragging(false)
      try await alex.expect(["Bread", "Eggs"])
      #expect(alex.list.failure == nil)
      #expect(try alex.household.contents().latestDrags.isEmpty)
    }
  }

  // VoiceOver moves an entry without dragging it, only in the ways it can go.
  @Test func anEntryMovesWithoutDragging() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs", "Jam", "Milk"])
      try await alex.expect(["Bread", "Eggs", "Jam", "Milk"])
      let steps: [(name: String, move: ListModel.Move, moves: [ListModel.Move], names: [String])] =
        [
          ("Milk", .up, [.up, .toTop], ["Bread", "Eggs", "Milk", "Jam"]),
          ("Milk", .down, [.up, .down, .toTop, .toBottom], ["Bread", "Eggs", "Jam", "Milk"]),
          ("Bread", .toBottom, [.down, .toBottom], ["Eggs", "Jam", "Milk", "Bread"]),
          ("Milk", .toTop, [.up, .down, .toTop, .toBottom], ["Milk", "Eggs", "Jam", "Bread"]),
          ("Milk", .down, [.down, .toBottom], ["Eggs", "Milk", "Jam", "Bread"]),
        ]
      for (name, move, moves, names) in steps {
        let entry = try #require(alex.list.contents?.onList.first { $0.name == name })
        #expect(alex.list.moves(of: entry) == moves)
        alex.list.move(entry, move)
        try await alex.expect(names)
      }
      try await alex.relaunch()
      try await alex.expect(["Eggs", "Milk", "Jam", "Bread"])
    }
  }

  // Dropping an entry where it was teaches nothing.
  @Test func droppingAnEntryWhereItWasIsNoDrag() async throws {
    try await withShoppers { alex, _ in
      try alex.add(["Bread", "Eggs"])
      try await alex.expect(["Bread", "Eggs"])
      try alex.drag("Bread", before: "Eggs")
      try alex.drag("Bread", before: "Bread")
      try alex.drag("Eggs", before: nil)
      #expect(try alex.household.contents().latestDrags.isEmpty)
    }
  }

  // Lets the list's observation deliver what the phone holds.
  private func settle() async throws {
    try await Task.sleep(for: .milliseconds(50))
  }
}

extension Shopper {
  // Drags an entry on the list to just before another, or to the end for nil.
  func drag(_ name: String, before next: String?) throws {
    let id = RecordID.item(name: name)
    if let next {
      list.move(id, before: RecordID.item(name: next))
    } else {
      list.move(id, before: nil)
    }
    #expect(list.failure == nil)
  }

  // Waits for the list to show these names in order, which only its order tells from what it showed.
  fileprivate func expectSoon(_ names: [String]) async throws {
    await until { [list] in list.names == names }
    #expect(list.names == names)
  }
}
