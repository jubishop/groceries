import Foundation
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

// What the engine asks of the server between cycles, and what it makes of each answer.
@Suite(.timeLimit(.minutes(1)))
struct WaitForChangeTests {
  // A time that passes only while the server holds a request.
  private final class HeldTime: Sendable {
    private let start = ContinuousClock.now
    private let passed = Mutex(Duration.zero)

    var now: ContinuousClock.Instant { start + passed.withLock { $0 } }

    func pass(_ duration: Duration) { passed.withLock { $0 += duration } }
  }

  // Runs `body` with an engine that has synced once, on a server that then answers every request with
  // `answer` after holding it.
  private func withSyncedEngine(
    holding: Duration = .zero,
    answer: @escaping ScriptedTransport.Handler = ScriptedTransport.accepting,
    _ body:
      @escaping @Sendable (
        Household, SyncEngine, ScriptedTransport, RecordingReporter
      ) async throws -> Void
  ) async throws {
    let transport = ScriptedTransport()
    let time = HeldTime()
    let now: @Sendable () -> ContinuousClock.Instant = { time.now }
    try await withEngine(transport: transport, now: now) { household, engine, reporter in
      #expect(await engine.sync() == .synced)
      transport.answer { request in
        time.pass(holding)
        return try answer(request)
      }
      try await body(household, engine, transport, reporter)
    }
  }

  @Test func asksTheServerToHoldThePull() async throws {
    try await withSyncedEngine(holding: .seconds(25)) { _, engine, transport, _ throws in
      let pull = try #require(transport.requests.last)
      #expect(await engine.waitForChange() == .unchanged)
      let request = try #require(transport.requests.last)
      let cursor = FeedCursor(feedID: ScriptedTransport.feed, seq: 1)
      let url = try #require(request.url)
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
      #expect(
        query == [
          URLQueryItem(name: "after", value: cursor.description),
          URLQueryItem(name: "wait", value: "25"),
        ]
      )
      #expect(request.value(forHTTPHeaderField: "If-None-Match") == cursor.entityTag)
      #expect(request.timeoutInterval == 35)
      // A cycle's own pull is answered at once.
      #expect(pull.url?.query()?.contains("wait") != true)
      #expect(pull.timeoutInterval == 10)
    }
  }

  @Test(arguments: [
    (Duration.zero, WaitOutcome.unchangedEarly), (.seconds(12), .unchangedEarly),
    (.seconds(24), .unchanged),
  ])
  func tellsAnEarlyAnswerFromAQuietWait(held: Duration, outcome: WaitOutcome) async throws {
    try await withSyncedEngine(holding: held) { _, engine, _, reporter throws in
      #expect(await engine.waitForChange() == outcome)
      #expect(reporter.reported.isEmpty)
    }
  }

  // The wait takes nothing from the answer, which the cycle that follows pulls.
  @Test func aChangeIsLeftToTheNextCycle() async throws {
    let bread = record(
      .item,
      RecordID.item(name: "Bread"),
      SyncClock(time: 5, counter: 0, member: otherMember),
      [.name: .string("Bread")]
    )
    let next = FeedCursor(feedID: ScriptedTransport.feed, seq: 2)
    let answer: ScriptedTransport.Handler = { request in
      if request.value(forHTTPHeaderField: "If-None-Match") == next.entityTag {
        return (304, Data())
      }
      let page = PullResponse(
        changes: [WireRecord(bread)],
        cursor: next.description,
        more: false
      )
      return (200, try SyncJSON.encode(page))
    }
    try await withSyncedEngine(answer: answer) { household, engine, _, _ throws in
      let progress = try household.progress()
      #expect(await engine.waitForChange() == .changed)
      #expect(try household.progress() == progress)
      #expect(try household.record(.item, bread.id) == nil)
      #expect(await engine.sync() == .synced)
      #expect(try household.record(.item, bread.id) != nil)
      #expect(await engine.waitForChange() == .unchangedEarly)
    }
  }

  // A cycle registers again, reconciles, or asks for the update.
  @Test(arguments: [
    (403, SyncErrorCode.memberNotRegistered), (410, .feedReset), (426, .updateRequired),
  ])
  func aRefusalACycleHandlesStartsOne(status: Int, code: SyncErrorCode) async throws {
    let answer: ScriptedTransport.Handler = { _ in
      (status, try SyncJSON.encode(ErrorResponse(error: "No.", code: code)))
    }
    try await withSyncedEngine(answer: answer) { _, engine, _, reporter throws in
      #expect(await engine.waitForChange() == .changed)
      #expect(reporter.reported.isEmpty)
    }
  }

  // A cycle shows that the phone is offline. Any other failure, such as a restarting server's, says
  // little, and nothing reports it.
  @Test(arguments: [
    (URLError.Code.notConnectedToInternet, WaitOutcome.changed), (.timedOut, .failed),
    (.networkConnectionLost, .failed), (.cancelled, .failed),
  ])
  func aFailureIsNotReported(error: URLError.Code, outcome: WaitOutcome) async throws {
    let answer: ScriptedTransport.Handler = { _ in throw URLError(error) }
    try await withSyncedEngine(answer: answer) { _, engine, _, reporter throws in
      #expect(await engine.waitForChange() == outcome)
      #expect(reporter.reported.isEmpty)
    }
  }

  @Test func aServerErrorIsNotReported() async throws {
    let answer: ScriptedTransport.Handler = { _ in (502, Data("<html>".utf8)) }
    try await withSyncedEngine(answer: answer) { _, engine, _, reporter throws in
      #expect(await engine.waitForChange() == .failed)
      #expect(reporter.reported.isEmpty)
    }
  }

  // Without a position in the feed, the server would answer at once each time.
  @Test func aPhoneThatHasPulledNothingDoesNotAsk() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { _, engine, reporter throws in
      #expect(await engine.waitForChange() == .failed)
      #expect(transport.requests.isEmpty)
      #expect(reporter.reported.isEmpty)
    }
  }
}
