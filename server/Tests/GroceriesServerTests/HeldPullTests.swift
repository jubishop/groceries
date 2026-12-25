import Foundation
import GroceriesSync
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import ServiceLifecycleTestKit
import Synchronization
import Testing

@testable import GroceriesServer

// Pulls that wait for a change. The clock moves only when a test moves it, so a pull that answers
// while it stands still didn't wait, and one that misses its change never answers.
@Suite(.timeLimit(.minutes(1)))
struct HeldPullTests {
  // A phone that has caught up, on a server whose daily sweep is the only other thing to sleep.
  private struct CaughtUp {
    let phone: Phone
    let clock: ManualClock
    let cursor: String

    init(_ client: any TestClientProtocol, _ server: TestServer) async throws {
      phone = Phone(client: client)
      clock = server.clock
      try await phone.register()
      cursor = try await phone.pull().decode(PullResponse.self).cursor
      await clock.waitForSleepers(1)
    }

    func pull(wait: String?) async throws -> TestResponse {
      try await phone.pull(after: cursor, ifNoneMatch: "\"\(cursor)\"", wait: wait)
    }

    // Has the server hold a pull, and returns it once its wait has begun.
    func held(wait: String = "25") async -> Task<TestResponse, any Error> {
      let pull = Task { try await pull(wait: wait) }
      await clock.waitForSleepers(2)
      return pull
    }
  }

  private func withCaughtUpPhone(
    _ body: @Sendable (CaughtUp, TestServer) async throws -> Void
  ) async throws {
    let server = try TestServer()
    try await server.run { client in try await body(try await CaughtUp(client, server), server) }
  }

