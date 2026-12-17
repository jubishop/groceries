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
      let member = try #require(try household.syncState()).memberID
      try household.setName("Sam")
      #expect(try household.syncState()?.memberID == member)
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
      #expect(throws: Household.Failure.unnamed) { try household.createList(named: "Groceries") }
    }
  }
}

struct ClockTests {
  @Test func oneActionStampsEveryWriteWithOneClock() throws {
    try withHousehold { household, time in
      let listID = try household.createList(named: "Groceries")
      let list = try #require(try household.record(.list, listID))
      let order = try #require(try household.record(.household, RecordID.household))
      let clock = try #require(list.fields[.name]?.clock)
      #expect(order.fields[.listOrder]?.clock == clock)
      #expect(clock.time == Int(time.now.timeIntervalSince1970 * 1000))
      let state = try #require(try household.syncState())
      #expect(state.latest == LatestClock(time: clock.time, counter: clock.counter))
    }
  }

  @Test func aNewEditFollowsEveryClockItHasSeen() throws {
    try withHousehold { household, time in
      let listID = try household.createList(named: "Groceries")
      // Another phone's clock runs an hour ahead.
      let ahead = SyncClock(
        time: Int(time.now.timeIntervalSince1970 * 1000) + 3_600_000,
        counter: 4,
        member: otherMember
      )
      try household.receive(record(.list, listID, ahead, [.name: .string("Theirs")]))
      try household.renameList(listID, to: "Ours")
      let name = try #require(try household.record(.list, listID)?.fields[.name])
      #expect(name.value == .string("Ours"))
      #expect(name.clock > ahead)
    }
  }

  // Sync adds its own columns to `syncState` in a later migration, which an edit keeps.
  @Test func anEditKeepsTheSyncStateItDoesNotWrite() throws {
    try withHousehold { household, _ in
      try household.database.writer.write { db in
        try db.execute(sql: "ALTER TABLE syncState ADD COLUMN cursor TEXT")
        try db.execute(sql: "UPDATE syncState SET cursor = 'page 3'")
      }
      try household.createList(named: "Groceries")
      let cursor = try household.read { db in
        try String.fetchOne(db, sql: "SELECT cursor FROM syncState")
      }
      #expect(cursor == "page 3")
    }
  }
}

struct ListTests {
  @Test func createdListsFollowTheOrder() throws {
    try withHousehold { household, _ in
      let first = try household.createList(named: "Weekly")
      let second = try household.createList(named: "Costco")
      #expect(try household.lists().map(\.id) == [first, second])
      try household.orderLists([second, first])
      #expect(try household.lists().map(\.name) == ["Costco", "Weekly"])
    }
  }

  @Test func listsMissingFromTheOrderFollowItByName() throws {
    try withHousehold { household, _ in
      let mine = try household.createList(named: "Weekly")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(
        record(
          .list,
          uuid("6C000000-0000-4000-8000-0000000000B0"),
          clock,
          [.name: .string("Bakery")]
        ),
        record(
          .list,
          uuid("6C000000-0000-4000-8000-0000000000A0"),
          clock,
          [.name: .string("Apples")]
        )
      )
      #expect(try household.lists().map(\.name) == ["Weekly", "Apples", "Bakery"])
      #expect(try household.lists().first?.id == mine)
    }
  }

  @Test func renamesAndDeletes() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.renameList(listID, to: "Costco")
      #expect(try household.lists().map(\.name) == ["Costco"])
      try household.add("Milk", to: listID)
      try household.deleteList(listID)
      #expect(try household.lists().isEmpty)
      #expect(try household.contents(of: listID) == nil)
      #expect(try household.record(.list, listID)?.bool(.deleted) == true)
      #expect(throws: Household.Failure.missing) { try household.add("Eggs", to: listID) }
      #expect(throws: Household.Failure.missing) { try household.renameList(listID, to: "Again") }
    }
  }

  @Test func refusesAnEmptyName() throws {
    try withHousehold { household, _ in
      #expect(throws: Household.Failure.invalidName) { try household.createList(named: " ") }
    }
  }

  @Test(arguments: [
    (IndexSet([0]), 3, ["B", "C", "A"]),
    (IndexSet([2]), 0, ["C", "A", "B"]),
    (IndexSet([0, 2]), 2, ["B", "A", "C"]),
    (IndexSet([1]), 1, ["A", "B", "C"]),
  ])
  func movesAsADragDoes(source: IndexSet, destination: Int, expected: [String]) {
    #expect(["A", "B", "C"].moving(fromOffsets: source, toOffset: destination) == expected)
  }
}

