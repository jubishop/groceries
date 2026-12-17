import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Synchronization
import Testing

struct RegistrationTests {
  @Test func registrationAddsTheMemberToTheFeed() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let response = try await phone.register(name: "Ann")
      #expect(response.status == .ok)
      #expect(response.text == "{}")

      let pull = try await phone.pull().decode(PullResponse.self)
      let member = try #require(pull.changes.first)
      #expect(pull.changes.count == 1)
      #expect(member.type == "member")
      #expect(member.id == phone.member.uuidString)
      #expect(member.fields["name"]?.value == .string("Ann"))
    }
  }

  @Test func repeatingARegistrationChangesNothing() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      let tag = try await phone.pull().headers[.eTag]
      #expect(try await phone.register().status == .ok)
      #expect(try await phone.pull().headers[.eTag] == tag)
    }
  }

  @Test func registrationNeedsAValidName() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let long = try await phone.register(name: String(repeating: "a", count: 41))
      #expect(long.status == .badRequest)
      #expect(long.errorCode == .badRequest)

      let nameless = try await phone.send(
        .put,
        SyncAPI.Path.member(phone.member),
        json: RegistrationRequest(fields: [:])
      )
      #expect(nameless.status == .badRequest)

      let malformedID = try await phone.send(
        .put,
        "\(SyncAPI.Path.members)/not-a-member",
        json: RegistrationRequest(fields: [:])
      )
      #expect(malformedID.status == .badRequest)
      #expect(try await phone.pull().status == .forbidden)
    }
  }
}

