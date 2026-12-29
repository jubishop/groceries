import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

// How events wait on the phone and reach the server, without the app or its sync noticing.
@Suite(.timeLimit(.minutes(5)))
struct EventLogTests {
  // An event that can't be written, as when the phone's storage fails, costs the edit nothing.
  @Test func anEventThatCannotBeWrittenFailsNoEdit() throws {
    try withHousehold { household, _ in
      try household.store.writer.write { db in try db.execute(sql: "DROP TABLE waitingEvent") }
      let edits = try household.outbox().pendingEdits
      let milk = try household.added("Milk")
      try household.setInCart(milk, true)
      household.events.record(.listShown)
      try household.clearCart([milk])
      #expect(try household.purchases().count == 1)
      #expect(try household.outbox().pendingEdits == edits + 3)
    }
  }

  // An edit that fails records nothing of itself.
  @Test func anEditThatFailsLeavesNoEvent() throws {
    try withHousehold { household, _ throws in
      #expect(throws: Household.Failure.missing) { try household.setInCart(UUID(), true) }
      #expect(try household.recorded().isEmpty)
    }
  }

  @Test func eventsAreNoWaitingEdits() throws {
    try withHousehold { household, _ in
      let milk = try household.added("Milk")
      let before = try household.outbox()
      household.events.record(.listShown)
      household.dragEndedWhereItBegan(milk, in: nil, at: 0, of: 1)
      #expect(try household.recorded(.listShown, .drag).count == 2)
      #expect(try household.outbox() == before)
    }
  }

  // Past its limit, the phone drops the oldest first.
  @Test func thePhoneKeepsOnlySoMany() throws {
    try withHousehold { household, _ in
      household.events.record(.launch)
      household.events.record(.open)
      _ = try household.recorded()
      try household.store.writer.write { db in
        try db.execute(
          sql: "UPDATE waitingEvent SET seq = seq + ? WHERE kind = 'open'",
          arguments: [WaitingEvents.limit - 3]
        )
      }
      household.events.record(.leave)
      #expect(try household.recorded().map(\.kind) == ["launch", "open", "leave"])
      household.events.record(.leave)
      #expect(try household.recorded().map(\.kind) == ["open", "leave", "leave"])
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct EventPushTests {
  // Events go in pushes of their own, oldest first, a batch at a time, and leave the phone once sent.
  @Test func eventsGoInBatchesOldestFirst() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport, member: nil) { household, engine, reporter throws in
      household.events.record(.launch)
      // Until someone chooses who uses the phone, they are nobody's.
      #expect(await engine.pushApart() == false)
      #expect(transport.requests.isEmpty)
      #expect(try household.recorded(.launch).count == 1)
      try household.choose(.owner)
      #expect(await engine.sync() == .synced)
      try household.forgetEvents()

      household.events.found(
        PhoneFix(coordinate: Coordinate(latitude: 40, longitude: -100), error: 5)
      )
      for index in 0...SyncLimits.pushRecords {
        household.events.record(.look, ["n": .integer(index)])
      }
      let recorded = try household.recorded()
      let calls = transport.requests.count
      var pushes = 1
      while await engine.pushApart() { pushes += 1 }
      #expect(pushes > 1)
      let sent = try transport.requests.dropFirst(calls)
        .flatMap { try ScriptedTransport.pushed($0) }
      let member = try household.member()
      #expect(sent.map(\.type) == recorded.map { _ in .event })
      #expect(sent.map { $0.value(.payload) } == recorded.map { .object($0.details) })
      #expect(sent.map { $0.value(.location) } == recorded.map { .object($0.location ?? [:]) })
      #expect(sent.map { $0.value(.memberID) } == recorded.map { _ in .id(member) })
      for event in sent { #expect(throws: Never.self) { try event.validate(against: nil) } }
      #expect(try household.recorded().isEmpty)
      #expect(await engine.pushApart() == false)
      #expect(transport.requests.count == calls + pushes)
      #expect(reporter.reported.isEmpty)
    }
  }

  @Test func aBatchStaysSmall() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      #expect(await engine.sync() == .synced)
      let text = String(repeating: "a", count: 10_000)
      for _ in 0..<13 { household.events.record(.siri, ["names": .string(text)]) }
      let calls = transport.requests.count
      while await engine.pushApart() {}
      let sizes = transport.requests.dropFirst(calls).map { $0.httpBody?.count ?? 0 }
      #expect(sizes.count == 3)
      #expect(sizes.allSatisfy { $0 <= WaitingEvents.pushBytes })
      #expect(try household.recorded(.siri).isEmpty)
    }
  }

