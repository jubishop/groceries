import AppSync
import AppSyncServer
import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import SQLiteNIO
import Synchronization
import Testing

// Builds through 23 kept each member's name in a record of its own, and registered it before
// anything else.
struct OlderBuildTests {
  // A rejection would have the phone delete its own copy, and ask for the person's name again.
  @Test func anOlderBuildsMemberRecordIsDroppedAndNotRejected() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let before = try await phone.pull().headers[.eTag]
      let member = WireRecord(
        type: "member",
        id: phone.member.id.uuidString,
        fields: ["name": WireField(value: .string("Ann"), clock: phone.clock(1_000).description)]
      )
      let alone = try await phone.push(wire: [member])
      #expect(try alone.decode(PushResponse.self).rejections.isEmpty)
      #expect(try await phone.pull().headers[.eTag] == before)

      let store = WireRecord(Records.store(name: "Costco", clock: phone.clock(2_000)))
      let both = try await phone.push(wire: [member, store])
      #expect(try both.decode(PushResponse.self).rejections.isEmpty)
      let pull = try await phone.pull().decode(PullResponse.self)
      #expect(pull.changes.map(\.type) == ["store"])
    }
  }

  // The members that registered with an earlier release are gone once this one starts, with
  // everything else kept and every phone's cursor still good.
  @Test func updatingDropsTheMembersThatRegistered() async throws {
    let server = try TestServer()
    defer { server.remove() }
    let cursor = try await pullCursor(server)
    try await server.edit([
      "UPDATE records SET seq = seq + 1",
      """
      INSERT INTO records (type, id, fields, seq)
      VALUES ('member', '\(UUID().uuidString)', '{}', 1), ('member', '\(Member.owner.id)', '{}', 3)
      """,
      "UPDATE metadata SET head = 3", "PRAGMA user_version = 2",
    ])
    try await server.runKeepingFiles { client in
      let phone = Phone(client: client)
      let pull = try await phone.pull().decode(PullResponse.self)
      #expect(pull.changes.map(\.type) == ["store"])
      #expect(try await phone.pull(after: cursor.description).status == .ok)
    }
  }
}

// The cursor of a phone that pushed a store to the server and pulled.
private func pullCursor(_ server: TestServer) async throws -> FeedCursor {
  let cursor = Mutex<FeedCursor?>(nil)
  try await server.runKeepingFiles { client in
    let phone = Phone(client: client)
    _ = try await phone.push([Records.store(name: "Costco", clock: phone.clock(2_000))])
    let text = try await phone.pull().decode(PullResponse.self).cursor
    cursor.withLock { $0 = FeedCursor(text) }
  }
  return try #require(cursor.withLock { $0 })
}

extension TestServer {
  // Runs statements on the stopped server's database, one after another.
  fileprivate func edit(_ statements: [String]) async throws {
    _ = try await query(statements)
  }

  // Returns the last statement's rows.
  private func query(_ statements: [String]) async throws -> [SQLiteRow] {
    let connection = try await SQLiteConnection.open(storage: .file(path: databasePath))
    var rows: [SQLiteRow] = []
    do {
      for statement in statements { rows = try await connection.query(statement) }
    } catch {
      try await connection.closeEvenIfCancelled()
      throw error
    }
    try await connection.closeEvenIfCancelled()
    return rows
  }
}
