import AppSync
import AppSyncHarness
import AppSyncPhone
import AppSyncServer
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// One person's phones share a member, so what either does is theirs, but not a phone ID, so what
// both do at the same moment settles the same way on each.
struct OnePersonTests {
  @Test(arguments: [false, true])
  func theSameEditsAtTheSameTimeSettleAlike(secondPushesFirst: Bool) async throws {
    try await withPhones(of: (.owner, .owner)) { server, first, second in
      try await server.session([first, second]) {
        for name in ["Apples", "Bread", "Cheese"] { _ = try first.add(name) }
        try await converge(first, second, on: server)
        try await settleTheSameEdits(first, second, on: server, secondPushesFirst)
      }
    }
  }

  // Ann sets up another phone from the first one's backup, which copies its ID along with its list
  // and an edit that it had yet to send, and goes on using both.
  @Test(arguments: [false, true])
  func aPhoneSetUpFromAnothersBackupSettlesWithIt(copyPushesFirst: Bool) async throws {
    try await withPhones { server, ann, ben in
      for name in ["Apples", "Bread"] { _ = try ann.add(name) }
      try await server.session([ann, ben]) { try await converge(ann, ben, on: server) }
      _ = try ann.add("Cheese")
      let copy = try TestPhone(fromBackupOf: ann)
      defer { copy.remove() }
      #expect(try copy.entries() == ann.entries())
      #expect(try copy.pendingEdits == 1)
      try await server.session([ann, ben, copy]) {
        try await settleTheSameEdits(ann, copy, on: server, copyPushesFirst)
        try await converge(ann, ben, on: server)
      }
    }
  }

  // Offline, both phones first name an item, then drag another, at the same times and to different
  // ends. Were their clocks the same too, each phone would keep its own.
  private func settleTheSameEdits(
    _ first: TestPhone,
    _ second: TestPhone,
    on server: TestServer,
    _ secondPushesFirst: Bool
  ) async throws {
    #expect(try first.member == second.member)
    #expect(try first.id() != second.id())

    var clocks: [SyncClock] = []
    for (phone, milk, order) in [
      (first, "Milk", ["Cheese", "Apples", "Bread", "Milk"]),
      (second, "MILK", ["Apples", "Cheese", "Bread", "Milk"]),
    ] {
      phone.link.goOffline()
      phone.time.set(10)
      _ = try phone.add(milk)
      let cheese = RecordID.item(name: "Cheese")
      try phone.household.drag(cheese, in: nil, showing: order.map { RecordID.item(name: $0) })
      let drag = try #require(try phone.record(.drag, RecordID.drag(of: cheese, in: nil)))
      clocks.append(try #require(drag.fields.values.map(\.clock).max()))
      phone.link.reconnect()
    }
    // Only the phone's ID tells the two drags apart.
    #expect(clocks[0] != clocks[1])
    #expect(clocks[0].time == clocks[1].time && clocks[0].counter == clocks[1].counter)

    let (one, other) = secondPushesFirst ? (second, first) : (first, second)
    try await converge(one, other, on: server)
    #expect(try first.view(of: nil) == second.view(of: nil))
    #expect(try first.visible().onList.map(\.addedBy) == Array(repeating: "Ann", count: 4))
  }

  // Ann buys Milk in a store on one phone, then starts using another there.
  @Test func aNewPhoneIsTheSamePerson() async throws {
    try await withPhones { server, ann, ben in
      let new = try TestPhone(of: nil)
      defer { new.remove() }
      try await server.session([ann, ben, new]) {
        let market = try ann.household.addStore(
          StoreDraft(
            name: "Market",
            address: StoreAddress(text: "1 Main Street", latitude: 40, longitude: -100),
            includesItemsWithoutStores: true
          )
        )
        await ann.open(at: "40,-100").close()
        let milk = try ann.add("Milk")
        try ann.tap("Milk", in: market)
        try ann.household.clearCart([milk])
        try ann.household.showStore(nil)
        #expect(await ann.sync() == .synced)
        let bought = try #require(try ann.history(of: milk))
        #expect(bought.purchases.map(\.boughtBy) == ["Ann"])

        // It asks the server for nothing until she says who she is.
        #expect(await new.sync() == .noMember)
        #expect(new.link.made.isEmpty)
        try new.household.choose(.owner)
        try await converge(new, ann, on: server)
        #expect(try new.history(of: milk) == bought)
        #expect(try new.visits(to: market) == ann.visits(to: market))
        #expect(try new.visits(to: market).map(\.who) == ["Ann"])

        // What she does on it is hers too, and adds to the same visit.
        new.time.set(60)
        await new.open(at: "40,-100").close()
        let eggs = try new.add("Eggs")
        new.time.set(61)
        try new.tap("Eggs", in: market)
        try new.household.clearCart([eggs])
        try new.household.showStore(nil)
        try await converge(new, ann, on: server)
        #expect(await ben.sync() == .synced)
        for phone in [ann, ben, new] {
          let visits = try phone.visits(to: market)
          #expect(visits.map(\.who) == ["Ann"])
          #expect(visits.map { $0.items.map(\.name) } == [["Milk", "Eggs"]])
          let purchase = try #require(try phone.history(of: eggs)?.purchases.first)
          #expect(purchase.boughtBy == "Ann")
          #expect(purchase.added?.byBuyer == true)
          #expect(phone.reporter.reported.isEmpty)
        }
      }
    }
  }
}
