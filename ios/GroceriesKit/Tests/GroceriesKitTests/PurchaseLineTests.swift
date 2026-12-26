import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// What a purchase's row in its item's history says.
struct PurchaseLineTests {
  private static let calendar = Calendar(identifier: .gregorian)

  // An hour on a day of December 2026.
  private static func date(_ day: Int, hour: Int = 12) throws -> Date {
    try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour)))
  }

  private static func purchase(
    by buyer: String?,
    at boughtAt: Date,
    added: Purchase.Addition?
  ) -> Purchase {
    Purchase(id: UUID(), boughtBy: buyer, boughtAt: boughtAt, added: added)
  }

  // Each line with its day, as of December 24.
  private static func read(_ purchase: Purchase) throws -> [String] {
    purchase.lines(now: try date(24), calendar: calendar).map { "\($0.text) | \($0.day.text)" }
  }

  @Test func differentDaysTakeALineEach() throws {
    let added = Purchase.Addition(by: "Sam", at: try Self.date(21), byBuyer: false)
    let purchase = Self.purchase(by: "Alex", at: try Self.date(24, hour: 9), added: added)
    let day = try Self.date(21).formatted(.dateTime.month(.abbreviated).day())
    #expect(
      try Self.read(purchase) == ["Added by Sam | \(day)", "Checked off by Alex | Today"]
    )
  }

  // Each day needs its label, even for one person.
  @Test func differentDaysTakeALineEachForOnePersonToo() throws {
    let added = Purchase.Addition(by: "Sam", at: try Self.date(23, hour: 23), byBuyer: true)
    let purchase = Self.purchase(by: "Sam", at: try Self.date(24, hour: 1), added: added)
    #expect(
      try Self.read(purchase) == ["Added by Sam | Yesterday", "Checked off by Sam | Today"]
    )
  }

  @Test func oneDayTakesOneSentence() throws {
    let added = Purchase.Addition(by: "Sam", at: try Self.date(24, hour: 1), byBuyer: false)
    let purchase = Self.purchase(by: "Alex", at: try Self.date(24, hour: 23), added: added)
    #expect(try Self.read(purchase) == ["Added by Sam, checked off by Alex | Today"])
  }

  @Test func oneDayAndOnePersonNameEachOnce() throws {
    let added = Purchase.Addition(by: "Sam", at: try Self.date(24, hour: 1), byBuyer: true)
    let purchase = Self.purchase(by: "Sam", at: try Self.date(24, hour: 23), added: added)
    #expect(try Self.read(purchase) == ["Added and checked off by Sam | Today"])
  }

  @Test func withoutARecordedAddOnlyTheCheckOffShows() throws {
    let purchase = Self.purchase(by: "Alex", at: try Self.date(24), added: nil)
    #expect(try Self.read(purchase) == ["Checked off by Alex | Today"])
  }

  @Test func anyoneButTheTwoMembersIsSomeone() throws {
    let earlier = Purchase.Addition(by: nil, at: try Self.date(23), byBuyer: false)
    #expect(
      try Self.read(Self.purchase(by: "Alex", at: try Self.date(24), added: earlier))
        == ["Added by someone | Yesterday", "Checked off by Alex | Today"]
    )
    let sameDay = Purchase.Addition(by: nil, at: try Self.date(24), byBuyer: false)
    #expect(
      try Self.read(Self.purchase(by: nil, at: try Self.date(24), added: sameDay))
        == ["Added by someone, checked off by someone | Today"]
    )
  }

  // Anyone but the two members is someone, and two of them may be two people.
  @Test(
    arguments: [
      (Member.owner, Member.owner, "Added and checked off by Alex"),
      (.second, .owner, "Added by Sam, checked off by Alex"),
      (nil, .owner, "Added by someone, checked off by Alex"),
      (nil, nil, "Added by someone, checked off by someone"),
    ]
  )
  func aPurchaseSaysWhoAddedItAndWhoCheckedItOff(
    adder: Member?,
    buyer: Member?,
    text: String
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
      #expect(purchase.lines(now: time.now) == [PurchaseLine(text: text, day: .today)])
    }
  }

  // Someone who isn't one of the two members is still one person.
  @Test func anyoneElseIsStillOnePerson() throws {
    try withHousehold { household, time in
      let someone = UUID()
      let milk = RecordID.item(name: "Milk")
      let now = milliseconds(time.now)
      try household.add("Milk")
      try household.receive(
        record(
          .purchase,
          RecordID.purchase(itemID: milk, boughtBy: someone, at: now),
          SyncClock(time: now, counter: 0, phone: otherMember),
          [
            .itemID: .id(milk), .boughtBy: .id(someone), .boughtAt: .integer(now),
            .addedBy: .id(someone), .addedAt: .integer(now),
          ]
        )
      )
      let purchase = try #require(try household.history(of: milk)?.purchases.first)
      #expect(
        purchase.lines(now: time.now)
          == [PurchaseLine(text: "Added and checked off by someone", day: .today)]
      )
    }
  }
}
