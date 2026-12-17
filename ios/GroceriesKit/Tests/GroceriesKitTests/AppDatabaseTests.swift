import Foundation
import GRDB
import GroceriesSync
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

  // The migration's tables are frozen SQL, so a field added to the record columns without a
  // migration fails here rather than on a phone.
  @Test func hasATableForEachRecordTypeWithItsColumns() throws {
    try withTemporaryDirectory { directory in
      let database = try AppDatabase(directory: directory)
      try database.writer.read { db in
        for type in RecordType.allCases {
          let columns = try db.columns(in: RecordColumns.table(type)).map(\.name)
          var expected = ["id"]
          for (field, _) in RecordColumns.fields(type) {
            expected += [field.rawValue, RecordColumns.clock(field)]
          }
          #expect(Set(columns) == Set(expected), "\(type)")
        }
      }
    }
  }
}
