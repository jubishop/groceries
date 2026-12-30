import AppSync
import Foundation

// What an app adds to the server: its definition and migrations, and whatever else of its own runs
// there. Everything but those two does nothing unless the app says otherwise.
public protocol ServerApp: Sendable {
  var definition: SyncDefinition { get }

  // The database's schema, one migration at a time, beginning with `Migration.syncTables`. `PRAGMA
  // user_version` counts the ones a database has run, so a migration never changes once a deployed
  // server has run it: change the schema with a new one at the end. A deployment that fails rolls
  // back to the release before it on the migrated database, so that release must still run with the
  // migration.
  var migrations: [Migration] { get }

  // Record types that older builds still push and nothing wants. The server skips them without a
  // rejection, since a phone deletes its copy of a record the server rejects.
  var retiredTypes: Set<String> { get }

  // Called for each record a push changes, in the push's transaction, once the record and its feed
  // entries are saved. It can read records and use the app's own tables, but must not change
  // records. Throwing rolls back the whole push.
  func recordChanged(_ change: RecordChange, in transaction: Transaction) async throws

  // Decides what goes of a unit of records that a phone erased, in the transaction of the push that
  // asks, once the push's own records are merged. It returns those of the request's records to erase
  // for good, or none to refuse the unit, and the phone gets back the rest. It can read records and
  // use the app's own tables, but must not change records. Throwing rolls back the whole push. Unless
  // the app says otherwise, a phone can erase nothing.
  func recordsToErase(
    _ request: ErasureRequest,
    in transaction: Transaction
  ) async throws -> [SyncRecord]

  // Called for each record erased, by a phone or by the server's own code, in the same transaction,
  // once it and whatever goes with it are gone, for the app to drop its own rows about it. Throwing
  // rolls back the transaction.
  func recordErased(_ erasure: RecordErasure, in transaction: Transaction) async throws

  // Keeps a pushed record of a type kept apart from the feeds, in the push's transaction. A phone
  // may push one again, which must add nothing. Throwing a `RejectionReason`, before it writes
  // anything, refuses that record alone, and any other error rolls back the whole push.
  func keep(_ record: SyncRecord, from arrival: Arrival, in transaction: Transaction) async throws

  // Called in the transaction that gives every feed a new ID, as after restoring a backup, with the
  // time in milliseconds since the Unix epoch.
  func feedsRotated(at time: Int, in transaction: Transaction) async throws

  func routes(on server: Server) -> [ServerRoute]
  func services(on server: Server) -> [ServerService]
}

extension ServerApp {
  public var retiredTypes: Set<String> { [] }
  public func recordChanged(_ change: RecordChange, in transaction: Transaction) async throws {}
  public func recordsToErase(
    _ request: ErasureRequest,
    in transaction: Transaction
  ) async throws -> [SyncRecord] { [] }
  public func recordErased(_ erasure: RecordErasure, in transaction: Transaction) async throws {}
  public func keep(
    _ record: SyncRecord,
    from arrival: Arrival,
    in transaction: Transaction
  ) async throws {}
  public func feedsRotated(at time: Int, in transaction: Transaction) async throws {}
  public func routes(on server: Server) -> [ServerRoute] { [] }
  public func services(on server: Server) -> [ServerService] { [] }
}

// Who sent a request, by the member and build its headers name, and when it arrived, in
// milliseconds since the Unix epoch.
public struct Arrival: Hashable, Sendable {
  public let member: UUID
  public let client: ClientHeader
  public let time: Int
}

// A record that a push changed.
public struct RecordChange: Sendable {
  // The server's copy before, or nil for a record it lacked.
  public let before: SyncRecord?
  public let after: SyncRecord
  // The fields the phone pushed, with their clocks, including any that lost to the server's.
  public let pushed: SyncRecord
  public let arrival: Arrival
}

// The records that a phone erased as one unit, as the server holds them now.
public struct ErasureRequest: Sendable {
  // Every record that the phone named, in its order.
  public let asked: [RecordKey]
  // The server's copies of those that can go, in the same order. It leaves out a record that the
  // server doesn't have, and one that the phone's feed doesn't carry, as when someone else hid it.
  public let records: [SyncRecord]
  public let arrival: Arrival
}

// A record that was erased.
public struct RecordErasure: Sendable {
  // The server's last copy.
  public let record: SyncRecord
  // The push that asked, or nil when the server's own code erased the record.
  public let arrival: Arrival?
}

// The running server, as an app's routes and services use it.
public struct Server: Sendable {
  public let clock: any ServerClock
  public let reporter: FailureReporter
  private let store: Store

  init(store: Store, clock: any ServerClock, reporter: FailureReporter) {
    self.store = store
    self.clock = clock
    self.reporter = reporter
  }

  // Runs `body` in a read transaction, which sees one consistent copy of the database.
  public func read<Value>(_ body: (Transaction) async throws -> Value) async throws -> Value {
    try await store.read(body)
  }

  // Runs `body` in a write transaction, which no other overlaps, and commits it, or rolls it back
  // when `body` throws. Transactions run one at a time, so starting one inside another never ends.
  public func write<Value>(_ body: (Transaction) async throws -> Value) async throws -> Value {
    try await store.write(body)
  }

  // The transactions that change the database from now on, from a push or anything else.
  public func commits() -> Commits {
    Commits(signal: store.commits, clock: clock)
  }
}

// The commits since a service began to watch.
public struct Commits: Sendable {
  private let commits: AsyncStream<Void>
  private let listener: AsyncStream<Void>.Continuation
  private let clock: any ServerClock

  init(signal: CommitSignal, clock: any ServerClock) {
    (commits, listener) = signal.listen()
    self.clock = clock
  }

  // Returns once something has been committed since the last call returned, or since watching
  // began, or after `limit`. It can return early, so look at the database rather than count on a
  // change. It throws when the task is cancelled.
  public func next(within limit: Duration? = nil) async throws {
    let timer = limit.map { limit in
      Task {
        try await clock.sleep(for: limit)
        listener.yield()
      }
    }
    defer { timer?.cancel() }
    var iterator = commits.makeAsyncIterator()
    _ = await iterator.next()
    try Task.checkCancellation()
  }
}
