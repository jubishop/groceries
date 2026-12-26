import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What an item's history counts once a name was renamed to it: only what that name's history held
// at the rename, while the name, added again, keeps every purchase made under it.
struct RenameHistoryTests {
  private static let milk = RecordID.item(name: "Milk")
  private static let wholeMilk = RecordID.item(name: "Whole Milk")
  private static let oatMilk = RecordID.item(name: "Oat Milk")

  @Test func purchasesOfTheOldNameAddedAgainStayWithIt() throws {
    try withPhone { phone in
      _ = try phone.buy("Milk")
      try phone.rename(Self.milk, to: "Whole Milk", after: 60)
      try phone.expectBought(["Whole Milk": 1])
      for _ in 0..<3 {
        phone.time.advance(by: 60)
        _ = try phone.buy("Milk")
      }
      try phone.expectBought(["Milk": 4, "Whole Milk": 1])
    }
  }

  // Each rename of a name that keeps coming back has its own time, so each new name counts the
  // purchases made under the old one before its own rename.
  @Test func eachRenameOfANameCountsWhatItsHistoryHeldThen() throws {
    try withPhone { phone in
      _ = try phone.buy("Milk")
      try phone.rename(Self.milk, to: "Whole Milk", after: 60)
      phone.time.advance(by: 60)
      _ = try phone.buy("Milk")
      try phone.rename(Self.milk, to: "Oat Milk", after: 60)
      try phone.expectBought(["Oat Milk": 2, "Whole Milk": 1])
      phone.time.advance(by: 60)
      _ = try phone.buy("Milk")
      try phone.expectBought(["Milk": 3, "Oat Milk": 2, "Whole Milk": 1])
      // Renamed into Whole Milk again, the name carries every purchase made under it by then.
      try phone.rename(Self.milk, to: "Whole Milk", after: 60, merging: true)
      try phone.expectBought(["Oat Milk": 2, "Whole Milk": 3])
    }
  }

  @Test func anItemRenamedIntoTheOldNameLaterStaysWithIt() throws {
    try withPhone { phone in
      _ = try phone.buy("Milk")
      phone.time.advance(by: 60)
      let lowFat = try phone.buy("2% Milk")
      try phone.rename(Self.milk, to: "Oat Milk", after: 60)
      try phone.rename(lowFat, to: "Milk", after: 60)
      try phone.expectBought(["Milk": 2, "Oat Milk": 1])
    }
  }

  // An item renamed into the old name before that name was renamed counts toward the new name,
  // even once the old name is added again, but its own later purchases don't.
  @Test func anItemRenamedIntoTheOldNameEarlierCountsTowardTheNewName() throws {
    try withPhone { phone in
      let soy = try phone.buy("Soy")
      try phone.rename(soy, to: "Milk", after: 60)
      phone.time.advance(by: 60)
      _ = try phone.buy("Milk")
      try phone.rename(Self.milk, to: "Oat Milk", after: 60)
      try phone.expectBought(["Oat Milk": 2])
      phone.time.advance(by: 60)
      _ = try phone.buy("Milk")
      phone.time.advance(by: 60)
      _ = try phone.buy("Soy")
      try phone.expectBought(["Milk": 3, "Oat Milk": 2, "Soy": 2])
    }
  }

  // Two names renamed into each other in turn lead back to each other, and each still counts what
  // the other held when it was renamed.
  @Test func aNameRenamedAwayAndBackCountsBothNames() throws {
    try withPhone { phone in
      _ = try phone.buy("Milk")
      try phone.rename(Self.milk, to: "Oat Milk", after: 60)
      phone.time.advance(by: 60)
      _ = try phone.buy("Oat Milk")
      try phone.rename(Self.oatMilk, to: "Milk", after: 60)
      try phone.expectBought(["Milk": 2])
      phone.time.advance(by: 60)
      _ = try phone.buy("Oat Milk")
      phone.time.advance(by: 60)
      _ = try phone.buy("Milk")
      try phone.expectBought(["Milk": 3, "Oat Milk": 3])
    }
  }

