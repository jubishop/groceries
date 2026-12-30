import AppSyncPhone
import Foundation

// Says when things happened, as of `now`, as rows read it: the day as `RelativeDay` has it, then the
// hour and minute, such as "Today, 5:48 PM" or "Dec 19, 2025, 17:48". The day and time are those of the
// calendar's time zone, and the locale holds the 12- or 24-hour setting.
struct RowTimes {
  let now: Date
  var calendar = Calendar.current
  var locale = Locale.current

  private var style: Date.FormatStyle {
    Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
  }

  func text(_ date: Date) -> String {
    let day = RelativeDay(date, now: now, calendar: calendar)
    return "\(day.text(style)), \(time(date))"
  }

  // The time alone when `date` is on the same day as `shown`, whose day the reader already sees.
  func text(_ date: Date, beside shown: Date) -> String {
    calendar.isDate(date, inSameDayAs: shown) ? time(date) : text(date)
  }

  private func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }
}

extension Household {
  var rowTimes: RowTimes { RowTimes(now: time.now()) }
}
