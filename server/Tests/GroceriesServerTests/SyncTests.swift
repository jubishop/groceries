import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import SQLiteNIO
import Synchronization
import Testing

// Builds through 23 kept each member's name in a record of its own, and registered it before anything
// else.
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

  // The members that registered with an earlier release are gone once this one starts, with everything
  // else kept and every phone's cursor still good.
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

struct PushTests {
  @Test func pushMergesRecordsByTheirClocks() async throws {
    try await withServer { client in
      let ann = Phone(client: client)
      let bob = Phone(client: client, member: .second)

      let pushes = [
        Records.store(name: "Safeway", clock: ann.clock(2_000)),
        Records.store(name: "Costco", clock: bob.clock(3_000)),
        // Older than Bob's rename, so it loses.
        Records.store(name: "Market", clock: ann.clock(2_500)),
      ]
      for record in pushes {
        let response = try await ann.push([record])
        #expect(response.status == .ok)
        #expect(try response.decode(PushResponse.self).rejections.isEmpty)
      }

      let store = try await bob.pull().decode(PullResponse.self).changes.last
      #expect(store?.id == Records.storeID.uuidString)
      #expect(
        store?.fields["name"]
          == WireField(value: .string("Costco"), clock: bob.clock(3_000).description)
      )
    }
  }

  @Test func repeatingAPushChangesNothing() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let store = Records.store(name: "Costco", clock: phone.clock(2_000))
      _ = try await phone.push([store])
      let tag = try await phone.pull().headers[.eTag]
      _ = try await phone.push([store])
      #expect(try await phone.pull().headers[.eTag] == tag)
    }
  }

  @Test func invalidRecordsAreRejectedWithTheServersCopy() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let item = Records.item(name: "Milk", clock: phone.clock(2_000))
      let purchase = Records.purchase(of: item.id, by: phone.member.id, at: 2_000)
      _ = try await phone.push([item, purchase])

      var rebought = purchase
      rebought.fields[.boughtBy] = SyncField(
        .id(uuid("7B000000-0000-4000-8000-000000000000")),
        clock: phone.clock(3_000)
      )
      var unknownField = WireRecord(Records.store(name: "Costco", clock: phone.clock(3_000)))
      unknownField.fields["color"] = WireField(
        value: .string("red"),
        clock: phone.clock(3_000).description
      )
      let misnamed = SyncRecord(
        type: .item,
        id: uuid("8C000000-0000-4000-8000-000000000000"),
        fields: [.name: SyncField(.string("Eggs"), clock: phone.clock(3_000))]
      )
      let photoless = Records.item(
        name: "Bread",
        clock: phone.clock(3_000),
        photo: PhotoAddress.of(jpeg())
      )
      let valid = Records.store(name: "Costco", clock: phone.clock(3_000))

      let response = try await phone.push(
        wire: [
          WireRecord(rebought), unknownField,
          WireRecord(type: "recipe", id: UUID().uuidString, fields: [:]),
          WireRecord(misnamed), WireRecord(photoless), WireRecord(valid),
        ]
      )
      #expect(response.status == .ok)
      let rejections = try response.decode(PushResponse.self).rejections
      #expect(
        rejections.map(\.reason) == [
          .immutableChanged, .unknownField, .unknownType, .idNotDerived, .photoMissing,
        ]
      )
      #expect(rejections[0].current == WireRecord(purchase))
      #expect(rejections[1].current == nil)
      #expect(rejections[0].id == purchase.id.uuidString)

      let changes = try await phone.pull().decode(PullResponse.self).changes
      #expect(changes.map(\.type) == ["item", "purchase", "store"])
    }
  }

  @Test func rejectionsWriteNullForARecordTheServerLacks() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      var record = WireRecord(Records.store(name: "Costco", clock: phone.clock(2_000)))
      record.fields["name"] = WireField(value: .integer(7), clock: phone.clock(2_000).description)
      let response = try await phone.push(wire: [record])
      #expect(response.text.contains(#""current":null"#))
      #expect(try response.decode(PushResponse.self).rejections.map(\.reason) == [.invalidValue])
    }
  }

  @Test func unreadableBodiesAreBadRequests() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      for body in [#"{"records": [{"type": "store", "id": "x"}]}"#, "not json"] {
        let response = try await phone.send(
          .post,
          SyncAPI.Path.records,
          body: ByteBuffer(string: body)
        )
        #expect(response.status == .badRequest)
        #expect(response.errorCode == .badRequest)
      }
      let response = try await phone.push([], cursor: "not-a-cursor")
      #expect(response.status == .badRequest)
    }
  }

  @Test func pushesBeyondTheLimitsAreTooLarge() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let stores = (0...SyncLimits.pushRecords)
        .map { _ in
          Records.store(UUID(), name: "Costco", clock: phone.clock(2_000))
        }
      let tooMany = try await phone.push(stores)
      #expect(tooMany.status == .contentTooLarge)
      #expect(tooMany.errorCode == .tooLarge)

      let tooBig = try await phone.send(
        .post,
        SyncAPI.Path.records,
        body: ByteBuffer(repeating: UInt8(ascii: " "), count: SyncLimits.pushBytes + 1)
      )
      #expect(tooBig.status == .contentTooLarge)
      #expect(tooBig.errorCode == .tooLarge)
      #expect(try await phone.pull().decode(PullResponse.self).changes.isEmpty)
    }
  }

  @Test func aCursorFromAnotherFeedIsRefusedBeforeMerging() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let cursor = try await phone.pull().decode(PullResponse.self).cursor
      let feedID = try #require(FeedCursor(cursor)).feedID
      for stale in [
        FeedCursor(feedID: UUID(), seq: 0), FeedCursor(feedID: feedID, seq: 1),
      ] {
        let response = try await phone.push(
          [Records.store(name: "Costco", clock: phone.clock(2_000))],
          cursor: stale.description
        )
        #expect(response.status == .gone)
        #expect(response.errorCode == .feedReset)
      }
      #expect(try await phone.pull().decode(PullResponse.self).cursor == cursor)

      let current = try await phone.push(
        [Records.store(name: "Costco", clock: phone.clock(2_000))],
        cursor: cursor
      )
      #expect(current.status == .ok)
    }
  }
}

