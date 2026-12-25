import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import SQLiteNIO
import Testing

// What the server keeps for analysis: phones' events, and the writes it merges.
@Suite(.timeLimit(.minutes(1)))
struct EventTests {
  private static let session = uuid("5E000000-0000-4000-8000-000000000001")

  private static func event(_ number: Int, by phone: Phone) -> SyncRecord {
    Records.event(number, in: session, by: phone.member)
  }

  @Test func keepsEachEventOnceAsThePhoneSentIt() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      let events = [
        Self.event(1, by: phone), Self.event(2, by: phone),
        Records.event(
          3,
          in: Self.session,
          by: phone.member,
          kind: "launch",
          location: nil,
          payload: [:]
        ),
      ]
      // The phone pushes again when it never heard the answer.
      for _ in 1...2 {
        let push = try await phone.push(events).decode(PushResponse.self)
        #expect(push.rejections.isEmpty)
      }
      let rows = try await server.rows("SELECT * FROM events ORDER BY number")
      #expect(rows.map { $0.column("number")?.integer } == [1, 2, 3])
      #expect(rows.map { $0.column("kind")?.string } == ["drag", "drag", "launch"])
      let first = try #require(rows.first)
      #expect(first.column("session")?.string == Self.session.uuidString)
      #expect(first.column("member")?.string == phone.member.uuidString)
      #expect(first.column("time")?.integer == 1_765_931_000_001)
      #expect(first.column("location")?.string == #"{"latitude":12.345678,"longitude":-65.5}"#)
      #expect(first.column("payload")?.string == #"{"from":4,"to":1}"#)
      #expect(first.column("received")?.integer == 1_765_931_234_000)
      #expect(rows.last?.column("location")?.isNull == true)
      #expect(rows.last?.column("payload")?.string == "{}")
    }
  }

  // Events leave the feed where it was, so no phone pulls them, or anything else on their account.
  @Test func pullsNeverCarryEvents() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      let before = try await phone.pull()
      #expect(try await phone.push([Self.event(1, by: phone)]).status == .ok)
      let after = try await phone.pull()
      #expect(after.headers[.eTag] == before.headers[.eTag])
      #expect(try after.decode(PullResponse.self).changes.map(\.type) == ["member"])
      #expect(try await server.rows("SELECT * FROM records WHERE type = 'event'").isEmpty)
    }
  }

  @Test func aRefusedEventLeavesTheRestOfItsPush() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      var broken = Self.event(1, by: phone)
      broken.fields[.kind] = nil
      let push = try await phone.push([broken, Self.event(2, by: phone)])
        .decode(PushResponse.self)
      #expect(push.rejections.map(\.reason) == [.invalidValue])
      let rows = try await server.rows("SELECT number FROM events")
      #expect(rows.map { $0.column("number")?.integer } == [2])
    }
  }

  // The report says what failed, and nothing about the events, which hold where the phone was.
  @Test func aFailureToKeepEventsReportsNothingOfThem() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      _ = try await server.rows(
        """
        CREATE TRIGGER failure BEFORE INSERT ON events
        BEGIN SELECT RAISE(ABORT, 'failure'); END
        """
      )
      let response = try await phone.push([Self.event(1, by: phone)])
      #expect(response.status == .internalServerError)
      let report = String(decoding: try await server.transport.next(), as: UTF8.self)
      #expect(report.contains("request failed"))
      for secret in ["12.345678", "-65.5", "latitude", Self.session.uuidString] {
        #expect(!report.contains(secret))
        #expect(!response.text.contains(secret))
      }
    }
  }

  @Test func keepsEachWriteThatAMergeTakesAsItArrived() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client, build: 41)
      try await phone.register(name: "Ann")
      let first = Records.item(name: "Milk", clock: phone.clock(3_000))
      _ = try await phone.push([first])
      server.clock.advance(by: .seconds(60))
      // One the server already has, and one that lost to a later write, change nothing.
      let stale = Records.item(name: "Milk", clock: phone.clock(2_000), deleted: true)
      _ = try await phone.push([first, stale])
      let last = Records.item(name: "Milk", clock: phone.clock(4_000), deleted: true)
      _ = try await phone.push([last])

      let rows = try await server.rows("SELECT * FROM writes ORDER BY rowid")
      #expect(rows.map { $0.column("type")?.string } == ["member", "item", "item"])
      #expect(
        rows.map { $0.column("received")?.integer }
          == [1_765_931_234_000, 1_765_931_234_000, 1_765_931_294_000]
      )
      #expect(Set(rows.map { $0.column("member")?.string }) == [phone.member.uuidString])
      #expect(Set(rows.map { $0.column("client")?.string }) == ["ios/1.0.0/41"])
      #expect(
        rows.map { $0.column("id")?.string }
          == [phone.member.uuidString, last.id.uuidString, last.id.uuidString]
      )
      let kept = try #require(rows.last?.column("fields")?.string)
      let fields = try JSONDecoder().decode([String: WireField].self, from: Data(kept.utf8))
      #expect(fields == WireRecord(last).fields)
    }
  }

  @Test func theDailySweepDropsEventsAndWritesPastTheirTime() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      // The sweep waits for its next day once its startup sweep is done.
      await server.clock.waitForSleepers(1)
      _ = try await phone.push([Self.event(1, by: phone)])
      func kept() async throws -> [Int] {
        var counts: [Int] = []
        for table in ["events", "writes"] {
          counts.append(try await server.rows("SELECT * FROM \(table)").count)
        }
        return counts
      }

      server.clock.advance(by: .seconds(400 * 86_400))
      await server.clock.waitForSleepers(1)
      #expect(try await kept() == [1, 1])
      _ = try await phone.push([
        Self.event(2, by: phone), Records.item(name: "Milk", clock: phone.clock(3_000)),
      ])
      #expect(try await kept() == [2, 2])

      server.clock.advance(by: .seconds(86_400))
      await server.clock.waitForSleepers(1)
      #expect(try await kept() == [1, 1])
      let events = try await server.rows("SELECT number FROM events")
      #expect(events.map { $0.column("number")?.integer } == [2])
      let writes = try await server.rows("SELECT type FROM writes")
      #expect(writes.map { $0.column("type")?.string } == ["item"])
      // The records stay however old they are.
      #expect(try await phone.pull().decode(PullResponse.self).changes.count == 2)
    }
  }
}

extension TestServer {
  // Runs a statement on the server's database, from a connection of its own.
  fileprivate func rows(_ sql: String) async throws -> [SQLiteRow] {
    let connection = try await SQLiteConnection.open(storage: .file(path: databasePath))
    do {
      let rows = try await connection.query(sql)
      try await connection.close()
      return rows
    } catch {
      try await connection.close()
      throw error
    }
  }
}
