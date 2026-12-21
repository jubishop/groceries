import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

@MainActor
struct SyncModelTests {
  // The model, on a named household, with the sleeps, sync, network, and background time the test
  // controls.
  @MainActor
  private struct Fixture {
    let model: SyncModel
    let household: Household
    let sleeper = ManualSleeper()
    let sync = FakeSync()
    let network = FakeNetwork()
    let activity = RecordingActivity()

    init(directory: URL) throws {
      household = Household(
        database: try AppDatabase(directory: directory),
        time: FakeTime().source
      )
      try household.setName("Alex")
      let sync = sync
      model = SyncModel(
        household: household,
        sync: { await sync.sync() },
        sleeper: sleeper,
        network: network,
        activity: activity
      )
      model.start()
    }
  }

  private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
    try await withAsyncTemporaryDirectory { directory in
      let fixture = try Fixture(directory: directory)
      defer { fixture.model.stop() }
      try await body(fixture)
    }
  }

  @Test func syncsAtOnceWhenActiveThenPolls() async throws {
    try await withFixture { fixture in
      fixture.model.setActive(true)
      #expect(await fixture.sleeper.requests(1) == [.zero])
      fixture.sleeper.wake()
      #expect(await fixture.sleeper.requests(2) == [.zero, .seconds(3)])
      #expect(fixture.sync.cycles == 1)
      fixture.sleeper.wake()
      #expect(await fixture.sleeper.requests(3) == [.zero, .seconds(3), .seconds(3)])
      #expect(fixture.sync.cycles == 2)

      // Inactive, it stops polling.
      fixture.model.setActive(false)
      #expect(fixture.sleeper.pendingCount == 0)
    }
  }

  @Test func anEditSyncsHalfASecondLater() async throws {
    try await withFixture { fixture in
      fixture.model.setActive(true)
      _ = await fixture.sleeper.requests(1)
      fixture.sleeper.wake()
      _ = await fixture.sleeper.requests(2)
      try fixture.household.add("Milk")
      // The edit's sync replaces the poll's.
      #expect(await fixture.sleeper.requests(3) == [.zero, .seconds(3), .milliseconds(500)])
      #expect(fixture.sleeper.pendingCount == 1)
      fixture.sleeper.wake()
      #expect(await fixture.sleeper.requests(4).last == .seconds(3))
      #expect(fixture.sync.cycles == 2)
    }
  }

  @Test func failuresBackOffAndShowAsUnreachable() async throws {
    try await withFixture { fixture in
      fixture.sync.answer(.failed)
      fixture.model.setActive(true)
      for count in 1...4 {
        _ = await fixture.sleeper.requests(count)
        fixture.sleeper.wake()
      }
      #expect(
        await fixture.sleeper.requests(5) == [
          .zero, .seconds(3), .seconds(6), .seconds(12), .seconds(24),
        ]
      )
      #expect(fixture.model.status == .unreachable)
      #expect(
        fixture.model.notice
          == SyncNotice(
            title: "Can't Reach the Server",
            systemImage: "exclamationmark.icloud",
            detail: "1 edit waiting to sync"
          )
      )
      fixture.sync.answer(.synced)
      fixture.sleeper.wake()
      #expect(await fixture.sleeper.requests(6).last == .seconds(3))
      #expect(fixture.model.status == .current)
      #expect(fixture.model.notice == nil)
    }
  }

  @Test func aReturningNetworkPathSyncsAtOnce() async throws {
    try await withFixture { fixture in
      fixture.sync.answer(.offline)
      fixture.model.setActive(true)
      _ = await fixture.sleeper.requests(1)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(1)
      #expect(fixture.model.status == .offline)
      try fixture.household.add("Milk")
      _ = await fixture.sleeper.requests(3)
      fixture.network.set(available: false)
      fixture.network.set(available: true)
      // The backoff, the edit, then the returning path, each in place of the one before.
      #expect(
        await fixture.sleeper.requests(4) == [.zero, .seconds(3), .milliseconds(500), .zero]
      )
      #expect(fixture.sleeper.pendingCount == 1)
      #expect(
        fixture.model.notice
          == SyncNotice(
            title: "Offline",
            systemImage: "wifi.slash",
            detail: "2 edits waiting to sync"
          )
      )
    }
  }

  @Test func aRequiredUpdateStopsSync() async throws {
    try await withFixture { fixture in
      fixture.sync.answer(.updateRequired(minimumBuild: 12))
      fixture.model.setActive(true)
      _ = await fixture.sleeper.requests(1)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(1)
      #expect(fixture.model.status == .updateRequired)
      #expect(fixture.model.notice == nil)
      fixture.model.setActive(true)
      try fixture.household.add("Milk")
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      #expect(fixture.sleeper.pendingCount == 0)
      #expect(fixture.sync.cycles == 1)
      #expect(fixture.activity.recorded.isEmpty)
    }
  }

  @Test func leavingPushesWaitingEditsInTheBackground() async throws {
    try await withFixture { fixture in
      #expect(fixture.model.pendingEdits == 1)
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      #expect(fixture.activity.recorded == ["Groceries sync"])
      #expect(fixture.sync.cycles == 1)
      #expect(fixture.sleeper.pendingCount == 0)
    }
  }
}

struct SyncScheduleTests {
  @Test func pollsOnlyWhileActive() {
    var schedule = SyncSchedule(active: true)
    #expect(schedule.next(after: .synced) == .seconds(3))
    #expect(schedule.next(after: .unnamed) == nil)
    schedule.active = false
    #expect(schedule.next(after: .synced) == nil)
  }

  @Test func failuresBackOffToAMinute() {
    var schedule = SyncSchedule(active: true)
    let waits = (0..<7).map { _ in schedule.next(after: .failed) }
    let expected: [Duration?] = [3, 6, 12, 24, 48, 60, 60].map { .seconds($0) }
    #expect(waits == expected)
    #expect(schedule.next(after: .synced) == .seconds(3))
    #expect(schedule.next(after: .failed) == .seconds(3))
  }

  @Test func offlineWaitsForANetworkPath() {
    var schedule = SyncSchedule(active: true, pathAvailable: false)
    #expect(schedule.next(after: .offline) == nil)
    #expect(schedule.failures == 0)
    // A path the requests can't use backs off like a failure.
    schedule.pathAvailable = true
    #expect(schedule.next(after: .offline) == .seconds(3))
  }

  @Test func aRequiredUpdateStops() {
    var schedule = SyncSchedule(active: true)
    #expect(schedule.next(after: .updateRequired(minimumBuild: 12)) == nil)
    #expect(schedule.stopped)
  }
}
