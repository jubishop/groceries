import Foundation
import GRDB
import GroceriesSync
import os

// What a sync cycle came to.
public enum SyncOutcome: Equatable, Sendable {
  // Every edit queued as the cycle began reached the server, but those that wait for a photo to upload,
  // and the phone holds the server's changes.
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

// What waiting on the server for a change came to.
public enum WaitOutcome: Equatable, Sendable {
  // The server has something for a cycle to act on, such as the other phone's change, or the phone lost
  // its network connection, which a cycle tells.
  case changed
  // Nothing changed for as long as the phone asked the server to wait.
  case unchanged
  // Nothing has changed, but the server answered well before the wait was over, as one that is shutting
  // down or from before it could wait does.
  case unchangedEarly
  // The server failed or timed out, or the phone dropped the request.
  case failed
}

// Which way a photo moves.
public enum PhotoDirection: Hashable, Sendable, CaseIterable {
  // To the server, from the phone that took or picked it.
  case upload
  // To the phone, which lacks a photo one of its items names.
  case download
}

// What moving one photo came to.
public enum PhotoOutcome: Equatable, Sendable {
  // The photo got through, so another may be waiting. After an upload, the write that waited for it
  // is ready to push.
  case moved
  // No photo is left to move that way for now.
  case idle
  // The photo didn't get through, and moves again on a later try. Whatever stops records too, such as
  // being offline or a required update, is for the next cycle to tell.
  case failed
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

// Where sync's problems go: to Sentry and the phone's log in the app.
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

// Moves records and photos between the phone's database and the server, as the sync design's phone
// engine describes. Each cycle registers the member if the server hasn't, pushes the phone's whole
// copy while reconciling, pushes the outbox oldest first, then pulls the server's changes. Cycles run
// one at a time. Between them, the phone waits on the server for a change. Photos move beside the
// cycles, one at a time each way, so one that is slow or stuck holds up no record, and no photo going
// the other way.
public actor SyncEngine {
  private let database: AppDatabase
  private let server: SyncServer
  private let transport: any HTTPTransport
  private let reporter: any SyncReporter
  // The time that tells how long the server held a request.
  private let now: @Sendable () -> ContinuousClock.Instant
  // Problems already reported, which this launch doesn't report again.
  private var reported: Set<SyncProblem> = []
  // How many pulled pages have brought changes.
  private var changes = 0
  // Photos the server didn't have or sent damaged, each with `changes` as the phone asked for it. They
  // wait for the next change it sends, or the next launch.
  private var unavailablePhotos: [String: Int] = [:]
  // Photos the server refused, which wait for the next launch.
  private var refusedPhotos: Set<String> = []
  // How many times this launch has tried each photo. The least tried goes first, so one that can't get
  // through holds up no other going the same way.
  private var photoTries: [String: Int] = [:]
  private var latestCycle: Task<SyncOutcome, Never>?
  // The photos on their way, at most one each way.
  private var transfers: [PhotoDirection: Task<PhotoOutcome, Never>] = [:]

  public init(
    database: AppDatabase,
    server: SyncServer,
    transport: any HTTPTransport,
    reporter: any SyncReporter = LoggingSyncReporter(),
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.database = database
    self.server = server
    self.transport = transport
    self.reporter = reporter
    self.now = now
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
    try await deleteUnusedPhotos()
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
      try await push(batch, rows: [], member: member)
      batch = try PushBatch(cursor: nil)
      _ = try batch.add(record)
    }
    if !batch.isEmpty { try await push(batch, rows: [], member: member) }
    try await updateProgress { $0.reconciling = false }
  }

  // Pushes the writes that wait as it begins, and those the server has the phone retry. Ones made
  // meanwhile go in the next cycle, so steady ones, such as guesses at several items' art, can't put
  // off the pull.
  private func pushOutbox(_ member: UUID) async throws {
    var newest = try await database.writer.read(Outbox.newest)
    while true {
      let next = try await database.writer.read { [newest] db in
        try Outbox.nextBatch(db, through: newest, cursor: try SyncProgress.fetch(db)?.cursor)
      }
      guard let (batch, rows) = next else { return }
      if let retry = try await push(batch, rows: rows, member: member) { newest = retry }
    }
  }

