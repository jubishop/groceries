import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// Renames racing other edits on two phones, which then merge each other's writes as sync would:
// every purchase counts once in the history of the item it belongs to, whichever phone's edit is
// later.
struct RenameRaceTests {
  // Each phone renames a different item to one new name. Each rename links its own old item to the
  // new one, so neither link overwrites the other, and the merged item counts both histories.
  @Test(arguments: [false, true])
  func twoRenamesIntoOneNameKeepBothHistories(samRenamesLater: Bool) throws {
    try withTwoPhones { alex, sam in
      let milk = try alex.buy("Milk")
      alex.time.advance(by: 60)
      let cream = try alex.buy("Cream")
      try sync(alex, sam)

      let dairy = RecordID.item(name: "Dairy")
      alex.time.advance(by: samRenamesLater ? 60 : 120)
      #expect(try alex.household.editItem(milk, name: "Dairy", note: "") == .saved(dairy))
      sam.time.advance(by: samRenamesLater ? 180 : 120)
      #expect(try sam.household.editItem(cream, name: "Dairy", note: "") == .saved(dairy))
      try sync(alex, sam)

      for phone in [alex, sam] {
        #expect(try phone.household.history(of: dairy)?.purchases.count == 2)
        let remembered = try phone.household.contents().remembered
        #expect(remembered.map(\.name) == ["Dairy"])
        #expect(remembered.map(\.timesBought) == [2])
      }
    }
  }

  // One phone renames an item in the cart, moving its entry with who carted it and when, while the
  // other clears the cart, recording the purchase under the old item. The moved entry stays in the
  // cart, and clearing it again records the same buy under the new item, which counts once.
  @Test(arguments: [false, true])
  func aRenameRacingClearCartCountsThePurchaseOnce(clearIsLater: Bool) throws {
    try withTwoPhones { alex, sam in
      let milk = try alex.add("Milk")
      try alex.household.setInCart(milk, true)
      let cartedAt = alex.time.now
      try sync(alex, sam)

      let oatMilk = RecordID.item(name: "Oat Milk")
      alex.time.advance(by: clearIsLater ? 60 : 120)
      #expect(try alex.household.editItem(milk, name: "Oat Milk", note: "") == .saved(oatMilk))
      sam.time.advance(by: clearIsLater ? 120 : 60)
      try sam.household.clearCart([milk])
      try sync(alex, sam)
      #expect(try alex.household.contents().inCart.map(\.id) == [oatMilk])
      #expect(try alex.household.history(of: oatMilk)?.purchases.count == 1)

      alex.time.advance(by: 600)
      try alex.household.clearCart([oatMilk])
      try sync(alex, sam)
      for phone in [alex, sam] {
        let purchases = try #require(try phone.household.history(of: oatMilk)).purchases
        #expect(purchases.map(\.boughtBy) == ["Alex"])
        #expect(purchases.map(\.boughtAt) == [cartedAt])
        #expect(try phone.household.contents().remembered.map(\.timesBought) == [1])
      }
    }
  }

  // As above, but the phones hold different adds of the entry, or one of them no add, as of a purchase
  // an older build recorded. The buy shows the add of whichever copy has one, and the later when both
  // do, though the rename gave the earlier one it moved a later clock.
  @Test(arguments: [true, false], [true, false])
  func aRenameRacingClearCartShowsTheLaterAdd(renamedHasOne: Bool, clearedHasOne: Bool) throws {
    try withTwoPhones { alex, sam in
      let start = alex.time.now
      let milk = try alex.add("Milk")
      sam.time.advance(by: 60)
      _ = try sam.add("Milk")
      alex.time.advance(by: 120)
      try alex.household.setInCart(milk, true)
      try sam.sync(with: alex)
      let oatMilk = RecordID.item(name: "Oat Milk")
      alex.time.advance(by: 60)
      #expect(try alex.household.editItem(milk, name: "Oat Milk") == .saved(oatMilk))
      try alex.household.clearCart([oatMilk])
      sam.time.advance(by: 300)
      try sam.household.clearCart([milk])
      if !renamedHasOne { try alex.dropAdds() }
      if !clearedHasOne { try sam.dropAdds() }
      try sync(alex, sam)
      for phone in [alex, sam] {
        let purchases = try #require(try phone.household.history(of: oatMilk)).purchases
        #expect(purchases.map(\.boughtBy) == ["Alex"])
        let added = try #require(purchases.first).added
        if clearedHasOne {
          #expect(added?.by == "Sam")
          #expect(added?.at == start.addingTimeInterval(60))
        } else if renamedHasOne {
          #expect(added?.by == "Alex")
          #expect(added?.at == start)
        } else {
          #expect(added == nil)
        }
      }
    }
  }

