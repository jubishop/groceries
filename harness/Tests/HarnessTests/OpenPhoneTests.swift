import Foundation
import GRDB
import GroceriesServer
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

// Both phones with the app open, so each syncs when the app's own model says to.
@Suite(.timeLimit(.minutes(1)))
struct OpenPhoneTests {
  @Test func anEditReachesTheOtherPhoneInUnderASecond() async throws {
    try await withOpenPhones { ann, ben, clock in
      let start = clock.instant
      try ann.phone.household.add("Milk")
      // The usual half second before an edit goes, though the server holds a request of Ann's.
      await clock.sleeping(for: .milliseconds(500), by: 1)
      clock.advance(by: .milliseconds(500))
      try await ben.phone.shows("Milk")
      #expect(clock.instant - start < .seconds(1))
    }
  }

  // Guesses written less than half a second apart, as while the app picks art for several items, drop
  // the request that would tell of the other phone's edit, but not the cycle that pulls it.
  @Test func anEditArrivesWhileAPhoneGuessesArt() async throws {
    try await withOpenPhones { ann, ben, clock in
      let items = try ["Apples", "Bread"].map { try ann.phone.add($0) }
      await clock.sleeping(for: .milliseconds(500), by: 1)
      clock.advance(by: .milliseconds(500))
      try await ben.phone.shows("Bread")
      await clock.sleeping(for: .seconds(25), by: 2)

      let set = try DrawingSet.newer.catalog()
      let start = clock.instant
      try ben.phone.household.add("Milk")
      for item in items {
        try ann.phone.household.guessArt(nil, from: set, for: item)
        await clock.sleeping(for: .milliseconds(500), by: 2)
        // Ann's app sees the guess before time moves on.
        for _ in 0..<1_000 { await Task.yield() }
        clock.advance(by: .milliseconds(300))
      }
      try await ann.phone.shows("Milk")
      #expect(clock.instant - start < .seconds(1))
    }
  }

  @Test func aQuietMinuteCostsEachPhoneThreeRequests() async throws {
    try await withOpenPhones { ann, ben, clock in
      let before = [ann, ben].map { $0.phone.link.made.count }
      for _ in 0..<2 {
        clock.advance(by: .seconds(25))
        await clock.sleeping(for: .seconds(25), by: 2)
      }
      clock.advance(by: .seconds(10))
      for (open, before) in zip([ann, ben], before) {
        let minute = open.phone.link.made.dropFirst(before)
        // The minute started with the request that the server held for each.
        #expect(minute.count + 1 == 3)
        #expect(minute.allSatisfy { $0.url?.path() == SyncAPI.Path.changes })
      }
    }
  }

  @Test func leavingTheAppEndsTheHeldRequest() async throws {
    try await withOpenPhones { ann, ben, clock in
      ann.app.enterBackground()
      await clock.sleeping(for: .seconds(25), by: 1)
      let made = ann.phone.link.made.count

      try ben.phone.household.add("Milk")
      await clock.sleeping(for: .milliseconds(500), by: 1)
      await clock.sleeping(for: .seconds(25), by: 0)
      clock.advance(by: .milliseconds(500))
      // Ben's next request, once his edit has gone, is the only one held.
      await clock.sleeping(for: .seconds(25), by: 1)
      #expect(ann.phone.link.made.count == made)

      ann.app.setActive(true)
      try await ann.phone.shows("Milk")
      await clock.sleeping(for: .seconds(25), by: 2)
    }
  }

  // Ann's events go behind her edit, whose change is all that Ben's phone hears of.
  @Test func aPhonesEventsWakeNoOther() async throws {
    try await withOpenPhones { ann, ben, clock in
      try ann.phone.household.add("Milk")
      await clock.sleeping(for: .milliseconds(500), by: 1)
      clock.advance(by: .milliseconds(500))
      try await ben.phone.shows("Milk")
      await clock.sleeping(for: .seconds(25), by: 2)
      await ann.app.events?.value
      let pushes = ann.phone.link.made.filter { $0.httpMethod == "POST" }
      let last = try pushes.suffix(2)
        .map { push in
          let body = try #require(push.httpBody)
          let records = try SyncJSON.decode(PushRequest.self, from: body).records
          return Set(records.map { $0.type == RecordType.event.rawValue })
        }
      #expect(last == [[false], [true]])

      let made = ben.phone.link.made.count
      ann.phone.household.events.record(.listShown)
      #expect(await ann.phone.engine.pushEvents() == false)
      #expect(ann.phone.link.made.filter { $0.httpMethod == "POST" }.count == pushes.count + 1)
      // Ben's phone would hear of a change before time moves on.
      for _ in 0..<1_000 { await Task.yield() }
      #expect(ben.phone.link.made.count == made)
    }
  }

  // A phone and its open app's model.
  private struct OpenPhone {
    let phone: TestPhone
    let app: SyncModel
  }

