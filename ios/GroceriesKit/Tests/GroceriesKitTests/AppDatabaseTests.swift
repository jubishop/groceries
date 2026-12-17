import Foundation
import GRDB
import Testing

@testable import GroceriesKit

struct AppDatabaseTests {
  @Test func keepsWhatItSavesAcrossLaunches() throws {
    try withTemporaryDirectory { directory in
      // The app's folder for it doesn't exist on first launch.
      let location = directory.appending(path: "Database")
      do {
        let database = try AppDatabase(directory: location)
        try database.writer.write { db in
          try db.execute(sql: "CREATE TABLE probe (value TEXT NOT NULL)")
          try db.execute(sql: "INSERT INTO probe (value) VALUES (?)", arguments: ["saved"])
        }
      }
      let reopened = try AppDatabase(directory: location)
      let value = try reopened.writer.read { db in
        try String.fetchOne(db, sql: "SELECT value FROM probe")
      }
      #expect(value == "saved")
    }
  }

  private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = URL.temporaryDirectory.appending(path: "GroceriesKitTests-\(UUID().uuidString)")
    defer {
      if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
        do {
          try FileManager.default.removeItem(at: directory)
        } catch {
          Issue.record(error, "Could not remove \(directory)")
        }
      }
    }
    try body(directory)
  }
}
