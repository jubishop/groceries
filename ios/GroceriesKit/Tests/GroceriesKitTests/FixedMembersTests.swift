import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// Updating a phone from a build whose every install made a member of its own, named by the person,
// to one that knows the household's two members.
struct FixedMembersTests {
  private static let time = 1_765_931_000_000

  // Runs `body` with the household of an updated phone whose earlier build had synced as `member`,
  // and had since renamed them and noted 2% on Milk, which neither had reached the server, and with
  // what launches the app there again.
  private func withUpdatedPhone(
    of member: UUID,
    _ body: (Household, _ relaunch: () throws -> Household) throws -> Void
  ) throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      do {
        let old = try DatabasePool(path: path)
        try AppDatabase.migrator.migrate(old, upTo: "waitingEvents")
        let milk = RecordID.item(name: "Milk")
        let adding = SyncClock(time: Self.time, counter: 0, phone: member).description
        let editing = SyncClock(time: Self.time + 1, counter: 0, phone: member).description
        try old.write { db in
          try db.execute(
            sql: """
              INSERT INTO syncState (id, memberID, latestTime, latestCounter, registered, cursor)
              VALUES (1, :member, :time, 3, 1, 'feed:7');
              INSERT INTO member (id, name, nameClock) VALUES (:member, 'Al', :editing);
              INSERT INTO item (id, name, nameClock, note, noteClock, deleted, deletedClock)
              VALUES (:milk, 'Milk', :adding, '2%', :editing, 0, :adding);
              INSERT INTO entry (id, checked, checkedClock, addedBy, addedByClock, addedAt, addedAtClock,
                deleted, deletedClock)
              VALUES (:milk, 0, :adding, :member, :adding, :time, :adding, 0, :adding);
              """,
            arguments: [
              "member": member.uuidString, "milk": milk.uuidString, "time": Self.time,
              "adding": adding, "editing": editing,
            ]
          )
          let writes = [
            WireRecord(
              type: "member",
              id: member.uuidString,
              fields: ["name": WireField(value: .string("Al"), clock: editing)]
            ),
            WireRecord(
              type: "item",
              id: milk.uuidString,
              fields: ["note": WireField(value: .string("2%"), clock: editing)]
            ),
          ]
          for (index, write) in writes.enumerated() {
            try db.execute(
              sql: "INSERT INTO outbox (edit, record) VALUES (?, ?)",
              arguments: [
                index + 1, String(decoding: try JSONEncoder().encode(write), as: UTF8.self),
              ]
            )
          }
        }
      }
      func launch() throws -> Household {
        try Household(database: AppDatabase(directory: directory), time: .system)
      }
      try body(launch(), launch)
    }
  }

  // Whoever used the phone, it keeps its list and its place in the feed, and the edit that waited is
  // still ready to go, with its clock. The name that waited isn't, since the server holds none. The
  // phone's ID was its member's, which every phone set up from its backup had too, so it takes a new
  // one.
  private func expectEverythingKept(_ household: Household, from member: UUID) throws {
    let state = try #require(try household.syncState())
    #expect(state.phoneID != member)
    #expect(state.latest == LatestClock(time: Self.time, counter: 3))
    let cursor = try household.store.read { db in
      try String.fetchOne(db, sql: "SELECT cursor FROM syncState")
    }
    #expect(cursor == "feed:7")
    #expect(try !household.store.isReconciling())
    #expect(try household.contents().onList.map(\.note) == ["2%"])
    #expect(try household.outbox().pendingEdits == 1)
    let waiting = try household.waiting()
    #expect(waiting.map(\.type) == [.item])
    #expect(waiting.map(\.id) == [RecordID.item(name: "Milk")])
    #expect(waiting.map { $0.string(.note) } == ["2%"])
    #expect(waiting.map { $0.fields[.note]?.clock.phone } == [member])
  }

  @Test(arguments: Member.allCases)
  func aPhoneOfEitherMemberKeepsThem(_ member: Member) throws {
    try withUpdatedPhone(of: member.id) { household, relaunch in
      try expectEverythingKept(household, from: member.id)
      let phone = try household.phone()
      #expect(try relaunch().phone() == phone)
      #expect(try household.syncState()?.member == member.id)
      // The build's name replaces the one the person typed.
      #expect(try household.contents().onList.map(\.addedBy) == [testNames[member]])
      let eggs = try household.added("Eggs")
      let entry = try #require(try household.record(.entry, eggs))
      #expect(entry.id(.addedBy) == member.id)
      #expect(entry.fields[.addedBy]?.clock.phone == phone)
    }
  }

  // Such as one that a check of a release made.
  @Test func aPhoneOfNeitherMemberAsksWhoUsesIt() throws {
    let stranger = UUID()
    try withUpdatedPhone(of: stranger) { household, _ in
      try expectEverythingKept(household, from: stranger)
      let phone = try household.phone()
      #expect(try household.syncState()?.member == nil)
      #expect(throws: Household.Failure.noMember) { try household.add("Eggs") }
      try household.choose(.second)
      try expectEverythingKept(household, from: stranger)
      let entry = try #require(try household.record(.entry, try household.added("Eggs")))
      #expect(entry.id(.addedBy) == Member.second.id)
      #expect(entry.fields[.addedBy]?.clock.phone == phone)
    }
  }

  // A phone on which nobody had entered a name still asks who uses it.
  @Test func aPhoneNobodyUsedYetAsksWhoUsesIt() throws {
    try withTemporaryDirectory { directory in
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
      do {
        try AppDatabase.migrator.migrate(try DatabasePool(path: path), upTo: "waitingEvents")
      }
      let household = try Household(database: AppDatabase(directory: directory), time: .system)
      #expect(try household.syncState() == nil)
      try household.choose(.owner)
      #expect(try household.syncState()?.member == Member.owner.id)
    }
  }
}