  // Runs `body` with two named phones that hold the same list and have the app open, once the server
  // holds a request for each. Only `clock` moves the time that the phones and the server wait on.
  @MainActor
  private func withOpenPhones(
    _ body: @MainActor (OpenPhone, OpenPhone, SharedClock) async throws -> Void
  ) async throws {
    let server = TestServer()
    let clock = SharedClock()
    let ann = try TestPhone(named: "Ann", now: { clock.instant })
    let ben = try TestPhone(named: "Ben", now: { clock.instant })
    defer {
      server.remove()
      ann.remove()
      ben.remove()
    }
    try await server.session([ann, ben], clock: clock) { @MainActor in
      try await converge(ann, ben, on: server)
      let open = [ann, ben].map { OpenPhone(phone: $0, app: $0.model(waitingOn: clock)) }
      defer { for phone in open { phone.app.stop() } }
      for phone in open {
        phone.app.start()
        phone.app.setActive(true)
      }
      await clock.sleeping(for: .seconds(25), by: 2)
      for phone in open { await phone.app.events?.value }
      try await body(open[0], open[1], clock)
      #expect(open.allSatisfy { $0.app.status == .current })
      #expect(ann.reporter.reported.isEmpty)
      #expect(ben.reporter.reported.isEmpty)
    }
  }
}

extension TestPhone {
  // The open app's model on the phone's engine.
  @MainActor
  fileprivate func model(waitingOn clock: SharedClock) -> SyncModel {
    let engine = engine
    return SyncModel(
      household: household,
      sync: { await engine.sync(for: $0) },
      waitForChange: { await engine.waitForChange() },
      movePhoto: { await engine.movePhoto($0) },
      pushEvents: { await engine.pushEvents() },
      sleeper: clock,
      photoSleeper: clock,
      network: SteadyNetwork(),
      activity: ProcessActivity()
    )
  }

  // Returns once the phone's list shows an item by this name.
  fileprivate func shows(_ name: String) async throws {
    let lists = ValueObservation.tracking { db in try Household.contents(db) }
      .values(in: household.database.writer)
    for try await list in lists where list.onList.contains(where: { $0.name == name }) { return }
  }
}

private struct SteadyNetwork: NetworkMonitor {
  func paths() -> AsyncStream<Bool> {
    AsyncStream { $0.yield(true) }
  }
}

// The time that the phones and the server share, which passes only when the test moves it.
private final class SharedClock: ServerClock, SyncSleeper {
  private struct Sleep {
    let duration: Duration
    let end: ContinuousClock.Instant
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct Watch {
    let id: UUID
    let duration: Duration
    let count: Int
    let continuation: CheckedContinuation<Void, Never>
  }

  private struct State {
    var instant = ContinuousClock.now
    var sleeps: [UUID: Sleep] = [:]
    var watches: [Watch] = []

    func sleeping(for duration: Duration) -> Int {
      sleeps.values.count { $0.duration == duration }
    }

    // Removes and returns the watches whose count of sleeps is reached.
    mutating func endedWatches() -> [Watch] {
      let ended = watches.filter { sleeping(for: $0.duration) == $0.count }
      watches = watches.filter { sleeping(for: $0.duration) != $0.count }
      return ended
    }
  }

  private let state = Mutex(State())

  var instant: ContinuousClock.Instant { state.withLock { $0.instant } }

  // The server's wall-clock time, which nothing here depends on.
  var now: Date { PhoneTime.start }

  func sleep(for duration: Duration) async throws {
    try Task.checkCancellation()
    guard duration > .zero else { return }
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let (cancelled, ready) = state.withLock { state in
          // Cancelled before it was among the sleeps, `onCancel` found nothing to end.
          guard !Task.isCancelled else { return (true, [Watch]()) }
          state.sleeps[id] = Sleep(
            duration: duration,
            end: state.instant + duration,
            continuation: continuation
          )
          return (false, state.endedWatches())
        }
        if cancelled { continuation.resume(throwing: CancellationError()) }
        for watch in ready { watch.continuation.resume() }
      }
    } onCancel: {
      let (sleep, ready) = state.withLock { state in
        (state.sleeps.removeValue(forKey: id), state.endedWatches())
      }
      sleep?.continuation.resume(throwing: CancellationError())
      for watch in ready { watch.continuation.resume() }
    }
  }

  // Returns once exactly `count` sleeps of this length are under way, or the test's time is up.
  func sleeping(for duration: Duration, by count: Int) async {
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let ready = state.withLock { state in
          guard state.sleeping(for: duration) != count, !Task.isCancelled else { return true }
          state.watches.append(
            Watch(id: id, duration: duration, count: count, continuation: continuation)
          )
          return false
        }
        if ready { continuation.resume() }
      }
    } onCancel: {
      let watch = state.withLock { state -> Watch? in
        guard let index = state.watches.firstIndex(where: { $0.id == id }) else { return nil }
        return state.watches.remove(at: index)
      }
      watch?.continuation.resume()
    }
  }

  // Moves the time forward, ending the sleeps it passes.
  func advance(by duration: Duration) {
    let (ended, ready) = state.withLock { state in
      state.instant += duration
      let ended = state.sleeps.filter { $0.value.end <= state.instant }
      for id in ended.keys { state.sleeps.removeValue(forKey: id) }
      return (Array(ended.values), state.endedWatches())
    }
    for sleep in ended { sleep.continuation.resume() }
    for watch in ready { watch.continuation.resume() }
  }
}
