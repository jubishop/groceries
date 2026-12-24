import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

struct NamingTests {
  @Test func firstNameMakesTheMember() throws {
    try withHousehold(named: false) { household, _ in
      #expect(try household.memberName() == nil)
      #expect(try household.syncState() == nil)
      try household.setName("  Alex \n")
      let state = try #require(try household.syncState())
      #expect(try household.memberName() == "Alex")
      let member = try #require(try household.record(.member, state.memberID))
      #expect(member.fields[.name]?.clock.member == state.memberID)
      #expect(member.fields[.name]?.clock.time ?? 0 > 0)
    }
  }

  @Test func renamingKeepsTheMember() throws {
    try withHousehold { household, _ in
      let member = try household.member()
      try household.setName("Sam")
      #expect(try household.member() == member)
      #expect(try household.memberName() == "Sam")
    }
  }

  @Test func refusesAnEmptyOrLongName() throws {
    try withHousehold(named: false) { household, _ in
      #expect(throws: Household.Failure.invalidName) { try household.setName("  ") }
      #expect(throws: Household.Failure.invalidName) {
        try household.setName(String(repeating: "a", count: 41))
      }
      let state = try household.syncState()
      #expect(state == nil)
    }
  }

  @Test func editsWaitForAName() throws {
    try withHousehold(named: false) { household, _ in
      #expect(throws: Household.Failure.unnamed) { try household.add("Milk") }
    }
  }
}

struct ClockTests {
  @Test func oneActionStampsEveryWriteWithOneClock() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      try household.setInCart(milk, true)
      time.advance(by: 60)
      try household.clearCart([milk])
      let entry = try #require(try household.record(.entry, milk))
      let clock = try #require(entry.fields[.deleted]?.clock)
      #expect(clock.time == milliseconds(time.now))
      let purchase = try #require(try household.purchases().first)
      // Its fields that never change take the zero clock, and its add keeps the entry's.
      let adds: Set<FieldName> = [.addedBy, .addedAt]
      for (field, written) in purchase.fields where !adds.contains(field) {
        #expect(written.clock == .zero(member: clock.member), "\(field)")
      }
      let state = try #require(try household.syncState())
      #expect(state.latest == LatestClock(time: clock.time, counter: clock.counter))
    }
  }

  @Test func aNewEditFollowsEveryClockItHasSeen() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      // Another phone's clock runs an hour ahead.
      let ahead = SyncClock(
        time: milliseconds(time.now) + 3_600_000,
        counter: 4,
        member: otherMember
      )
      try household.receive(record(.item, milk, ahead, [.note: .string("Theirs")]))
      _ = try household.editItem(milk, name: "Milk", note: "Ours")
      let note = try #require(try household.record(.item, milk)?.fields[.note])
      #expect(note.value == .string("Ours"))
      #expect(note.clock > ahead)
    }
  }

  // Sync keeps its own columns in `syncState`, which an edit keeps.
  @Test func anEditKeepsTheSyncStateItDoesNotWrite() throws {
    try withHousehold { household, _ in
      let progress = SyncProgress(registered: true, cursor: "page 3", reconciling: true)
      try household.database.writer.write { db in try progress.save(db) }
      try household.add("Milk")
      #expect(try household.read { db in try SyncProgress.fetch(db) } == progress)
    }
  }
}

// The household has one list, and an item's ID derives from its name alone.
struct OneListTests {
  @Test func anItemsIDDerivesFromItsNameAlone() throws {
    try withHousehold { household, _ in
      #expect(try household.add(" Milk ") == .added(RecordID.item(name: "milk")))
      let item = try #require(try household.record(.item, RecordID.item(name: "MILK")))
      #expect(item.string(.name) == "Milk")
      #expect(Set(item.fields.keys) == [.name, .deleted])
    }
  }

  // Another phone's add of the same name, in any case, is the same item on the same list.
  @Test func everyPhonesAddsShareOneList() throws {
    try withHousehold { household, _ in
      try household.add("Milk")
      let eggs = RecordID.item(name: "Eggs")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(
        record(.member, otherMember, clock, [.name: .string("Sam")]),
        record(.item, eggs, .zero(member: otherMember), [.name: .string("eggs")]),
        record(.item, eggs, clock, [.deleted: .bool(false)]),
        record(
          .entry,
          eggs,
          clock,
          [
            .checked: .bool(false), .addedBy: .id(otherMember), .addedAt: .integer(1),
            .deleted: .bool(false),
          ]
        )
      )
      let contents = try household.contents()
      #expect(contents.onList.map(\.name) == ["eggs", "Milk"])
      #expect(contents.onList.map(\.addedBy) == ["Sam", "Alex"])
      #expect(try household.add("EGGS") == .alreadyOnList(name: "eggs"))
      #expect(try household.contents().remembered.count == 2)
    }
  }
}

