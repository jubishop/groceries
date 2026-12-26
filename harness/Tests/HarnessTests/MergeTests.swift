import AppSync
import AppSyncHarness
import AppSyncPhone
import AppSyncServer
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Both phones edit while offline, then sync: each row of the sync design's merge outcomes, which
// hold whichever phone pushes first.
struct MergeTests {
  @Test func offlineEditsOnBothPhonesMerge() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.link.goOffline()
      ben.link.goOffline()
      ann.time.set(10)
      let eggs = try ann.add("Eggs")
      _ = try ann.household.editItem(milk, name: "Milk", note: "2%")
      ben.time.set(11)
      try ben.household.add("Bread")
      try ben.household.setInCart(milk, true)
      #expect(await ann.sync() == .offline)
      #expect(await ben.sync() == .offline)
      #expect(try ann.pendingEdits == 2)
      #expect(try ben.pendingEdits == 2)

      ann.link.reconnect()
      ben.link.reconnect()
      try await converge(ann, ben, on: server)
      #expect(try ben.entries() == (["Eggs", "Bread"], ["Milk"]))
      #expect(try ben.visible().inCart.first?.note == "2%")
      #expect(try ben.visible().onList.first?.id == eggs)
    }
  }

  @Test(arguments: [false, true])
  func theLaterWriteOfAFieldWins(laterPushesFirst: Bool) async throws {
    try await withMilk { server, ann, ben, milk in
      // Ben's edits are later.
      ann.time.set(10)
      _ = try ann.household.editItem(milk, name: "Milk", note: "Ann's")
      try ann.household.setInCart(milk, false)
      ben.time.set(20)
      _ = try ben.household.editItem(milk, name: "Milk", note: "Ben's")
      try ben.household.setInCart(milk, true)
      let (first, second) = laterPushesFirst ? (ben, ann) : (ann, ben)
      try await converge(first, second, on: server)
      #expect(try ann.entries() == ([], ["Milk"]))
      #expect(try ann.visible().inCart.first?.note == "Ben's")
    }
  }

  @Test func checkingAndEditingOneItemKeepsBoth() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(10)
      try ann.household.setInCart(milk, true)
      ben.time.set(11)
      #expect(try ben.household.editItem(milk, name: "MILK", note: "2%") == .saved(milk))
      try await converge(ann, ben, on: server)
      #expect(try ann.entries() == ([], ["MILK"]))
      #expect(try ann.visible().inCart.first?.note == "2%")
    }
  }

  @Test func theSameItemAddedOnBothPhonesIsOneItem() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        ann.link.goOffline()
        ben.link.goOffline()
        ann.time.set(10)
        try ann.household.add("Milk")
        ben.time.set(11)
        try ben.household.add(" milk ")
        ann.link.reconnect()
        ben.link.reconnect()
        try await converge(ann, ben, on: server)
        let contents = try ann.visible()
        #expect(contents.remembered.count == 1)
        #expect(contents.onList.count == 1)
        // Credited to the later add.
        #expect(contents.onList.first?.addedBy == "Ben")
        // Between two first-seen guesses at the name, the higher phone ID's wins.
        let winner = try ann.phoneID.uuidString > ben.phoneID.uuidString ? "Milk" : "milk"
        #expect(contents.onList.first?.name == winner)
      }
    }
  }

  @Test func aNoteEditedDuringAForgetStaysForgotten() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(10)
      try ann.household.forgetItem(milk)
      ben.time.set(11)
      _ = try ben.household.editItem(milk, name: "Milk", note: "2%")
      try await converge(ann, ben, on: server)
      #expect(try ann.visible().remembered.isEmpty)
      let item = try #require(try ann.record(.item, milk))
      #expect(item.deleted)
      #expect(item.string(.note) == "2%")
      #expect(try ann.entries() == ([], []))
    }
  }

  @Test func anAddLaterThanAForgetBringsTheItemBack() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      _ = try ann.household.editItem(milk, name: "Milk", note: "2%")
      try ann.household.setInCart(milk, true)
      try await converge(ann, ben, on: server)

      ann.time.set(10)
      try ann.household.forgetItem(milk)
      ben.time.set(11)
      #expect(try ben.household.add("Milk") == .added(milk))
      try await converge(ann, ben, on: server)
      #expect(try ann.entries() == (["Milk"], []))
      #expect(try ann.visible().onList.first?.note == "2%")
      #expect(try ann.visible().onList.first?.addedBy == "Ben")
    }
  }

  @Test func anUncheckAfterClearCartStaysCleared() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try await converge(ann, ben, on: server)

      ann.time.set(10)
      try ann.household.clearCart([milk])
      ben.time.set(11)
      try ben.household.setInCart(milk, false)
      try await converge(ann, ben, on: server)
      #expect(try ann.entries() == ([], []))
      #expect(try ann.remembered(milk)?.placement == .remembered)
      let purchases = try #require(try ben.history(of: milk)).purchases
      #expect(purchases.map(\.boughtBy) == ["Ann"])
    }
  }

  // Removing an entry takes it off the other phone's list or cart too, with no purchase, and its
  // item keeps its details there, which the other phone's add brings back.
  @Test(arguments: [false, true])
  func aRemovedEntryLeavesTheOtherPhoneToo(inCart: Bool) async throws {
    try await withMilk { server, ann, ben, milk in
      let costco = try ann.addStore("Costco")
      ann.time.set(5)
      _ = try ann.household.editItem(milk, note: "2%", stores: [costco])
      try ann.household.setInCart(milk, inCart)
      try await converge(ann, ben, on: server)
      #expect(try ben.entries() == (inCart ? ([], ["Milk"]) : (["Milk"], [])))
      let item = try #require(try ben.record(.item, milk))

      ann.time.set(10)
      try ann.household.removeEntry(milk)
      try await converge(ann, ben, on: server)
      #expect(try ben.entries() == ([], []))
      #expect(try ben.remembered(milk)?.placement == .remembered)
      #expect(try ben.record(.item, milk) == item)
      #expect(try ben.records().filter { $0.type == .purchase }.isEmpty)

      ben.time.set(20)
      #expect(try ben.household.add("Milk") == .added(milk))
      try await converge(ann, ben, on: server)
      #expect(try ann.entries() == (["Milk"], []))
      let returned = try #require(try ann.visible().onList.first)
      #expect(returned.note == "2%")
      #expect(returned.addedBy == "Ben")
      #expect(try ann.record(.item, milk)?.ids(.stores) == [costco])
    }
  }

  @Test func bothClearingTheSameCartedEntryRecordsOnePurchase() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try await converge(ann, ben, on: server)

      ann.link.goOffline()
      ben.link.goOffline()
      ann.time.set(10)
      try ann.household.clearCart([milk])
      ben.time.set(11)
      try ben.household.clearCart([milk])
      ann.link.reconnect()
      ben.link.reconnect()
      try await converge(ann, ben, on: server)
      #expect(try ann.entries() == ([], []))
      // Credited to whoever moved it into the cart, at the time they did.
      let purchases = try #require(try ben.history(of: milk)).purchases
      #expect(purchases.map(\.boughtBy) == ["Ann"])
      #expect(purchases.map(\.boughtAt) == [PhoneTime.start.addingTimeInterval(5)])
      #expect(try ann.remembered(milk)?.timesBought == 1)
    }
  }

  // Both add Milk offline, and Ann's phone clears her cart before it learns of Ben's later add. The
  // purchase each records of it holds a different add, of which both phones keep the later.
  @Test(arguments: [false, true])
  func clearingTheSameCartedEntryWithDifferentAddsKeepsTheLater(annPushesFirst: Bool) async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        try await converge(ann, ben, on: server)
        ben.link.goOffline()
        ann.time.set(10)
        let milk = try ann.add("Milk")
        ben.time.set(11)
        #expect(try ben.add("Milk") == milk)
        ann.time.set(12)
        try ann.household.setInCart(milk, true)
        #expect(await ann.sync() == .synced)

        ann.link.goOffline()
        ben.link.reconnect()
        #expect(await ben.sync() == .synced)
        #expect(try ann.record(.entry, milk)?.id(.addedBy) == ann.member)
        #expect(try ben.record(.entry, milk)?.id(.addedBy) == ben.member)
        ben.link.goOffline()
        ann.time.set(20)
        try ann.household.clearCart([milk])
        ben.time.set(21)
        try ben.household.clearCart([milk])
        ann.link.reconnect()
        ben.link.reconnect()
        let (first, second) = annPushesFirst ? (ann, ben) : (ben, ann)
        try await converge(first, second, on: server)
        for phone in [ann, ben] {
          let purchases = try #require(try phone.history(of: milk)).purchases
          #expect(purchases.map(\.boughtBy) == ["Ann"])
          #expect(purchases.map(\.added?.by) == ["Ben"])
          #expect(purchases.map(\.added?.at) == [PhoneTime.start.addingTimeInterval(11)])
          #expect(phone.reporter.reported.isEmpty)
        }
      }
    }
  }

  // Ben's build doesn't record who added what a purchase is of. Whichever phone's copy of a purchase
  // arrives first, the add that Ann's names stays.
  @Test(arguments: [false, true])
  func anOlderBuildLosesNoAdd(olderPushesFirst: Bool) async throws {
    try await withMilk { server, ann, ben, milk in
      let adds: Set<FieldName> = [.addedBy, .addedAt]
      ben.link.hide([.purchase: adds])
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try await converge(ann, ben, on: server)

      ann.link.goOffline()
      ben.link.goOffline()
      ann.time.set(10)
      try ann.household.clearCart([milk])
      ben.time.set(11)
      try ben.household.clearCart([milk])
      ann.link.reconnect()
      ben.link.reconnect()
      for phone in olderPushesFirst ? [ben, ann, ben] : [ann, ben, ann] {
        #expect(await phone.sync() == .synced)
      }
      let purchases = try await server.feed(of: ann).records.filter { $0.type == .purchase }
      #expect(purchases.map { $0.id(.addedBy) } == [try ann.member])
      let shown = try #require(try ann.history(of: milk)).purchases
      #expect(shown.map(\.added?.by) == ["Ann"])
      #expect(shown.map(\.added?.at) == [PhoneTime.start])
      #expect(ann.reporter.reported.isEmpty)
      #expect(ben.reporter.reported.isEmpty)
    }
  }

  @Test func aStoresAddressChangedOnBothPhonesKeepsTheLaterWithItsCoordinates() async throws {
    try await withMilk { server, ann, ben, _ in
      let costco = try ann.addStore("Costco")
      try await converge(ann, ben, on: server)

      ann.time.set(10)
      try ann.write { edit in
        edit.write(
          .store,
          costco,
          [.address: .string("1 Main St"), .latitude: .number(37.5), .longitude: .number(-122.25)]
        )
      }
      ben.time.set(11)
      try ben.write { edit in
        edit.write(
          .store,
          costco,
          [.address: .string("2 Oak Ave"), .latitude: .number(38.5), .longitude: .number(-121.25)]
        )
      }
      try await converge(ann, ben, on: server)
      let store = try #require(try ann.record(.store, costco))
      #expect(store.string(.address) == "2 Oak Ave")
      #expect(store.value(.latitude) == .number(38.5))
      #expect(store.value(.longitude) == .number(-121.25))
    }
  }

  @Test func theSameStoreNameOnBothPhonesMakesTwoStores() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        ann.link.goOffline()
        let first = try ann.addStore("Costco")
        ben.time.set(5)
        let second = try ben.addStore("Costco")
        ann.link.reconnect()
        try await converge(ann, ben, on: server)
        #expect(first != second)
        let stores = try ann.records().filter { $0.type == .store }
        #expect(stores.map { $0.string(.name) } == ["Costco", "Costco"])
      }
    }
  }
}

