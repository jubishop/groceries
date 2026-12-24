import Foundation

// Where the app reads the time, for clocks, when entries were added, and how long ago that was.
// Tests and UI tests fix it.
public struct TimeSource: Sendable {
  public let now: @Sendable () -> Date

  public init(now: @escaping @Sendable () -> Date) {
    self.now = now
  }

  public static let system = TimeSource { Date() }

  public static func fixed(_ date: Date) -> TimeSource {
    TimeSource { date }
  }

  // Milliseconds since the Unix epoch, as clocks and `addedAt` hold time.
  var milliseconds: Int {
    Int((now().timeIntervalSince1970 * 1000).rounded(.down))
  }
}

extension Date {
  // A time in milliseconds since the Unix epoch, as records hold it.
  init(milliseconds: Int) {
    self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
  }
}
