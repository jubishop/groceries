import Foundation
import GRDB
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

struct OutboxTests {
  @Test func eachEditAppendsItsWritesAsOneEdit() throws {
    try withHousehold { household, _ in
      // Naming is the first edit.
      #expect(try household.outbox().pendingEdits == 1)
      let milk = try household.added("Milk")
      #expect(try household.outbox().pendingEdits == 2)
      let (batch, _) = try #require(try household.batch())
      #expect(batch.record(.item, milk) == (try household.record(.item, milk)))
      #expect(batch.record(.entry, milk) == (try household.record(.entry, milk)))
      #expect(
        batch.record(.member, try household.member())
          == (try household.record(.member, try household.member()))
      )
    }
  }

  @Test func aBatchMergesWritesToOneRecord() throws {
    try withHousehold { household, time in
      let milk = try household.added("Milk")
      time.advance(by: 1)
      _ = try household.editItem(milk, name: "Milk", note: "2%")
      time.advance(by: 1)
      _ = try household.editItem(milk, name: "Milk", note: "Whole")
      let (batch, rows, _) = try #require(
        try household.read { db in try Outbox.nextBatch(db, through: .max, cursor: "feed:3") }
      )
      #expect(batch.request.cursor == "feed:3")
      // The member, the item, and its entry.
      #expect(batch.request.records.count == 3)
      #expect(batch.record(.item, milk)?.string(.note) == "Whole")
      #expect(batch.record(.item, milk) == (try household.record(.item, milk)))
      try household.database.writer.write { db in try Outbox.remove(rows, in: db) }
      #expect(
        try household.outbox()
          == Outbox.Summary(pendingEdits: 0, waitingPhotos: 0, newest: 0, newestEdit: 0)
      )
    }
  }

  @Test func aBatchStaysWithinTheRecordLimit() throws {
    try withHousehold { household, _ in
      try household.edit { edit in
        for index in 0...SyncLimits.pushRecords {
          let name = "Item \(index)"
          edit.write(.item, RecordID.item(name: name), [.name: .string(name)])
        }
      }
      let (first, rows) = try #require(try household.batch())
      // The member's name, then the items.
      #expect(first.request.records.count == SyncLimits.pushRecords)
      try household.database.writer.write { db in try Outbox.remove(rows, in: db) }
      let (second, _) = try #require(try household.batch())
      #expect(second.request.records.count == 2)
    }
  }

  @Test func aBatchStaysWithinTheByteLimit() throws {
    try withHousehold { household, _ in
      // Four bytes a character, so 300 notes pass the byte limit well under the record limit.
      let note = String(repeating: "\u{1F34E}", count: SyncLimits.note)
      try household.edit { edit in
        for index in 0..<300 {
          let name = "Item \(index)"
          edit.write(
            .item,
            RecordID.item(name: name),
            [.name: .string(name), .note: .string(note)]
          )
        }
      }
      var total = 0
      while let (batch, rows) = try household.batch() {
        let size = try SyncJSON.encode(batch.request).count
        #expect(size <= SyncLimits.pushBytes)
        total += batch.request.records.count
        try household.database.writer.write { db in try Outbox.remove(rows, in: db) }
      }
      // The member and the items.
      #expect(total == 301)
    }
  }
}

extension Household {
  fileprivate func batch() throws -> (PushBatch, rows: [Int64])? {
    try read { db in try Outbox.nextBatch(db, through: .max, cursor: nil) }
      .map { ($0.batch, $0.rows) }
  }
}

@Suite(.timeLimit(.minutes(1)))
struct SyncEngineTests {
  private let cursor = FeedCursor(feedID: ScriptedTransport.feed, seq: 1)

