// The database's schema, built one migration at a time. `PRAGMA user_version` counts the
// migrations a database has run. A migration never changes once a deployed server has run it;
// change the schema with a new migration at the end. A deployment that fails rolls back to the
// release before it on the migrated database, so that release must still run with the migration.
enum Migrations {
  static let all: [[String]] = [
    [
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
  ]
}