  // Pushes a batch, then in one transaction removes `rows`, the outbox rows it carried, and settles
  // the records the server rejected. Returns the newest outbox row when it holds any to retry.
  @discardableResult
  private func push(_ batch: PushBatch, rows: [Int64], member: UUID) async throws -> Int64? {
    let body = try SyncJSON.encode(batch.request)
    let (data, _) = try await send(
      server.request("POST", SyncAPI.Path.records, member: member, body: body)
    )
    let rejections = try decode(PushResponse.self, data, path: SyncAPI.Path.records).rejections
    let (lost, retry) = try await database.writer.write { db in
      try Outbox.remove(rows, in: db)
      let (lost, retried) = try Self.settle(rejections, of: batch, in: db)
      return (lost, retried ? try Outbox.newest(db) : nil)
    }
    for rejection in lost {
      report(.rejected(type: rejection.type, reason: rejection.reason.rawValue))
    }
    return retry
  }

  // Settles rejected records, and returns the rejections that cost an edit, to report, and whether any
  // record is to be retried. A record naming a photo the server lacks, as after a restore, goes back in
  // the outbox to retry: its photo waits to upload again when the phone holds it, and is left out
  // otherwise. For any other rejection, the server's copy replaces the phone's, or removes it when the
  // server has none.
  private static func settle(
    _ rejections: [Rejection],
    of batch: PushBatch,
    in db: Database
  ) throws -> (lost: [Rejection], retried: Bool) {
    guard !rejections.isEmpty else { return ([], false) }
    var state = try SyncState.fetch(db)
    var retried: [SyncRecord] = []
    var lost: [Rejection] = []
    for rejection in rejections {
      guard let type = RecordType(rawValue: rejection.type),
        let id = UUID(uuidString: rejection.id)
      else { continue }
      if rejection.reason == .photoMissing {
        guard var record = batch.record(type, id) else { continue }
        if try !HeldPhotos.uploadAgain(record.string(.photo), in: db) {
          record.fields[.photo] = nil
          lost.append(rejection)
        }
        if !record.fields.isEmpty { retried.append(record) }
        continue
      }
      lost.append(rejection)
      try RecordColumns.delete(type, id: id, in: db)
      guard let wire = rejection.current, let current = try SyncRecord(pulled: wire) else {
        continue
      }
      try RecordColumns.save(current, in: db)
      state?.latest.observe(current)
    }
    try state?.save(db)
    try Outbox.append(retried, in: db)
    return (lost, !retried.isEmpty)
  }

  // Asks the server to hold a pull until something changes, outside any cycle, so no edit waits behind
  // it. It takes nothing from the answer: a cycle pulls what is new. Cancelling the task that calls it
  // drops the request, which isn't a problem to report.
  public func waitForChange() async -> WaitOutcome {
    do {
      let found = try await database.writer.read { db in
        (try SyncState.fetch(db)?.memberID, try SyncProgress.fetch(db)?.cursor)
      }
      // The server answers at once unless the phone says what it holds.
      guard case (let member?, let cursor?) = found, FeedCursor(cursor) != nil else {
        return .failed
      }
      let start = now()
      let (_, response) = try await send(
        changesRequest(member, after: cursor, wait: SyncLimits.pullWait)
      )
      guard response.statusCode == 304 else { return .changed }
      return now() - start < .seconds(SyncLimits.pullWait) / 2 ? .unchangedEarly : .unchanged
    } catch let interruption as Interruption {
      switch interruption {
      case .failed: return .failed
      case .offline, .unregistered, .feedReset, .updateRequired: return .changed
      }
    } catch {
      if !Task.isCancelled { report(.failure(String(reflecting: type(of: error)))) }
      return .failed
    }
  }

  // A pull of the changes after the cursor. A phone that has caught up sends its cursor back as the
  // ETag, so an unchanged feed answers 304, at once or, given a wait in seconds, once that is over.
  private func changesRequest(_ member: UUID, after cursor: String?, wait: Int? = nil) -> URLRequest
  {
    var query: [URLQueryItem] = []
    if let cursor { query.append(URLQueryItem(name: SyncAPI.Path.after, value: cursor)) }
    if let wait { query.append(URLQueryItem(name: SyncAPI.Path.wait, value: String(wait))) }
    var request = server.request(
      "GET",
      SyncAPI.Path.changes,
      member: member,
      query: query,
      timeout: wait == nil ? SyncServer.timeout : SyncServer.heldTimeout
    )
    if let cursor, let position = FeedCursor(cursor) {
      request.setValue(position.entityTag, forHTTPHeaderField: "If-None-Match")
    }
    return request
  }

  // Pulls pages of changes after the cursor until the last, merging each page and its cursor in
  // one transaction.
  private func pull(_ member: UUID) async throws {
    while true {
      let cursor = try await database.writer.read { db in try SyncProgress.fetch(db)?.cursor }
      let (data, response) = try await send(changesRequest(member, after: cursor))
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
      if !records.isEmpty { changes += 1 }
      if !page.more { return }
    }
  }

