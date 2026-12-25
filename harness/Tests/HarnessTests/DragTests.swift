import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// Both phones show the same orders after either one's person drags items in All or a store's view.
struct DragTests {
  private static let names = ["Apples", "Bread", "Cheese", "Dill"]

  // The other phone follows a drag in All, which carries into the stores that are part of it. A trip
  // there that follows the store's list leaves it, and one against the list ends it there.
  @Test(arguments: [
    (["Cheese", "Apples", "Dill"], ["Cheese", "Bread", "Apples", "Dill"]),
    (["Dill", "Apples"], ["Dill", "Cheese", "Bread", "Apples"]),
  ])
  func bothPhonesFollowADragInAll(walk: [String], after: [String]) async throws {
    let all = ["Apples", "Dill", "Bread", "Cheese"]
    try await withList { server, ann, ben, costco, corner in
      try ann.drag("Dill", to: all)
      try await converge(ann, ben, on: server)
      for phone in [ann, ben] {
        #expect(try phone.view(of: nil) == all)
        #expect(try phone.view(of: costco) == ["Cheese", "Bread", "Apples", "Dill"])
        #expect(try phone.view(of: corner) == all)
      }
      try await shop(ben, ann, walk, in: costco, day: 3, on: server)
      for phone in [ann, ben] {
        #expect(try phone.view(of: nil) == all)
        #expect(try phone.view(of: costco) == after)
        #expect(try phone.view(of: corner) == all)
      }
    }
  }

  // A drag in a store's view stays in that store.
  @Test func bothPhonesFollowADragInAStoresView() async throws {
    try await withList { server, ann, ben, costco, corner in
      let all = try ann.view(of: nil)
      try ben.drag("Dill", to: ["Cheese", "Dill", "Bread", "Apples"], in: costco)
      try await converge(ben, ann, on: server)
      for phone in [ann, ben] {
        #expect(try phone.view(of: costco) == ["Cheese", "Dill", "Bread", "Apples"])
        #expect(try phone.view(of: nil) == all)
        #expect(try phone.view(of: corner) == all)
      }
    }
  }

  // Each phone drags an item in All while offline. Both hold, wherever each phone's own put the other
  // item. Of two drags of one item, the later holds.
  @Test(arguments: [false, true])
  func bothDragWhileOffline(theSameItem: Bool) async throws {
    try await withList { server, ann, ben, costco, _ in
      for phone in [ann, ben] {
        #expect(try phone.view(of: nil) == Self.names)
        phone.link.goOffline()
      }
      ann.time.set(150_001)
      try ann.drag("Dill", to: ["Apples", "Dill", "Bread", "Cheese"])
      ben.time.set(150_002)
      if theSameItem {
        try ben.drag("Dill", to: ["Dill", "Apples", "Bread", "Cheese"])
      } else {
        try ben.drag("Apples", to: ["Bread", "Cheese", "Apples", "Dill"])
      }
      ann.link.reconnect()
      ben.link.reconnect()
      try await converge(ann, ben, on: server)
      let all = try ann.view(of: nil)
      let store = try ann.view(of: costco)
      #expect(try ben.view(of: nil) == all)
      #expect(try ben.view(of: costco) == store)
      if theSameItem {
        #expect(all == ["Dill", "Apples", "Bread", "Cheese"])
      } else {
        #expect(all == ["Dill", "Bread", "Cheese", "Apples"])
      }
    }
  }

  // Ben's build doesn't know drags. It shows and syncs everything else as before, loses none of Ann's,
  // and follows them once it updates.
  @Test func anOlderBuildLosesNoDrag() async throws {
    try await withList { server, ann, ben, costco, _ in
      ben.link.hide(.drag)
      try ann.drag("Dill", to: ["Apples", "Dill", "Bread", "Cheese"])
      for phone in [ann, ben] { #expect(await phone.sync() == .synced) }
      #expect(try ben.records().allSatisfy { $0.type != .drag })
      #expect(try ben.view(of: nil) == Self.names)
      ben.time.set(150_000)
      _ = try ben.add("Eggs")
      try ben.tap("Bread", in: costco)
      for phone in [ben, ann] { #expect(await phone.sync() == .synced) }
      #expect(try ann.view(of: nil) == ["Apples", "Dill", "Cheese", "Eggs"])
      #expect(try ben.view(of: nil) == ["Apples", "Cheese", "Dill", "Eggs"])

      // Updating has the phone reconcile, as the migration that adds the records does.
      ben.link.hide([:])
      try await ben.household.database.writer.write { db in
        var progress = try #require(try SyncProgress.fetch(db))
        progress.cursor = nil
        progress.reconciling = true
        try progress.save(db)
      }
      try await converge(ben, ann, on: server)
      #expect(try ben.view(of: nil) == ["Apples", "Dill", "Cheese", "Eggs"])
    }
  }

  // Runs `body` with the names on both phones' lists, in a household that has been to a corner shop
  // twice, where it picked up three of them in the order they are named, and once to Costco, where it
  // went the other way. Both are part of All, which follows the corner shop.
  private func withList(
    _ body:
      @Sendable (TestServer, TestPhone, TestPhone, _ costco: UUID, _ corner: UUID) async throws ->
      Void
  ) async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let corner = try ann.addStore("Corner Shop")
        let costco = try ann.addStore("Costco")
        try await converge(ann, ben, on: server)
        try await shop(ann, ben, ["Apples", "Bread", "Cheese"], in: corner, day: 0, on: server)
        try await shop(ann, ben, ["Apples", "Bread", "Cheese"], in: corner, day: 1, on: server)
        try await shop(ann, ben, ["Cheese", "Bread", "Apples"], in: costco, day: 2, on: server)
        try await body(server, ann, ben, costco, corner)
        #expect(ann.reporter.reported.isEmpty)
        #expect(ben.reporter.reported.isEmpty)
      }
    }
  }

  // Has one phone's person pick items up in a store, a minute apart, and clear the cart, then puts the
  // names that are missing back on the list.
  private func shop(
    _ shopper: TestPhone,
    _ other: TestPhone,
    _ walk: [String],
    in store: UUID,
    day: Int,
    on server: TestServer
  ) async throws {
    let start = day * 43_200
    shopper.time.set(start)
    for name in walk { _ = try shopper.add(name) }
    for (step, name) in walk.enumerated() {
      shopper.time.set(start + 60 * (step + 1))
      try shopper.tap(name, in: store)
    }
    try shopper.household.clearCart(walk.map { RecordID.item(name: $0) })
    for (step, name) in Self.names.enumerated() {
      shopper.time.set(start + 3_600 + step)
      _ = try shopper.add(name)
    }
    other.time.set(start + 3_610)
    try await converge(shopper, other, on: server)
  }
}

extension TestPhone {
  // Drags an item in a store's view, or in All for nil, which then shows the names in this order.
  fileprivate func drag(_ name: String, to order: [String], in store: UUID? = nil) throws {
    #expect(try view(of: store).filter { $0 != name } == order.filter { $0 != name })
    try household.drag(
      RecordID.item(name: name),
      in: store,
      showing: order.map { RecordID.item(name: $0) }
    )
  }
}
