import AppSyncPhone
import AppSyncServer
import Foundation
import Synchronization

// A phone's time, which the test sets: seconds after a fixed start.
public final class PhoneTime: Sendable {
  public static let start = Date(timeIntervalSince1970: 1_765_931_234)

  private let date = Mutex(PhoneTime.start)

  public init() {}

  public var source: TimeSource { TimeSource { [self] in date.withLock { $0 } } }

  public func set(_ seconds: Int) {
    date.withLock { $0 = Self.start.addingTimeInterval(TimeInterval(seconds)) }
  }
}

// The time that the phones and the server share, which passes only when the test moves it.
public final class SharedClock: ServerClock, SyncSleeper {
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
    let start = ContinuousClock.now
    var instant: ContinuousClock.Instant
    var sleeps: [UUID: Sleep] = [:]
    var watches: [Watch] = []

    init() { instant = start }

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

  private let date: Date
  private let state = Mutex(State())

  // `date` is the server's wall-clock time as the test begins.
  public init(at date: Date = PhoneTime.start) {
    self.date = date
  }

  // What SyncEngine's `now` reads.
  public var instant: ContinuousClock.Instant { state.withLock { $0.instant } }

  // The server's wall-clock time, which moves along.
  public var now: Date {
    let passed = state.withLock { $0.instant - $0.start }
    return date.addingTimeInterval(passed / .seconds(1))
  }

  public func sleep(for duration: Duration) async throws {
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
  public func sleeping(for duration: Duration, by count: Int) async {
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
  public func advance(by duration: Duration) {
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