struct EntryTests {
  @Test func addingANewItemWritesGuessesAtTheZeroClock() throws {
    try withHousehold { household, time in
      let listID = try household.createList(named: "Weekly")
      time.advance(by: 60)
      #expect(
        try household.add(" Milk ", to: listID)
          == .added(RecordID.item(listID: listID, name: "milk"))
      )
      let id = RecordID.item(listID: listID, name: "Milk")
      let member = try #require(try household.syncState()).memberID
      let item = try #require(try household.record(.item, id))
      #expect(item.fields[.name] == SyncField(.string("Milk"), clock: .zero(member: member)))
      #expect(item.fields[.listID] == SyncField(.id(listID), clock: .zero(member: member)))
      #expect(item.fields[.note] == nil)
      #expect(item.fields[.deleted]?.value == .bool(false))
      #expect(item.fields[.deleted]?.clock.time ?? 0 > 0)
      let contents = try #require(try household.contents(of: listID))
      #expect(contents.onList.map(\.name) == ["Milk"])
      #expect(contents.onList.first?.addedBy == "Alex")
      #expect(
        contents.onList.first?.addedAt.timeIntervalSince1970 == time.now.timeIntervalSince1970
      )
    }
  }

  @Test func addingAnUncheckedEntryAgainChangesNothing() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.add("Milk", to: listID)
      let before = try household.syncState()
      #expect(try household.add("MILK", to: listID) == .alreadyOnList(name: "Milk"))
      #expect(try household.syncState() == before)
    }
  }

  @Test func addingAnEntryInTheCartMovesItBackAsANewAddition() throws {
    try withHousehold { household, time in
      let listID = try household.createList(named: "Weekly")
      let id = RecordID.item(listID: listID, name: "Milk")
      // Another phone added it a day ago.
      let addedAt = Int(time.now.timeIntervalSince1970 * 1000) - 86_400_000
      let clock = SyncClock(time: addedAt, counter: 0, member: otherMember)
      try household.receive(
        record(.member, otherMember, clock, [.name: .string("Sam")]),
        record(
          .item,
          id,
          clock,
          [.listID: .id(listID), .name: .string("Milk"), .note: .string("2%")]
        ),
        record(
          .entry,
          id,
          clock,
          [
            .listID: .id(listID), .checked: .bool(true), .addedBy: .id(otherMember),
            .addedAt: .integer(addedAt),
          ]
        )
      )
      #expect(try household.contents(of: listID)?.inCart.first?.addedBy == "Sam")
      #expect(try household.add("milk", to: listID) == .added(id))
      let contents = try #require(try household.contents(of: listID))
      #expect(contents.inCart.isEmpty)
      let entry = try #require(contents.onList.first)
      #expect(entry.name == "Milk")
      #expect(entry.note == "2%")
      #expect(entry.addedBy == "Alex")
      #expect(entry.addedAt == time.now)
    }
  }

  @Test func checkingMovesAnEntryToTheCartAndBack() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      guard case .added(let milk) = try household.add("Milk", to: listID) else {
        Issue.record("Milk wasn't added")
        return
      }
      try household.add("Eggs", to: listID)
      try household.setInCart(milk, true)
      var contents = try #require(try household.contents(of: listID))
      #expect(contents.onList.map(\.name) == ["Eggs"])
      #expect(contents.inCart.map(\.name) == ["Milk"])
      try household.setInCart(milk, false)
      contents = try #require(try household.contents(of: listID))
      #expect(Set(contents.onList.map(\.name)) == ["Eggs", "Milk"])
      #expect(contents.inCart.isEmpty)
    }
  }

  @Test func clearCartRemovesOnlyTheCartsEntriesAndRemembersTheirItems() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let milk = RecordID.item(listID: listID, name: "Milk")
      let eggs = RecordID.item(listID: listID, name: "Eggs")
      try household.add("Milk", to: listID)
      try household.add("Eggs", to: listID)
      try household.setInCart(milk, true)
      try household.clearCart([milk, eggs])
      let contents = try #require(try household.contents(of: listID))
      #expect(contents.onList.map(\.name) == ["Eggs"])
      #expect(contents.inCart.isEmpty)
      #expect(contents.remembered.map(\.name) == ["Eggs", "Milk"])
      #expect(contents.remembered.map(\.placement) == [.onList, .remembered])
    }
  }

  @Test func addingARememberedItemBringsBackItsFields() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let id = RecordID.item(listID: listID, name: "Milk")
      try household.add("Milk", to: listID)
      let sectionID = uuid("6C000000-0000-4000-8000-0000000000C0")
      let storeID = uuid("6C000000-0000-4000-8000-0000000000D0")
      let photo = String(repeating: "b", count: 64)
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(
        record(
          .item,
          id,
          clock,
          [.sectionID: .id(sectionID), .stores: .ids([storeID]), .photo: .string(photo)]
        )
      )
      _ = try household.editItem(id, name: "Milk", note: "2%")
      try household.setInCart(id, true)
      try household.clearCart([id])
      try household.add("milk", to: listID)
      let item = try #require(try household.record(.item, id))
      #expect(item.id(.sectionID) == sectionID)
      #expect(item.ids(.stores) == [storeID])
      #expect(item.string(.photo) == photo)
      #expect(try household.contents(of: listID)?.onList.first?.note == "2%")
    }
  }

  @Test func sameNameInAnotherCaseIsTheSameItem() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.add("Milk", to: listID)
      #expect(try household.add(" milk ", to: listID) == .alreadyOnList(name: "Milk"))
      #expect(try household.contents(of: listID)?.remembered.count == 1)
    }
  }

  @Test func addedByUnknownMemberReadsAsNobody() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let id = RecordID.item(listID: listID, name: "Milk")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(
        record(.item, id, clock, [.listID: .id(listID), .name: .string("Milk")]),
        record(.entry, id, clock, [.listID: .id(listID), .addedBy: .id(otherMember)])
      )
      #expect(try household.contents(of: listID)?.onList.first?.addedBy == nil)
    }
  }

  @Test func showsTheMembersCurrentName() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      try household.add("Milk", to: listID)
      try household.setName("Sam")
      #expect(try household.contents(of: listID)?.onList.first?.addedBy == "Sam")
    }
  }

  @Test func refusesAnEmptyOrLongName() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      #expect(throws: Household.Failure.invalidName) { try household.add(" ", to: listID) }
      #expect(throws: Household.Failure.invalidName) {
        try household.add(String(repeating: "a", count: 101), to: listID)
      }
    }
  }
}

