import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

@testable import GroceriesKit

// An event as it waits on the phone.
struct RecordedEvent: Equatable {
  let kind: String
  let session: UUID
  // Its place in the session.
  let number: Int
  let time: Int
  let location: [String: JSONValue]?
  let details: [String: JSONValue]

  init(_ row: Row) throws {
    kind = row["kind"]
    session = uuid(row["session"])
    number = row["number"]
    time = row["time"]
    let location: String? = row["location"]
    self.location = try location.map(Self.object)
    details = try Self.object(row["payload"])
  }

  subscript(_ detail: String) -> JSONValue? { details[detail] }

  private static func object(_ text: String) throws -> [String: JSONValue] {
    try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
  }
}

extension Household {
  // The events that wait, of these kinds or of every one, oldest first.
  func recorded(_ kinds: EventKind...) throws -> [RecordedEvent] {
    // A write waits its turn behind the events recorded so far.
    let all = try store.writer.write { db in
      try Row.fetchAll(db, sql: "SELECT * FROM waitingEvent ORDER BY seq").map(RecordedEvent.init)
    }
    return kinds.isEmpty ? all : all.filter { kinds.map(\.rawValue).contains($0.kind) }
  }

  // Drops the events that wait, so a test sees only those that follow.
  func forgetEvents() throws {
    try store.writer.write { db in try db.execute(sql: "DELETE FROM waitingEvent") }
  }
}