  // A push that fails leaves its events for the next, and one the server refuses drops them. Neither
  // says anything of where the phone was.
  @Test func aFailedOrRefusedPushReportsNoLocation() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, reporter throws in
      #expect(await engine.sync() == .synced)
      try household.forgetEvents()
      household.events.found(
        PhoneFix(coordinate: Coordinate(latitude: 12.345678, longitude: -65.4321), error: 5)
      )
      household.events.record(.launch)
      for failure in [URLError.Code.timedOut, .notConnectedToInternet] {
        transport.answer { _ in throw URLError(failure) }
        #expect(await engine.pushApart() == false)
      }
      transport.answer { _ in (500, Data()) }
      #expect(await engine.pushApart() == false)
      #expect(try household.recorded().count == 1)
      #expect(reporter.reported.isEmpty)

      transport.answer { request in
        let rejections = try ScriptedTransport.pushed(request)
          .map { event in
            Rejection(
              type: event.type.rawValue,
              id: event.id.uuidString,
              reason: .invalidValue,
              current: nil
            )
          }
        return (200, try JSONEncoder().encode(PushResponse(rejections: rejections)))
      }
      #expect(await engine.pushApart() == false)
      #expect(try household.recorded().isEmpty)
      #expect(reporter.reported == [.rejected(type: "event", reason: "INVALID_VALUE")])
    }
  }

  // An edit's cycle leaves the events for a push of their own, whose failure isn't sync's.
  @Test func aCycleSendsNoEvents() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      try household.add("Milk")
      household.events.record(.launch)
      #expect(await engine.sync() == .synced)
      #expect(try transport.pushed().allSatisfy { $0.type != .event })
      #expect(try !household.recorded(.launch).isEmpty)
    }
  }

  // Each cycle that moved something or failed tells what it did, and a quiet one leaves nothing.
  @Test func cyclesThatMovedSomethingOrFailedAreRecorded() async throws {
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      let item = RecordID.item(name: "Bread")
      let now = household.time.milliseconds
      let theirs = SyncClock(time: now - 4_000, counter: 0, phone: otherMember)
      let bread = record(.item, item, theirs, [.name: .string("Bread")])
      let feed = ScriptedTransport.feed
      transport.answer { request in
        guard request.httpMethod == "GET" else { return try ScriptedTransport.accepting(request) }
        let first = request.url?.query() == nil
        let page = PullResponse(
          changes: first ? [] : [WireRecord(bread)],
          cursor: FeedCursor(feedID: feed, seq: first ? 1 : 2).description,
          more: false
        )
        return (200, try JSONEncoder().encode(page))
      }
      try household.add("Milk")
      #expect(await engine.sync(for: .opened) == .synced)
      #expect(await engine.sync(for: .change) == .synced)
      transport.answer(ScriptedTransport.accepting)
      #expect(await engine.sync(for: .change) == .synced)
      let quiet = try household.recorded(.sync).count
      transport.answer { _ in (304, Data()) }
      #expect(await engine.sync(for: .change) == .synced)
      #expect(try household.recorded(.sync).count == quiet)
      transport.answer { _ in throw URLError(.timedOut) }
      #expect(await engine.sync(for: .retry) == .failed)
      transport.answer { _ in (503, Data()) }
      #expect(await engine.sync(for: .network) == .failed)

      let syncs = try household.recorded(.sync)
      try #require(syncs.map { $0["cause"]?.text }.prefix(2) == ["opened", "change"])
      let push = syncs[0]
      // The item and its entry.
      #expect(push["pushed"] == .integer(2))
      #expect(push["pulled"] == .integer(0))
      #expect(push["oldestEditWaited"] == .integer(0))
      #expect(push["failure"] == nil)
      let pull = syncs[1]
      #expect(pull["pushed"] == .integer(0))
      #expect(pull["pulled"] == .integer(1))
      #expect(
        pull["arrivals"]
          == .array([.details(["type": .string("item"), "id": .id(item), "took": .integer(4_000)])])
      )
      #expect(
        syncs.suffix(2).map { $0["failure"]?.text } == ["NSURLErrorDomain -1001", "status 503"]
      )
      #expect(syncs.suffix(2).map { $0["cause"]?.text } == ["retry", "network"])
      #expect(syncs.allSatisfy { $0["took"]?.milliseconds != nil })
    }
  }

  // Each try at a photo tells how long it took, how large it was, and what stopped it.
  @Test func eachPhotoTellsHowItsTransferWent() async throws {
    let photo = try await preparedPhoto()
    let theirs = try await preparedPhoto(9)
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      transport.answer { request in
        if request.httpMethod == "PUT" { throw URLError(.timedOut) }
        return try ScriptedTransport.accepting(request)
      }
      #expect(await engine.sync() == .synced)
      #expect(await engine.movePhoto(.upload) == .failed)
      transport.answer(ScriptedTransport.accepting)
      #expect(await engine.movePhoto(.upload) == .moved)
      let eggs = record(
        .item,
        RecordID.item(name: "Eggs"),
        SyncClock(time: household.time.milliseconds, counter: 0, phone: otherMember),
        [.name: .string("Eggs"), .photo: .string(theirs.address)]
      )
      try household.receive(eggs)
      #expect(await engine.movePhoto(.download) == .idle)

      let photos = try household.recorded(.photo)
      #expect(photos.map { $0["direction"]?.text } == ["upload", "upload", "download"])
      #expect(
        photos.map { $0["bytes"] } == [.integer(photo.jpeg.count), .integer(photo.jpeg.count), nil]
      )
      #expect(photos.map { $0["failure"]?.text } == ["NSURLErrorDomain -1001", nil, "status 404"])
      #expect(photos.allSatisfy { $0["took"]?.milliseconds != nil })
    }
  }

  // Everything the household has is news to a new phone, however old it is, through the last page, even
  // when a request between two of them fails.
  @Test func aPullOfEverythingTimesNoArrival() async throws {
    let refusals = Refusals(count: 1)
    let names = ["Apples", "Bread", "Cheese"]
    let transport = ScriptedTransport()
    try await withEngine(transport: transport) { household, engine, _ throws in
      let theirs = SyncClock(
        time: household.time.milliseconds - 9_000,
        counter: 0,
        phone: otherMember
      )
      transport.answer { request in
        guard request.httpMethod == "GET" else { return try ScriptedTransport.accepting(request) }
        // Each page holds one item, and only the first tells of more.
        let seen = names.indices.first { index in
          request.url?.query()
            == "after=\(FeedCursor(feedID: ScriptedTransport.feed, seq: index + 1))"
        }
        let index = seen.map { $0 + 1 } ?? 0
        if index == 1, refusals.take() { return (503, Data()) }
        guard index < names.count else { return (304, Data()) }
        let item = record(
          .item,
          RecordID.item(name: names[index]),
          theirs,
          [.name: .string(names[index])]
        )
        let page = PullResponse(
          changes: [WireRecord(item)],
          cursor: FeedCursor(feedID: ScriptedTransport.feed, seq: index + 1).description,
          more: index == 0
        )
        return (200, try JSONEncoder().encode(page))
      }
      #expect(await engine.sync() == .failed)
      #expect(await engine.sync() == .synced)
      #expect(await engine.sync() == .synced)
      let syncs = try household.recorded(.sync)
      #expect(syncs.map { $0["pulled"] } == [.integer(1), .integer(1), .integer(1)])
      #expect(syncs.map { $0["arrivals"] == nil } == [true, true, false])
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