  private func deleteUnusedPhotos() async throws {
    guard try await database.writer.read(HeldPhotos.hasUnused) else { return }
    try await database.writer.write(HeldPhotos.deleteUnused)
  }

  // Moves one photo, whatever cycle is running: uploads the first one waiting, or fetches one that a
  // live item names. A call made while a photo is on its way in that direction waits for that one. It
  // returns what that came to, unless it failed: that try began earlier, perhaps on a connection the
  // phone has since lost, so the call then makes one of its own.
  public func movePhoto(_ direction: PhotoDirection) async -> PhotoOutcome {
    while let transfer = transfers[direction] {
      let outcome = await transfer.value
      guard outcome == .failed else { return outcome }
    }
    let next = Task {
      defer { transfers[direction] = nil }
      return await moveNextPhoto(direction)
    }
    transfers[direction] = next
    return await next.value
  }

  private func moveNextPhoto(_ direction: PhotoDirection) async -> PhotoOutcome {
    do {
      let state = try await database.writer.read { db in try SyncState.fetch(db) }
      guard let member = state?.memberID else { return .idle }
      switch direction {
      case .upload:
        let waiting = try await database.writer.read(HeldPhotos.waiting)
        for address in leastTried(waiting) where !refusedPhotos.contains(address) {
          if try await upload(address, member: member) { return .moved }
        }
      case .download:
        let missing = try await database.writer.read(HeldPhotos.missing)
        for address in leastTried(missing) where unavailablePhotos[address] != changes {
          if try await fetch(address, member: member) { return .moved }
        }
      }
      return .idle
    } catch is Interruption {
      return .failed
    } catch {
      report(.failure(String(reflecting: type(of: error))))
      return .failed
    }
  }

  // Keeps the order of photos tried as often.
  private func leastTried(_ addresses: [String]) -> [String] {
    addresses.sorted { photoTries[$0, default: 0] < photoTries[$1, default: 0] }
  }

  // Uploads a photo, which readies the writes that wait for it, and returns whether the server took
  // it. The phone makes only photos the server takes, so should it refuse one, trying again soon
  // wouldn't help: the phone reports it, keeps showing it, and leaves it and those writes waiting.
  private func upload(_ address: String, member: UUID) async throws -> Bool {
    let jpeg = try await database.writer.read { db in try HeldPhotos.jpeg(address, in: db) }
    guard let jpeg else { return false }
    photoTries[address, default: 0] += 1
    let request = server.request(
      "PUT",
      SyncAPI.Path.photo(address),
      member: member,
      body: jpeg,
      contentType: "image/jpeg",
      timeout: SyncServer.photoTimeout
    )
    let (data, response) = try await send(request, allowing: [400, 413])
    guard response.statusCode < 400 else {
      refusedPhotos.insert(address)
      reportRefusal(response, data)
      return false
    }
    try await database.writer.write { db in try HeldPhotos.markUploaded(address, in: db) }
    return true
  }

  // Fetches a photo the phone lacks, and returns whether the server had it.
  private func fetch(_ address: String, member: UUID) async throws -> Bool {
    let asked = changes
    photoTries[address, default: 0] += 1
    let request = server.request(
      "GET",
      SyncAPI.Path.photo(address),
      member: member,
      timeout: SyncServer.photoTimeout
    )
    let (jpeg, response) = try await send(request, allowing: [404])
    if response.statusCode == 404 {
      unavailablePhotos[address] = asked
      return false
    }
    guard PhotoAddress.of(jpeg) == address else {
      unavailablePhotos[address] = asked
      report(.unreadable(path: SyncAPI.Path.photos))
      return false
    }
    try await database.writer.write { db in
      try HeldPhotos.save(downloaded: jpeg, address: address, in: db)
    }
    return true
  }

  // Sends a request, turning a failure to reach the server and every status but success, 304, and
  // those in `allowed` into an interruption.
  private func send(
    _ request: URLRequest,
    allowing allowed: Set<Int> = []
  ) async throws -> (Data, HTTPURLResponse) {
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
    case let status where allowed.contains(status):
      return (data, response)
    case 403 where Self.errorBody(data)?.code == .memberNotRegistered:
      throw Interruption.unregistered
    case 410:
      throw Interruption.feedReset
    case 426:
      throw Interruption.updateRequired(minimumBuild: Self.errorBody(data)?.minimumBuild)
    case 400..<500:
      reportRefusal(response, data)
      throw Interruption.failed
    default:
      throw Interruption.failed
    }
  }

  private func reportRefusal(_ response: HTTPURLResponse, _ data: Data) {
    report(.refused(status: response.statusCode, code: Self.errorBody(data)?.code.rawValue))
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