struct EntryTests {
  @Test func addingANewItemWritesItsNameAsAGuessAtTheZeroClock() throws {
    try withHousehold { household, time in
      time.advance(by: 60)
      let id = RecordID.item(name: "Milk")
      #expect(try household.add("Milk") == .added(id))
      let member = try household.member()
      let item = try #require(try household.record(.item, id))
      #expect(item.fields[.name] == SyncField(.string("Milk"), clock: .zero(member: member)))
      #expect(item.fields[.note] == nil)
      #expect(item.fields[.deleted]?.value == .bool(false))
      #expect(item.fields[.deleted]?.clock.time ?? 0 > 0)
      let contents = try household.contents()
      #expect(contents.onList.map(\.name) == ["Milk"])
      #expect(contents.onList.first?.addedBy == "Alex")
      #expect(contents.onList.first?.addedAt == time.now)
    }
  }

  @Test func addingWithANoteSetsIt() throws {
    try withHousehold { household, _ in
      let id = RecordID.item(name: "Milk")
      try household.add("Milk", note: " 2% ")
      let item = try #require(try household.record(.item, id))
      #expect(item.string(.note) == "2%")
      #expect(item.fields[.note]?.clock.time ?? 0 > 0)
      try household.add("Eggs", note: "")
      #expect(try household.record(.item, RecordID.item(name: "Eggs"))?.fields[.note] == nil)
    }
  }

  @Test func addingAnUncheckedEntryAgainChangesOnlyAGivenNote() throws {
    try withHousehold { household, _ in
      try household.add("Milk")
      let before = try household.syncState()
      #expect(try household.add("MILK") == .alreadyOnList(name: "Milk"))
      #expect(try household.syncState() == before)
      #expect(try household.add("milk", note: "2%") == .alreadyOnList(name: "Milk"))
      #expect(try household.contents().onList.map(\.note) == ["2%"])
    }
  }

  @Test func addingAnEntryInTheCartMovesItBackAsANewAddition() throws {
    try withHousehold { household, time in
      let id = RecordID.item(name: "Milk")
      // Another phone added it a day ago.
      let addedAt = milliseconds(time.now) - 86_400_000
      let clock = SyncClock(time: addedAt, counter: 0, member: otherMember)
      try household.receive(
        record(.member, otherMember, clock, [.name: .string("Sam")]),
        record(.item, id, clock, [.name: .string("Milk"), .note: .string("2%")]),
        record(
          .entry,
          id,
          clock,
          [.checked: .bool(true), .addedBy: .id(otherMember), .addedAt: .integer(addedAt)]
        )
      )
      #expect(try household.contents().inCart.first?.addedBy == "Sam")
      #expect(try household.add("milk") == .added(id))
      let contents = try household.contents()
      #expect(contents.inCart.isEmpty)
      let entry = try #require(contents.onList.first)
      #expect(entry.name == "Milk")
      #expect(entry.note == "2%")
      #expect(entry.addedBy == "Alex")
      #expect(entry.addedAt == time.now)
    }
  }

