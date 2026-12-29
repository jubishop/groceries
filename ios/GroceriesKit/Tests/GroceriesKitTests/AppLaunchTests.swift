import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

// A launch before the phone's first unlock after a restart, when iOS can't read the database, and one
// whose database is damaged.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct AppLaunchTests {
  // Runs `body` with Alex's phone, which has restarted and not been unlocked since.
  private func withLockedPhone(
    _ body: @escaping @MainActor @Sendable (RestartedPhone) async throws -> Void
  ) async throws {
    try await withEngine { @MainActor household, engine, reporter throws in
      try raiseMainThread()
      let sync = SyncModel(store: household.store, engine: engine)
      defer { sync.stop() }
      try await body(RestartedPhone(app: appModel(household), sync: sync))
      await sync.backgroundPush()
      #expect(reporter.reported.isEmpty)
    }
  }

  @Test func theListOpensOnceThePhoneIsUnlocked() async throws {
    try await withLockedPhone { phone in
      let launch = phone.launch()
      #expect(launch.isLocked)
      launch.open()
      #expect(launch.isLocked)
      phone.database = .readable
      launch.open()
      #expect(launch.app === phone.app)
      #expect(phone.failures.isEmpty)
    }
  }

  // The app was suspended as the phone was unlocked, so nothing told it.
  @Test func theListOpensWhenThePersonOpensTheApp() async throws {
    try await withLockedPhone { phone in
      let launch = phone.launch()
      phone.database = .readable
      launch.open(inFront: true)
      #expect(launch.app === phone.app)
      #expect(phone.failures.isEmpty)
    }
  }

  // Siri says that the list didn't open while it can't, and a later request opens it by itself.
  @Test func siriAddsItemsOnceThePhoneIsUnlocked() async throws {
    try await withLockedPhone { phone in
      let launch = phone.launch()
      let actions = ShortcutActions(launch: launch)
      #expect(throws: ShortcutActions.Failure.unopened) { try actions.addItems(["Milk"]) }
      #expect(launch.isLocked)
      phone.database = .readable
      let result = try actions.addItems(["Eggs"])
      #expect(result.message == "Added Eggs.")
      #expect(try phone.app.household.contents().onList.map(\.name) == ["Eggs"])
      #expect(launch.app === phone.app)
      #expect(phone.failures.isEmpty)
    }
  }

  @Test func aDamagedDatabaseFailsTheLaunchAndIsReportedOnce() async throws {
    try await withLockedPhone { phone in
      phone.database = .damaged
      let launch = phone.launch()
      #expect(launch.hasFailed)
      launch.open()
      launch.open(inFront: true)
      #expect(throws: ShortcutActions.Failure.unopened) {
        try ShortcutActions(launch: launch).addItems(["Milk"])
      }
      #expect(launch.hasFailed)
      #expect(phone.failures.map(\.resultCode) == [.SQLITE_CORRUPT])
    }
  }

  // The phone is unlocked by the time that a person sees the app, so something else is wrong.
  @Test func aDatabaseThatStaysUnreadableFailsTheLaunchAndIsReported() async throws {
    try await withLockedPhone { phone in
      let launch = phone.launch()
      launch.open(inFront: true)
      #expect(launch.hasFailed)
      #expect(phone.failures.map(\.resultCode) == [.SQLITE_AUTH])
    }
  }
}

// A phone that iOS launches the app on, with the same model once the database opens.
@MainActor
private final class RestartedPhone {
  enum Database {
    // SQLite says so of a file that iOS keeps from the app until the first unlock.
    case locked
    case readable
    case damaged
  }

  let app: AppModel
  var database = Database.locked
  // What a failed launch reported.
  private(set) var failures: [DatabaseError] = []
  private let sync: SyncModel

  init(app: AppModel, sync: SyncModel) {
    self.app = app
    self.sync = sync
  }

  func launch() -> AppLaunch {
    AppLaunch(
      onFailure: { [self] error in
        guard let error = error as? DatabaseError else {
          Issue.record(error, "The launch failed for another reason")
          return
        }
        failures.append(error)
      },
      openApp: { [self] in
        switch database {
        case .locked: throw DatabaseError(resultCode: .SQLITE_AUTH)
        case .readable: return (app, sync)
        case .damaged: throw DatabaseError(resultCode: .SQLITE_CORRUPT)
        }
      }
    )
  }
}

extension AppLaunch {
  fileprivate var app: AppModel? {
    guard case .ready(let app, _) = state else { return nil }
    return app
  }

  fileprivate var isLocked: Bool {
    guard case .locked = state else { return false }
    return true
  }

  fileprivate var hasFailed: Bool {
    guard case .failed = state else { return false }
    return true
  }
}
