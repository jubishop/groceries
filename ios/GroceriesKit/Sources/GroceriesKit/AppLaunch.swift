import AppSyncPhone
import Foundation
import GRDB
import Observation

// The app from the moment iOS launches it, which can be in the background before the phone's first
// unlock after a restart, when nothing can read the database. The app then opens its database once
// it can.
@MainActor
@Observable
public final class AppLaunch {
  public enum State {
    // The phone hasn't been unlocked since it restarted.
    case locked
    // The household on its local database, with its sync.
    case ready(AppModel, SyncModel)
    // Why the database didn't open.
    case failed(String)
  }

  public private(set) var state = State.locked
  private let onFailure: (any Error) -> Void
  private let openApp: () throws -> (AppModel, SyncModel)

  // Opens the app with `openApp`, which throws when the database doesn't open. `onFailure` gets why
  // it never will.
  public init(
    onFailure: @escaping (any Error) -> Void,
    openApp: @escaping () throws -> (AppModel, SyncModel)
  ) {
    self.onFailure = onFailure
    self.openApp = openApp
    open()
  }

  // Tries the database again, unless it has opened or failed. SQLite says that it isn't authorized to
  // read it before the first unlock, which the app waits for. Nobody can have the app in front of them
  // until then, so there it means that something else is wrong.
  public func open(inFront: Bool = false) {
    guard case .locked = state else { return }
    do {
      let (app, sync) = try openApp()
      state = .ready(app, sync)
    } catch DatabaseError.SQLITE_AUTH where !inFront {
      return
    } catch {
      onFailure(error)
      state = .failed(error.localizedDescription)
    }
  }
}