  @Test func movingToTheCartCreditsTheMemberAndTheTime() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      try household.add("Eggs")
      time.advance(by: 60)
      try household.setInCart(milk, true)
      var contents = try household.contents()
      #expect(contents.onList.map(\.name) == ["Eggs"])
      #expect(contents.inCart.map(\.name) == ["Milk"])
      let entry = try #require(try household.record(.entry, milk))
      let member = try household.member()
      #expect(entry.id(.cartedBy) == member)
      #expect(entry.integer(.cartedAt) == milliseconds(time.now))
      try household.setInCart(milk, false)
      contents = try household.contents()
      #expect(Set(contents.onList.map(\.name)) == ["Eggs", "Milk"])
      #expect(contents.inCart.isEmpty)
    }
  }

  @Test func clearCartRemovesOnlyTheCartsEntriesAndRemembersTheirItems() throws {
    try withHousehold { household, _ in
      let milk = RecordID.item(name: "Milk")
      let eggs = RecordID.item(name: "Eggs")
      try household.add("Milk")
      try household.add("Eggs")
      try household.setInCart(milk, true)
      try household.clearCart([milk, eggs])
      let contents = try household.contents()
      #expect(contents.onList.map(\.name) == ["Eggs"])
      #expect(contents.inCart.isEmpty)
      #expect(contents.remembered.map(\.name) == ["Eggs", "Milk"])
      #expect(contents.remembered.map(\.placement) == [.onList, .remembered])
    }
  }

  // Removing an entry writes only that it is deleted, so its item keeps its details and history, and
  // adding the name again brings them back.
  @Test(arguments: [false, true])
  func removingAnEntryKeepsItsItemAndRecordsNoPurchase(inCart: Bool) throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      let storeID = uuid("6C000000-0000-4000-8000-0000000000D0")
      let photo = String(repeating: "b", count: 64)
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(
        record(.store, storeID, clock, [.name: .string("Costco")]),
        record(.item, milk, clock, [.photo: .string(photo)])
      )
      try household.add("Milk", note: "2%", stores: [storeID])
      // Bought once before.
      try household.setInCart(milk, true)
      try household.clearCart([milk])
      time.advance(by: 60)
      try household.add("Milk")
      try household.add("Eggs")
      try household.setInCart(milk, inCart)
      let item = try household.record(.item, milk)
      let history = try household.history(of: milk)
      var entry = try #require(try household.record(.entry, milk))

      time.advance(by: 60)
      try household.removeEntry(milk)
      let contents = try household.contents()
      #expect(contents.onList.map(\.name) == ["Eggs"])
      #expect(contents.inCart.isEmpty)
      let remembered = try #require(contents.remembered.first { $0.id == milk })
      #expect(remembered.placement == .remembered)
      #expect(remembered.note == "2%")
      #expect(remembered.stores == [storeID])
      #expect(remembered.timesBought == 1)
      #expect(try household.history(of: milk) == history)
      #expect(try household.purchases().count == 1)
      #expect(try household.record(.item, milk) == item)
      let removed = try #require(try household.record(.entry, milk))
      entry.fields[.deleted] = removed.fields[.deleted]
      #expect(removed.deleted)
      #expect(removed == entry)

      #expect(try household.add("milk") == .added(milk))
      let added = try #require(try household.contents().onList.first { $0.id == milk })
      #expect(added.note == "2%")
      #expect(added.addedAt == time.now)
      #expect(try household.record(.item, milk)?.string(.photo) == photo)
      #expect(try household.record(.item, milk)?.ids(.stores) == [storeID])
      #expect(try household.history(of: milk) == history)
    }
  }

  // Another phone can remove, clear, or forget it first, which leaves nothing to do.
  @Test func removingAnEntryAlreadyGoneWritesNothing() throws {
    try withHousehold { household, _ in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      try household.removeEntry(milk)
      let before = try household.syncState()
      try household.removeEntry(milk)
      try household.removeEntry(RecordID.item(name: "Eggs"))
      #expect(try household.syncState() == before)
    }
  }

  @Test func addingARememberedItemBringsBackItsFields() throws {
    try withHousehold { household, _ in
      let id = RecordID.item(name: "Milk")
      try household.add("Milk")
      let storeID = uuid("6C000000-0000-4000-8000-0000000000D0")
      let photo = String(repeating: "b", count: 64)
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(
        record(.item, id, clock, [.stores: .ids([storeID]), .photo: .string(photo)])
      )
      _ = try household.editItem(id, name: "Milk", note: "2%")
      try household.setInCart(id, true)
      try household.clearCart([id])
      try household.add("milk")
      let item = try #require(try household.record(.item, id))
      #expect(item.ids(.stores) == [storeID])
      #expect(item.string(.photo) == photo)
      #expect(try household.contents().onList.first?.note == "2%")
    }
  }

  @Test func addedByUnknownMemberReadsAsNobody() throws {
    try withHousehold { household, _ in
      let id = RecordID.item(name: "Milk")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(
        record(.item, id, clock, [.name: .string("Milk")]),
        record(.entry, id, clock, [.addedBy: .id(otherMember)])
      )
      #expect(try household.contents().onList.first?.addedBy == nil)
    }
  }

  @Test func showsTheMembersCurrentName() throws {
    try withHousehold { household, _ in
      try household.add("Milk")
      try household.setName("Sam")
      #expect(try household.contents().onList.first?.addedBy == "Sam")
    }
  }

  @Test func refusesAnEmptyOrLongNameOrNote() throws {
    try withHousehold { household, _ in
      #expect(throws: Household.Failure.invalidName) { try household.add(" ") }
      #expect(throws: Household.Failure.invalidName) {
        try household.add(String(repeating: "a", count: 101))
      }
      #expect(throws: Household.Failure.invalidNote) {
        try household.add("Milk", note: String(repeating: "a", count: 1_001))
      }
      let remembered = try household.contents().remembered
      #expect(remembered.isEmpty)
    }
  }
}

