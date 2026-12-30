import Foundation
import Testing

@testable import GroceriesKit

// When things happened, as rows read it.
struct RowTimesTests {
  // Times that fall on different days in Los Angeles and Tokyo: one today and one yesterday in Los
  // Angeles, one earlier this year, and one in another year.
  private static let dates = [
    "2026-12-16T01:48:00Z", "2026-12-15T05:12:00Z", "2026-12-03T04:15:00Z", "2025-12-20T06:48:00Z",
  ]

  // Each date as of 6 PM on December 15 in Los Angeles, which is 11 AM on December 16 in Tokyo.
  private static func read(_ cycle: Locale.HourCycle, in zone: String) throws -> [String] {
    var components = Locale.Components(identifier: "en_US")
    components.hourCycle = cycle
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    let now = try Date("2026-12-16T02:00:00Z", strategy: .iso8601)
    let times = RowTimes(now: now, calendar: calendar, locale: Locale(components: components))
    return try dates.map { date in
      // The system puts a narrow space before AM and PM.
      times.text(try Date(date, strategy: .iso8601)).replacing("\u{202F}", with: " ")
    }
  }

  @Test func timesFollowThe12Or24HourSetting() throws {
    #expect(
      try Self.read(.oneToTwelve, in: "America/Los_Angeles")
        == ["Today, 5:48 PM", "Yesterday, 9:12 PM", "Dec 2, 8:15 PM", "Dec 19, 2025, 10:48 PM"]
    )
    #expect(
      try Self.read(.zeroToTwentyThree, in: "America/Los_Angeles")
        == ["Today, 17:48", "Yesterday, 21:12", "Dec 2, 20:15", "Dec 19, 2025, 22:48"]
    )
  }

  @Test func daysAndTimesFollowTheTimeZone() throws {
    #expect(
      try Self.read(.oneToTwelve, in: "Asia/Tokyo")
        == ["Today, 10:48 AM", "Yesterday, 2:12 PM", "Dec 3, 1:15 PM", "Dec 20, 2025, 3:48 PM"]
    )
  }
}
