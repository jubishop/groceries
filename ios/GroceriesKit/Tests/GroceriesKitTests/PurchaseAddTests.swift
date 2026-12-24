import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a purchase records of the add that put its item on the list: who added it, and when.
struct PurchaseAddTests {
  // Clear cart copies the add from the entry with the entry's own clocks, whoever checks the entry off.
  @Test(arguments: [false, true])
  func clearCartRecordsWhoAddedTheEntryAndWhen(samChecksItOff: Bool) throws {
    try withTwoPhones { alex, sam in
      let milk = try alex.add("Milk")
      let added = alex.time.now
      try sync(alex, sam)

      let buyer = samChecksItOff ? sam : alex
      buyer.time.advance(by: 86_400)
      try buyer.household.setInCart(milk, true)
      let entry = try #require(try buyer.household.record(.entry, milk))
      buyer.time.advance(by: 60)
      try buyer.household.clearCart([milk])
      try sync(alex, sam)
      for phone in [alex, sam] {
        let purchase = try #require(try phone.household.purchases().first)
        #expect(purchase.id(.addedBy) == (try alex.household.member()))
        #expect(purchase.integer(.addedAt) == milliseconds(added))
        #expect(purchase.id(.boughtBy) == (try buyer.household.member()))
        for field in [FieldName.addedBy, .addedAt] {
          #expect(purchase.fields[field] == entry.fields[field], "\(field)")
        }
      }
    }
  }

  // A rename moves the entry with its add, so whoever renamed it isn't credited.
  @Test func anEntryRenamedOnTheListKeepsItsAdd() throws {
    try withTwoPhones { alex, sam in
      let milk = try alex.add("Milk")
      let added = alex.time.now
      try sync(alex, sam)

      let oatMilk = RecordID.item(name: "Oat Milk")
      sam.time.advance(by: 60)
      #expect(try sam.household.editItem(milk, name: "Oat Milk") == .saved(oatMilk))
      sam.time.advance(by: 60)
      try sam.household.setInCart(oatMilk, true)
      try sam.household.clearCart([oatMilk])
      let purchase = try #require(try sam.household.purchases().first)
      #expect(purchase.id(.itemID) == oatMilk)
      #expect(purchase.id(.addedBy) == (try alex.household.member()))
      #expect(purchase.integer(.addedAt) == milliseconds(added))
    }
  }

  // An earlier build recorded no adds, so a phone that updates takes the one the latest purchase's
  // cleared entry still holds, with its clocks, and pushes it and pulls every record again. An item
  // bought before that, or added again since, holds none of an earlier purchase's add.
  @Test(arguments: [false, true])
  func updatingFillsInTheLatestPurchasesAdd(addedAgain: Bool) throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      let member = UUID()
      let milk = RecordID.item(name: "Milk")
      let earlier = RecordID.purchase(itemID: milk, boughtBy: member, at: 10)
      let latest = RecordID.purchase(itemID: milk, boughtBy: otherMember, at: 30)
      let adding = SyncClock(time: 21, counter: 0, member: member)
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "alwaysFindingStore")
        try old.write { db in
          try db.execute(
            sql: """
              INSERT INTO syncState (id, memberID, latestTime, latestCounter, registered, cursor)
              VALUES (1, :member, 40, 0, 1, 'feed:7');
              INSERT INTO item (id, name, nameClock, deleted, deletedClock)
              VALUES (:milk, 'Milk', :adding, 0, :adding);
              INSERT INTO entry (id, checked, checkedClock, addedBy, addedByClock, addedAt,
                addedAtClock, cartedBy, cartedByClock, cartedAt, cartedAtClock, deleted, deletedClock)
              VALUES (:milk, 1, :carting, :member, :adding, 20, :adding, :buyer, :carting, 30,
                :carting, 1, :clearing);
              INSERT INTO purchase (id, itemID, itemIDClock, boughtBy, boughtByClock, boughtAt,
                boughtAtClock)
              VALUES (:earlier, :milk, :zero, :member, :zero, 10, :zero),
                (:latest, :milk, :zero, :buyer, :zero, 30, :zero);
              """,
            arguments: [
              "member": member.uuidString, "buyer": otherMember.uuidString,
              "milk": milk.uuidString, "earlier": earlier.uuidString, "latest": latest.uuidString,
              "adding": adding.description,
              "carting": SyncClock(time: 30, counter: 0, member: otherMember).description,
              "clearing": SyncClock(time: 40, counter: 0, member: member).description,
              "zero": SyncClock.zero(member: member).description,
            ]
          )
          if addedAgain {
            // As an add writes it.
            try db.execute(
              sql: """
                UPDATE entry SET checked = 0, checkedClock = :clock, addedBy = :member,
                  addedByClock = :clock, addedAt = 50, addedAtClock = :clock, deleted = 0,
                  deletedClock = :clock
                """,
              arguments: [
                "member": member.uuidString,
                "clock": SyncClock(time: 50, counter: 0, member: member).description,
              ]
            )
          }
        }
      }
      let household = Household(database: try AppDatabase(directory: directory), time: .system)
      #expect(
        try household.progress() == SyncProgress(registered: true, cursor: nil, reconciling: true)
      )
      let bought = try #require(try household.record(.purchase, latest))
      #expect(bought.id(.boughtBy) == otherMember)
      if addedAgain {
        #expect(bought.fields[.addedBy] == nil)
        #expect(bought.fields[.addedAt] == nil)
      } else {
        #expect(bought.fields[.addedBy] == SyncField(.id(member), clock: adding))
        #expect(bought.fields[.addedAt] == SyncField(.integer(20), clock: adding))
      }
      let before = try #require(try household.record(.purchase, earlier))
      #expect(before.integer(.boughtAt) == 10)
      #expect(before.fields[.addedBy] == nil)
      #expect(before.fields[.addedAt] == nil)
    }
  }
}