// Removing an entry, forgetting an item, or deleting a store on one phone while the other uses it.
struct DeletionRaceTests {
  @Test(arguments: [false, true])
  func anEntryRemovedWhileTheOtherPhoneCartsItStaysRemoved(removerPushesFirst: Bool) async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(10)
      try ann.household.removeEntry(milk)
      ben.time.set(11)
      try ben.household.setInCart(milk, true)
      let (first, second) = removerPushesFirst ? (ann, ben) : (ben, ann)
      try await converge(first, second, on: server)
      #expect(try ben.entries() == ([], []))
      #expect(try ben.remembered(milk)?.placement == .remembered)
      #expect(try ben.history(of: milk)?.purchases.isEmpty == true)
    }
  }

  @Test(arguments: [false, true])
  func anItemForgottenWhileTheOtherPhoneCartsItStaysForgotten(forgetterPushesFirst: Bool)
    async throws
  {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(10)
      try ann.household.forgetItem(milk)
      ben.time.set(11)
      try ben.household.setInCart(milk, true)
      let (first, second) = forgetterPushesFirst ? (ann, ben) : (ben, ann)
      try await converge(first, second, on: server)
      // The entry names a forgotten item, so it counts as deleted.
      #expect(try ann.entries() == ([], []))
      #expect(try ann.visible().remembered.isEmpty)
      #expect(try ann.record(.entry, milk)?.bool(.checked) == true)
    }
  }

  @Test func anItemForgottenWhileTheOtherPhoneRenamesItMovesToTheNewName() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(10)
      let oatMilk = RecordID.item(name: "Oat Milk")
      #expect(try ann.household.editItem(milk, name: "Oat Milk", note: "") == .saved(oatMilk))
      ben.time.set(11)
      try ben.household.forgetItem(milk)
      try await converge(ann, ben, on: server)
      // The forget lands on the item the rename left behind.
      #expect(try ben.entries() == (["Oat Milk"], []))
      #expect(try ben.visible().remembered.map(\.id) == [oatMilk])
      #expect(try ben.record(.item, milk)?.deleted == true)
    }
  }

  @Test func aStoreDeletedWhileTheOtherPhoneMarksAnItemWithItIsIgnored() async throws {
    try await withMilk { server, ann, ben, milk in
      let costco = try ann.addStore("Costco")
      try await converge(ann, ben, on: server)

      ann.time.set(10)
      try ann.write { edit in edit.write(.store, costco, [.deleted: .bool(true)]) }
      ben.time.set(11)
      try ben.write { edit in edit.write(.item, milk, [.stores: .idSet([costco])]) }
      try await converge(ann, ben, on: server)
      // The item names a deleted store, which readers leave out of its stores.
      #expect(try ann.record(.store, costco)?.deleted == true)
      #expect(try ann.record(.item, milk)?.ids(.stores) == [costco])
      #expect(try ann.entries() == (["Milk"], []))
    }
  }
}

