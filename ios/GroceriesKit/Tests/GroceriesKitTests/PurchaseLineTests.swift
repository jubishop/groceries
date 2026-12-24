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

  @Test func aMemberThePhoneDoesNotKnowIsSomeone() throws {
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

  // Reinstalling the app makes a person a new member, entered with the same name again. Two members
  // the phone doesn't know may be two people.
  @Test(
    arguments: [
      ("Alex", "Alex", "Added and checked off by Alex"),
      ("Sam", "Alex", "Added by Sam, checked off by Alex"),
      (nil, "Alex", "Added by someone, checked off by Alex"),
      (nil, nil, "Added by someone, checked off by someone"),
    ]
  )
  func twoMembersAreOnePersonOnlyByName(adder: String?, buyer: String?, text: String) throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      let buyerID = uuid("3C000000-0000-4000-8000-000000000000")
      let now = milliseconds(time.now)
      let clock = SyncClock(time: now, counter: 0, member: otherMember)
      for (id, name) in [(otherMember, adder), (buyerID, buyer)] {
        guard let name else { continue }
        try household.receive(record(.member, id, clock, [.name: .string(name)]))
      }
      try household.add("Milk")
      try household.receive(
        record(
          .purchase,
          RecordID.purchase(itemID: milk, boughtBy: buyerID, at: now),
          clock,
          [
            .itemID: .id(milk), .boughtBy: .id(buyerID), .boughtAt: .integer(now),
            .addedBy: .id(otherMember), .addedAt: .integer(now),
          ]
        )
      )
      let purchase = try #require(try household.history(of: milk)?.purchases.first)
      #expect(purchase.lines(now: time.now) == [PurchaseLine(text: text, day: .today)])
    }
  }

  // One member the phone doesn't know is still one person.
  @Test func oneUnknownMemberIsOnePerson() throws {
    try withHousehold { household, time in
      let milk = RecordID.item(name: "Milk")
      let now = milliseconds(time.now)
      try household.add("Milk")
      try household.receive(
        record(
          .purchase,
          RecordID.purchase(itemID: milk, boughtBy: otherMember, at: now),
          SyncClock(time: now, counter: 0, member: otherMember),
          [
            .itemID: .id(milk), .boughtBy: .id(otherMember), .boughtAt: .integer(now),
            .addedBy: .id(otherMember), .addedAt: .integer(now),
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
