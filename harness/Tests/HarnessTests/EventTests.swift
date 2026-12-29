import AppSync
import AppSyncHarness
import AppSyncPhone
import AppSyncServer
import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// What one phone records reaches the server, and no other phone.
@Suite(.timeLimit(.minutes(5)))
struct EventTests {
  // Ann drags an item twice without signal. The other phone needs only where the item ended up, and the
  // server holds both moves, with where and when they were made.
  @Test func bothDragsOfAnItemReachTheServerAlone() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        for name in ["Apples", "Bread"] { _ = try ann.add(name) }
        let cheese = try ann.add("Cheese")
        try await converge(ann, ben, on: server)
        await ann.sendEvents()

        ann.link.goOffline()
        ann.household.events.found(
          PhoneFix(coordinate: Coordinate(latitude: 40.25, longitude: -100.5), error: 20)
        )
        for (time, order) in [
          (60, ["Cheese", "Apples", "Bread"]), (90, ["Apples", "Cheese", "Bread"]),
        ] {
          let from = try ann.view(of: nil).firstIndex(of: "Cheese")
          ann.time.set(time)
          let showing = order.map { RecordID.item(name: $0) }
          try ann.household.drag(cheese, in: nil, showing: showing, from: from, by: .drag)
        }
        #expect(await ann.sync() == .offline)
        #expect(await ann.engine.pushApart() == false)
        #expect(try server.events("drag").isEmpty)

