import Foundation

// Where the app reads the time, for clocks and for times in its records. Tests fix it.
public struct TimeSource: Sendable {
  public let now: @Sendable () -> Date

  public init(now: @escaping @Sendable () -> Date) {
    self.now = now
  }

  public static let system = TimeSource { Date() }

  public static func fixed(_ date: Date) -> TimeSource {
    TimeSource { date }
  }

  // Milliseconds since the Unix epoch, as clocks hold time.
  public var milliseconds: Int {
    Int((now().timeIntervalSince1970 * 1000).rounded(.down))
  }
}
