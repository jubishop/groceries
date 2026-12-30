import Foundation

// The day something happened, such as a purchase, as rows read it: Today, Yesterday, then a calendar
// date, with its year only when that isn't the current year. `RowTimes` adds the time.
enum RelativeDay: Hashable, Sendable {
  case today
  case yesterday
  case thisYear(Date)
  case otherYear(Date)

  init(_ date: Date, now: Date, calendar: Calendar = .current) {
    if calendar.isDate(date, inSameDayAs: now) {
      self = .today
    } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      self = .yesterday
    } else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
      self = .thisYear(date)
    } else {
      self = .otherYear(date)
    }
  }

  // The day in a style's locale, calendar, and time zone.
  func text(_ style: Date.FormatStyle = .dateTime) -> String {
    switch self {
    case .today: "Today"
    case .yesterday: "Yesterday"
    case .thisYear(let date): date.formatted(style.month(.abbreviated).day())
    case .otherYear(let date): date.formatted(style.month(.abbreviated).day().year())
    }
  }

  // The day within a sentence, such as "Last bought today by Sam".
  var inSentence: String {
    switch self {
    case .today: "today"
    case .yesterday: "yesterday"
    case .thisYear, .otherYear: text()
    }
  }
}