struct PurchaseTests {
  // Clear cart credits whoever moved the item into the cart, at the time they did, in the same
  // action that clears its entry.
  @Test func clearCartRecordsAPurchaseForWhoeverCartedIt() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      // Another phone moves it into the cart half an hour later, and this phone clears the cart
      // half an hour after that.
      let cartedAt = milliseconds(time.now) + 1_800_000
      let clock = SyncClock(time: cartedAt, counter: 0, member: otherMember)
      try household.receive(
        record(.member, otherMember, clock, [.name: .string("Sam")]),
        record(
          .entry,
          milk,
          clock,
          [.checked: .bool(true), .cartedBy: .id(otherMember), .cartedAt: .integer(cartedAt)]
        )
      )
      time.advance(by: 3_600)
      try household.clearCart([milk])
      let purchases = try household.purchases()
      let expected = RecordID.purchase(itemID: milk, boughtBy: otherMember, at: cartedAt)
      #expect(purchases.map(\.id) == [expected])
      #expect(purchases.first?.id(.itemID) == milk)
      #expect(purchases.first?.id(.boughtBy) == otherMember)
      #expect(purchases.first?.integer(.boughtAt) == cartedAt)
      let history = try #require(try household.history(of: milk))
      #expect(history.purchases.map(\.boughtBy) == ["Sam"])
      #expect(history.purchases.map(\.boughtAt) == [time.now.addingTimeInterval(-1_800)])
    }
  }

  // An add alone isn't logged, and items left in the cart don't count until it is cleared.
  @Test func onlyClearingTheCartRecordsAPurchase() throws {
    try withHousehold { household, _ in
      let milk = RecordID.item(name: "Milk")
      try household.add("Milk")
      try household.setInCart(milk, true)
      try household.setInCart(milk, false)
      try household.setInCart(milk, true)
      #expect(try household.purchases().isEmpty)
      #expect(try household.history(of: milk)?.purchases.isEmpty == true)
      try household.clearCart([milk])
      #expect(try household.purchases().count == 1)
      // Clearing an entry no longer in the cart records nothing more.
      try household.clearCart([milk])
      #expect(try household.purchases().count == 1)
    }
  }

  @Test func rememberedItemsCountPurchasesAndShowTheLatest() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      var times: [Date] = []
      for _ in 0..<3 {
        try household.add("Milk")
        try household.setInCart(milk, true)
        times.append(time.now)
        try household.clearCart([milk])
        time.advance(by: 9 * 86_400)
      }
      try household.add("Eggs")
      let remembered = try household.contents().remembered
      #expect(remembered.map(\.name) == ["Eggs", "Milk"])
      #expect(remembered.map(\.timesBought) == [0, 3])
      #expect(remembered.first?.lastPurchase == nil)
      #expect(remembered.last?.lastPurchase?.boughtAt == times.last)
      #expect(remembered.last?.lastPurchase?.boughtBy == "Alex")
      let history = try #require(try household.history(of: milk))
      #expect(history.purchases.map(\.boughtAt) == times.reversed())
      #expect(history.typicalGap == .days(9))
    }
  }

  @Test func historyOfAForgottenItemIsNil() throws {
    try withHousehold { household, _ in
      let milk = RecordID.item(name: "Milk")
      #expect(try household.history(of: milk) == nil)
      try household.add("Milk")
      try household.forgetItem(milk)
      #expect(try household.history(of: milk) == nil)
    }
  }
}