struct MemoryTests {
  @Test func forgettingTakesTheEntryOffAndAddingAgainStartsFresh() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let id = RecordID.item(listID: listID, name: "Milk")
      try household.add("Milk", to: listID)
      let storeID = uuid("6C000000-0000-4000-8000-0000000000D0")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(record(.item, id, clock, [.stores: .ids([storeID])]))
      _ = try household.editItem(id, name: "Milk", note: "2%")
      try household.forgetItem(id)
      var contents = try #require(try household.contents(of: listID))
      #expect(contents.onList.isEmpty)
      #expect(contents.remembered.isEmpty)
      try household.add("MILK", to: listID)
      contents = try #require(try household.contents(of: listID))
      #expect(contents.onList.map(\.name) == ["MILK"])
      #expect(contents.onList.first?.note == "")
      let item = try #require(try household.record(.item, id))
      #expect(item.ids(.stores) == [])
      #expect(item.value(.photo) == .null)
      #expect(item.fields[.name]?.clock.time ?? 0 > 0)
    }
  }

  @Test func renamingInAnotherCaseKeepsTheItem() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let id = RecordID.item(listID: listID, name: "Milk")
      try household.add("milk", to: listID)
      #expect(try household.editItem(id, name: "Milk", note: "") == .saved(id))
      let item = try #require(try household.record(.item, id))
      #expect(item.string(.name) == "Milk")
      #expect(item.fields[.note] == nil)
    }
  }

  @Test func renamingMovesTheItemAndItsEntry() throws {
    try withHousehold { household, time in
      let listID = try household.createList(named: "Weekly")
      let old = RecordID.item(listID: listID, name: "Milk")
      let new = RecordID.item(listID: listID, name: "Oat Milk")
      try household.add("Milk", to: listID)
      let addedAt = time.now
      try household.setInCart(old, true)
      let storeID = uuid("6C000000-0000-4000-8000-0000000000D0")
      let clock = SyncClock(time: 1, counter: 0, member: otherMember)
      try household.receive(record(.item, old, clock, [.stores: .ids([storeID])]))
      time.advance(by: 60)
      #expect(try household.editItem(old, name: "Oat Milk", note: "Barista") == .saved(new))
      #expect(try household.record(.item, old)?.deleted == true)
      #expect(try household.record(.entry, old)?.deleted == true)
      #expect(try household.record(.item, new)?.ids(.stores) == [storeID])
      let contents = try #require(try household.contents(of: listID))
      #expect(contents.remembered.map(\.name) == ["Oat Milk"])
      let entry = try #require(contents.inCart.first)
      #expect(entry.name == "Oat Milk")
      #expect(entry.note == "Barista")
      #expect(entry.addedAt == addedAt)
    }
  }

  @Test func renamingAnItemOffTheListLeavesItOff() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let old = RecordID.item(listID: listID, name: "Milk")
      try household.add("Milk", to: listID)
      try household.setInCart(old, true)
      try household.clearCart([old])
      _ = try household.editItem(old, name: "Oat Milk", note: "")
      let contents = try #require(try household.contents(of: listID))
      #expect(contents.onList.isEmpty && contents.inCart.isEmpty)
      #expect(contents.remembered.map(\.name) == ["Oat Milk"])
      #expect(try household.record(.entry, RecordID.item(listID: listID, name: "Oat Milk")) == nil)
    }
  }

  @Test func renamingIntoAnotherRememberedItemWaitsForConfirmation() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let milk = RecordID.item(listID: listID, name: "Milk")
      let eggs = RecordID.item(listID: listID, name: "Eggs")
      try household.add("Milk", to: listID)
      try household.add("Eggs", to: listID)
      _ = try household.editItem(eggs, name: "Eggs", note: "Dozen")
      #expect(try household.editItem(milk, name: "eggs", note: "") == .needsMerge(into: "Eggs"))
      #expect(try household.record(.item, milk)?.deleted == false)
      #expect(try household.editItem(milk, name: "eggs", note: "", merging: true) == .saved(eggs))
      let contents = try #require(try household.contents(of: listID))
      #expect(contents.remembered.map(\.name) == ["eggs"])
      #expect(contents.remembered.first?.note == "")
      #expect(contents.onList.map(\.name) == ["eggs"])
    }
  }

  @Test func renamingIntoAForgottenItemBringsItBack() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let milk = RecordID.item(listID: listID, name: "Milk")
      let eggs = RecordID.item(listID: listID, name: "Eggs")
      try household.add("Eggs", to: listID)
      try household.forgetItem(eggs)
      try household.add("Milk", to: listID)
      #expect(try household.editItem(milk, name: "Eggs", note: "") == .saved(eggs))
      #expect(try household.contents(of: listID)?.onList.map(\.name) == ["Eggs"])
    }
  }

  @Test func refusesALongNote() throws {
    try withHousehold { household, _ in
      let listID = try household.createList(named: "Weekly")
      let id = RecordID.item(listID: listID, name: "Milk")
      try household.add("Milk", to: listID)
      #expect(throws: Household.Failure.invalidNote) {
        try household.editItem(id, name: "Milk", note: String(repeating: "a", count: 1_001))
      }
    }
  }
}
