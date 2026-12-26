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
    ],
    // What happened in the app, for the owner to analyze: `events` as phones recorded them, and
    // `writes`, each write that a merge took, as it arrived. Times are in milliseconds since the Unix
    // epoch, and `received` is the server's. Nothing here is in the change feed.
    [
      """
      CREATE TABLE events (
        session TEXT NOT NULL,
        number INTEGER NOT NULL,
        member TEXT NOT NULL,
        time INTEGER NOT NULL,
        kind TEXT NOT NULL,
        location TEXT,
        payload TEXT NOT NULL,
        received INTEGER NOT NULL,
        PRIMARY KEY (session, number)
      ) WITHOUT ROWID
      """,
      """
      CREATE TABLE writes (
        received INTEGER NOT NULL,
        member TEXT NOT NULL,
        client TEXT NOT NULL,
        type TEXT NOT NULL,
        id TEXT NOT NULL,
        fields TEXT NOT NULL
      )
      """,
    ],
    // The members are fixed, and the app holds their names, so no record does. This also drops the
    // members that checks of production's server made. Should a deployment roll back, each phone
    // registers its member again.
    ["DELETE FROM records WHERE type = 'member'"],
  ]
}