struct PushTests {
  @Test func pushMergesRecordsByTheirClocks() async throws {
    try await withServer { client in
      let ann = Phone(client: client)
      let bob = Phone(client: client)
      try await ann.register()
      try await bob.register(name: "Bob")

      let pushes = [
        Records.list(name: "Groceries", clock: ann.clock(2_000)),
        Records.list(name: "Costco", clock: bob.clock(3_000)),
        // Older than Bob's rename, so it loses.
        Records.list(name: "Market", clock: ann.clock(2_500)),
      ]
      for record in pushes {
        let response = try await ann.push([record])
        #expect(response.status == .ok)
        #expect(try response.decode(PushResponse.self).rejections.isEmpty)
      }

      let list = try await bob.pull().decode(PullResponse.self).changes.last
      #expect(list?.id == Records.listID.uuidString)
      #expect(
        list?.fields["name"]
          == WireField(value: .string("Costco"), clock: bob.clock(3_000).description)
      )
    }
  }

  @Test func repeatingAPushChangesNothing() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      let list = Records.list(name: "Groceries", clock: phone.clock(2_000))
      _ = try await phone.push([list])
      let tag = try await phone.pull().headers[.eTag]
      _ = try await phone.push([list])
      #expect(try await phone.pull().headers[.eTag] == tag)
    }
  }

  @Test func invalidRecordsAreRejectedWithTheServersCopy() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      let otherList = uuid("7B000000-0000-4000-8000-000000000000")
      let item = Records.item(name: "Milk", clock: phone.clock(2_000))
      _ = try await phone.push([item])

      var movedItem = item
      movedItem.fields[.listID] = SyncField(.id(otherList), clock: phone.clock(3_000))
      var unknownField = WireRecord(Records.list(name: "Groceries", clock: phone.clock(3_000)))
      unknownField.fields["color"] = WireField(
        value: .string("red"),
        clock: phone.clock(3_000).description
      )
      let misnamed = SyncRecord(
        type: .item,
        id: uuid("8C000000-0000-4000-8000-000000000000"),
        fields: [
          .listID: SyncField(.id(Records.listID), clock: .zero(member: phone.member)),
          .name: SyncField(.string("Eggs"), clock: phone.clock(3_000)),
        ]
      )
      let photoless = Records.item(
        name: "Bread",
        clock: phone.clock(3_000),
        photo: PhotoAddress.of(jpeg())
      )
      let valid = Records.list(name: "Groceries", clock: phone.clock(3_000))

      let response = try await phone.push(
        wire: [
          WireRecord(movedItem), unknownField,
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
      #expect(rejections[0].current == WireRecord(item))
      #expect(rejections[1].current == nil)
      #expect(rejections[0].id == item.id.uuidString)

      let changes = try await phone.pull().decode(PullResponse.self).changes
      #expect(changes.map(\.type) == ["member", "item", "list"])
    }
  }

  @Test func rejectionsWriteNullForARecordTheServerLacks() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      var record = WireRecord(Records.list(name: "Groceries", clock: phone.clock(2_000)))
      record.fields["name"] = WireField(value: .integer(7), clock: phone.clock(2_000).description)
      let response = try await phone.push(wire: [record])
      #expect(response.text.contains(#""current":null"#))
      #expect(try response.decode(PushResponse.self).rejections.map(\.reason) == [.invalidValue])
    }
  }

  @Test func unreadableBodiesAreBadRequests() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      for body in [#"{"records": [{"type": "list", "id": "x"}]}"#, "not json"] {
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
      try await phone.register()
      let lists = (0...SyncLimits.pushRecords)
        .map { _ in
          Records.list(UUID(), name: "Groceries", clock: phone.clock(2_000))
        }
      let tooMany = try await phone.push(lists)
      #expect(tooMany.status == .contentTooLarge)
      #expect(tooMany.errorCode == .tooLarge)

      let tooBig = try await phone.send(
        .post,
        SyncAPI.Path.records,
        body: ByteBuffer(repeating: UInt8(ascii: " "), count: SyncLimits.pushBytes + 1)
      )
      #expect(tooBig.status == .contentTooLarge)
      #expect(tooBig.errorCode == .tooLarge)
      #expect(try await phone.pull().decode(PullResponse.self).changes.count == 1)
    }
  }

  @Test func aCursorFromAnotherFeedIsRefusedBeforeMerging() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      let cursor = try await phone.pull().decode(PullResponse.self).cursor
      let feedID = try #require(FeedCursor(cursor)).feedID
      for stale in [
        FeedCursor(feedID: UUID(), seq: 1), FeedCursor(feedID: feedID, seq: 2),
      ] {
        let response = try await phone.push(
          [Records.list(name: "Groceries", clock: phone.clock(2_000))],
          cursor: stale.description
        )
        #expect(response.status == .gone)
        #expect(response.errorCode == .feedReset)
      }
      #expect(try await phone.pull().decode(PullResponse.self).cursor == cursor)

      let current = try await phone.push(
        [Records.list(name: "Groceries", clock: phone.clock(2_000))],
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
      try await phone.register()
      let lists = (0..<SyncLimits.pullRecords + 1)
        .map { index in
          Records.list(UUID(), name: "List \(index)", clock: phone.clock(2_000))
        }
      _ = try await phone.push(Array(lists[..<SyncLimits.pushRecords]))
      _ = try await phone.push(Array(lists[SyncLimits.pushRecords...]))
      // Renaming the first list moves it to the end of the feed, where it appears once.
      _ = try await phone.push([
        Records.list(lists[0].id, name: "Renamed", clock: phone.clock(3_000))
      ])

      let first = try await phone.pull().decode(PullResponse.self)
      #expect(first.changes.count == SyncLimits.pullRecords)
      #expect(first.more)
      #expect(first.changes.first?.type == "member")
      #expect(first.changes.last?.id == lists[SyncLimits.pullRecords - 1].id.uuidString)

      let second = try await phone.pull(after: first.cursor).decode(PullResponse.self)
      #expect(!second.more)
      #expect(
        second.changes.map(\.id) == [
          lists[SyncLimits.pullRecords].id.uuidString, lists[0].id.uuidString,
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
      try await phone.register()
      let first = try await phone.pull()
      let tag = try #require(first.headers[.eTag])
      let cursor = try first.decode(PullResponse.self).cursor
      #expect(tag == "\"\(cursor)\"")

      let poll = try await phone.pull(after: cursor, ifNoneMatch: tag)
      #expect(poll.status == .notModified)
      #expect(poll.headers[.eTag] == tag)
      #expect(poll.body.readableBytes == 0)

      _ = try await phone.push([Records.list(name: "Groceries", clock: phone.clock(2_000))])
      let changed = try await phone.pull(after: cursor, ifNoneMatch: tag)
      #expect(changed.status == .ok)
      #expect(try changed.decode(PullResponse.self).changes.count == 1)
      #expect(changed.headers[.eTag] != tag)
    }
  }

  @Test func cursorsTheFeedCantContinueAreGone() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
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
    let member = UUID()
    try await server.runKeepingFiles { client in
      let phone = Phone(client: client, member: member)
      try await phone.register()
      _ = try await phone.push([Records.list(name: "Groceries", clock: phone.clock(2_000))])
    }
    try await server.runKeepingFiles { client in
      let phone = Phone(client: client, member: member)
      let pull = try await phone.pull().decode(PullResponse.self)
      #expect(pull.changes.map(\.type) == ["member", "list"])
    }
  }

  @Test func rotatingTheFeedMakesPhonesReconcile() async throws {
    let server = try TestServer()
    defer { server.remove() }
    let member = UUID()
    let cursor = try await pullCursor(server, member: member)
    let feedID = try await rotateFeed(databasePath: server.databasePath)
    #expect(feedID != cursor.feedID)

    try await server.runKeepingFiles { client in
      let phone = Phone(client: client, member: member)
      #expect(try await phone.pull(after: cursor.description).status == .gone)
      let fresh = try await phone.pull().decode(PullResponse.self)
      #expect(fresh.changes.map(\.type) == ["member", "list"])
      #expect(try #require(FeedCursor(fresh.cursor)) == FeedCursor(feedID: feedID, seq: cursor.seq))
    }
  }

  private func pullCursor(_ server: TestServer, member: UUID) async throws -> FeedCursor {
    let cursor = Mutex<FeedCursor?>(nil)
    try await server.runKeepingFiles { client in
      let phone = Phone(client: client, member: member)
      try await phone.register()
      _ = try await phone.push([Records.list(name: "Groceries", clock: phone.clock(2_000))])
      let text = try await phone.pull().decode(PullResponse.self).cursor
      cursor.withLock { $0 = FeedCursor(text) }
    }
    return try #require(cursor.withLock { $0 })
  }
}
