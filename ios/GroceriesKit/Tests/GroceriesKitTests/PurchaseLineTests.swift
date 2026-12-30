import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a purchase's row in its item's history says.
struct PurchaseLineTests {
  private static let calendar = Calendar(identifier: .gregorian)

  // A time in December 2026.
  private static func date(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
    try #require(
      calendar.date(
        from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)
      )
    )
  }

  private static func added(
    by adder: String,
    _ day: Int,
    _ hour: Int,
    _ minute: Int
  ) throws -> Purchase.Addition {
    Purchase.Addition(by: adder, at: try date(day, hour, minute))
  }

  // Each line of a purchase by Alex with when it happened, as of noon on December 24, on a phone set
  // to 24 hours.
  private static func read(at boughtAt: Date, added: Purchase.Addition?) throws -> [String] {
    var components = Locale.Components(identifier: "en_US")
    components.hourCycle = .zeroToTwentyThree
    let times = RowTimes(
      now: try date(24, 12, 0),
      calendar: calendar,
      locale: Locale(components: components)
    )
    return Purchase(id: UUID(), boughtBy: "Alex", boughtAt: boughtAt, added: added).lines(times)
      .map { "\($0.text) | \($0.when)" }
  }

  // Whether one person did both or not.
  @Test(arguments: ["Alex", "Sam"])
  func eachLineNamesItsDayWhenTheyDiffer(adder: String) throws {
    #expect(
      try Self.read(at: try Self.date(24, 9, 48), added: Self.added(by: adder, 23, 21, 12))
        == ["Added by \(adder) | Yesterday, 21:12", "Checked off by Alex | Today, 09:48"]
    )
    #expect(
      try Self.read(at: try Self.date(22, 0, 5), added: Self.added(by: adder, 21, 23, 55))
        == ["Added by \(adder) | Dec 21, 23:55", "Checked off by Alex | Dec 22, 00:05"]
    )
  }

  @Test(arguments: ["Alex", "Sam"])
  func oneDayIsNamedOnce(adder: String) throws {
    #expect(
      try Self.read(at: try Self.date(24, 9, 48), added: Self.added(by: adder, 24, 8, 15))
        == ["Added by \(adder) | Today, 08:15", "Checked off by Alex | 09:48"]
    )
    #expect(
      try Self.read(at: try Self.date(19, 18, 10), added: Self.added(by: adder, 19, 9, 3))
        == ["Added by \(adder) | Dec 19, 09:03", "Checked off by Alex | 18:10"]
    )
  }

  @Test func withoutARecordedAddOnlyTheCheckOffShows() throws {
    #expect(
      try Self.read(at: try Self.date(24, 9, 48), added: nil)
        == ["Checked off by Alex | Today, 09:48"]
    )
  }

  // Anyone but the two members is someone.
  @Test(
    arguments: [
      (Member.owner, Member.owner, ["Added by Alex", "Checked off by Alex"]),
      (.second, .owner, ["Added by Sam", "Checked off by Alex"]),
      (nil, .owner, ["Added by someone", "Checked off by Alex"]),
      (nil, nil, ["Added by someone", "Checked off by someone"]),
    ]
  )
  func aPurchaseSaysWhoAddedItAndWhoCheckedItOff(
    adder: Member?,
    buyer: Member?,
    lines: [String]
  ) throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      let (adderID, buyerID) = (adder?.id ?? UUID(), buyer?.id ?? UUID())
      let now = milliseconds(time.now)
      let clock = SyncClock(time: now, counter: 0, phone: otherMember)
      try household.add("Milk")
      try household.receive(
        record(
          .purchase,
          RecordID.purchase(itemID: milk, boughtBy: buyerID, at: now),
          clock,
          [
            .itemID: .id(milk), .boughtBy: .id(buyerID), .boughtAt: .integer(now),
            .addedBy: .id(adderID), .addedAt: .integer(now),
          ]
        )
      )
      let purchase = try #require(try household.history(of: milk)?.purchases.first)
      #expect(purchase.lines(household.rowTimes).map(\.text) == lines)
    }
  }
}
