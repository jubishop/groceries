import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Both phones edit while offline, then sync: each row of the sync design's merge outcomes, which
// hold whichever phone pushes first.
struct MergeTests {
  @Test func offlineEditsOnBothPhonesMerge() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let weekly = try ann.household.createList(named: "Weekly")
        try await converge(ann, ben, on: server)

        ann.link.goOffline()
        ben.link.goOffline()
        ann.time.set(10)
        try ann.household.add("Milk", to: weekly)
        let costco = try ann.household.createList(named: "Costco")
        try ann.household.add("Paper Towels", to: costco)
        ben.time.set(11)
        try ben.household.add("Eggs", to: weekly)
        try ben.household.renameList(weekly, to: "Weekly Shop")
        #expect(await ann.sync() == .offline)
        #expect(await ben.sync() == .offline)
        #expect(try ann.pendingEdits == 3)
        #expect(try ben.pendingEdits == 2)

        ann.link.reconnect()
        ben.link.reconnect()
        try await converge(ann, ben, on: server)
        #expect(try ann.visible().lists.map(\.name) == ["Weekly Shop", "Costco"])
        #expect(try ann.entries(weekly).onList == ["Milk", "Eggs"])
        #expect(try ben.entries(costco).onList == ["Paper Towels"])
      }
    }
  }

  @Test func checkingAndEditingOneItemKeepsBoth() async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      ann.time.set(10)
      try ann.household.setInCart(milk, true)
      ben.time.set(11)
      #expect(try ben.household.editItem(milk, name: "MILK", note: "2%") == .saved(milk))
      try await converge(ann, ben, on: server)
      #expect(try ann.entries(listID) == ([], ["MILK"]))
      #expect(try ann.list(named: "Weekly")?.inCart.first?.note == "2%")
    }
  }

  @Test(arguments: [false, true])
  func theLaterWriteOfAFieldWins(laterPushesFirst: Bool) async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      // Ben's edits are later.
      ann.time.set(10)
      try ann.household.renameList(listID, to: "Ann's")
      try ann.household.setInCart(milk, false)
      ben.time.set(20)
      try ben.household.renameList(listID, to: "Ben's")
      try ben.household.setInCart(milk, true)
      let (first, second) = laterPushesFirst ? (ben, ann) : (ann, ben)
      try await converge(first, second, on: server)
      #expect(try ann.visible().lists.map(\.name) == ["Ben's"])
      #expect(try ann.entries(listID) == ([], ["Milk"]))
    }
  }

  @Test func aNoteEditedDuringAForgetStaysForgotten() async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      ann.time.set(10)
      try ann.household.forgetItem(milk)
      ben.time.set(11)
      _ = try ben.household.editItem(milk, name: "Milk", note: "2%")
      try await converge(ann, ben, on: server)
      #expect(try ann.list(named: "Weekly")?.remembered.isEmpty == true)
      let item = try #require(try ann.record(.item, milk))
      #expect(item.deleted)
      #expect(item.string(.note) == "2%")
      #expect(try ann.entries(listID) == ([], []))
    }
  }

  @Test func anAddLaterThanAForgetBringsTheItemBack() async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      ann.time.set(5)
      _ = try ann.household.editItem(milk, name: "Milk", note: "2%")
      try ann.household.setInCart(milk, true)
      try await converge(ann, ben, on: server)

      ann.time.set(10)
      try ann.household.forgetItem(milk)
      ben.time.set(11)
      #expect(try ben.household.add("Milk", to: listID) == .added(milk))
      try await converge(ann, ben, on: server)
      #expect(try ann.entries(listID) == (["Milk"], []))
      #expect(try ann.list(named: "Weekly")?.onList.first?.note == "2%")
      #expect(try ann.list(named: "Weekly")?.onList.first?.addedBy == "Ben")
    }
  }

  @Test func anUncheckAfterClearCartStaysCleared() async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try await converge(ann, ben, on: server)

      ann.time.set(10)
      try ann.household.clearCart([milk])
      ben.time.set(11)
      try ben.household.setInCart(milk, false)
      try await converge(ann, ben, on: server)
      #expect(try ann.entries(listID) == ([], []))
      #expect(try ann.list(named: "Weekly")?.remembered.map(\.placement) == [.remembered])
    }
  }

  @Test func twoReordersKeepTheLater() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let ids = try ["A", "B", "C"].map { try ann.household.createList(named: $0) }
        try await converge(ann, ben, on: server)
        ann.time.set(10)
        try ann.household.orderLists([ids[2], ids[1], ids[0]])
        // A list made before the later reorder follows it.
        ann.time.set(11)
        try ann.household.createList(named: "D")
        ben.time.set(12)
        try ben.household.orderLists([ids[1], ids[0], ids[2]])
        try await converge(ann, ben, on: server)
        #expect(try ann.visible().lists.map(\.name) == ["B", "A", "C", "D"])
      }
    }
  }

  @Test func theSameItemAddedOnBothPhonesIsOneItem() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let listID = try ann.household.createList(named: "Weekly")
        try await converge(ann, ben, on: server)
        ann.link.goOffline()
        ben.link.goOffline()
        ann.time.set(10)
        try ann.household.add("Milk", to: listID)
        ben.time.set(11)
        try ben.household.add(" milk ", to: listID)
        ann.link.reconnect()
        ben.link.reconnect()
        try await converge(ann, ben, on: server)
        let contents = try #require(try ann.list(named: "Weekly"))
        #expect(contents.remembered.count == 1)
        #expect(contents.onList.count == 1)
        // Credited to the later add.
        #expect(contents.onList.first?.addedBy == "Ben")
        #expect(["Milk", "milk"].contains(contents.onList.first?.name ?? ""))
      }
    }
  }

  @Test func theSameListNameOnBothPhonesMakesTwoLists() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        ann.link.goOffline()
        try ann.household.createList(named: "Costco")
        ben.time.set(5)
        try ben.household.createList(named: "Costco")
        ann.link.reconnect()
        try await converge(ann, ben, on: server)
        #expect(try ann.visible().lists.map(\.name) == ["Costco", "Costco"])
      }
    }
  }
}