  @Test func aQuietPullLastsItsWait() async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      let answered = Mutex(false)
      let pull = await caughtUp.held()
      let watch = Task {
        _ = try await pull.valueInTime
        answered.withLock { $0 = true }
      }
      caughtUp.clock.advance(by: .seconds(24))
      // Another request comes and goes meanwhile.
      #expect(try await caughtUp.pull(wait: nil).status == .notModified)
      #expect(!answered.withLock { $0 })
      caughtUp.clock.advance(by: .seconds(1))
      try await watch.valueInTime
      let response = try await pull.valueInTime
      #expect(response.status == .notModified)
      #expect(response.headers[.eTag] == "\"\(caughtUp.cursor)\"")
    }
  }

  @Test func aPushAnswersAHeldPullAtOnce() async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      let pull = await caughtUp.held()
      let phone = caughtUp.phone
      let store = Records.store(name: "Costco", clock: phone.clock(2_000))
      #expect(try await phone.push([store]).status == .ok)
      let response = try await pull.valueInTime
      #expect(response.status == .ok)
      let page = try response.decode(PullResponse.self)
      #expect(page.changes.map(\.id) == [store.id.uuidString])
      #expect(!page.more)
    }
  }

  // Another phone's registration is a change too.
  @Test func aRegistrationAnswersAHeldPull() async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      let pull = await caughtUp.held()
      try await Phone(client: caughtUp.phone.client).register(name: "Ben")
      #expect(
        try await pull.valueInTime.decode(PullResponse.self).changes.map(\.type) == ["member"]
      )
    }
  }

  @Test func aPushThatChangesNothingLeavesAPullHeld() async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      let pull = await caughtUp.held()
      try await caughtUp.phone.register()
      caughtUp.clock.advance(by: .seconds(25))
      #expect(try await pull.valueInTime.status == .notModified)
    }
  }

  @Test func aPullWithSomethingToSayAnswersAtOnce() async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      let phone = caughtUp.phone
      _ = try await phone.push([Records.store(name: "Costco", clock: phone.clock(2_000))])
      #expect(try await caughtUp.pull(wait: "25").status == .ok)
      #expect(try await phone.pull(wait: "25").status == .ok)
      #expect(try await phone.pull(after: "\(UUID()):0", wait: "25").status == .gone)
    }
  }

  // As from the builds that came before held pulls.
  @Test(arguments: [nil, "0"]) func aPullWithoutAWaitAnswersAtOnce(wait: String?) async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      let response = try await caughtUp.pull(wait: wait)
      #expect(response.status == .notModified)
    }
  }

  @Test func theServerLimitsTheWait() async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      let pull = await caughtUp.held(wait: "3600")
      caughtUp.clock.advance(by: .seconds(SyncLimits.pullWait))
      #expect(try await pull.valueInTime.status == .notModified)
      for wait in ["-1", "soon", ""] {
        let response = try await caughtUp.pull(wait: wait)
        #expect(response.status == .badRequest, "\(wait)")
        #expect(response.errorCode == .badRequest)
      }
    }
  }

  // The push commits after the pull has read `head`, and before it waits.
  @Test func aPushBetweenTheReadAndTheWaitIsNotMissed() async throws {
    let server = try TestServer()
    defer { server.remove() }
    let store = try await Store.open(path: server.databasePath)
    let routes = Self.routes(server, store)
    var heads: [Int] = []
    let response = try await routes.hold(for: .seconds(25)) {
      heads.append(try await store.read { try await $0.feed().head })
      if heads.count == 1 { try await store.write { try await $0.setHead(1) } }
      return Response(status: heads.last == 0 ? .notModified : .ok)
    }
    #expect(response.status == .ok)
    #expect(heads == [0, 1])
    try await store.close()
  }

  // A commit that leaves `head` where it was, as one of events does, has the pull read nothing again.
  @Test func aPushOfEventsWakesNoPull() async throws {
    let server = try TestServer()
    defer { server.remove() }
    let store = try await Store.open(path: server.databasePath)
    let routes = Self.routes(server, store)
    let event = Records.event(1, in: UUID(), by: UUID())
    let ending = Task {
      await server.clock.waitForSleepers(1)
      server.clock.advance(by: .seconds(25))
    }
    var pages = 0
    let response = try await routes.hold(for: .seconds(25)) {
      pages += 1
      try await store.write { try await $0.save(event, received: 1) }
      return Response(status: .notModified)
    }
    await ending.value
    #expect(response.status == .notModified)
    #expect(pages == 1)
    try await store.close()
  }

  private static func routes(_ server: TestServer, _ store: Store) -> SyncRoutes {
    SyncRoutes(
      store: store,
      photos: PhotoStore(directory: server.photosDirectory, clock: server.clock),
      clock: server.clock,
      reporter: server.configuration.reporter
    )
  }

  // Cancelling a request here cancels its work on the server too, wherever it has got to.
  @Test func aDroppedPullFailsNothing() async throws {
    try await withCaughtUpPhone { caughtUp, server throws in
      for turns in 0..<200 {
        let pull = Task { try await caughtUp.pull(wait: "25").status }
        for _ in 0..<turns { await Task.yield() }
        pull.cancel()
        _ = await pull.result
      }
      let phone = caughtUp.phone
      let store = Records.store(name: "Costco", clock: phone.clock(2_000))
      #expect(try await phone.push([store]).status == .ok)
      #expect(try await caughtUp.pull(wait: "25").status == .ok)
      await server.configuration.reporter.flush()
      let reports = await server.transport.received
      #expect(reports.isEmpty)
    }
  }

  @Test func shuttingDownAnswersAHeldPull() async throws {
    try await withCaughtUpPhone { caughtUp, _ in
      try await testGracefulShutdown { shutdown async throws in
        let pull = await caughtUp.held()
        shutdown.triggerGracefulShutdown()
        #expect(try await pull.valueInTime.status == .notModified)
        // One that arrives while the server shuts down isn't held either.
        #expect(try await caughtUp.pull(wait: "25").status == .notModified)
      }
    }
  }

  // The clock never moves, so only the shutdown can end the pulls: one whose phone still waits, and
  // one whose phone is gone.
  @Test func theServerStopsWhileItHoldsPulls() async throws {
    let server = try TestServer()
    try await server.runListening { client in
      let caughtUp = try await CaughtUp(client, server)
      let dropped = await caughtUp.held()
      dropped.cancel()
      await #expect(throws: (any Error).self) { try await dropped.value }
      _ = Task { try await caughtUp.pull(wait: "25") }
      await caughtUp.clock.waitForSleepers(3)
    }
    await server.configuration.reporter.flush()
    let reports = await server.transport.received
    #expect(reports.isEmpty)
  }
}

extension Task where Failure == any Error {
  // The task's value, for as long as the test's time limit allows. A pull that is never answered
  // would otherwise hold its test forever.
  fileprivate var valueInTime: Success {
    get async throws {
      try await withTaskCancellationHandler {
        try await value
      } onCancel: {
        cancel()
      }
    }
  }
}
