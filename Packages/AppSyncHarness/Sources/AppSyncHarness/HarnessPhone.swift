import AppSync
import AppSyncPhone
import Foundation
import Synchronization

// One of the app's phones in the harness, on a database of its own, which its test target makes
// from the app's own parts, with a link in place of the network.
public protocol HarnessPhone: Sendable {
  var store: PhoneStore { get }
  // The engine, which sends its requests through `link` to `SyncServer.harness`.
  var engine: SyncEngine { get }
  var link: ServerLink { get }
  // The build of the app that the phone runs.
  var client: ClientHeader { get }
}

extension HarnessPhone {
  // Runs a cycle, then uploads photos until none is left or one fails, with another cycle after
  // each, then fetches photos the same way. Returns what the last cycle came to.
  public func sync() async -> SyncOutcome {
    var outcome = await engine.sync()
    while outcome == .synced, await engine.movePhoto(.upload) == .moved {
      outcome = await engine.sync()
    }
    while outcome == .synced, await engine.movePhoto(.download) == .moved {}
    return outcome
  }

  // The phone's own ID, which its clocks carry, or nil before anyone chooses who uses it.
  public func id() throws -> UUID? {
    try store.read(SyncState.fetch)?.phoneID
  }

  public func record(_ type: RecordType, _ id: UUID) throws -> SyncRecord? {
    try store.read { db in try RecordColumns.fetch(type, id: id, in: db) }
  }

  // Every record the phone holds, by type and ID.
  public func records() throws -> [SyncRecord] {
    try store.read { db in
      try store.definition.typesInFeeds.flatMap { type in try RecordColumns.fetchAll(type, in: db) }
    }
    .sorted(by: byKey)
  }

  // What waits for a push.
  public func outbox() throws -> Outbox.Summary {
    try store.read(Outbox.summary)
  }

  // Every photo the phone holds, by its address.
  public func photos() throws -> Set<String> {
    try store.read(HeldPhotos.addresses)
  }
}

extension SyncServer {
  static let harnessAppKey = "harness-app-key"

  // The harness's server, for a phone's engine.
  public static func harness(_ definition: SyncDefinition, client: ClientHeader) -> SyncServer {
    guard let url = URL(string: "https://\(definition.identifier).test") else {
      preconditionFailure("\(definition.identifier) names no host")
    }
    return SyncServer(definition, url: url, appKey: harnessAppKey, client: client)
  }
}

// Keeps sync's problems for a test to look at.
public final class RecordingReporter: SyncReporter {
  private let problems = Mutex<[SyncProblem]>([])

  public init() {}

  public var reported: [SyncProblem] { problems.withLock { $0 } }

  public func report(_ problem: SyncProblem) {
    problems.withLock { $0.append(problem) }
  }
}

func byKey(_ lhs: SyncRecord, _ rhs: SyncRecord) -> Bool {
  (lhs.type.rawValue, lhs.id.uuidString) < (rhs.type.rawValue, rhs.id.uuidString)
}