        ann.link.reconnect()
        #expect(await ann.sync() == .synced)
        let tag = try await server.feedTag(of: ben)
        await ann.sendEvents()
        let drags = try server.events("drag")
        try #require(drags.count == 2)
        for (drag, time) in zip(drags, [60, 90]) {
          #expect(drag["member"] as String == (try ann.member.uuidString))
          #expect(
            drag["time"] as Int == Int(PhoneTime.start.timeIntervalSince1970 + Double(time)) * 1_000
          )
          let location: String = drag["location"]
          #expect(location.contains(#""latitude":40.25"#))
        }
        let payloads = drags.map { $0["payload"] as String }
        #expect(payloads.allSatisfy { $0.contains(#""item":"\#(cheese.uuidString)""#) })
        #expect(payloads[0].contains(#""from":2"#) && payloads[0].contains(#""to":0"#))
        #expect(payloads[1].contains(#""from":0"#) && payloads[1].contains(#""to":1"#))
        #expect(Set(drags.map { $0["number"] as Int }).count == 2)

        // The events moved nothing that a pull carries.
        #expect(try await server.feedTag(of: ben) == tag)
        try await converge(ben, ann, on: server)
        #expect(try await server.feed(of: ben).records.allSatisfy { $0.type != .event })
        #expect(try ben.view(of: nil) == ["Apples", "Cheese", "Bread"])
        #expect(ann.reporter.reported.isEmpty)
        #expect(ben.reporter.reported.isEmpty)
      }
    }
  }

  // Clear cart's purchases keep the clocks of the adds they record, days old by the time it runs. Without
  // signal, both phones tell how long the edits really waited.
  @Test(arguments: [false, true])
  func clearingTheCartIsTimedFromWhenItRan(offline: Bool) async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        try await converge(ann, ben, on: server)
        ann.time.set(Self.later)
        if offline { ann.link.goOffline() }
        try ann.household.setInCart(milk, true)
        if !offline { for phone in [ann, ben] { #expect(await phone.sync() == .synced) } }
        ann.time.set(Self.later + 60)
        try ann.household.clearCart([milk])
        ann.link.reconnect()
        let signal = Self.later + (offline ? 3_600 : 60)
        for phone in [ann, ben] {
          phone.time.set(signal)
          #expect(await phone.sync() == .synced)
        }
        #expect(try ann.lastSync()["oldestEditWaited"] == .integer(offline ? 3_600_000 : 0))
        #expect(
          try ben.lastSync()["arrivals"] == arrival(.entry, milk, took: offline ? 3_540 : 0)
        )
        #expect(try ben.records().filter { $0.type == .purchase }.count == 1)
      }
    }
  }

  // A newer set's guess outranks only older guesses, so its clock tells of no time.
  @Test func clipArtPickedAgainIsNoArrival() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let item = try ann.add("Oat milk")
        try await ann.guess(from: .older)
        try await converge(ann, ben, on: server)
        for phone in [ann, ben] { phone.time.set(Self.later) }
        try await ann.guess(from: .newer)
        for phone in [ann, ben] { #expect(await phone.sync() == .synced) }
        #expect(try ben.remembered(item)?.image == ItemImage(art: "oat-milk"))
        #expect(try ben.lastSync()["pulled"] == .integer(1))
        #expect(try ben.lastSync()["arrivals"] == nil)
        #expect(try ann.lastSync()["pushed"] == .integer(1))
        #expect(try ann.lastSync()["oldestEditWaited"] == nil)
      }
    }
  }

  // What the other phone did between a check-off and the settling of its store.
  enum Meanwhile: CaseIterable {
    case nothing
    case clearedTheCart
    // Before hearing of the first check-off, whose store then arrives alone.
    case checkedItOffToo
  }

  // A store settled for a check-off keeps the check-off's clock, on the entry, and tells of no time on
  // the purchase.
  @Test(arguments: Meanwhile.allCases)
  func aStoreSettledLaterIsNoArrival(meanwhile: Meanwhile) async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let store = try ann.addStore("Costco")
        let milk = try ann.add("Milk")
        try await converge(ann, ben, on: server)
        for phone in [ann, ben] { phone.time.set(Self.later) }
        try ann.household.setInCart(milk, true, by: .waiting)
        #expect(await ann.sync() == .synced)

        ben.time.set(Self.later + 60)
        switch meanwhile {
        case .nothing:
          #expect(await ben.sync() == .synced)
        case .clearedTheCart:
          #expect(await ben.sync() == .synced)
          try ben.household.clearCart([milk])
          for phone in [ben, ann] { #expect(await phone.sync() == .synced) }
        case .checkedItOffToo:
          try ben.household.setInCart(milk, true)
          #expect(await ben.sync() == .synced)
        }

        for phone in [ann, ben] { phone.time.set(Self.later + 3_600) }
        try ann.household.nameWaitingMoves { _ in store }
        for phone in [ann, ben] { #expect(await phone.sync() == .synced) }
        #expect(try ben.record(.entry, milk)?.id(.cartedIn) == store)
        if meanwhile == .clearedTheCart {
          let purchases = try ben.records().filter { $0.type == .purchase }
          #expect(purchases.map { $0.id(.boughtIn) } == [store])
        }
        #expect(try ben.lastSync()["arrivals"] == nil)
        #expect(try ann.lastSync()["oldestEditWaited"] == nil)
      }
    }
  }

  // Three days after the phones' start, in seconds.
  private static let later = 3 * 86_400

  // A phone whose link drops the answer sends its events again, and the server keeps each once.
  @Test func eventsSentTwiceAreKeptOnce() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        try await converge(ann, ben, on: server)
        await ann.sendEvents()
        ann.household.events.record(.listShown)
        ann.link.fail(.lostResponse)
        #expect(await ann.engine.pushApart() == false)
        #expect(try server.events("listShown").count == 1)
        await ann.sendEvents()
        #expect(ann.link.handled.suffix(2) == ["POST /v1/records", "POST /v1/records"])
        #expect(try server.events("listShown").count == 1)
      }
    }
  }
}

extension TestPhone {
  // Sends every event that waits.
  fileprivate func sendEvents() async {
    while await engine.pushApart() {}
  }
}

extension TestServer {
  // The events of a kind that the server holds, oldest first.
  fileprivate func events(_ kind: String) throws -> [Row] {
    var configuration = Configuration()
    configuration.readonly = true
    return try DatabaseQueue(path: databasePath, configuration: configuration)
      .read { db in
        try Row.fetchAll(
          db,
          sql: "SELECT * FROM events WHERE kind = ? ORDER BY time",
          arguments: [kind]
        )
      }
  }
}
