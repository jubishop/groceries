import Foundation
import GRDB
import GroceriesSync
import os

// What a sync cycle came to.
public enum SyncOutcome: Equatable, Sendable {
  // Every queued edit reached the server, and the phone holds the server's changes.
  case synced
  // No name has been entered on this phone, so it has no member to sync.
  case unnamed
  // The phone has no network connection.
  case offline
  // The server failed, timed out, or refused a request, or sent what the phone couldn't read.
  case failed
  // The server no longer serves this build.
  case updateRequired(minimumBuild: Int?)
}

// A problem sync reports, which never carries list content.
public enum SyncProblem: Hashable, Sendable {
  // The server rejected a pushed record, named by its type and the reason.
  case rejected(type: String, reason: String)
  // The server refused a request with a 4xx status, such as a wrong app key.
  case refused(status: Int, code: String?)
  // A response the phone couldn't read, from the request to `path`.
  case unreadable(path: String)
  // The phone failed on its own, as its database might, named by the error's type.
  case failure(String)
}

// Where sync's problems go. The app logs them until it reports to Sentry.
public protocol SyncReporter: Sendable {
  func report(_ problem: SyncProblem)
}

public struct LoggingSyncReporter: SyncReporter {
  private let logger = Logger(subsystem: "com.artisanalsoftware.Groceries", category: "sync")

  public init() {}

  public func report(_ problem: SyncProblem) {
    logger.error("Sync problem: \(String(describing: problem), privacy: .public)")
  }
}