// Purchase history as phones record it: Clear cart's purchases reach the other phone, and an
// item's history follows it through a rename, a forget, and adding its name again.
struct HistoryTests {
  @Test func purchasesFollowTheItemAcrossPhones() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      ann.time.set(6)
      try ann.household.clearCart([milk])
      try await converge(ann, ben, on: server)
      let bought = try #require(try ben.remembered(milk)?.lastPurchase)
      #expect(bought.boughtBy == "Ann")
      #expect(bought.boughtAt == PhoneTime.start.addingTimeInterval(5))

      // Ben renames the item, which carries its purchases to the new name.
      ben.time.set(20)
      let oatMilk = RecordID.item(name: "Oat Milk")
      #expect(try ben.household.editItem(milk, name: "Oat Milk", note: "") == .saved(oatMilk))
      try await converge(ann, ben, on: server)
      #expect(try ann.history(of: oatMilk)?.purchases == [bought])
      #expect(try ann.history(of: milk) == nil)

      // Ann forgets it, and Ben adds it again, which brings its history back.
      ann.time.set(30)
      try ann.household.forgetItem(oatMilk)
      try await converge(ann, ben, on: server)
      #expect(try ben.visible().remembered.isEmpty)
      ben.time.set(40)
      try ben.household.add("Oat Milk")
      // The name renamed away counts its purchases from before the rename too.
      ben.time.set(41)
      try ben.household.add("Milk")
      try await converge(ann, ben, on: server)
      #expect(try ann.entries() == (["Oat Milk", "Milk"], []))
      #expect(try ann.history(of: oatMilk)?.purchases == [bought])
      #expect(try ann.history(of: milk)?.purchases == [bought])
    }
  }

  @Test func purchasesOnBothPhonesCountInOneHistory() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try ann.household.clearCart([milk])
      try await converge(ann, ben, on: server)

      ben.time.set(20)
      try ben.household.add("Milk")
      try ben.household.setInCart(milk, true)
      try ben.household.clearCart([milk])
      try await converge(ann, ben, on: server)
      let purchases = try #require(try ann.history(of: milk)).purchases
      #expect(purchases.map(\.boughtBy) == ["Ben", "Ann"])
      #expect(try ann.remembered(milk)?.timesBought == 2)
    }
  }
}