  // An item renamed into the old name both before and after that name was renamed: the new name
  // counts what the first of those renames carried.
  @Test func anItemRenamedIntoTheOldNameTwiceCountsByTheFirst() throws {
    try withPhone { phone in
      let soy = try phone.buy("Soy")
      try phone.rename(soy, to: "Milk", after: 60)
      try phone.rename(Self.milk, to: "Oat Milk", after: 60)
      phone.time.advance(by: 60)
      _ = try phone.buy("Soy")
      try phone.rename(soy, to: "Milk", after: 60)
      try phone.expectBought(["Milk": 2, "Oat Milk": 1])
    }
  }

  // Generated buys, renames, and forgets on one phone, checked against a model in which each name
  // keeps every purchase made under it, and a rename copies the old name's purchases to the new.
  @Test(arguments: 0..<30)
  func matchesWhatEachNameHeld(seed: Int) throws {
    var random = SplitMix64(seed: UInt64(seed))
    try withPhone { phone in
      let names = ["Milk", "Soy", "Oat Milk", "Cream"]
      var held: [String: Set<Date>] = [:]
      var live = Set<String>()
      for _ in 0..<25 {
        phone.time.advance(by: 60)
        let name = try #require(names.randomElement(using: &random))
        let other = try #require(names.filter { $0 != name }.randomElement(using: &random))
        if !live.contains(name) || Int.random(in: 0..<10, using: &random) < 4 {
          _ = try phone.buy(name)
          held[name, default: []].insert(phone.time.now)
          live.insert(name)
        } else if Int.random(in: 0..<6, using: &random) == 0 {
          try phone.household.forgetItem(RecordID.item(name: name))
          live.remove(name)
        } else {
          try phone.rename(RecordID.item(name: name), to: other, after: 0, merging: true)
          held[other, default: []].formUnion(held[name] ?? [])
          live.remove(name)
          live.insert(other)
        }
        var expected: [String: Int] = [:]
        for name in live { expected[name] = held[name]?.count ?? 0 }
        try phone.expectBought(expected)
      }
    }
  }

  // The renaming phone's time runs behind the phone that made the purchase. The rename still
  // comes after the purchase it had seen, so the new name counts it.
  @Test func aPurchaseFromAPhoneWhoseTimeRunsAheadStillCounts() throws {
    try withTwoPhones { alex, sam in
      sam.time.advance(by: 600)
      _ = try sam.buy("Milk")
      try sync(alex, sam)
      try alex.rename(Self.milk, to: "Whole Milk", after: 60)
      _ = try alex.add("Milk")
      try alex.expectBought(["Milk": 1, "Whole Milk": 1])
    }
  }

  private func withPhone(_ body: (TestPhone) throws -> Void) throws {
    try withHousehold { household, time in try body(TestPhone(household, time)) }
  }
}

extension TestPhone {
  // Renames an item once some seconds have passed.
  func rename(
    _ id: UUID,
    to name: String,
    after seconds: TimeInterval,
    merging: Bool = false
  ) throws {
    time.advance(by: seconds)
    let outcome = try household.editItem(id, name: name, merging: merging)
    #expect(outcome == .saved(RecordID.item(name: name)))
  }

  // Checks how many times each remembered item was bought, which the list and the item's own
  // history both count.
  func expectBought(
    _ expected: [String: Int],
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    var listed: [String: Int] = [:]
    var histories: [String: Int] = [:]
    for item in try household.contents().remembered {
      listed[item.name] = item.timesBought
      histories[item.name] = try household.history(of: item.id)?.purchases.count
    }
    #expect(listed == expected, sourceLocation: sourceLocation)
    #expect(histories == expected, sourceLocation: sourceLocation)
  }
}
