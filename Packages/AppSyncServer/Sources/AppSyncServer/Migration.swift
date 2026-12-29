import AppSync

// One step of the database's schema, which runs in a transaction of its own.
public struct Migration: Sendable {
  let run: @Sendable (Transaction) async throws -> Void

  public init(_ run: @escaping @Sendable (Transaction) async throws -> Void) {
    self.run = run
  }

  public init(_ statements: String...) {
    self.init { transaction in
      for statement in statements { try await transaction.execute(statement) }
    }
  }

  // The tables that sync keeps, which an app's first migration makes and which never change. Which
  // ones depends on whether the app has a rule for its feeds.
  public static let syncTables = Migration { transaction in
    let statements = transaction.feeds.haveRule ? feedTables : oneFeedTables
    for statement in statements { try await transaction.execute(statement) }
  }

  // Applies the feeds' rule to every stored record and adds the entries that differ, which an app
  // needs when it changes its rule or adds a feed. A change also needs a new migration if an
  // earlier one did this, even one whose deployment was rolled back, since the release before it
  // went on adding entries by its own rule.
  public static func applyFeedRule() -> Migration {
    Migration { transaction in try await transaction.applyFeedRule() }
  }

  // With one feed, each record holds its own place in it.
  private static let oneFeedTables = [
    """
    CREATE TABLE metadata (
      singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
      feed_id TEXT NOT NULL,
      head INTEGER NOT NULL
    )
    """,
    """
    CREATE TABLE records (
      type TEXT NOT NULL,
      id TEXT NOT NULL,
      fields TEXT NOT NULL,
      seq INTEGER NOT NULL,
      PRIMARY KEY (type, id)
    ) WITHOUT ROWID
    """,
    "CREATE UNIQUE INDEX records_by_seq ON records (seq)",
  ]

  // With a rule, each feed has at most one entry for a record: the record itself, or its removal. A
  // removal whose record isn't stored says that the record was erased, so nothing else may leave one.
  private static let feedTables = [
    """
    CREATE TABLE feeds (
      name TEXT PRIMARY KEY NOT NULL,
      id TEXT NOT NULL,
      head INTEGER NOT NULL
    ) WITHOUT ROWID
    """,
    """
    CREATE TABLE records (
      type TEXT NOT NULL,
      id TEXT NOT NULL,
      fields TEXT NOT NULL,
      PRIMARY KEY (type, id)
    ) WITHOUT ROWID
    """,
    """
    CREATE TABLE entries (
      feed TEXT NOT NULL REFERENCES feeds (name),
      type TEXT NOT NULL,
      id TEXT NOT NULL,
      seq INTEGER NOT NULL,
      removed INTEGER NOT NULL,
      PRIMARY KEY (feed, type, id)
    ) WITHOUT ROWID
    """,
    "CREATE UNIQUE INDEX entries_by_seq ON entries (feed, seq)",
  ]
}
