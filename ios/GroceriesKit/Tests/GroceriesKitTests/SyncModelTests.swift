import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SyncModelTests {
  // The model, on a phone that `member` uses, or nobody has chosen who does for nil, with the sleeps,
  // sync, waits on the server, photos, network, and background time the test controls.
  @MainActor
  private struct Fixture {
    let model: SyncModel
    let household: Household
    let sleeper = ManualSleeper()
    let photoSleeper = ManualSleeper()
    let sync = FakeSync()
    let server = FakeServerWait()
    let photos = FakePhotos()
    let events = FakeEventPush()
    let network = FakeNetwork()
    let activity = RecordingActivity()

    // With `milk`, the household has that item, which waits to upload `photo`, if any. The model
    // follows the household unless `started` is false, as in an app that hasn't been on screen.
    init(
      directory: URL,
      member: Member?,
      milk: Bool,
      photo: PreparedPhoto?,
      started: Bool
    ) throws {
      household = Household(
        database: try AppDatabase(directory: directory),
        time: FakeTime().source
      )
      if let member { try household.choose(member) }
      if milk {
        let id = try household.added("Milk")
        if let photo { _ = try household.editItem(id, image: ImageEdit(photo: .set(photo))) }
      }
      let (sync, server, photos, events) = (sync, server, photos, events)
      model = SyncModel(
        household: household,
        sync: { _ in await sync.sync() },
        waitForChange: { await server.wait() },
        movePhoto: { await photos.move($0) },
        pushEvents: { events.push(after: sync.cycles) },
        sleeper: sleeper,
        photoSleeper: photoSleeper,
        network: network,
        activity: activity
      )
      if started { model.start() }
    }

    // Has the app become active, its first cycle run, and the next one wait: on the server after one
    // that synced, or for its backoff.
    func activate() async {
      model.setActive(true)
      _ = await sleeper.requests(1)
      sleeper.wake()
      await model.runsEnded(1)
      if model.status == .current {
        await server.began(1)
      } else {
        _ = await sleeper.requests(2)
      }
    }

    // Loses the network path while the model waits on the server, then regains it, each of which has a
    // cycle start at once.
    func loseAndRegainNetwork() async {
      network.set(available: false)
      _ = await sleeper.requests(2)
      network.set(available: true)
      #expect(await sleeper.requests(3) == [.zero, .zero, .zero])
    }

    // Guesses Milk's art, and returns once the model has seen that. A guess changes nothing the model
    // shows, so the household's edits then leave the outbox, as after a push, which does.
    func guessArt() async throws {
      try household.guessArt("milk", for: RecordID.item(name: "Milk"))
      try await household.database.writer.write { db in
        try db.execute(sql: "DELETE FROM outbox WHERE edit != 0")
      }
      await until { model.pendingEdits == 0 }
    }

    // Empties the outbox, as a push does.
    func emptyOutbox() async throws {
      try await household.database.writer.write { db in try db.execute(sql: "DELETE FROM outbox") }
    }
  }

  private func withFixture(
    member: Member? = .owner,
    milk: Bool = false,
    photo: PreparedPhoto? = nil,
    started: Bool = true,
    _ body: (Fixture) async throws -> Void
  ) async throws {
    try await withAsyncTemporaryDirectory { directory in
      let fixture = try Fixture(
        directory: directory,
        member: member,
        milk: milk || photo != nil,
        photo: photo,
        started: started
      )
      defer { fixture.model.stop() }
      try await body(fixture)
    }
  }

  @Test func syncsAtOnceWhenActiveThenOnEachChange() async throws {
    try await withFixture { fixture in
      await fixture.activate()
      #expect(fixture.sync.cycles == 1)
      // A quiet wait is followed by another, not a cycle.
      fixture.server.answer(.unchanged)
      await fixture.server.began(2)
      #expect(fixture.sync.cycles == 1)
      // The other phone's change is synced at once.
      fixture.server.answer(.changed)
      await fixture.model.runsEnded(2)
      #expect(fixture.sync.cycles == 2)
      await fixture.server.began(3)
      #expect(await fixture.sleeper.requests(1) == [.zero])
      #expect(fixture.sleeper.requestedCount == 1)
    }
  }

  // Choosing who uses a new phone writes nothing for sync to push, and brings the household's list at
  // once. Choosing again changes nothing the server has.
  @Test func choosingWhoUsesThePhoneSyncsAtOnce() async throws {
    try await withFixture(member: nil) { fixture in
      fixture.sync.answer(.noMember)
      fixture.model.setActive(true)
      _ = await fixture.sleeper.requests(1)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(1)
      #expect(fixture.model.status == .current)
      #expect(fixture.server.count == 0)
      try #require(fixture.sleeper.pendingCount == 0)

      fixture.sync.answer(.synced)
      try fixture.household.choose(.owner)
      #expect(await fixture.sleeper.requests(2) == [.zero, .zero])
      fixture.sleeper.wake()
      await fixture.server.began(1)
      #expect(fixture.sync.cycles == 2)

      try fixture.household.choose(.second)
      try fixture.household.add("Milk")
      #expect(await fixture.sleeper.requests(3) == [.zero, .zero, .milliseconds(500)])
      #expect(fixture.sync.cycles == 2)
    }
  }

  // One made as the launch's cycle still finds nobody has another follow it.
  @Test func choosingDuringTheFirstCycleRunsAnother() async throws {
    try await withFixture(member: nil) { fixture in
      let gate = Gate()
      fixture.sync.answer(.noMember)
      fixture.sync.hold(at: gate)
      fixture.model.setActive(true)
      _ = await fixture.sleeper.requests(1)
      fixture.sleeper.wake()
      await gate.arrival()
      try fixture.household.choose(.owner)
      await until { fixture.model.member == .owner }
      gate.open()
      await fixture.model.runsEnded(1)
      #expect(fixture.sync.cycles == 2)
    }
  }

  // Nothing syncs from off screen for a choice, which the app can't show then.
  @Test func aChoiceWhileInactiveWaitsForTheApp() async throws {
    try await withFixture(member: nil) { fixture in
      try fixture.household.choose(.owner)
      await until { fixture.model.member == .owner }
      #expect(fixture.sleeper.requestedCount == 0)
      await fixture.activate()
      #expect(fixture.sync.cycles == 1)
    }
  }

  @Test func anEditSyncsHalfASecondLaterDuringAWait() async throws {
    try await withFixture { fixture in
      await fixture.activate()
      #expect(fixture.server.heldCount == 1)
      try fixture.household.add("Milk")
      #expect(await fixture.sleeper.requests(2) == [.zero, .milliseconds(500)])
      // The edit's cycle takes the wait's place, and pulls as well.
      #expect(fixture.server.heldCount == 0)
      #expect(fixture.sleeper.pendingCount == 1)
      fixture.sleeper.wake()
      await fixture.server.began(2)
      #expect(fixture.sync.cycles == 2)
    }
  }

  // The first write takes the place of the wait on the server, or of a longer backoff. Those that follow
  // before its cycle starts, such as guesses at several items' art, share that cycle rather than
  // postpone it.
  @Test(arguments: [SyncOutcome.synced, .failed])
  func steadyWritesShareACycle(after outcome: SyncOutcome) async throws {
    try await withFixture { fixture in
      fixture.sync.answer(outcome)
      await fixture.activate()
      let sleeps = fixture.sleeper.requestedCount + 1
      let milk = try fixture.household.added("Milk")
      #expect(await fixture.sleeper.requests(sleeps).last == .milliseconds(500))
      try fixture.household.guessArt("milk", for: milk)
      try fixture.household.add("Eggs")
      await until { fixture.model.pendingEdits == 2 }
      // The same sleep is still the only one.
      try #require(fixture.sleeper.requestedCount == sleeps)
      try #require(fixture.sleeper.pendingCount == 1)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(2)
      #expect(fixture.sync.cycles == 2)
    }
  }

  // Nobody waits for a guess, so it syncs as soon as an edit would, but never hurries a server that
  // can't be reached.
  @Test(arguments: [SyncOutcome.synced, .failed, .offline])
  func aGuessWaitsOutABackoff(after outcome: SyncOutcome) async throws {
    try await withFixture(milk: true) { fixture in
      fixture.sync.answer(outcome)
      await fixture.activate()
      let sleeps = fixture.sleeper.requestedCount
      try await fixture.guessArt()
      if outcome == .synced {
        #expect(await fixture.sleeper.requests(sleeps + 1).last == .milliseconds(500))
      } else {
        #expect(await fixture.sleeper.requests(sleeps) == [.zero, .seconds(3)])
        try #require(fixture.sleeper.requestedCount == sleeps)
      }
      // The guess goes with the cycle that comes next.
      #expect(fixture.sleeper.pendingCount == 1)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(2)
      #expect(fixture.sync.cycles == 2)
    }
  }

  @Test func aGuessWaitsForANetworkPath() async throws {
    try await withFixture(milk: true) { fixture in
      await fixture.activate()
      fixture.sync.answer(.offline)
      fixture.network.set(available: false)
      _ = await fixture.sleeper.requests(2)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(2)
      try await fixture.guessArt()
      try #require(fixture.sleeper.requestedCount == 2)
      fixture.network.set(available: true)
      #expect(await fixture.sleeper.requests(3).last == .zero)
    }
  }

  // The running cycle may have pushed already, so another carries the write: at once, but for a guess
  // after a failure, which the backoff's cycle carries.
  @Test(arguments: [SyncOutcome.synced, .failed], [true, false])
  func aWriteDuringACycleIsFollowedByAnother(outcome: SyncOutcome, guess: Bool) async throws {
    try await withFixture(milk: true) { fixture in
      let gate = Gate()
      fixture.sync.answer(outcome)
      fixture.sync.hold(at: gate)
      fixture.model.setActive(true)
      _ = await fixture.sleeper.requests(1)
      fixture.sleeper.wake()
      await gate.arrival()
      if guess {
        try await fixture.guessArt()
      } else {
        try fixture.household.add("Eggs")
        await until { fixture.model.pendingEdits == 2 }
      }
      gate.open()
      await fixture.model.runsEnded(1)
      #expect(fixture.sync.cycles == (guess && outcome == .failed ? 1 : 2))
    }
  }

  // The request a server holds ends as the person leaves the app, whether or not an edit waits, and
  // another follows the cycle that runs on returning.
  @Test(arguments: [true, false]) func leavingTheAppDropsTheWait(background: Bool) async throws {
    try await withFixture(milk: background) { fixture in
      await fixture.activate()
      if background {
        fixture.model.enterBackground()
        await fixture.model.backgroundPush()
      } else {
        fixture.model.setActive(false)
      }
      #expect(fixture.server.heldCount == 0)
      #expect(fixture.sleeper.pendingCount == 0)
      #expect(fixture.model.status == .current)
      #expect(fixture.server.count == 1)

      fixture.model.setActive(true)
      #expect(await fixture.sleeper.requests(2) == [.zero, .zero])
      fixture.sleeper.wake()
      await fixture.server.began(2)
      #expect(fixture.server.heldCount == 1)
    }
  }

  // A server that doesn't hold requests is polled every 3 seconds.
  @Test func anEarlyAnswerWaitsBeforeAskingAgain() async throws {
    try await withFixture { fixture in
      await fixture.activate()
      for count in 2...4 {
        fixture.server.answer(.unchangedEarly)
        #expect(await fixture.sleeper.requests(count).last == .seconds(3))
        #expect(fixture.server.count == count - 1)
        fixture.sleeper.wake()
        await fixture.server.began(count)
      }
      #expect(fixture.sync.cycles == 1)
      // An edit needn't wait for the poll.
      fixture.server.answer(.unchangedEarly)
      _ = await fixture.sleeper.requests(5)
      try fixture.household.add("Milk")
      #expect(await fixture.sleeper.requests(6).last == .milliseconds(500))
      #expect(fixture.sleeper.pendingCount == 1)
    }
  }

  // A wait that fails, as when a server restarts, isn't shown. A cycle tells whether the server can be
  // reached.
  @Test func aFailedWaitIsFollowedByACycle() async throws {
    try await withFixture { fixture in
      await fixture.activate()
      fixture.server.answer(.failed)
      #expect(await fixture.sleeper.requests(2) == [.zero, .seconds(3)])
      #expect(fixture.model.status == .current)
      #expect(fixture.model.notice == nil)
      fixture.sync.answer(.failed)
      fixture.sleeper.wake()
      #expect(await fixture.sleeper.requests(3).last == .seconds(3))
      #expect(fixture.sync.cycles == 2)
      #expect(fixture.model.status == .unreachable)
      #expect(fixture.server.count == 1)
    }
  }

  // A wait that ends just as something else asks for a cycle gives way to it. Were both to run one, the
  // model would hold two requests and know of only one, which leaving the app would then drop alone.
  @Test(arguments: [true, false])
  func aWaitThatEndsAsACycleIsAskedForGivesWay(poll: Bool) async throws {
    try await withFixture { fixture in
      await fixture.activate()
      if poll {
        fixture.server.answer(.failed)
      } else {
        try fixture.household.add("Milk")
      }
      _ = await fixture.sleeper.requests(2)
      fixture.sleeper.wake()
      // The wait has ended, but its task goes on only once this one gives up the main actor.
      fixture.model.setActive(true)
      #expect(await fixture.sleeper.requests(3).last == .zero)
      for _ in 0..<1_000 { await Task.yield() }
      #expect(fixture.sync.cycles == 1)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(2)
      #expect(fixture.sync.cycles == 2)
      await fixture.server.began(2)
      fixture.model.setActive(false)
      #expect(fixture.server.heldCount == 0)
    }
  }

  @Test func losingTheNetworkDuringAWaitShowsAtOnce() async throws {
    try await withFixture { fixture in
      await fixture.activate()
      fixture.sync.answer(.offline)
      fixture.network.set(available: false)
      #expect(await fixture.sleeper.requests(2) == [.zero, .zero])
      #expect(fixture.server.heldCount == 0)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(2)
      #expect(fixture.model.status == .offline)
      // It then waits for a network path.
      #expect(fixture.sleeper.pendingCount == 0)
      #expect(fixture.server.count == 1)
    }
  }

  @Test func failuresBackOffAndShowAsUnreachable() async throws {
    try await withFixture(milk: true) { fixture in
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
      await fixture.server.began(1)
      #expect(fixture.model.status == .current)
      #expect(fixture.model.notice == nil)
    }
  }

  @Test func aReturningNetworkPathSyncsAtOnce() async throws {
    try await withFixture(milk: true) { fixture in
      fixture.sync.answer(.offline)
      fixture.model.setActive(true)
      _ = await fixture.sleeper.requests(1)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(1)
      #expect(fixture.model.status == .offline)
      try fixture.household.add("Eggs")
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
      fixture.model.pushWhileInactive()
      await fixture.model.backgroundPush()
      #expect(fixture.sleeper.pendingCount == 0)
      #expect(fixture.sync.cycles == 1)
      #expect(fixture.activity.recorded.isEmpty)
    }
  }

  @Test func leavingPushesWaitingEditsInTheBackground() async throws {
    try await withFixture(milk: true) { fixture in
      #expect(fixture.model.pendingEdits == 1)
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      #expect(fixture.activity.recorded == ["Groceries sync"])
      #expect(fixture.sync.cycles == 1)
      #expect(fixture.sleeper.pendingCount == 0)
      #expect(fixture.photos.moves(.upload) == 0)
    }
  }

  // The other phone needs what no person made too, such as a store settled as the app leaves the screen,
  // though it counts among no waiting edits.
  @Test func leavingPushesWhatNoPersonMade() async throws {
    try await withFixture { fixture in
      let market = try fixture.household.addStore(StoreDraft(name: "Market", at: townMarket))
      try await fixture.emptyOutbox()
      await until { fixture.model.pendingEdits == 0 }
      let now = fixture.household.time.milliseconds
      try fixture.household.recordSighting(Stay(store: market, time: now))
      #expect(try fixture.household.outbox().pendingEdits == 0)
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      #expect(fixture.activity.recorded == ["Groceries sync"])
      #expect(fixture.sync.cycles == 1)
    }
  }

  // Seeing a write made just before leaving starts no cycle beside the push that carries it.
  @Test func aWriteJustBeforeLeavingGoesInOnePush() async throws {
    try await withFixture { fixture in
      try fixture.household.add("Milk")
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      await until { fixture.model.pendingEdits == 1 }
      #expect(fixture.sync.cycles == 1)
      // The next cycle asked for is the one for the app becoming active.
      fixture.model.setActive(true)
      #expect(await fixture.sleeper.requests(1) == [.zero])
    }
  }

  // Events alone, such as the one about leaving, wait for the next cycle.
  @Test func leavingWithNothingToPushAsksForNoTime() async throws {
    try await withFixture { fixture in
      fixture.household.events.record(.leave)
      _ = try fixture.household.recorded()
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      #expect(fixture.activity.recorded.isEmpty)
      #expect(fixture.sync.cycles == 0)
      #expect(fixture.events.cycles.isEmpty)
    }
  }

  // A photo that an edit waits for goes too, then the edit. Fetching photos can wait.
  @Test func leavingUploadsWaitingPhotosInTheBackground() async throws {
    try await withFixture(photo: try await preparedPhoto()) { fixture in
      #expect(fixture.model.pendingEdits == 2)
      fixture.photos.answer(.upload, .moved, .failed)
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      #expect(fixture.sync.cycles == 3)
      #expect(fixture.photos.moves(.upload) == 2)
      #expect(fixture.photos.moves(.download) == 0)
      #expect(fixture.sleeper.pendingCount == 0)
      #expect(fixture.photoSleeper.pendingCount == 0)
    }
  }

  // An edit through Siri goes in one push, whether the app has been on screen or not. Seeing the
  // edit afterward starts no cycle, which the app might be suspended during.
  @Test(arguments: [true, false]) func anEditWhileInactiveGoesInOnePush(started: Bool) async throws
  {
    try await withFixture(started: started) { fixture in
      try fixture.household.add("Milk")
      fixture.model.pushWhileInactive()
      await fixture.model.backgroundPush()
      await until { fixture.model.pendingEdits == 1 }
      #expect(fixture.activity.recorded == ["Groceries sync"])
      #expect(fixture.sync.cycles == 1)
      // The next cycle asked for is the one for the app becoming active.
      fixture.model.setActive(true)
      #expect(await fixture.sleeper.requests(1) == [.zero])
    }
  }

  // A photo that waited already goes along, even if the app hasn't been on screen.
  @Test func anEditWhileInactiveTakesWaitingPhotosAlong() async throws {
    let photo = try await preparedPhoto()
    try await withFixture(photo: photo, started: false) { fixture in
      fixture.photos.answer(.upload, .moved)
      try fixture.household.add("Eggs")
      fixture.model.pushWhileInactive()
      await fixture.model.backgroundPush()
      #expect(fixture.photos.moves(.upload) == 2)
      #expect(fixture.sync.cycles == 3)
    }
  }

  // While the app is active, an edit through Siri syncs like any other.
  @Test func anEditWhileActiveNeedsNoPush() async throws {
    try await withFixture { fixture in
      await fixture.activate()
      try fixture.household.add("Milk")
      fixture.model.pushWhileInactive()
      #expect(await fixture.sleeper.requests(2) == [.zero, .milliseconds(500)])
      #expect(fixture.activity.recorded.isEmpty)
      #expect(fixture.sync.cycles == 1)
    }
  }

  // The app comes back while the background push still uploads a photo, and syncs. Should the push then
  // fail, a cycle tells whether the server can be reached, rather than leave the notice to the next
  // change.
  @Test func aBackgroundPushThatFailsAfterReturningIsFollowedByACycle() async throws {
    try await withFixture(photo: try await preparedPhoto()) { fixture in
      let upload = Gate()
      fixture.photos.hold(.upload, at: upload)
      fixture.model.enterBackground()
      await fixture.photos.asked(.upload, 1)
      await fixture.activate()
      #expect(fixture.server.heldCount == 1)

      fixture.sync.answer(.failed)
      upload.open()
      await fixture.model.backgroundPush()
      #expect(fixture.model.status == .unreachable)
      try #require(fixture.server.heldCount == 0)
      #expect(await fixture.sleeper.requests(2) == [.zero, .zero])
      fixture.sync.answer(.synced)
      fixture.sleeper.wake()
      await fixture.server.began(2)
      #expect(fixture.model.status == .current)
    }
  }

  // Events go after a cycle that synced, one push after another, and none starts a cycle of its own or
  // counts among the edits that wait.
  @Test func eventsFollowACycleThatSyncedAndStartNone() async throws {
    try await withFixture { fixture in
      fixture.events.leaveSome(2)
      await fixture.activate()
      await end(of: fixture.model.events)
      #expect(fixture.events.cycles == [1, 1, 1])
      let sleeps = fixture.sleeper.requestedCount

      fixture.household.events.record(.launch)
      _ = try fixture.household.recorded()
      // An edit seen after the event shows that the model has had the chance to act on both.
      try fixture.household.add("Milk")
      await until { fixture.model.pendingEdits == 1 }
      #expect(await fixture.sleeper.requests(sleeps + 1).last == .milliseconds(500))
      #expect(fixture.sleeper.requestedCount == sleeps + 1)
      #expect(fixture.server.count == 1)

      // One that fails sends none.
      fixture.sync.answer(.failed)
      fixture.sleeper.wake()
      await fixture.model.runsEnded(2)
      #expect(fixture.model.events == nil)
      #expect(fixture.events.cycles == [1, 1, 1])
    }
  }

  @Test func eventsGoLastInTheBackground() async throws {
    try await withFixture(photo: try await preparedPhoto()) { fixture in
      fixture.photos.answer(.upload, .moved, .idle)
      fixture.model.enterBackground()
      await fixture.model.backgroundPush()
      #expect(fixture.sync.cycles == 3)
      #expect(fixture.events.cycles == [3])
    }
  }

  @Test func photosFollowACycleThatSyncs() async throws {
    try await withFixture { fixture in
      fixture.sync.answer(.failed)
      fixture.photos.answer(.upload, .moved)
      fixture.photos.answer(.download, .moved)
      await fixture.activate()
      #expect(fixture.photos.moves(.upload) == 0)
      #expect(fixture.photos.moves(.download) == 0)
      fixture.sync.answer(.synced)
      fixture.sleeper.wake()
      await fixture.photos.asked(.upload, 2)
      await fixture.photos.asked(.download, 2)
      // Each photo follows the last, and the upload's write goes at once.
      #expect(await fixture.sleeper.requests(3) == [.zero, .seconds(3), .zero])
      #expect(fixture.photoSleeper.pendingCount == 0)
    }
  }

  @Test func aPhotoThatFailsBacksOffWithoutSlowingRecords() async throws {
    try await withFixture(photo: try await preparedPhoto()) { fixture in
      fixture.photos.answer(.upload, .failed, .failed, .failed, .failed, .moved)
      await fixture.activate()
      #expect(await fixture.photoSleeper.requests(1) == [.seconds(3)])
      // Changes sync as they come, and start no upload meanwhile, but still fetch photos.
      for count in 2...4 {
        fixture.server.answer(.changed)
        await fixture.server.began(count)
      }
      #expect(fixture.sync.cycles == 4)
      #expect(fixture.photos.moves(.upload) == 1)
      await fixture.photos.asked(.download, 4)
      #expect(fixture.model.status == .current)
      #expect(
        fixture.model.notice
          == SyncNotice(
            title: "1 Photo Waiting to Upload",
            systemImage: "photo.badge.exclamationmark",
            detail: "Groceries keeps trying while other edits sync."
          )
      )
      for count in 2...4 {
        fixture.photoSleeper.wake()
        _ = await fixture.photoSleeper.requests(count)
      }
      #expect(
        await fixture.photoSleeper.requests(4) == [
          .seconds(3), .seconds(6), .seconds(12), .seconds(24),
        ]
      )
      #expect(fixture.sleeper.requestedCount == 1)
      fixture.photoSleeper.wake()
      #expect(await fixture.sleeper.requests(2).last == .zero)
      #expect(fixture.model.notice == nil)
    }
  }

  // A fetch that fails neither delays an upload nor says that one failed.
  @Test func aFailedFetchHoldsUpNoUpload() async throws {
    try await withFixture(photo: try await preparedPhoto()) { fixture in
      fixture.photos.answer(.download, .failed)
      await fixture.activate()
      #expect(await fixture.photoSleeper.requests(1) == [.seconds(3)])
      #expect(fixture.model.notice == nil)
      fixture.server.answer(.changed)
      await fixture.photos.asked(.upload, 2)
      #expect(fixture.photos.moves(.download) == 1)
      #expect(fixture.photoSleeper.pendingCount == 1)
    }
  }

  // A photo readied just as the last one finished has no change to start it.
  @Test func aQuietWaitStartsPhotos() async throws {
    try await withFixture { fixture in
      await fixture.activate()
      await fixture.photos.asked(.upload, 1)
      await fixture.photos.asked(.download, 1)
      fixture.server.answer(.unchanged)
      await fixture.photos.asked(.upload, 2)
      await fixture.photos.asked(.download, 2)
      #expect(fixture.sync.cycles == 1)
    }
  }

  // While records can't sync either, a photo's next try waits for a cycle that does.
  @Test func photosWaitForRecordsThatCannotSync() async throws {
    try await withFixture(photo: try await preparedPhoto()) { fixture in
      fixture.photos.answer(.upload, .failed)
      await fixture.activate()
      _ = await fixture.photoSleeper.requests(1)
      fixture.sync.answer(.failed)
      fixture.server.answer(.changed)
      await fixture.model.runsEnded(2)
      #expect(fixture.model.notice?.title == "Can't Reach the Server")
      _ = await fixture.sleeper.requests(2)
      fixture.photoSleeper.wake()
      fixture.sync.answer(.synced)
      fixture.sleeper.wake()
      await fixture.photos.asked(.upload, 2)
      #expect(fixture.sync.cycles == 3)
    }
  }

  // Coming back to the app, or into a network path, tries a waiting photo at once.
  @Test(arguments: [true, false])
  func aFreshStartDropsAPhotosBackoff(byPath: Bool) async throws {
    try await withFixture { fixture in
      fixture.photos.answer(.upload, .failed)
      fixture.photos.answer(.download, .failed)
      await fixture.activate()
      _ = await fixture.photoSleeper.requests(2)
      if byPath {
        await fixture.loseAndRegainNetwork()
      } else {
        fixture.model.setActive(false)
        #expect(fixture.photoSleeper.pendingCount == 0)
        fixture.model.setActive(true)
        #expect(await fixture.sleeper.requests(2) == [.zero, .zero])
      }
      #expect(fixture.photoSleeper.pendingCount == 0)
      fixture.sleeper.wake()
      await fixture.photos.asked(.upload, 2)
      await fixture.photos.asked(.download, 2)
    }
  }

  // A try under way at that moment used the connection the phone had before, so its failure doesn't
  // hold back the next one.
  @Test(arguments: [true, false])
  func aTryUnderWayAtAFreshStartIsRepeatedAtOnce(byPath: Bool) async throws {
    try await withFixture { fixture in
      let gate = Gate()
      fixture.photos.hold(.upload, at: gate)
      fixture.photos.answer(.upload, .failed, .failed)
      await fixture.activate()
      await gate.arrival()
      if byPath {
        await fixture.loseAndRegainNetwork()
      } else {
        fixture.model.setActive(false)
        fixture.model.setActive(true)
        _ = await fixture.sleeper.requests(2)
      }
      gate.open()
      // Only the second failure waits, and as long as two in a row do.
      #expect(await fixture.photoSleeper.requests(1) == [.seconds(6)])
      #expect(fixture.photos.moves(.upload) == 2)
    }
  }
}

