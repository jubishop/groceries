import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// Both phones learn a store's route from the purchases they share, and show the same order.
struct RouteTests {
  // Items added at once show by name, which is the other way round.
  private static let walk = ["Dill", "Cheese", "Bread", "Apples"]

  // Ann and Ben walk the store together, and each taps some of the items while offline. One such
  // trip teaches both phones the whole walk, and each later one agrees. Ben's clock runs a second
  // ahead.
  @Test func bothPhonesReachTheSameOrder() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let store = try ann.addStore("Costco")
        for name in Self.walk + ["Ale"] { _ = try ann.add(name) }
        try await converge(ann, ben, on: server)
        for (trip, taps) in ["ABAB", "AABB", "BAAB"].enumerated() {
          let start = trip * 86_400
          ann.link.goOffline()
          ben.link.goOffline()
          for (step, (name, tapper)) in zip(Self.walk, taps).enumerated() {
            ann.time.set(start + 60 * (step + 1))
            ben.time.set(start + 60 * (step + 1) + 1)
            try (tapper == "A" ? ann : ben).tap(name, in: store)
          }
          ann.link.reconnect()
          ben.link.reconnect()
          try await converge(ben, ann, on: server)
          try ben.household.clearCart(try ben.visible().inCart.map(\.id))
          try await converge(ann, ben, on: server)

          ann.time.set(start + 3_600)
          for name in Self.walk { _ = try ann.add(name) }
          try await converge(ann, ben, on: server)
          #expect(try ann.view(of: store) == Self.walk + ["Ale"])
          #expect(try ben.view(of: store) == Self.walk + ["Ale"])
        }
        #expect(ann.reporter.reported.isEmpty)
        #expect(ben.reporter.reported.isEmpty)
      }
    }
  }

  // Ben's build doesn't record the store. Whichever phone's purchases arrive first, the ones that
  // name it stay, and Ben's phone learns the route from them once it updates.
  @Test(arguments: [false, true])
  func anOlderBuildLosesNoStore(olderPushesFirst: Bool) async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        ben.link.hide([.entry: [.cartedIn], .purchase: [.boughtIn]])
        let store = try ann.addStore("Costco")
        for name in Self.walk { _ = try ann.add(name) }
        for (step, name) in Self.walk.enumerated() {
          ann.time.set(60 * (step + 1))
          try ann.tap(name, in: store)
        }
        for phone in [ann, ben, ann] { #expect(await phone.sync() == .synced) }
        let carted = try ben.visible().inCart.map(\.id)
        #expect(carted.count == Self.walk.count)

        ann.link.goOffline()
        ben.link.goOffline()
        ann.time.set(600)
        try ann.household.clearCart(carted)
        ben.time.set(601)
        try ben.household.clearCart(carted)
        ann.link.reconnect()
        ben.link.reconnect()
        for phone in olderPushesFirst ? [ben, ann, ben] : [ann, ben, ann] {
          #expect(await phone.sync() == .synced)
        }
        let purchases = try await server.records(asking: ann).filter { $0.type == .purchase }
        #expect(purchases.map { $0.id(.boughtIn) } == Self.walk.map { _ in store })
        ann.time.set(1200)
        for name in Self.walk { _ = try ann.add(name) }
        for phone in [ann, ben] { #expect(await phone.sync() == .synced) }
        #expect(try ann.view(of: store) == Self.walk)
        #expect(try ben.view(of: store) == Self.walk.reversed())

        // Updating has the phone reconcile, as the migration that adds the fields does.
        ben.link.hide([:])
        try await ben.household.database.writer.write { db in
          var progress = try #require(try SyncProgress.fetch(db))
          progress.cursor = nil
          progress.reconciling = true
          try progress.save(db)
        }
        try await converge(ben, ann, on: server)
        #expect(try ben.view(of: store) == Self.walk)
        #expect(ann.reporter.reported.isEmpty)
        #expect(ben.reporter.reported.isEmpty)
      }
    }
  }
}

extension TestPhone {
  // Moves an entry into the cart in a store.
  func tap(_ name: String, in store: UUID) throws {
    try household.setInCart(RecordID.item(name: name), true, in: store)
  }

  // Opens a store's view, or All for nil, and gives the names of the entries on the list as it shows
  // them.
  func view(of store: UUID?) throws -> [String] {
    try household.showStore(store)
    let shown = try household.arranged(try visible(), opening: true)
    try household.showStore(nil)
    return shown.map(\.name)
  }
}
