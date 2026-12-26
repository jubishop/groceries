import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a visit lists of the items bought, whatever has become of them since.
struct VisitItemTests {
  // Items come in the order they were checked off, each once, by whoever checked it off first. Those
  // checked off at the very same time go by name.
  @Test func anItemCheckedOffTwiceCountsOnce() throws {
    try withVisit { alex, sam, market in
      try alex.buy(["Milk"], in: market)
      try alex.buy(["Eggs", "Bread"], in: market)
      try sync(alex, sam)
      sam.time.advance(by: 600)
      try sam.buy(["Milk", "Tea"], in: market)
      try sync(alex, sam)
      for phone in [alex, sam] {
        let visit = try phone.visit(to: market)
        #expect(visit.items.map(\.name) == ["Milk", "Bread", "Eggs", "Tea"])
        #expect(visit.items.map(\.checkedOffBy) == ["Alex", "Alex", "Alex", "Sam"])
        #expect(visit.itemCount == "4 items")
      }
    }
  }

  // An item shows as what each rename since has made it, though its old name was added and bought
  // again. That one is another item.
  @Test func aRenamedItemShowsUnderItsPresentName() throws {
    try withVisit { alex, _, market in
      try alex.buy(["Milk"], in: market)
      try alex.rename(RecordID.item(name: "Milk"), to: "Oat Milk", after: 60)
      #expect(try alex.visit(to: market).items.map(\.name) == ["Oat Milk"])
      alex.time.advance(by: 60)
      try alex.buy(["Milk"], in: market)
      #expect(try alex.visit(to: market).items.map(\.name) == ["Oat Milk", "Milk"])
      try alex.rename(RecordID.item(name: "Oat Milk"), to: "Barista Milk", after: 60)
      let items = try alex.visit(to: market).items
      #expect(items.map(\.name) == ["Barista Milk", "Milk"])
      #expect(items.map(\.id) == ["Barista Milk", "Milk"].map { RecordID.item(name: $0) })
      // Merged into the other, both are one item.
      try alex.rename(RecordID.item(name: "Milk"), to: "Barista Milk", after: 60, merging: true)
      #expect(try alex.visit(to: market).items.map(\.name) == ["Barista Milk"])
    }
  }

  // A rename racing Clear Cart on the other phone records one buy under the old item and the new. It
  // counts once, even once the old name is added again.
  @Test(arguments: [false, true], [false, true])
  func aBuyRecordedUnderTwoItemsCountsOnce(clearIsLater: Bool, addedAgain: Bool) throws {
    try withVisit { alex, sam, market in
      let milk = try alex.add("Milk")
      alex.time.advance(by: 60)
      try alex.household.setInCart(milk, true, in: market)
      try sync(alex, sam)
      try alex.rename(milk, to: "Oat Milk", after: clearIsLater ? 60 : 120)
      sam.time.advance(by: clearIsLater ? 240 : 90)
      try sam.household.clearCart([milk])
      try sync(alex, sam)
      let oatMilk = RecordID.item(name: "Oat Milk")
      alex.time.advance(by: 600)
      try alex.household.clearCart([oatMilk])
      if addedAgain { _ = try alex.add("Milk") }
      try sync(alex, sam)
      for phone in [alex, sam] {
        #expect(try phone.household.purchases().count == 2)
        #expect(try phone.visit(to: market).items.map(\.id) == [oatMilk])
      }
    }
  }

  // A phone that hasn't seen a rename buys the old item after it, which counts as the new one until the
  // old name is added again.
  @Test func aBuyOfTheOldNameByAPhoneThatMissedTheRenameFollowsIt() throws {
    try withVisit { alex, sam, market in
      let milk = try alex.add("Milk")
      try sync(alex, sam)
      try alex.rename(milk, to: "Oat Milk", after: 60)
      sam.time.advance(by: 120)
      try sam.household.setInCart(milk, true, in: market)
      try sam.household.clearCart([milk])
      try sync(alex, sam)
      #expect(try alex.visit(to: market).items.map(\.name) == ["Oat Milk"])
      sam.time.advance(by: 60)
      _ = try sam.add("Milk")
      try sync(alex, sam)
      #expect(try alex.visit(to: market).items.map(\.name) == ["Milk"])
    }
  }

  // A forgotten item keeps its last name and its art, but not its photo, and has no details to open.
  @Test func aForgottenItemKeepsItsNameAndArt() async throws {
    let photo = try await preparedPhoto()
    try withVisit { alex, _, market in
      let milk = RecordID.item(name: "Milk")
      try alex.household.add("Milk", image: ImageEdit(art: "milk", photo: .set(photo)))
      try alex.buy(["Milk"], in: market)
      let bought = try #require(try alex.visit(to: market).items.first)
      #expect(bought.image == ItemImage(art: "milk", photo: photo.address))
      #expect(bought.isRemembered)
      try alex.rename(milk, to: "Oat Milk", after: 60)
      alex.time.advance(by: 60)
      try alex.household.forgetItem(RecordID.item(name: "Oat Milk"))
      // The old name's return changes nothing.
      _ = try alex.add("Milk")
      let visit = try alex.visit(to: market)
      let item = try #require(visit.items.first)
      #expect(visit.itemCount == "1 item")
      #expect(item.name == "Oat Milk")
      #expect(item.image == ItemImage(art: "milk"))
      #expect(!item.isRemembered)

      alex.time.advance(by: 60)
      _ = try alex.add("Oat Milk")
      #expect(try alex.visit(to: market).items.map(\.isRemembered) == [true])
    }
  }

  // Runs `body` with two phones that know a store, where the app found Alex's this morning.
  private func withVisit(_ body: (TestPhone, TestPhone, _ market: UUID) throws -> Void) throws {
    try withTwoPhones { alex, sam in
      for phone in [alex, sam] { try phone.time.wait(until: 9, on: 1) }
      let market = try alex.household.addStore("Market")
      try alex.household.recordSighting(Stay(store: market, time: milliseconds(alex.time.now)))
      try sync(alex, sam)
      try body(alex, sam, market)
    }
  }
}

extension TestPhone {
  // Adds the items that aren't on the list, then checks them all off at once in a store and clears the
  // cart.
  fileprivate func buy(_ names: [String], in store: UUID) throws {
    let ids = try names.map(add)
    time.advance(by: 60)
    for id in ids { try household.setInCart(id, true, in: store) }
    try household.clearCart(ids)
  }

  // The only visit to a store.
  fileprivate func visit(to store: UUID) throws -> Visit {
    let visits = try household.visits(to: store)
    #expect(visits.count == 1)
    return try #require(visits.first)
  }
}
