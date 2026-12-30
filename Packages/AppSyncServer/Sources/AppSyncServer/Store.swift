import AppSync
import Foundation
import Logging
import SQLiteNIO

// The server's SQLite database: every record, keyed by type and ID, with its fields and clocks as
// JSON, the feeds, each with its ID and `head`, and the app's own tables. One connection serves
// every request, one transaction at a time.
final class Store: Sendable {
  // Sent once each transaction that changed anything has committed.
  let commits = CommitSignal()
  let feeds: SyncFeeds
  // Sent once each transaction that moved a feed's `head` has committed, by the feed's name.
  private let feedCommits: [String: CommitSignal]
  private let definition: SyncDefinition
  private let recordErased: Transaction.ErasureHook
  private let connection: SQLiteConnection
  private let lock = AsyncLock()

  private init(connection: SQLiteConnection, app: some ServerApp) {
    self.connection = connection
    definition = app.definition
    recordErased = { try await app.recordErased($0, in: $1) }
    feeds = definition.feeds
    feedCommits = Dictionary(
      uniqueKeysWithValues: definition.feeds.names.map { ($0, CommitSignal()) }
    )
  }

  // Opens the database at `path`, creating it if needed, and brings its schema up to date.
  static func open(path: String, for app: some ServerApp) async throws -> Store {
    let connection = try await SQLiteConnection.open(
      storage: .file(path: path),
      logger: Logger(label: "\(app.definition.identifier)-server.sqlite")
    )
    let store = Store(connection: connection, app: app)
    do {
      try await store.prepare(app.migrations)
    } catch {
      try await store.close()
      throw error
    }
    return store
  }

  // In a task of its own, since a cancelled task runs nothing on the connection.
  func close() async throws {
    try await Task { try await connection.close() }.value
  }

  // The commits that move this feed's `head`.
  func commits(to feed: String) -> CommitSignal {
    guard let signal = feedCommits[feed] else { preconditionFailure("There is no feed \(feed)") }
    return signal
  }

  // Runs `body` in a write transaction, which no other transaction overlaps, and commits it, or
  // rolls it back when `body` throws.
  func write<Value>(_ body: (Transaction) async throws -> Value) async throws -> Value {
    let (value, changed, moved) = try await transaction(begin: "BEGIN IMMEDIATE") { transaction in
      let before = try await transaction.totalChanges()
      let value = try await body(transaction)
      return (value, try await transaction.totalChanges() != before, transaction.movedFeeds)
    }
    // An erasure also moves a feed that only a later release, since rolled back, has.
    for feed in moved { feedCommits[feed]?.send() }
    if changed { commits.send() }
    return value
  }

  // Runs `body` in a read transaction, which sees one consistent copy of the database.
  func read<Value>(_ body: (Transaction) async throws -> Value) async throws -> Value {
    try await transaction(begin: "BEGIN", body)
  }

  private func prepare(_ migrations: [Migration]) async throws {
    // A write-ahead log lets backups read while the server writes, and FULL syncs each commit, so
    // a push a phone saw succeed survives a power loss.
    _ = try await connection.query("PRAGMA journal_mode = WAL")
    _ = try await connection.query("PRAGMA synchronous = FULL")
    _ = try await connection.query("PRAGMA busy_timeout = 5000")
    let version = try await connection.query("PRAGMA user_version").first?.column("user_version")?
      .integer
    guard let version else { throw StoreError.missingVersion }
    // A version past this release's migrations is the next release's, whose deployment failed and
    // rolled back to this one, so serve it rather than leave production down.
    for (index, migration) in migrations.enumerated() where index >= version {
      try await write { transaction in
        try await migration.run(transaction)
        try await transaction.execute("PRAGMA user_version = \(index + 1)")
      }
    }
    try await write { try await $0.makeFeeds() }
  }

  private func transaction<Value>(
    begin: String,
    _ body: (Transaction) async throws -> Value
  ) async throws -> Value {
    try await lock.withLock {
      _ = try await connection.query(begin)
      let value: Value
      do {
        value = try await body(
          Transaction(
            connection: connection,
            definition: definition,
            recordErased: recordErased
          )
        )
        _ = try await connection.query("COMMIT")
      } catch {
        await rollBack()
        throw error
      }
      return value
    }
  }

  // In a task of its own, since a cancelled task runs nothing on the connection, which would leave
  // the transaction open for the next one to fail in.
  private func rollBack() async {
    do {
      try await Task { _ = try await connection.query("ROLLBACK") }.value
    } catch {
      // SQLite has already rolled the transaction back after some errors, such as a full disk,
      // which fails this ROLLBACK. The error that ended the transaction is the one to report.
    }
  }
}

enum StoreError: Error {
  // The app has one feed, which keeps no removal to tell its phones that a record is gone.
  case cannotErase
  case missingVersion
  case missingFeed
  case unreadableRecord
}