// Renames racing other edits on the two phones: every purchase counts once in the history of the
// item it belongs to.
struct RenameRaceTests {
  // Each phone renames a different item to one new name, and each links its own old item to it,
  // so the new item counts both old items' purchases.
  @Test func twoRenamesIntoOneNameKeepBothHistories() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try ann.household.clearCart([milk])
      ann.time.set(6)
      let cream = try ann.add("Cream")
      try ann.household.setInCart(cream, true)
      try ann.household.clearCart([cream])
      try await converge(ann, ben, on: server)

      let dairy = RecordID.item(name: "Dairy")
      ann.time.set(10)
      #expect(try ann.household.editItem(milk, name: "Dairy", note: "") == .saved(dairy))
      ben.time.set(11)
      #expect(try ben.household.editItem(cream, name: "Dairy", note: "") == .saved(dairy))
      try await converge(ann, ben, on: server)
      #expect(try ann.visible().remembered.map(\.name) == ["Dairy"])
      let purchases = try #require(try ben.history(of: dairy)).purchases
      #expect(purchases.map(\.boughtAt) == [6, 5].map { PhoneTime.start.addingTimeInterval($0) })
      #expect(try ann.remembered(dairy)?.timesBought == 2)
    }
  }

  // One phone renames an item in the cart while the other clears the cart. The moved entry stays
  // in the cart, and clearing it again records the same buy under the new name, which counts once.
  @Test func aRenameRacingClearCartCountsThePurchaseOnce() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try await converge(ann, ben, on: server)

      let oatMilk = RecordID.item(name: "Oat Milk")
      ann.time.set(10)
      #expect(try ann.household.editItem(milk, name: "Oat Milk", note: "") == .saved(oatMilk))
      ben.time.set(11)
      try ben.household.clearCart([milk])
      try await converge(ann, ben, on: server)
      #expect(try ben.entries() == ([], ["Oat Milk"]))

      ben.time.set(20)
      try ben.household.clearCart([oatMilk])
      try await converge(ann, ben, on: server)
      #expect(try ann.entries() == ([], []))
      let purchases = try #require(try ann.history(of: oatMilk)).purchases
      #expect(purchases.map(\.boughtBy) == ["Ann"])
      #expect(purchases.map(\.boughtAt) == [PhoneTime.start.addingTimeInterval(5)])
      #expect(try ben.remembered(oatMilk)?.timesBought == 1)
    }
  }

  // One phone renames an item while the other, which hasn't seen the rename, buys it under its old
  // name. The new item counts that purchase until the old name is added again and counts it.
  @Test func aPurchaseByAPhoneThatMissedTheRenameCountsTowardTheNewName() async throws {
    try await withMilk { server, ann, ben, milk in
      let oatMilk = RecordID.item(name: "Oat Milk")
      ann.time.set(10)
      #expect(try ann.household.editItem(milk, name: "Oat Milk", note: "") == .saved(oatMilk))
      ben.time.set(11)
      try ben.household.setInCart(milk, true)
      try ben.household.clearCart([milk])
      try await converge(ann, ben, on: server)
      let bought = try #require(try ann.remembered(oatMilk)?.lastPurchase)
      #expect(bought.boughtAt == PhoneTime.start.addingTimeInterval(11))

      ann.time.set(20)
      try ann.household.add("Milk")
      try await converge(ann, ben, on: server)
      #expect(try ben.history(of: milk)?.purchases == [bought])
      #expect(try ben.history(of: oatMilk)?.purchases == [])
    }
  }

  // Each phone renames the same item to a different name. Both new items stay, and the later
  // rename's link wins, so only its item counts the old item's purchases.
  @Test func oneItemRenamedToTwoNamesCountsItsPurchasesInTheLater() async throws {
    try await withMilk { server, ann, ben, milk in
      ann.time.set(5)
      try ann.household.setInCart(milk, true)
      try ann.household.clearCart([milk])
      try await converge(ann, ben, on: server)

      let oatMilk = RecordID.item(name: "Oat Milk")
      let soyMilk = RecordID.item(name: "Soy Milk")
      ann.time.set(10)
      #expect(try ann.household.editItem(milk, name: "Oat Milk", note: "") == .saved(oatMilk))
      ben.time.set(11)
      #expect(try ben.household.editItem(milk, name: "Soy Milk", note: "") == .saved(soyMilk))
      try await converge(ann, ben, on: server)
      #expect(try ann.visible().remembered.map(\.name) == ["Oat Milk", "Soy Milk"])
      #expect(try ann.remembered(oatMilk)?.timesBought == 0)
      #expect(try ann.remembered(soyMilk)?.timesBought == 1)
    }
  }
}

// Runs `body` while the server runs, after both phones have synced Milk on the list, added by Ann.
// Phones sync only when a test says, so edits made before `converge` are concurrent.
func withMilk(
  _ body: @Sendable (TestServer, TestPhone, TestPhone, UUID) async throws -> Void
) async throws {
  try await withPhones { server, ann, ben in
    try await server.session([ann, ben]) {
      let milk = try ann.add("Milk")
      try await converge(ann, ben, on: server)
      try await body(server, ann, ben, milk)
    }
  }
}

extension TestPhone {
  // Adds a store, as the store screens will, and returns its ID.
  func addStore(_ name: String) throws -> UUID {
    let id = UUID()
    try write { edit in
      edit.write(
        .store,
        id,
        [.name: .string(name), .includesItemsWithoutStores: .bool(true), .deleted: .bool(false)]
      )
    }
    return id
  }
}