struct PullTests {
  @Test func pullsPageThroughTheFeedInOrder() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let stores = (0..<SyncLimits.pullRecords + 2)
        .map { index in
          Records.store(UUID(), name: "Store \(index)", clock: phone.clock(2_000))
        }
      _ = try await phone.push(Array(stores[..<SyncLimits.pushRecords]))
      _ = try await phone.push(Array(stores[SyncLimits.pushRecords...]))
      // Renaming the first store moves it to the end of the feed, where it appears once.
      _ = try await phone.push([
        Records.store(stores[0].id, name: "Renamed", clock: phone.clock(3_000))
      ])

      let first = try await phone.pull().decode(PullResponse.self)
      #expect(first.changes.count == SyncLimits.pullRecords)
      #expect(first.more)
      #expect(first.changes.first?.id == stores[1].id.uuidString)
      #expect(first.changes.last?.id == stores[SyncLimits.pullRecords].id.uuidString)

      let second = try await phone.pull(after: first.cursor).decode(PullResponse.self)
      #expect(!second.more)
      #expect(
        second.changes.map(\.id) == [
          stores[SyncLimits.pullRecords + 1].id.uuidString, stores[0].id.uuidString,
        ]
      )
      #expect(second.changes.last?.fields["name"]?.value == .string("Renamed"))
      #expect(try #require(FeedCursor(second.cursor)).seq == SyncLimits.pullRecords + 3)

      let caughtUp = try await phone.pull(after: second.cursor).decode(PullResponse.self)
      #expect(caughtUp.changes.isEmpty)
      #expect(caughtUp.cursor == second.cursor)
    }
  }

  @Test func unchangedPollsAreNotModified() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let first = try await phone.pull()
      let tag = try #require(first.headers[.eTag])
      let cursor = try first.decode(PullResponse.self).cursor
      #expect(tag == "\"\(cursor)\"")

      let poll = try await phone.pull(after: cursor, ifNoneMatch: tag)
      #expect(poll.status == .notModified)
      #expect(poll.headers[.eTag] == tag)
      #expect(poll.body.readableBytes == 0)

      _ = try await phone.push([Records.store(name: "Costco", clock: phone.clock(2_000))])
      let changed = try await phone.pull(after: cursor, ifNoneMatch: tag)
      #expect(changed.status == .ok)
      #expect(try changed.decode(PullResponse.self).changes.count == 1)
      #expect(changed.headers[.eTag] != tag)
    }
  }

  @Test func cursorsTheFeedCantContinueAreGone() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let cursor = try #require(
        FeedCursor(try await phone.pull().decode(PullResponse.self).cursor)
      )
      for stale in [
        FeedCursor(feedID: UUID(), seq: 0),
        FeedCursor(feedID: cursor.feedID, seq: cursor.seq + 1),
      ] {
        let response = try await phone.pull(after: stale.description)
        #expect(response.status == .gone)
        #expect(response.errorCode == .feedReset)
      }
      #expect(try await phone.pull(after: "garbage").status == .badRequest)
    }
  }
}

