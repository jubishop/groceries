import AppSync
import Foundation

extension SyncClock {
  // The clock of a guess at an item's art from the clip art set with this revision. It ranks below
  // every real clock and above every guess from an older set. Builds from before sets had revisions
  // guessed with the zero clock.
  public static func guess(from revision: Int, phone: UUID) -> SyncClock {
    SyncClock(time: 0, counter: revision, phone: phone)
  }

  // Whether an item's art with this clock is a guess, which no person chose.
  public var isGuess: Bool { time == 0 }
}