  // One phone renames an item to a new name while the other renames a second item to the first
  // item's old name. When the first rename is later, only the new name remains, holding both
  // histories. When it is earlier, the old name comes back with both, and the new one counts only
  // what the first item held.
  @Test(arguments: [false, true])
  func renamesThatCrossKeepEachPurchase(firstIsLater: Bool) throws {
    try withTwoPhones { alex, sam in
      let milk = try alex.buy("Milk")
      alex.time.advance(by: 60)
      let soy = try alex.buy("Soy")
      try sync(alex, sam)

      try alex.rename(milk, to: "Oat Milk", after: firstIsLater ? 180 : 60)
      try sam.rename(soy, to: "Milk", after: 180, merging: true)
      try sync(alex, sam)
      for phone in [alex, sam] {
        try phone.expectBought(firstIsLater ? ["Oat Milk": 2] : ["Milk": 2, "Oat Milk": 1])
      }

      // The old name added again keeps its history, and the new name keeps what it held.
      alex.time.advance(by: 600)
      _ = try alex.buy("Milk")
      try alex.expectBought(["Milk": 3, "Oat Milk": firstIsLater ? 2 : 1])
    }
  }

  // A phone that hasn't seen a rename moves the old item into the cart and clears it after the
  // rename. The old name never came back, so the purchase counts toward the new one, until the
  // old name is added again and counts it itself.
  @Test func aPurchaseOfTheOldNameByAPhoneThatMissedTheRenameCounts() throws {
    try withTwoPhones { alex, sam in
      let milk = try alex.add("Milk")
      try sync(alex, sam)

      try alex.rename(milk, to: "Oat Milk", after: 60)
      sam.time.advance(by: 120)
      try sam.household.setInCart(milk, true)
      sam.time.advance(by: 60)
      try sam.household.clearCart([milk])
      try sync(alex, sam)
      for phone in [alex, sam] { try phone.expectBought(["Oat Milk": 1]) }

      // A second rename carries it on.
      try sam.rename(RecordID.item(name: "Oat Milk"), to: "Barista Milk", after: 60)
      try sync(alex, sam)
      for phone in [alex, sam] { try phone.expectBought(["Barista Milk": 1]) }

      sam.time.advance(by: 60)
      _ = try sam.add("Milk")
      try sync(alex, sam)
      for phone in [alex, sam] { try phone.expectBought(["Barista Milk": 0, "Milk": 1]) }
    }
  }
}

extension TestPhone {
  // Adds an item to the list by name and returns its ID, which derives from the name.
  func add(_ name: String) throws -> UUID {
    try household.add(name)
    return RecordID.item(name: name)
  }

  // Leaves the adds out of the purchases the phone holds, as an older build records them.
  func dropAdds() throws {
    try household.database.writer.write { db in
      for var purchase in try RecordColumns.fetchAll(.purchase, in: db) {
        purchase.fields[.addedBy] = nil
        purchase.fields[.addedAt] = nil
        try RecordColumns.save(purchase, in: db)
      }
    }
  }

  // Adds an item, moves it to the cart, and clears the cart, recording one purchase of it, and
  // returns its ID.
  func buy(_ name: String) throws -> UUID {
    let id = try add(name)
    try household.setInCart(id, true)
    try household.clearCart([id])
    return id
  }
}
