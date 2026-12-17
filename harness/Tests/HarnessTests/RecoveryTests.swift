import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Lost responses, registration, restores, and old builds.
struct RecoveryTests {
  @Test func aPushRepeatedAfterALostResponseChangesNothing() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let member = try ann.member
        try ann.household.createList(named: "Weekly")
        // The registration arrives, and the push is applied, but its response is lost.
        ann.link.fail(nil, .lostResponse)
        #expect(await ann.sync() == .failed)
        #expect(try ann.pendingEdits == 2)
        let tag = try await server.feedTag(asking: ann)

        #expect(await ann.sync() == .synced)
        #expect(try await server.feedTag(asking: ann) == tag)
        #expect(
          ann.link.handled == [
            "PUT /v1/members/\(member.uuidString)", "POST /v1/records", "POST /v1/records",
            "GET /v1/changes",
          ]
        )
        try await converge(ann, ben, on: server)
        #expect(try ben.visible().lists.map(\.name) == ["Weekly"])
      }
    }
  }

  @Test func registrationWaitsForTheNetwork() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        ann.link.goOffline()
        #expect(try ann.progress?.registered == false)
        #expect(await ann.sync() == .offline)
        #expect(ann.link.handled.isEmpty)

        ann.link.reconnect()
        #expect(await ann.sync() == .synced)
        #expect(ann.link.handled.first == "PUT /v1/members/\(try ann.member.uuidString)")
        #expect(try ann.progress?.registered == true)
        try await converge(ben, ann, on: server)
        #expect(try ben.record(.member, try ann.member)?.string(.name) == "Ann")
      }
    }
  }

  // The server is restored to a backup that lacks Ben's registration and Ann's latest edits, so
  // both phones reconcile and restore what the backup lost, including an edit Ann queued to a
  // record the restored server lacks.
  @Test func aRestoredServerGetsBackWhatItLost() async throws {
    try await withPhones { server, ann, ben in
      let weekly = try await server.session([ann, ben]) {
        let weekly = try ann.household.createList(named: "Weekly")
        #expect(await ann.sync() == .synced)
        return weekly
      }
      try server.backUp()
      let eggs = try await server.session([ann, ben]) {
        ann.time.set(10)
        guard case .added(let eggs) = try ann.household.add("Eggs", to: weekly) else {
          throw HarnessFailure.unnamed
        }
        try await converge(ann, ben, on: server)
        return eggs
      }
      try await server.restore()

      try await server.session([ann, ben]) {
        ann.time.set(20)
        _ = try ann.household.editItem(eggs, name: "Eggs", note: "A dozen")
        try await converge(ann, ben, on: server)
        #expect(try ann.list(named: "Weekly")?.onList.first?.note == "A dozen")
        #expect(try await server.records(asking: ben).contains { $0.id == eggs && $0.type == .item })
        #expect(try ann.progress?.reconciling == false)
        #expect(try ben.progress?.reconciling == false)
      }
    }
  }

  @Test func aServerThatLostTheMemberRegistersItAgain() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        #expect(await ann.sync() == .synced)
      }
      try server.backUp()
      try await server.session([ann, ben]) {
        try ben.household.createList(named: "Weekly")
        #expect(await ben.sync() == .synced)
      }
      try await server.restore()

      try await server.session([ann, ben]) {
        let member = try ben.member.uuidString
        #expect(await ben.sync() == .synced)
        // Refused as unregistered, it registers, then reconciles after the feed reset.
        #expect(
          ben.link.handled.suffix(5) == [
            "GET /v1/changes", "PUT /v1/members/\(member)", "GET /v1/changes", "POST /v1/records",
            "GET /v1/changes",
          ]
        )
        try await converge(ben, ann, on: server)
        #expect(try ann.visible().lists.map(\.name) == ["Weekly"])
      }
    }
  }

  @Test func anInterruptedReconcileStartsOver() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        #expect(await ann.sync() == .synced)
      }
      try server.backUp()
      try await server.session([ann, ben]) {
        // More records than one push carries.
        try ann.write { edit in
          for index in 0..<SyncLimits.pushRecords {
            edit.write(.list, UUID(), [.name: .string("List \(index)")])
          }
        }
        #expect(await ann.sync() == .synced)
      }
      try await server.restore()

      try await server.session([ann, ben]) {
        // The pull finds the feed reset; the reconcile's first push lands and its second fails.
        ann.link.fail(nil, nil, .status(503))
        #expect(await ann.sync() == .failed)
        #expect(try ann.progress?.reconciling == true)
        #expect(try await server.records(asking: ann).count == SyncLimits.pushRecords)

        try await converge(ann, ben, on: server)
        #expect(try ben.visible().lists.count == SyncLimits.pushRecords)
      }
    }
  }

  @Test func anOldBuildWaitsForTheUpdate() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben], minimumBuild: 12) {
        try ann.household.createList(named: "Weekly")
        #expect(await ann.sync() == .updateRequired(minimumBuild: 12))
        #expect(try ann.pendingEdits == 2)
        #expect(ann.link.handled.count == 1)

        let updated = try TestPhone(updating: ann, toBuild: 12)
        #expect(await updated.sync() == .synced)
        #expect(try updated.pendingEdits == 0)
        let newBen = try TestPhone(updating: ben, toBuild: 12)
        try await converge(updated, newBen, on: server)
        #expect(try newBen.visible().lists.map(\.name) == ["Weekly"])
      }
    }
  }
}
