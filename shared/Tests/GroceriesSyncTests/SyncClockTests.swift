import Foundation
import GroceriesSync
import Testing

struct SyncClockTests {
  @Test func readsAndWritesTheWireForm() throws {
    let text = "1765931234567:0:5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718"
    let clock = try #require(SyncClock(text))
    #expect(clock.time == 1_765_931_234_567)
    #expect(clock.counter == 0)
    #expect(clock.member == uuid("5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718"))
    #expect(clock.description == text)
  }

  @Test func writesTheMemberInUppercase() throws {
    let clock = try #require(SyncClock("5:1:5f0e1c2a-9b3d-4e8f-a1b2-c3d4e5f60718"))
    #expect(clock.description == "5:1:5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718")
  }

  @Test(
    arguments: [
      "", "1:2", "1:2:3:4", ":0:1A000000-0000-4000-8000-000000000000",
      "1::1A000000-0000-4000-8000-000000000000", "-1:0:1A000000-0000-4000-8000-000000000000",
      "+1:0:1A000000-0000-4000-8000-000000000000", "1:-1:1A000000-0000-4000-8000-000000000000",
      " 1:0:1A000000-0000-4000-8000-000000000000", "1.5:0:1A000000-0000-4000-8000-000000000000",
      "99999999999999999999:0:1A000000-0000-4000-8000-000000000000", "1:0:not-a-member",
      "1:0:1A000000-0000-4000-8000-000000000000:2",
    ]
  )
  func rejectsAMalformedClock(_ text: String) {
    #expect(SyncClock(text) == nil)
  }

  @Test func comparesByTimeThenCounterThenMember() {
    #expect(clock(1, 9, memberC) < clock(2, 0, memberA))
    #expect(clock(2, 0, memberC) < clock(2, 1, memberA))
    #expect(clock(2, 1, memberA) < clock(2, 1, memberB))
    #expect(!(clock(2, 1, memberB) < clock(2, 1, memberB)))
  }

  // As uppercase strings, digits sort before letters, so "9…" ranks below "A…".
  @Test func comparesMembersAsUppercaseStrings() {
    let digit = uuid("9FFFFFFF-FFFF-4FFF-BFFF-FFFFFFFFFFFF")
    let letter = uuid("A0000000-0000-4000-8000-000000000000")
    #expect(clock(5, 0, digit) < clock(5, 0, letter))
  }

  @Test func ranksTheZeroClockBelowEveryRealClock() {
    let zero = SyncClock.zero(member: memberC)
    #expect(zero.description == "0:0:3C000000-0000-4000-8000-000000000000")
    #expect(zero < clock(1, 0, memberA))
    #expect(SyncClock.zero(member: memberA) < zero)
  }

  // The set's revision counts for more than who guessed, and any real clock for more than both.
  @Test func ranksAGuessByItsRevisionBelowEveryRealClock() {
    let guess = SyncClock.guess(from: 2, member: memberA)
    #expect(guess.description == "0:2:1A000000-0000-4000-8000-000000000000")
    #expect(.guess(from: 1, member: memberC) < guess)
    #expect(.zero(member: memberC) < guess)
    #expect(guess < .guess(from: 2, member: memberC))
    #expect(guess < clock(1, 0, memberA))
    #expect(guess.isGuess)
    #expect(SyncClock.zero(member: memberA).isGuess)
    #expect(!clock(1, 0, memberA).isGuess)
  }

  @Test func stampsANewClockFromTheTime() {
    var latest = LatestClock()
    #expect(latest.next(now: 1_000, member: memberA) == clock(1_000, 0, memberA))
    #expect(latest.next(now: 2_000, member: memberA) == clock(2_000, 0, memberA))
  }

  @Test func countsWritesWithinOneMillisecond() {
    var latest = LatestClock()
    _ = latest.next(now: 1_000, member: memberA)
    #expect(latest.next(now: 1_000, member: memberA) == clock(1_000, 1, memberA))
    #expect(latest.next(now: 1_000, member: memberA) == clock(1_000, 2, memberA))
  }

  @Test func keepsCountingWhenTheTimeGoesBack() {
    var latest = LatestClock(time: 5_000, counter: 3)
    #expect(latest.next(now: 4_000, member: memberA) == clock(5_000, 4, memberA))
    #expect(latest.time == 5_000)
    #expect(latest.counter == 4)
  }

  @Test func raisesLatestToTheGreatestClockInAMergedRecord() {
    var latest = LatestClock(time: 2_000, counter: 0)
    var item = SyncRecord(type: .item, id: UUID())
    item.fields[.name] = SyncField(.string("Milk"), clock: .zero(member: memberB))
    item.fields[.note] = SyncField(.string("2%"), clock: clock(3_000, 2, memberB))
    item.fields[.deleted] = SyncField(.bool(false), clock: clock(2_500, 0, memberC))
    latest.observe(item)
    #expect(latest == LatestClock(time: 3_000, counter: 2))
  }

  @Test func neverLowersLatest() {
    var latest = LatestClock(time: 2_000, counter: 5)
    latest.observe(clock(2_000, 4, memberC))
    latest.observe(clock(1_000, 9, memberC))
    latest.observe(.zero(member: memberC))
    #expect(latest == LatestClock(time: 2_000, counter: 5))
  }

  // A phone whose own time runs behind still beats an edit it has seen from a phone whose time runs
  // ahead.
  @Test func beatsEveryClockItHasSeen() {
    var latest = LatestClock()
    let fast = clock(9_000, 0, memberC)
    latest.observe(fast)
    let next = latest.next(now: 1_000, member: memberA)
    #expect(fast < next)
    #expect(next == clock(9_000, 1, memberA))
  }
}
