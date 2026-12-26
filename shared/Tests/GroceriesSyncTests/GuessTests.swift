import AppSync
import GroceriesSync
import Testing

struct GuessTests {
  // The set's revision counts for more than who guessed, and any real clock for more than both.
  @Test func ranksAGuessByItsRevisionBelowEveryRealClock() {
    let guess = SyncClock.guess(from: 2, phone: memberA)
    #expect(guess.description == "0:2:1A000000-0000-4000-8000-000000000000")
    #expect(.guess(from: 1, phone: memberC) < guess)
    #expect(.zero(phone: memberC) < guess)
    #expect(guess < .guess(from: 2, phone: memberC))
    #expect(guess < clock(1, 0, memberA))
    #expect(guess.isGuess)
    #expect(SyncClock.zero(phone: memberA).isGuess)
    #expect(!clock(1, 0, memberA).isGuess)
  }
}
