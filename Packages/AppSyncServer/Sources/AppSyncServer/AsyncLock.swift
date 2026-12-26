import Synchronization

// A lock that tasks wait on without blocking a thread, granted in the order they asked. The store
// holds it for each transaction, since statements of two tasks on one SQLite connection would
// otherwise interleave inside each other's transactions.
final class AsyncLock: Sendable {
  private struct State {
    var held = false
    var waiting: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  func withLock<Value>(_ body: () async throws -> Value) async throws -> Value {
    await lock()
    defer { unlock() }
    return try await body()
  }

  private func lock() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let granted = state.withLock { state in
        if state.held {
          state.waiting.append(continuation)
          return false
        }
        state.held = true
        return true
      }
      if granted { continuation.resume() }
    }
  }

  // Hands the lock to the longest waiter, or frees it.
  private func unlock() {
    let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
      guard !state.waiting.isEmpty else {
        state.held = false
        return nil
      }
      return state.waiting.removeFirst()
    }
    next?.resume()
  }
}
