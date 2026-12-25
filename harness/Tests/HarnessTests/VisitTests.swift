import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// Both phones show the same visits to a store, whichever was found there.
struct VisitTests {
  private static let address = StoreAddress(text: "1 Main Street", latitude: 40, longitude: -100)
  // Where the store is, and a home far from it.
  private static let there = "40,-100"
  private static let home = "41,-100"
  private static let names = ["Apples", "Bread"]

  // Ann's phone and Ben's are found in the store, Ben's while it is offline, and only Ann checks
  // anything off. Once Ben's phone is back, both list both of them, with what she bought.
  @Test func bothPhonesListBothMembers() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let store = try await shop(ann, ben, on: server)
        try await converge(ben, ann, on: server)
        for phone in [ann, ben] {
          let visits = try phone.visits(to: store)
          #expect(visits.map(\.who) == ["Ann and Ben"])
          #expect(visits.map { $0.items.map(\.name) } == [Self.names])
          #expect(visits.map { $0.items.map(\.checkedOffBy) } == [["Ann", "Ann"]])
          #expect(phone.reporter.reported.isEmpty)
        }
      }
    }
  }

  // Ben's build doesn't know sightings. It syncs everything else as before, loses none of Ann's, and
  // shows them once it updates.
  @Test func anOlderBuildLosesNoSighting() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        ben.link.hide(.sighting)
        let store = try await shop(ann, ben, benIsThere: false, on: server)
        _ = try ben.add("Cheese")
        for phone in [ben, ann, ben] { #expect(await phone.sync() == .synced) }
        #expect(try ben.records().allSatisfy { $0.type != .sighting })
        #expect(try ann.records().filter { $0.type == .sighting }.count == 1)
        #expect(try ann.visible() == ben.visible())
        #expect(try ann.visits(to: store).map(\.who) == ["Ann"])

        // Updating has the phone reconcile, as the migration that adds the records does.
        ben.link.hide([:])
        try await ben.household.database.writer.write { db in
          var progress = try #require(try SyncProgress.fetch(db))
          progress.cursor = nil
          progress.reconciling = true
          try progress.save(db)
        }
        try await converge(ben, ann, on: server)
        #expect(try ben.visits(to: store) == ann.visits(to: store))
        #expect(try ben.visits(to: store).map(\.who) == ["Ann"])
        #expect(ann.reporter.reported.isEmpty)
        #expect(ben.reporter.reported.isEmpty)
      }
    }
  }

  // Has Ann's phone found in a new store, where she buys everything on the list, and Ben's too, unless
  // he isn't there, while it is offline. Both then go home, and only Ann's phone has synced since.
  // Returns the store.
  private func shop(
    _ ann: TestPhone,
    _ ben: TestPhone,
    benIsThere: Bool = true,
    on server: TestServer
  ) async throws -> UUID {
    let store = try ann.household.addStore(
      StoreDraft(name: "Costco", address: Self.address, includesItemsWithoutStores: true)
    )
    for name in Self.names { _ = try ann.add(name) }
    try await converge(ann, ben, on: server)
    ann.time.set(60)
    ben.time.set(90)
    #expect(try await ann.look(from: Self.there) == store)
    ben.link.goOffline()
    if benIsThere { #expect(try await ben.look(from: Self.there) == store) }
    for (step, name) in Self.names.enumerated() {
      ann.time.set(120 + 60 * step)
      try ann.tap(name, in: store)
    }
    try ann.household.clearCart(Self.names.map { RecordID.item(name: $0) })
    for phone in [ann, ben] { #expect(try await phone.look(from: Self.home) == nil) }
    #expect(await ann.sync() == .synced)
    ben.link.reconnect()
    return store
  }
}

extension TestPhone {
  // Opens the app at a place until its first look ends, and returns the store that found, if any.
  @MainActor
  fileprivate func look(from place: String) async throws -> UUID? {
    let finder = StoreFinder(household: household, location: SampleLocation(place)) {
      duration in
      // The rest after a look ends the looking.
      if duration == StoreFinder.interval { throw CancellationError() }
      try await Task.sleep(for: duration)
    }
    finder.open()
    await finder.work?.value
    let store = finder.store
    finder.close()
    return store
  }

  fileprivate func visits(to store: UUID) throws -> [Visit] {
    try #require(try household.read { db in try Household.visits(to: store, in: db) }).visits
  }
}