struct FeedTests {
  @Test func recordsOutliveARestart() async throws {
    let server = try TestServer()
    defer { server.remove() }
    try await server.runKeepingFiles { client in
      let phone = Phone(client: client)
      _ = try await phone.push([Records.store(name: "Costco", clock: phone.clock(2_000))])
    }
    try await server.runKeepingFiles { client in
      let phone = Phone(client: client)
      let pull = try await phone.pull().decode(PullResponse.self)
      #expect(pull.changes.map(\.type) == ["store"])
    }
  }

  // A deployment that fails its health checks after migrating the database rolls back to this
  // release, which then serves the database with a migration it doesn't know.
  @Test func aRollbackServesTheNextReleasesDatabase() async throws {
    let server = try TestServer()
    defer { server.remove() }
    let cursor = try await pullCursor(server)
    try await migrateToTheNextRelease(server)

    try await server.runKeepingFiles { client in
      let phone = Phone(client: client)
      _ = try await phone.push([Records.store(name: "Safeway", clock: phone.clock(3_000))])
      let pull = try await phone.pull(after: cursor.description).decode(PullResponse.self)
      #expect(pull.changes.map(\.type) == ["store"])
    }
  }

  @Test func rotatingTheFeedMakesPhonesReconcile() async throws {
    let server = try TestServer()
    defer { server.remove() }
    let cursor = try await pullCursor(server)
    let feedID = try await rotateFeed(databasePath: server.databasePath)
    #expect(feedID != cursor.feedID)

    try await server.runKeepingFiles { client in
      let phone = Phone(client: client)
      #expect(try await phone.pull(after: cursor.description).status == .gone)
      let fresh = try await phone.pull().decode(PullResponse.self)
      #expect(fresh.changes.map(\.type) == ["store"])
      #expect(try #require(FeedCursor(fresh.cursor)) == FeedCursor(feedID: feedID, seq: cursor.seq))
    }
  }

  private func migrateToTheNextRelease(_ server: TestServer) async throws {
    let version = try await server.schemaVersion()
    try await server.edit([
      "ALTER TABLE records ADD COLUMN added TEXT", "PRAGMA user_version = \(version + 1)",
    ])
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

  fileprivate func schemaVersion() async throws -> Int {
    let row = try await query(["PRAGMA user_version"]).first
    return try #require(row?.column("user_version")?.integer)
  }

  // Returns the last statement's rows.
  private func query(_ statements: [String]) async throws -> [SQLiteRow] {
    let connection = try await SQLiteConnection.open(storage: .file(path: databasePath))
    var rows: [SQLiteRow] = []
    do {
      for statement in statements { rows = try await connection.query(statement) }
    } catch {
      try await connection.close()
      throw error
    }
    try await connection.close()
    return rows
  }
}
