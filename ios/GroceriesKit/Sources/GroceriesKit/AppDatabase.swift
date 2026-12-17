import Foundation
import GRDB

// The phone's local database, which keeps the household's lists so the app works offline. The
// schema changes only through migrations that `migrator` registers in order: once a build that
// ran a migration ships, that migration never changes.
public struct AppDatabase: Sendable {
  let writer: any DatabaseWriter

  // Opens the database in `directory`, creating the directory and the database as needed, and
  // migrates it to the current schema.
  public init(directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
    let pool = try DatabasePool(path: path)
    try Self.migrator.migrate(pool)
    writer = pool
  }

  // The record tables, the outbox, and the sync state arrive with the app's lists and sync.
  private static var migrator: DatabaseMigrator {
    DatabaseMigrator()
  }
}