struct MemoryTests {
  @Test func forgettingTakesTheEntryOffAndAddingAgainStartsFreshWithItsHistory() throws {
    try withHousehold { household, _ in
      let id = RecordID.item(name: "Milk")
      try household.add("Milk")
      let storeID = uuid("6C000000-0000-4000-8000-0000000000D0")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(record(.item, id, clock, [.stores: .ids([storeID])]))
      _ = try household.editItem(id, name: "Milk", note: "2%")
      try household.setInCart(id, true)
      try household.clearCart([id])
      try household.add("Milk")
      try household.forgetItem(id)
      var contents = try household.contents()
      #expect(contents.onList.isEmpty)
      #expect(contents.remembered.isEmpty)
      #expect(try household.purchases().count == 1)

      try household.add("MILK")
      contents = try household.contents()
      #expect(contents.onList.map(\.name) == ["MILK"])
      #expect(contents.onList.first?.note == "")
      #expect(contents.remembered.first?.timesBought == 1)
      let item = try #require(try household.record(.item, id))
      #expect(item.ids(.stores) == [])
      #expect(item.value(.photo) == .null)
      #expect(item.fields[.name]?.clock.time ?? 0 > 0)
    }
  }

  @Test func addingAForgottenItemWithANoteStartsFreshWithIt() throws {
    try withHousehold { household, _ in
      let id = RecordID.item(name: "Milk")
      try household.add("Milk", note: "2%")
      try household.forgetItem(id)
      try household.add("Milk", note: "Oat")
      #expect(try household.contents().onList.map(\.note) == ["Oat"])
    }
  }

  @Test func renamingInAnotherCaseKeepsTheItem() throws {
    try withHousehold { household, _ in
      let id = RecordID.item(name: "Milk")
      try household.add("milk")
      #expect(try household.editItem(id, name: "Milk", note: "") == .saved(id))
      let item = try #require(try household.record(.item, id))
      #expect(item.string(.name) == "Milk")
      #expect(item.fields[.note] == nil)
    }
  }

  @Test func renamingMovesTheItemItsEntryAndItsPurchases() throws {
    try withHousehold { household, time in
      let old = RecordID.item(name: "Milk")
      let new = RecordID.item(name: "Oat Milk")
      try household.add("Milk")
      try household.setInCart(old, true)
      try household.clearCart([old])
      time.advance(by: 60)
      try household.add("Milk")
      let addedAt = time.now
      try household.setInCart(old, true)
      let carted = try #require(try household.record(.entry, old))
      let storeID = uuid("6C000000-0000-4000-8000-0000000000D0")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(record(.item, old, clock, [.stores: .ids([storeID])]))
      time.advance(by: 60)
      #expect(try household.editItem(old, name: "Oat Milk", note: "Barista") == .saved(new))
      let oldItem = try #require(try household.record(.item, old))
      #expect(oldItem.deleted)
      // Its link holds the rename's own clock, as `deleted` does.
      let renamedAt = try #require(oldItem.fields[.deleted]?.clock)
      #expect(oldItem.renames(.renamedTo) == [renamedAt: new])
      #expect(try household.record(.entry, old)?.deleted == true)
      let item = try #require(try household.record(.item, new))
      #expect(item.ids(.stores) == [storeID])
      #expect(item.renames(.renamedTo).isEmpty)
      let entry = try #require(try household.record(.entry, new))
      #expect(entry.id(.cartedBy) == carted.id(.cartedBy))
      #expect(entry.integer(.cartedAt) == carted.integer(.cartedAt))
      let contents = try household.contents()
      #expect(contents.remembered.map(\.name) == ["Oat Milk"])
      #expect(contents.remembered.first?.timesBought == 1)
      let inCart = try #require(contents.inCart.first)
      #expect(inCart.name == "Oat Milk")
      #expect(inCart.note == "Barista")
      #expect(inCart.addedAt == addedAt)

      // Clearing the cart after the move records the purchase under the new name.
      try household.clearCart([new])
      #expect(try household.history(of: new)?.purchases.count == 2)
      // A second rename carries the purchases of both earlier names, through the links they left.
      let final = RecordID.item(name: "Barista Milk")
      #expect(try household.editItem(new, name: "Barista Milk", note: "") == .saved(final))
      let renamed = try #require(try household.record(.item, new))
      #expect(Array(renamed.renames(.renamedTo).values) == [final])
      #expect(try household.history(of: final)?.purchases.count == 2)
    }
  }