// Moves records between the phone's database and the server. Each cycle registers the member if
// the server hasn't, pushes the phone's whole copy while reconciling, pushes the outbox oldest
// first, then pulls the server's changes, as the sync design's phone engine describes. Cycles run
// one at a time.
public actor SyncEngine {
  private let database: AppDatabase
  private let server: SyncServer
  private let transport: any HTTPTransport
  private let reporter: any SyncReporter
  // Problems already reported, which this launch doesn't report again.
  private var reported: Set<SyncProblem> = []
  private var latestCycle: Task<SyncOutcome, Never>?

  public init(
    database: AppDatabase,
    server: SyncServer,
    transport: any HTTPTransport,
    reporter: any SyncReporter = LoggingSyncReporter()
  ) {
    self.database = database
    self.server = server
    self.transport = transport
    self.reporter = reporter
  }

  // Runs a cycle once any cycle already running ends, and returns what it came to.
  public func sync() async -> SyncOutcome {
    let previous = latestCycle
    let cycle = Task {
      _ = await previous?.value
      return await run()
    }
    latestCycle = cycle
    return await cycle.value
  }

  private func run() async -> SyncOutcome {
    // A 403 sends the cycle back to register, and a 410 back to reconcile. A cycle needs at most
    // one of each.
    for _ in 0..<3 {
      do {
        return try await cycle()
      } catch let interruption as Interruption {
        do {
          switch interruption {
          case .unregistered:
            try await updateProgress { $0.registered = false }
          case .feedReset:
            // The server's feed restarted, as after restoring a backup, so the phone pushes every
            // record it holds before its outbox, then pulls from the beginning.
            try await updateProgress { progress in
              progress.cursor = nil
              progress.reconciling = true
            }
          case .offline, .failed, .updateRequired:
            return interruption.outcome
          }
        } catch {
          return fail(error)
        }
      } catch {
        return fail(error)
      }
    }
    return .failed
  }

  private func cycle() async throws -> SyncOutcome {
    let found = try await database.writer.read { db -> (UUID, SyncProgress)? in
      guard let state = try SyncState.fetch(db), let progress = try SyncProgress.fetch(db) else {
        return nil
      }
      return (state.memberID, progress)
    }
    guard let (member, progress) = found else { return .unnamed }
    if !progress.registered { try await register(member) }
    if progress.reconciling { try await pushEverything(member) }
    try await pushOutbox(member)
    try await pull(member)
    return .synced
  }

  // Registers the member with its record, which holds its name, before any other request.
  private func register(_ member: UUID) async throws {
    let record = try await database.writer.read { db in
      try RecordColumns.fetch(.member, id: member, in: db)
    }
    guard let record else { throw Failure.memberMissing }
    let body = try SyncJSON.encode(RegistrationRequest(fields: WireRecord(record).fields))
    _ = try await send(
      server.request("PUT", SyncAPI.Path.member(member), member: member, body: body)
    )
    try await updateProgress { $0.registered = true }
  }

  // Reconciling: pushes every record the phone holds, whole and without a cursor, and clears the
  // mark once every batch is through. An interrupted reconcile starts over at the next cycle.
  private func pushEverything(_ member: UUID) async throws {
    let records = try await database.writer.read { db in
      try RecordType.allCases.flatMap { type in try RecordColumns.fetchAll(type, in: db) }
    }
    var batch = try PushBatch(cursor: nil)
    for record in records {
      if try batch.add(record) { continue }
      // The batch is full, so it goes, and the record starts the next.
      try await push(batch, through: nil, member: member)
      batch = try PushBatch(cursor: nil)
      _ = try batch.add(record)
    }
    if !batch.isEmpty { try await push(batch, through: nil, member: member) }
    try await updateProgress { $0.reconciling = false }
  }

  private func pushOutbox(_ member: UUID) async throws {
    while true {
      let next = try await database.writer.read { db in
        try Outbox.nextBatch(db, cursor: try SyncProgress.fetch(db)?.cursor)
      }
      guard let (batch, through) = next else { return }
      try await push(batch, through: through, member: member)
    }
  }

  // Pushes a batch, then in one transaction removes the outbox rows it carried, through `through`,
  // and settles the records the server rejected.
  private func push(_ batch: PushBatch, through: Int64?, member: UUID) async throws {
    let body = try SyncJSON.encode(batch.request)
    let (data, _) = try await send(
      server.request("POST", SyncAPI.Path.records, member: member, body: body)
    )
    let rejections = try decode(PushResponse.self, data, path: SyncAPI.Path.records).rejections
    try await database.writer.write { db in
      if let through { try Outbox.remove(through: through, in: db) }
      try Self.settle(rejections, of: batch, in: db)
    }
    for rejection in rejections {
      report(.rejected(type: rejection.type, reason: rejection.reason.rawValue))
    }
  }

  // A record naming a photo the server lacks goes back in the outbox without the photo, since this
  // build keeps no photo to upload. For any other rejection, the server's copy replaces the phone's,
  // or removes it when the server has none.
  private static func settle(
    _ rejections: [Rejection],
    of batch: PushBatch,
    in db: Database
  ) throws {
    guard !rejections.isEmpty else { return }
    var state = try SyncState.fetch(db)
    for rejection in rejections {
      guard let type = RecordType(rawValue: rejection.type),
        let id = UUID(uuidString: rejection.id)
      else { continue }
      if rejection.reason == .photoMissing {
        guard var record = batch.record(type, id) else { continue }
        record.fields[.photo] = nil
        if !record.fields.isEmpty { try Outbox.append([record], in: db) }
        continue
      }
      try RecordColumns.delete(type, id: id, in: db)
      guard let wire = rejection.current, let current = try SyncRecord(pulled: wire) else {
        continue
      }
      try RecordColumns.save(current, in: db)
      state?.latest.observe(current)
    }
    try state?.save(db)
  }

  // Pulls pages of changes after the cursor until the last, merging each page and its cursor in
  // one transaction. A phone that has caught up sends its cursor back as the ETag, so an unchanged
  // feed answers 304.
  private func pull(_ member: UUID) async throws {
    while true {
      let cursor = try await database.writer.read { db in try SyncProgress.fetch(db)?.cursor }
      var query: [URLQueryItem] = []
      if let cursor { query = [URLQueryItem(name: SyncAPI.Path.after, value: cursor)] }
      var request = server.request("GET", SyncAPI.Path.changes, member: member, query: query)
      if let cursor, let position = FeedCursor(cursor) {
        request.setValue(position.entityTag, forHTTPHeaderField: "If-None-Match")
      }
      let (data, response) = try await send(request)
      if response.statusCode == 304 { return }
      let page = try decode(PullResponse.self, data, path: SyncAPI.Path.changes)
      var records: [SyncRecord] = []
      do {
        for wire in page.changes {
          // A type this build doesn't know is left out.
          if let record = try SyncRecord(pulled: wire) { records.append(record) }
        }
      } catch {
        report(.unreadable(path: SyncAPI.Path.changes))
        throw Interruption.failed
      }
      let next = page.cursor
      try await database.writer.write { [records] db in
        var state = try SyncState.fetch(db)
        for record in records {
          try RecordColumns.merge(record, in: db)
          state?.latest.observe(record)
        }
        try state?.save(db)
        guard var progress = try SyncProgress.fetch(db) else { return }
        progress.cursor = next
        try progress.save(db)
      }
      if !page.more { return }
    }
  }

  // Sends a request, turning a failure to reach the server and every status but success and 304
  // into an interruption.
  private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await transport.send(request)
    } catch let error as URLError {
      throw Self.offline.contains(error.code) ? Interruption.offline : Interruption.failed
    }
    switch response.statusCode {
    case 200..<300, 304:
      return (data, response)
    case 403 where Self.errorBody(data)?.code == .memberNotRegistered:
      throw Interruption.unregistered
    case 410:
      throw Interruption.feedReset
    case 426:
      throw Interruption.updateRequired(minimumBuild: Self.errorBody(data)?.minimumBuild)
    case 400..<500:
      report(.refused(status: response.statusCode, code: Self.errorBody(data)?.code.rawValue))
      throw Interruption.failed
    default:
      throw Interruption.failed
    }
  }

  // URLSession's errors for a phone with no network connection. Any other, such as a timeout or a
  // server that can't be reached, counts as a failure, which backs off.
  private static let offline: Set<URLError.Code> = [
    .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
  ]

  private static func errorBody(_ data: Data) -> ErrorResponse? {
    do {
      return try SyncJSON.decode(ErrorResponse.self, from: data)
    } catch {
      // A body that isn't the server's, such as a proxy's error page, names no code.
      return nil
    }
  }

  private func decode<Value: Decodable>(
    _ type: Value.Type,
    _ data: Data,
    path: String
  ) throws -> Value {
    do {
      return try SyncJSON.decode(type, from: data)
    } catch {
      report(.unreadable(path: path))
      throw Interruption.failed
    }
  }

  private func updateProgress(
    _ change: @escaping @Sendable (inout SyncProgress) -> Void
  ) async throws {
    try await database.writer.write { db in
      guard var progress = try SyncProgress.fetch(db) else { return }
      change(&progress)
      try progress.save(db)
    }
  }

  private func fail(_ error: any Error) -> SyncOutcome {
    report(.failure(String(reflecting: type(of: error))))
    return .failed
  }

  // Reports each problem once per launch, so a failure that repeats each cycle is reported once.
  private func report(_ problem: SyncProblem) {
    guard reported.insert(problem).inserted else { return }
    reporter.report(problem)
  }

  private enum Interruption: Error {
    case offline
    case failed
    case unregistered
    case feedReset
    case updateRequired(minimumBuild: Int?)

    var outcome: SyncOutcome {
      switch self {
      case .offline: .offline
      case .failed, .unregistered, .feedReset: .failed
      case .updateRequired(let minimumBuild): .updateRequired(minimumBuild: minimumBuild)
      }
    }
  }

  private enum Failure: Error {
    // The phone has sync state but no member record, which naming writes together.
    case memberMissing
  }
}
