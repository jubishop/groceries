import Foundation

// The hybrid logical clock of one write: a time in milliseconds since the Unix epoch, a counter,
// and the ID of the phone that made it, which no other phone has, not even another of the same
// person's, so a clock names a single write. Clocks compare by time, then counter, then phone ID as its
// uppercase string, and on the wire one is "<time>:<counter>:<phone ID>".
public struct SyncClock: Hashable, Sendable, Comparable, LosslessStringConvertible {
  public let time: Int
  public let counter: Int
  public let phone: UUID

  public init(time: Int, counter: Int, phone: UUID) {
    self.time = time
    self.counter = counter
    self.phone = phone
  }

  public init?(_ description: String) {
    let parts = description.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3,
      let time = parts[0].decimalNumber,
      let counter = parts[1].decimalNumber,
      let phone = UUID(uuidString: String(parts[2]))
    else { return nil }
    self.init(time: time, counter: counter, phone: phone)
  }

  // The zero clock ranks below every real clock. Phones write immutable fields and first-seen
  // guesses with it.
  public static func zero(phone: UUID) -> SyncClock {
    SyncClock(time: 0, counter: 0, phone: phone)
  }

  // The clock of a guess at an item's art from the clip art set with this revision. It ranks below
  // every real clock and above every guess from an older set. Builds from before sets had revisions
  // guessed with the zero clock.
  public static func guess(from revision: Int, phone: UUID) -> SyncClock {
    SyncClock(time: 0, counter: revision, phone: phone)
  }

  // Whether an item's art with this clock is a guess, which no person chose.
  public var isGuess: Bool { time == 0 }

  public var description: String { "\(time):\(counter):\(phone.uuidString)" }

  public static func < (lhs: SyncClock, rhs: SyncClock) -> Bool {
    (lhs.time, lhs.counter, lhs.phone.uuidString) < (rhs.time, rhs.counter, rhs.phone.uuidString)
  }
}

// A phone's `latest`: the greatest time and counter it has made or merged. Each new clock is later
// than every clock the phone has seen, whatever its own time says, so a phone's new edit never
// loses to an edit it has already seen.
public struct LatestClock: Hashable, Sendable {
  public private(set) var time: Int
  public private(set) var counter: Int

  public init(time: Int = 0, counter: Int = 0) {
    self.time = time
    self.counter = counter
  }

  // A clock for one user action, which stamps all its writes with it. Its time is the later of
  // `now` and `latest`'s, and its counter follows `latest`'s when the times are equal.
  public mutating func next(now: Int, phone: UUID) -> SyncClock {
    if now > time {
      time = now
      counter = 0
    } else {
      counter += 1
    }
    return SyncClock(time: time, counter: counter, phone: phone)
  }

  public mutating func observe(_ clock: SyncClock) {
    guard (clock.time, clock.counter) > (time, counter) else { return }
    time = clock.time
    counter = clock.counter
  }

  // Merging any record raises `latest` to the greatest clock in it.
  public mutating func observe(_ record: SyncRecord) {
    for field in record.fields.values {
      observe(field.clock)
    }
  }
}
