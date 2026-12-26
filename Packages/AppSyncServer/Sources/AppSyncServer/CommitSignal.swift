import Foundation
import Synchronization

// Tells its listeners that a write committed, and nothing more: writes can finish out of order, so
// each listener reads what it needs from the database rather than trust a value sent here.
final class CommitSignal: Sendable {
  private let listeners = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

  // The commits from now on, with any that the reader hasn't taken yet folded into one. Finishing
  // the continuation ends them.
  func listen() -> (commits: AsyncStream<Void>, listener: AsyncStream<Void>.Continuation) {
    let (commits, listener) = AsyncStream.makeStream(
      of: Void.self,
      bufferingPolicy: .bufferingNewest(1)
    )
    let id = UUID()
    listener.onTermination = { [weak self] _ in
      _ = self?.listeners.withLock { $0.removeValue(forKey: id) }
    }
    listeners.withLock { $0[id] = listener }
    return (commits, listener)
  }

  func send() {
    for listener in listeners.withLock({ Array($0.values) }) { listener.yield() }
  }
}