  // A name renamed away, added again, and renamed to another name keeps both links, each with its
  // own rename's clock.
  @Test func renamingANameAgainAfterAddingItBackKeepsBothLinks() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      let wholeMilk = RecordID.item(name: "Whole Milk")
      let oatMilk = RecordID.item(name: "Oat Milk")
      try household.add("Milk")
      _ = try household.editItem(milk, name: "Whole Milk", note: "")
      let first = try #require(try household.record(.item, milk)?.fields[.deleted]?.clock)
      time.advance(by: 60)
      try household.add("Milk")
      _ = try household.editItem(milk, name: "Oat Milk", note: "")
      let item = try #require(try household.record(.item, milk))
      let second = try #require(item.fields[.deleted]?.clock)
      #expect(first < second)
      #expect(item.renames(.renamedTo) == [first: wholeMilk, second: oatMilk])
    }
  }

  @Test func renamingAnItemOffTheListLeavesItOff() throws {
    try withHousehold { household, _ in
      let old = RecordID.item(name: "Milk")
      try household.add("Milk")
      try household.setInCart(old, true)
      try household.clearCart([old])
      _ = try household.editItem(old, name: "Oat Milk", note: "")
      let contents = try household.contents()
      #expect(contents.onList.isEmpty && contents.inCart.isEmpty)
      #expect(contents.remembered.map(\.name) == ["Oat Milk"])
      #expect(try household.record(.entry, RecordID.item(name: "Oat Milk")) == nil)
    }
  }

  @Test func renamingIntoAnotherRememberedItemWaitsForConfirmationThenJoinsTheirHistories() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      let eggs = RecordID.item(name: "Eggs")
      for name in ["Milk", "Eggs"] {
        try household.add(name)
        try household.setInCart(RecordID.item(name: name), true)
        try household.clearCart([RecordID.item(name: name)])
        time.advance(by: 60)
      }
      try household.add("Milk")
      try household.add("Eggs")
      _ = try household.editItem(eggs, name: "Eggs", note: "Dozen")
      #expect(try household.editItem(milk, name: "eggs", note: "") == .needsMerge(into: "Eggs"))
      #expect(try household.record(.item, milk)?.deleted == false)
      #expect(try household.editItem(milk, name: "eggs", note: "", merging: true) == .saved(eggs))
      let contents = try household.contents()
      #expect(contents.remembered.map(\.name) == ["eggs"])
      #expect(contents.remembered.first?.note == "")
      #expect(contents.remembered.first?.timesBought == 2)
      #expect(contents.onList.map(\.name) == ["eggs"])
    }
  }

  @Test func renamingIntoAForgottenItemBringsItBack() throws {
    try withHousehold { household, _ in
      let milk = RecordID.item(name: "Milk")
      let eggs = RecordID.item(name: "Eggs")
      try household.add("Eggs")
      try household.forgetItem(eggs)
      try household.add("Milk")
      #expect(try household.editItem(milk, name: "Eggs", note: "") == .saved(eggs))
      #expect(try household.contents().onList.map(\.name) == ["Eggs"])
    }
  }

  @Test func refusesALongNote() throws {
    try withHousehold { household, _ in
      let id = RecordID.item(name: "Milk")
      try household.add("Milk")
      #expect(throws: Household.Failure.invalidNote) {
        try household.editItem(id, name: "Milk", note: String(repeating: "a", count: 1_001))
      }
    }
  }
}

struct PurchaseGapTests {
  private static let start = Date(timeIntervalSince1970: 1_765_931_234)

  private static func times(_ days: [Double]) -> [Date] {
    days.map { start.addingTimeInterval($0 * 86_400) }
  }

  @Test(
    arguments: [
      ([], nil),
      ([0], nil),
      ([0, 9], PurchaseGap.days(9)),
      // The median gap, so one long gap doesn't count for much.
      ([0, 7, 14, 60], .days(7)),
      ([0, 4, 14], .days(7)),
      ([0, 0.2], .days(1)),
      ([0, 13.4], .days(13)),
      ([0, 14], .weeks(2)),
      ([0, 59], .weeks(8)),
      ([0, 60], .months(2)),
      ([0, 365], .months(12)),
    ]
  )
  func takesTheMedianGap(days: [Double], gap: PurchaseGap?) {
    #expect(PurchaseGap(Self.times(days).shuffled()) == gap)
  }

  @Test func readsAsASentence() {
    #expect(PurchaseGap.days(1).text == "About every day")
    #expect(PurchaseGap.days(9).text == "About every 9 days")
    #expect(PurchaseGap.weeks(3).text == "About every 3 weeks")
    #expect(PurchaseGap.months(2).text == "About every 2 months")
  }
}