struct SyncScheduleTests {
  @Test func waitsForChangesOnlyWhileActive() {
    var schedule = SyncSchedule(active: true)
    #expect(schedule.next(after: .synced) == .change)
    #expect(schedule.next(after: .noMember) == nil)
    schedule.active = false
    #expect(schedule.next(after: .synced) == nil)
  }

  @Test func failuresBackOffToAMinute() {
    var schedule = SyncSchedule(active: true)
    let waits = (0..<7).map { _ in schedule.next(after: .failed) }
    let expected = [3, 6, 12, 24, 48, 60, 60].map { SyncSchedule.Wait?.some(.delay(.seconds($0))) }
    #expect(waits == expected)
    #expect(schedule.next(after: .synced) == .change)
    #expect(schedule.next(after: .failed) == .delay(.seconds(3)))
  }

  @Test func offlineWaitsForANetworkPath() {
    var schedule = SyncSchedule(active: true, pathAvailable: false)
    #expect(schedule.next(after: .offline) == nil)
    #expect(schedule.failures == 0)
    // A path the requests can't use backs off like a failure.
    schedule.pathAvailable = true
    #expect(schedule.next(after: .offline) == .delay(.seconds(3)))
  }

  @Test func aRequiredUpdateStops() {
    var schedule = SyncSchedule(active: true)
    #expect(schedule.next(after: .updateRequired(minimumBuild: 12)) == nil)
    #expect(schedule.stopped)
  }
}