// Deleting a list, section, or store on one phone while the other edits in it.
struct DeletionRaceTests {
  @Test(arguments: [false, true])
  func aListDeletedDuringEditsStaysDeleted(deleterPushesFirst: Bool) async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      ann.time.set(10)
      try ann.household.deleteList(listID)
      ben.time.set(11)
      try ben.household.renameList(listID, to: "Renamed")
      try ben.household.add("Eggs", to: listID)
      try ben.household.setInCart(milk, true)
      let (first, second) = deleterPushesFirst ? (ann, ben) : (ben, ann)
      try await converge(first, second, on: server)
      #expect(try ann.visible() == Visible(lists: [], contents: []))
      #expect(try ann.record(.list, listID)?.deleted == true)
      #expect(try ann.record(.list, listID)?.string(.name) == "Renamed")
    }
  }

  @Test func aSectionDeletedWhileAnItemMovesIntoItLeavesTheItemUnsorted() async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      let dairy = UUID()
      try ann.write { edit in
        edit.write(.section, dairy, [.listID: .id(listID)], clock: edit.zero)
        edit.write(.section, dairy, [.name: .string("Dairy")])
        edit.write(.list, listID, [.sectionOrder: .ids([dairy])])
      }
      try await converge(ann, ben, on: server)
      #expect(try ben.record(.section, dairy)?.string(.name) == "Dairy")

      ann.time.set(10)
      try ann.write { edit in edit.write(.section, dairy, [.deleted: .bool(true)]) }
      ben.time.set(11)
      try ben.write { edit in edit.write(.item, milk, [.sectionID: .id(dairy)]) }
      try await converge(ann, ben, on: server)
      // The item names a deleted section, which readers show as Unsorted.
      #expect(try ann.record(.section, dairy)?.deleted == true)
      #expect(try ann.record(.item, milk)?.id(.sectionID) == dairy)
      #expect(try ann.entries(listID) == (["Milk"], []))
    }
  }

  @Test func aStoreDeletedWhileAnotherPhoneUsesItIsIgnored() async throws {
    try await withShoppingList { server, ann, ben, listID, milk in
      let costco = UUID()
      try ann.write { edit in edit.write(.store, costco, [.name: .string("Costco")]) }
      try await converge(ann, ben, on: server)

      ann.time.set(10)
      try ann.write { edit in edit.write(.store, costco, [.deleted: .bool(true)]) }
      ben.time.set(11)
      let order = RecordID.storeOrder(listID: listID, storeID: costco)
      try ben.write { edit in
        edit.write(.item, milk, [.stores: .idSet([costco])])
        edit.write(.storeOrder, order, [.listID: .id(listID), .storeID: .id(costco)], clock: edit.zero)
        edit.write(.storeOrder, order, [.sectionOrder: .ids([]), .deleted: .bool(false)])
      }
      try await converge(ann, ben, on: server)
      // The item names a deleted store, so it is available anywhere, and the store's order counts
      // as deleted with it.
      #expect(try ann.record(.store, costco)?.deleted == true)
      #expect(try ann.record(.item, milk)?.ids(.stores) == [costco])
      #expect(try ann.record(.storeOrder, order)?.id(.storeID) == costco)
      #expect(try ann.entries(listID) == (["Milk"], []))
    }
  }
}

// Runs `body` while the server runs, after both phones have synced a list named Weekly with Milk
// on it. Phones sync only when a test says, so edits made before `converge` are concurrent.
func withShoppingList(
  _ body: @Sendable (TestServer, TestPhone, TestPhone, UUID, UUID) async throws -> Void
) async throws {
  try await withPhones { server, ann, ben in
    try await server.session([ann, ben]) {
      let listID = try ann.household.createList(named: "Weekly")
      guard case .added(let milk) = try ann.household.add("Milk", to: listID) else {
        Issue.record("Milk wasn't added")
        return
      }
      try await converge(ann, ben, on: server)
      try await body(server, ann, ben, listID, milk)
    }
  }
}
