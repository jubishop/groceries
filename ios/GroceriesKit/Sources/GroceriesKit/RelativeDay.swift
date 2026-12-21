import Foundation

// The day something happened, such as an entry's addition or a purchase, as rows read it: Today,
// Yesterday, then a calendar date, with its year only when that isn't the current year.
public enum RelativeDay: Hashable, Sendable {
  case today
  case yesterday
  case thisYear(Date)
  case otherYear(Date)

  public init(_ date: Date, now: Date, calendar: Calendar = .current) {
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

  public var text: String {
    switch self {
    case .today: "Today"
    case .yesterday: "Yesterday"
    case .thisYear(let date): date.formatted(.dateTime.month(.abbreviated).day())
    case .otherYear(let date): date.formatted(.dateTime.month(.abbreviated).day().year())
    }
  }

  // The day within a sentence, such as "Last bought today by Sam".
  public var inSentence: String {
    switch self {
    case .today: "today"
    case .yesterday: "yesterday"
    case .thisYear, .otherYear: text
    }
  }
}