  @Test func registersFirstThenPushesAndPulls() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, reporter throws in
      let member = try #require(try household.syncState()).memberID
      #expect(await engine.sync() == .synced)
      #expect(
        transport.calls == [
          "PUT /v1/members/\(member.uuidString)", "POST /v1/records", "GET /v1/changes",
        ]
      )
      let registration = try SyncJSON.decode(
        RegistrationRequest.self,
        from: try #require(transport.requests.first?.httpBody)
      )
      #expect(registration.fields["name"]?.value == .string("Alex"))
      for request in transport.requests {
        #expect(request.value(forHTTPHeaderField: "Groceries-App-Key") == "test-app-key")
        #expect(request.value(forHTTPHeaderField: "Groceries-Client") == "ios/1.0/7")
        #expect(request.value(forHTTPHeaderField: "Groceries-Member") == member.uuidString)
        #expect(
          SyncAPI.isRequestID(request.value(forHTTPHeaderField: "Groceries-Request-Id") ?? "")
        )
        #expect(request.timeoutInterval == 10)
      }
      #expect(try household.outbox().pendingEdits == 0)
      #expect(
        try household.progress()
          == SyncProgress(registered: true, cursor: cursor.description, reconciling: false)
      )

      // Registered and caught up, it pushes the new edit and polls with its cursor and ETag.
      let milk = try household.added("Milk")
      #expect(await engine.sync() == .synced)
      #expect(transport.calls.count == 5)
      let push = try ScriptedTransport.pushed(transport.requests[3])
      #expect(push.map(\.type) == [.item, .entry])
      #expect(push.first == (try household.record(.item, milk)))
      let poll = transport.requests[4]
      #expect(poll.url?.query() == "after=\(cursor.description)")
      #expect(poll.value(forHTTPHeaderField: "If-None-Match") == cursor.entityTag)

      // With nothing waiting, it only polls.
      #expect(await engine.sync() == .synced)
      #expect(transport.calls.suffix(1) == ["GET /v1/changes"])
      #expect(reporter.reported.isEmpty)
    }
  }

  // Were each push to take the writes made during the one before, steady ones, such as guesses at several
  // items' art while the link is slow, would keep the cycle from pulling the other phone's changes.
  @Test func writesMadeDuringAPushWaitForTheNextCycle() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      let milk = try household.added("Milk")
      #expect(await engine.sync() == .synced)
      let guesses = Refusals(count: 3)
      transport.answer { request in
        if request.httpMethod == "POST", guesses.take() {
          try household.edit(byPerson: false) { edit in
            edit.write(.item, milk, [.note: .string(UUID().uuidString)])
          }
        }
        return try ScriptedTransport.accepting(request)
      }
      try household.add("Eggs")
      let cycle = ["POST /v1/records", "GET /v1/changes"]
      for _ in 0..<4 {
        #expect(await engine.sync() == .synced)
        #expect(transport.calls.suffix(3) == ["GET /v1/changes"] + cycle)
      }
      #expect(try household.outbox().newest == 0)
    }
  }

  @Test func pullsEveryPageAndRaisesLatest() async throws {
    let eggs = RecordID.item(name: "Eggs")
    let clock = SyncClock(time: 9_000_000_000_000, counter: 3, member: otherMember)
    let item = record(.item, eggs, clock, [.name: .string("Eggs"), .deleted: .bool(false)])
    let entry = record(
      .entry,
      eggs,
      clock,
      [.checked: .bool(false), .addedBy: .id(otherMember), .addedAt: .integer(9_000_000_000_000)]
    )
    let member = record(.member, otherMember, clock, [.name: .string("Sam")])
    let transport = ScriptedTransport { request in
      guard request.httpMethod == "GET" else { return try ScriptedTransport.accepting(request) }
      let page =
        request.url?.query() == nil
        ? PullResponse(
          changes: [WireRecord(item), WireRecord(entry)],
          cursor: "feed:5",
          more: true
        )
        : PullResponse(changes: [WireRecord(member)], cursor: "feed:6", more: false)
      return (200, try SyncJSON.encode(page))
    }
    try await withEngine(transport: transport) { household, engine, _ throws in
      #expect(await engine.sync() == .synced)
      #expect(transport.requests.last?.url?.query() == "after=feed:5")
      let onList = try household.contents().onList
      #expect(onList.map(\.name) == ["Eggs"])
      #expect(onList.map(\.addedBy) == ["Sam"])
      #expect(try household.record(.member, otherMember) == member)
      #expect(try household.progress()?.cursor == "feed:6")
      #expect(try household.syncState()?.latest == LatestClock(time: clock.time, counter: 3))
    }
  }

  @Test func aRejectionTakesTheServersCopy() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, reporter throws in
      let kept = try household.added("Milk")
      let removed = try household.added("Eggs")
      let clock = SyncClock(time: 2_000, counter: 0, member: otherMember)
      let current = record(
        .item,
        kept,
        clock,
        [.name: .string("Milk"), .note: .string("Server's")]
      )
      transport.answer { request in
        guard request.httpMethod == "POST" else { return try ScriptedTransport.accepting(request) }
        let rejections = [
          Rejection(
            type: "item",
            id: kept.uuidString,
            reason: .outsideLimits,
            current: WireRecord(current)
          ),
          Rejection(type: "item", id: removed.uuidString, reason: .outsideLimits, current: nil),
        ]
        return (200, try SyncJSON.encode(PushResponse(rejections: rejections)))
      }
      #expect(await engine.sync() == .synced)
      #expect(try household.record(.item, kept) == current)
      #expect(try household.record(.item, removed) == nil)
      #expect(try household.outbox().pendingEdits == 0)
      #expect(reporter.reported == [.rejected(type: "item", reason: "OUTSIDE_LIMITS")])
    }
  }

  // The phone doesn't hold the photo, as one it hadn't fetched, so it can't upload it again.
  @Test func aMissingPhotoThePhoneLacksIsRetriedWithoutIt() async throws {
    let photo = String(repeating: "ab", count: 32)
    let transport = ScriptedTransport { request in
      guard request.httpMethod == "POST" else { return try ScriptedTransport.accepting(request) }
      let rejections = try ScriptedTransport.pushed(request)
        .filter { $0.fields[.photo] != nil }
        .map {
          Rejection(
            type: $0.type.rawValue,
            id: $0.id.uuidString,
            reason: .photoMissing,
            current: nil
          )
        }
      return (200, try SyncJSON.encode(PushResponse(rejections: rejections)))
    }
    try await withEngine(transport: transport) { household, engine, reporter throws in
      let itemID = try household.added("Milk")
      try household.edit { edit in edit.write(.item, itemID, [.photo: .string(photo)]) }
      #expect(await engine.sync() == .synced)
      let pushes = transport.requests.filter { $0.httpMethod == "POST" }
      #expect(pushes.count == 2)
      let retried = try #require(try ScriptedTransport.pushed(pushes[1]).first)
      #expect(retried.id == itemID)
      #expect(retried.fields[.photo] == nil)
      #expect(retried.string(.name) == "Milk")
      // The phone keeps its own copy.
      #expect(try household.record(.item, itemID)?.value(.photo) == .string(photo))
      #expect(reporter.reported == [.rejected(type: "item", reason: "PHOTO_MISSING")])
    }
  }

  @Test func refusalsAreReportedOncePerLaunch() async throws {
    let transport = ScriptedTransport { _ in
      (401, try SyncJSON.encode(ErrorResponse(error: "No.", code: .appKeyInvalid)))
    }
    try await withEngine(transport: transport) { household, engine, reporter throws in
      #expect(await engine.sync() == .failed)
      #expect(await engine.sync() == .failed)
      #expect(reporter.reported == [.refused(status: 401, code: "APP_KEY_INVALID")])
      #expect(try household.outbox().pendingEdits == 1)
      #expect(try household.progress()?.registered == false)
    }
  }

  @Test(arguments: [
    (URLError.Code.notConnectedToInternet, SyncOutcome.offline),
    (.timedOut, .failed),
    (.cannotConnectToHost, .failed),
    (.networkConnectionLost, .failed),
  ])
  func aRequestThatFailsStopsTheCycle(error: URLError.Code, outcome: SyncOutcome) async throws {
    let transport = ScriptedTransport { _ in throw URLError(error) }
    try await withEngine(transport: transport) { household, engine, reporter throws in
      #expect(await engine.sync() == outcome)
      #expect(transport.requests.count == 1)
      #expect(try household.outbox().pendingEdits == 1)
      #expect(reporter.reported.isEmpty)
    }
  }

  @Test func aServerErrorFailsWithoutAReport() async throws {
    let transport = ScriptedTransport { _ in (503, Data()) }
    try await withEngine(transport: transport) { _, engine, reporter throws in
      #expect(await engine.sync() == .failed)
      #expect(reporter.reported.isEmpty)
    }
  }

  @Test func aRequiredUpdateKeepsTheOutbox() async throws {
    let transport = ScriptedTransport { _ in
      let body = ErrorResponse(error: "Update.", code: .updateRequired, minimumBuild: 12)
      return (426, try SyncJSON.encode(body))
    }
    try await withEngine(transport: transport) { household, engine, _ throws in
      try household.add("Milk")
      #expect(await engine.sync() == .updateRequired(minimumBuild: 12))
      #expect(try household.outbox().pendingEdits == 2)
    }
  }

  @Test func anUnreadableResponseFails() async throws {
    let transport = ScriptedTransport { request in
      guard request.httpMethod == "GET" else { return try ScriptedTransport.accepting(request) }
      return (200, Data("<html>".utf8))
    }
    try await withEngine(transport: transport) { household, engine, reporter throws in
      #expect(await engine.sync() == .failed)
      #expect(reporter.reported == [.unreadable(path: SyncAPI.Path.changes)])
      #expect(try household.progress()?.cursor == nil)
    }
  }

  @Test func anUnnamedPhoneSendsNothing() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport, named: false) { _, engine, _ throws in
      #expect(await engine.sync() == .unnamed)
      #expect(transport.requests.isEmpty)
    }
  }

  @Test func anUnregisteredMemberRegistersAgain() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      let member = try #require(try household.syncState()).memberID
      #expect(await engine.sync() == .synced)
      let refused = Refusals(count: 1)
      transport.answer { request in
        if request.httpMethod == "POST", refused.take() {
          let body = ErrorResponse(error: "Register.", code: .memberNotRegistered)
          return (403, try SyncJSON.encode(body))
        }
        return try ScriptedTransport.accepting(request)
      }
      try household.add("Milk")
      #expect(await engine.sync() == .synced)
      #expect(
        transport.calls.suffix(4) == [
          "POST /v1/records", "PUT /v1/members/\(member.uuidString)", "POST /v1/records",
          "GET /v1/changes",
        ]
      )
      #expect(try household.progress()?.registered == true)
      #expect(try household.outbox().pendingEdits == 0)
    }
  }

  @Test func aFeedResetReconcilesBeforeTheOutbox() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      #expect(await engine.sync() == .synced)
      transport.answer { request in
        if request.httpMethod == "POST",
          let body = request.httpBody,
          try SyncJSON.decode(PushRequest.self, from: body).cursor != nil
        {
          return (410, try SyncJSON.encode(ErrorResponse(error: "Reset.", code: .feedReset)))
        }
        return try ScriptedTransport.accepting(request)
      }
      let milk = try household.added("Milk")
      #expect(await engine.sync() == .synced)
      let requests = Array(transport.requests.suffix(4))
      #expect(requests.map(\.httpMethod) == ["POST", "POST", "POST", "GET"])
      // Every record the phone holds, whole, then the outbox, then a pull from the beginning.
      let everything = try ScriptedTransport.pushed(requests[1])
      #expect(Set(everything.map(\.type)) == [.member, .item, .entry])
      #expect(everything.contains(try #require(try household.record(.item, milk))))
      #expect(try ScriptedTransport.pushed(requests[2]).map(\.type) == [.item, .entry])
      #expect(requests[3].url?.query() == nil)
      #expect(try household.progress()?.reconciling == false)
    }
  }
}

// Refuses a set number of requests, then lets the rest through.
final class Refusals: Sendable {
  private let remaining: Mutex<Int>

  init(count: Int) {
    remaining = Mutex(count)
  }

  // Whether to refuse this request.
  func take() -> Bool {
    remaining.withLock { remaining in
      guard remaining > 0 else { return false }
      remaining -= 1
      return true
    }
  }
}
