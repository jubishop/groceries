import AppSync
import Foundation
import GRDB
import os

// What a sync cycle came to.
public enum SyncOutcome: Equatable, Sendable {
  // Every edit queued as the cycle began reached the server, but those that wait for a photo to
  // upload and any erasure that the server is too old to take, and the phone holds the server's
  // changes.
  case synced
  // Nobody has chosen who uses this phone, so it has no member to sync.
  case noMember
  // The phone has no network connection.
  case offline
  // The server failed, timed out, or refused a request, or sent what the phone couldn't read.
  case failed
  // The server no longer serves this build.
  case updateRequired(minimumBuild: Int?)
}

// What a sync cycle runs for, which its report names.
public enum SyncCause: String, Sendable {
  // The app came to the front, or launched there, or a person chose who uses the phone.
  case opened
  // A person's edit.
  case edit
  // A write that no person made, such as a guess the app filled in.
  case guess
  // The server said that something changed, or a poll of one that couldn't hold the request was
  // due.
  case change
  // The network came back, or went.
  case network
  // A photo got through, so the write that waited for it is ready.
  case photo
  // The wait after a failure ended.
  case retry
  // The app left the front with writes waiting, or made an edit while it wasn't there.
  case background
}

// What waiting on the server for a change came to.
public enum WaitOutcome: Equatable, Sendable {
  // The server has something for a cycle to act on, such as the other phone's change, or the phone
  // lost its network connection, which a cycle tells.
  case changed
  // Nothing changed for as long as the phone asked the server to wait.
  case unchanged
  // Nothing has changed, but the server answered well before the wait was over, as one that is
  // shutting down or from before it could wait does.
  case unchangedEarly
  // The server failed or timed out, or the phone dropped the request.
  case failed
}

// Which way a photo moves.
public enum PhotoDirection: String, Sendable, CaseIterable {
  // To the server, from the phone that took or picked it.
  case upload
  // To the phone, which lacks a photo one of its records names.
  case download
}

// What moving one photo came to.
public enum PhotoOutcome: Equatable, Sendable {
  // The photo got through, so another may be waiting. After an upload, the write that waited for it
  // is ready to push.
  case moved
  // No photo is left to move that way for now.
  case idle
  // The photo didn't get through, and moves again on a later try. Whatever stops records too, such
  // as being offline or a required update, is for the next cycle to tell.
  case failed
}

// A problem sync reports, which never carries anything of the records.
public enum SyncProblem: Hashable, Sendable {
  // The server rejected a pushed record, named by its type and the reason.
  case rejected(type: String, reason: String)
  // The server refused a request with a 4xx status, such as a wrong app key.
  case refused(status: Int, code: String?)
  // A response the phone couldn't read, from the request to `path`.
  case unreadable(path: String)
  // The phone failed on its own, as its database might, by the error's `reportedName`.
  case failure(String)
}

// Where sync's problems go, such as to Sentry and the phone's log.
public protocol SyncReporter: Sendable {
  func report(_ problem: SyncProblem)
}

public struct LoggingSyncReporter: SyncReporter {
  private let logger: Logger

  // `subsystem` is the app's name in the log, by custom its bundle ID.
  public init(subsystem: String) {
    logger = Logger(subsystem: subsystem, category: "sync")
  }

  public func report(_ problem: SyncProblem) {
    logger.error("Sync problem: \(String(describing: problem), privacy: .public)")
  }
}

// Moves records and photos between the phone's database and the server. Each cycle pushes the
// phone's whole copy while reconciling, pushes the outbox oldest first, then pulls the server's
// changes. Cycles run one at a time. Between them, the phone waits on the server for a change.
// Photos move beside the cycles, one at a time each way, so one that is slow or stuck holds up no
// record, and no photo going the other way.
public actor SyncEngine {
  private let store: PhoneStore
  private let server: SyncServer
  private let transport: any HTTPTransport
  private let reporter: any SyncReporter
  private let observer: (any SyncObserver)?
  private let apart: (any ApartQueue)?
  // The time that tells how long the server held a request.
  private let now: @Sendable () -> ContinuousClock.Instant
  // Problems already reported, which this launch doesn't report again.
  private var reported: Set<SyncProblem> = []
  // How many pulled pages have brought changes.
  private var changes = 0
  // Whether the phone is pulling everything, from the beginning, until the last page of it.
  private var pullsEverything = false
  // Photos the server didn't have or sent damaged, each with `changes` as the phone asked for it.
  // They wait for the next change it sends, or the next launch.
  private var unavailablePhotos: [String: Int] = [:]
  // Photos the server refused, which wait for the next launch.
  private var refusedPhotos: Set<String> = []
  // How many times this launch has tried each photo. The least tried goes first, so one that can't
  // get through holds up no other going the same way.
  private var photoTries: [String: Int] = [:]
  private var latestCycle: Task<SyncOutcome, Never>?
  // What the cycle that is running has moved.
  private var traffic = Traffic()
  // The photos on their way, at most one each way.
  private var transfers: [PhotoDirection: Task<PhotoOutcome, Never>] = [:]

  public init(
    store: PhoneStore,
    server: SyncServer,
    transport: any HTTPTransport = URLSessionTransport(),
    reporter: any SyncReporter,
    observer: (any SyncObserver)? = nil,
    apart: (any ApartQueue)? = nil,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.store = store
    self.server = server
    self.transport = transport
    self.reporter = reporter
    self.observer = observer
    self.apart = apart
    self.now = now
  }

  // Runs a cycle once any cycle already running ends, and returns what it came to.
  public func sync(for cause: SyncCause = .opened) async -> SyncOutcome {
    let previous = latestCycle
    let cycle = Task {
      _ = await previous?.value
      return await recorded(for: cause)
    }
    latestCycle = cycle
    return await cycle.value
  }

  // Changes who uses the phone to someone who may read another feed. It syncs first, and throws
  // `PhoneStore.Failure.unsynced`, changing nothing, unless that gets through and leaves nothing to
  // send. `beforehand` then runs as the person before, for what the app still has to do as them,
  // such as having the server drop a push token, and changes nothing either if it throws. An edit
  // made meanwhile stops the change too.
  public func change(
    to member: UUID,
    beforehand: @Sendable () async throws -> Void = {}
  ) async throws {
    let current = try await person()
    guard await sync() == .synced,
      try await store.writer.read({ [store] db in try store.hasSentEverything(db) })
    else { throw PhoneStore.Failure.unsynced }
    try await beforehand()
    try await store.writer.write { [store] db in
      try store.choose(member, synced: current, in: db)
    }
  }

  // Runs a cycle and reports it.
  private func recorded(for cause: SyncCause) async -> SyncOutcome {
    traffic = Traffic()
    let start = now()
    let (outcome, failure) = await run()
    observer?
      .cycleEnded(
        CycleReport(
          cause: cause,
          took: now() - start,
          pushed: traffic.pushed,
          pulled: traffic.pulled,
          edits: traffic.edits,
          news: traffic.news,
          failure: failure
        )
      )
    return outcome
  }

  // What a cycle came to, and what stopped it.
  private func run() async -> (SyncOutcome, failure: String?) {
    // A 410 sends the cycle back to reconcile, which it needs at most once.
    var resets = 0
    while resets < 2 {
      do {
        guard let member = try await person() else { return (.noMember, nil) }
        do {
          try await cycle(as: member)
          return (.synced, nil)
        } catch Interruption.feedReset {
          // The server's feed restarted, as after restoring a backup, so the phone pushes every
          // record it holds before its outbox, then pulls from the beginning.
          resets += 1
          try await updateProgress(for: member) { progress in
            progress.cursor = nil
            progress.reconciling = true
          }
        }
      } catch Interruption.personChanged {
        // Someone else uses the phone now, so the cycle starts over as theirs.
        continue
      } catch let interruption as Interruption {
        return (interruption.outcome, interruption.failure)
      } catch {
        return fail(error)
      }
    }
    // The server kept sending the cycle back.
    return (.failed, "unsettled")
  }

  // Who uses the phone, or nil before anyone chooses.
  private func person() async throws -> UUID? {
    try await store.writer.read { [store] db in try store.member(db) }
  }

  private func cycle(as member: UUID) async throws {
    let progress = try await store.writer.read { db in try SyncProgress.fetch(db) }
    if progress?.reconciling == true { try await pushEverything(member) }
    try await pushOutbox(member)
    try await pull(member)
    try await deleteUnusedPhotos()
  }

  // Reconciling: pushes every record the phone holds, whole and without a cursor. The pull that
  // follows clears the mark, and a cycle interrupted before then starts the reconcile over.
  private func pushEverything(_ member: UUID) async throws {
    let records = try await store.writer.read { [store] db in
      try Self.checkPerson(member, still: store, in: db)
      return try store.definition.typesInFeeds.flatMap { type in
        try RecordColumns.fetchAll(type, in: db)
      }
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
  }

  // Pushes the writes that wait as it begins, and those the server has the phone retry. Ones made
  // meanwhile go in the next cycle, so steady ones, such as guesses the app fills in one after
  // another, can't put off the pull. Each batch is read only while `member` still uses the phone.
  // So an edit goes as whoever made it, unless the phone changed since to someone who reads the
  // same feed, who sends what still waits.
  private func pushOutbox(_ member: UUID) async throws {
    var newest = try await store.writer.read(Outbox.newest)
    // The erasures sent, which each cycle sends once, since the server may not take them. Those that
    // it is to get again after a write come back in new rows.
    var sent: Set<Int64> = []
    while true {
      let next = try await store.writer.read { [store, newest, sent] db in
        try Self.checkPerson(member, still: store, in: db)
        return try Outbox.nextBatch(
          db,
          in: store.definition,
          through: newest,
          passing: sent,
          cursor: try SyncProgress.fetch(db)?.cursor
        )
      }
      guard let next else { return }
      sent.formUnion(next.erasures)
      let retry = try await push(
        next.push,
        rows: next.rows,
        erasures: next.erasures,
        member: member
      )
      if let retry { newest = retry }
      let at = store.time.milliseconds
      if observer != nil { traffic.edits += next.edits.map { .init(record: $0, at: at) } }
    }
  }

  // Pushes a batch, then in one transaction removes `rows`, the outbox rows of the writes it carried,
  // and settles `erasures`, those of the units it erased, and the records the server rejected.
  // Returns the newest outbox row when it holds any to retry.
  //
  // Without a cursor, the phone can't tell which feed took the batch. Were the server restored
  // before a pull gives it one, nothing would show that the batch was lost, so until then the phone
  // is reconciling.
  @discardableResult
  private func push(
    _ batch: PushBatch,
    rows: [Int64],
    erasures: [Int64] = [],
    member: UUID
  ) async throws -> Int64? {
    let body = try SyncJSON.encode(batch.request)
    let (data, _) = try await send(
      server.request("POST", SyncAPI.Path.records, member: member, body: body)
    )
    let answer = try decode(PushResponse.self, data, path: SyncAPI.Path.records)
    traffic.pushed += batch.count
    let (lost, retry) = try await store.writer.write { [store] db in
      try Self.check(member, still: store, in: db)
      try Outbox.remove(rows, in: db)
      if batch.cursor == nil, var progress = try SyncProgress.fetch(db) {
        progress.reconciling = true
        try progress.save(db)
      }
      try Self.settle(answer.erasures ?? [], of: erasures, db, in: store.definition)
      let (lost, retried) = try Self.settle(
        answer.rejections,
        of: batch,
        db,
        in: store.definition
      )
      return (lost, retried ? try Outbox.newest(db) : nil)
    }
    for rejection in lost {
      report(.rejected(type: rejection.type, reason: rejection.reason.rawValue))
    }
    return retry
  }

  // Forgets each unit that the server took up, by the unit's row. What it kept comes back, with any
  // photo that the phone had yet to upload for it, and the writes that would upload one for the rest
  // go. The photos that nothing needs then go as the cycle ends. A unit without an answer, as from a
  // server that knows nothing of erasures, goes on waiting.
  private static func settle(
    _ answers: [ErasureAnswer?],
    of rows: [Int64],
    _ db: Database,
    in definition: SyncDefinition
  ) throws {
    // The server's copy of each record, or nil for one that is gone, as the last unit to name it left
    // it.
    var left: [RecordKey: SyncRecord?] = [:]
    for (row, answer) in zip(rows, answers) {
      guard let answer else { continue }
      for key in try Outbox.takeErasure(row, db, in: definition) {
        left.updateValue(nil, forKey: key)
      }
      for wire in answer.kept {
        guard let record = try SyncRecord(pulled: wire, in: definition) else { continue }
        left.updateValue(record, forKey: record.key)
      }
    }
    guard !left.isEmpty else { return }
    try PhoneStore.receive(left.values.compactMap(\.self), in: db, of: definition)
    // One that another unit names waits for the answer to that.
    let erased = try Outbox.erased(db, in: definition)
    for (key, record) in left where !erased.contains(key) {
      if record == nil {
        try Outbox.removePhotos(of: key, in: db)
      } else {
        for write in try Outbox.photoWrites(of: key, db, in: definition) {
          try RecordColumns.merge(write, in: db)
        }
      }
    }
  }

  // Settles rejected records, and returns the rejections that cost an edit, to report, and whether
  // any record is to be retried. A record naming a photo the server lacks, as after a restore, goes
  // back in the outbox to retry, with its other writes that are ready to go: its photo waits to
  // upload again when the phone holds it, and is left out otherwise, or cleared when feeds differ.
  // One outside the limits that adds items to a field, as when two phones together add too many,
  // loses those items, and the rest is retried the same way. For any other rejection, the server's
  // copy replaces the phone's, or removes it when the server has none.
  //
  // A record that the phone has erased since doesn't come back, and costs nothing to report. What is
  // left of its write still goes, and goes first, since what the server lets the phone erase can hang
  // on it.
  private static func settle(
    _ rejections: [Rejection],
    of batch: PushBatch,
    _ db: Database,
    in definition: SyncDefinition
  ) throws -> (lost: [Rejection], retried: Bool) {
    guard !rejections.isEmpty else { return ([], false) }
    var state = try SyncState.fetch(db)
    let erased = try Outbox.erased(db, in: definition)
    var retried: [SyncRecord] = []
    var lost: [Rejection] = []
    var refused: Set<RecordKey> = []
    for rejection in rejections {
      guard let key = RecordKey(type: rejection.type, id: rejection.id, in: definition) else {
        continue
      }
      let isErased = erased.contains(key)
      refused.insert(key)
      if rejection.reason == .photoMissing {
        guard var record = batch.record(key) else { continue }
        var isLost = false
        for field in key.type.photoFields {
          guard case .string(let address)? = record.fields[field]?.value,
            try !HeldPhotos.uploadAgain(address, in: db)
          else { continue }
          record.fields[field] = Outbox.placeholder(for: field, in: record, definition)
          isLost = true
        }
        if isLost, !isErased { lost.append(rejection) }
        // Pushed ahead of the retry, a later write could share the record while the server still
        // holds the photo it had while it was hidden.
        record.merge(try Outbox.takeReady(for: key, db, in: definition).fields)
        if !record.fields.isEmpty { retried.append(record) }
        continue
      }
      if !isErased { lost.append(rejection) }
      let current = try rejection.current.flatMap { try SyncRecord(pulled: $0, in: definition) }
      if let current { state?.latest.observe(current) }
      if rejection.reason == .outsideLimits, var write = batch.record(key),
        write.withoutItems(addedTo: current) != write
      {
        // Left to go by itself, a later write to one of those items would add it again, with only
        // the fields it sets.
        write.merge(try Outbox.takeReady(for: key, db, in: definition).fields)
        let rest = write.withoutItems(addedTo: current)
        if !rest.fields.isEmpty { retried.append(rest) }
        if !isErased {
          try RecordColumns.replaceItems(of: key, with: current, and: rest, in: db)
        }
        continue
      }
      try RecordColumns.delete(key, in: db)
      try Outbox.removePhotos(of: key, in: db)
      if let current, !isErased { try RecordColumns.save(current, in: db) }
    }
    try state?.save(db)
    try Outbox.append(retried, in: db, of: definition)
    refused.formIntersection(erased)
    try Outbox.moveErasures(of: refused, in: db, of: definition)
    return (lost, !retried.isEmpty || !refused.isEmpty)
  }

  // Throws unless `member` still uses the phone.
  private static func checkPerson(
    _ member: UUID,
    still store: PhoneStore,
    in db: Database
  ) throws {
    guard try store.member(db) == member else { throw Interruption.personChanged }
  }

  // Throws unless the phone's person still reads the feed that `member` did when the request went.
  // An answer to someone who reads another says nothing of what the phone now holds.
  private static func check(
    _ member: UUID,
    still store: PhoneStore,
    in db: Database
  ) throws {
    let feeds = store.definition.feeds
    guard let now = try store.member(db), feeds.name(for: now) == feeds.name(for: member) else {
      throw Interruption.personChanged
    }
  }

  // Asks the server to hold a pull until something changes, outside any cycle, so no edit waits
  // behind it. It takes nothing from the answer: a cycle pulls what is new. Cancelling the task
  // that calls it drops the request, which isn't a problem to report.
  public func waitForChange() async -> WaitOutcome {
    do {
      let found = try await store.writer.read { [store] db in
        (try store.member(db), try SyncProgress.fetch(db)?.cursor)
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
      case .offline, .feedReset, .personChanged, .updateRequired: return .changed
      }
    } catch {
      if !Task.isCancelled { report(.failure(error.reportedName)) }
      return .failed
    }
  }

  // A pull of the changes after the cursor. A phone that has caught up sends its cursor back as the
  // ETag, so an unchanged feed answers 304, at once or, given a wait in seconds, once that is over.
  private func changesRequest(_ member: UUID, after cursor: String?, wait: Int? = nil)
    -> URLRequest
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
  // one transaction. With a cursor, the phone hears of a restore, so its reconcile is over.
  private func pull(_ member: UUID) async throws {
    while true {
      let cursor = try await store.writer.read { db in try SyncProgress.fetch(db)?.cursor }
      if cursor == nil { pullsEverything = true }
      let (data, response) = try await send(changesRequest(member, after: cursor))
      if response.statusCode == 304 { return }
      let page = try decode(PullResponse.self, data, path: SyncAPI.Path.changes)
      var records: [SyncRecord] = []
      do {
        for wire in page.changes {
          // A type this build doesn't know is left out.
          if let record = try SyncRecord(pulled: wire, in: store.definition) {
            records.append(record)
          }
        }
      } catch {
        report(.unreadable(path: SyncAPI.Path.changes))
        throw Interruption.failed("unreadable")
      }
      let removed = page.removed.compactMap {
        RecordKey(type: $0.type, id: $0.id, in: store.definition)
      }
      let next = page.cursor
      let (news, phone) = try await store.writer.write { [store, records] db in
        try Self.check(member, still: store, in: db)
        guard var progress = try SyncProgress.fetch(db) else { throw Interruption.personChanged }
        let news = try PhoneStore.receive(records, in: db, of: store.definition)
        for key in removed { try Self.remove(key, db, in: store.definition) }
        progress.cursor = next
        progress.reconciling = false
        try progress.save(db)
        return (news, try SyncState.fetch(db)?.phoneID)
      }
      if !records.isEmpty || !removed.isEmpty { changes += 1 }
      traffic.pulled += records.count + removed.count
      if observer != nil, !pullsEverything {
        let at = store.time.milliseconds
        // What this phone wrote is no news to it.
        for record in news {
          let theirs = record.writes { $0.phone != phone }
          if !theirs.fields.isEmpty { traffic.news.append(.init(record: theirs, at: at)) }
        }
      }
      if !page.more {
        pullsEverything = false
        return
      }
    }
  }

  // Deletes a record that the person's feed no longer carries, with the photos that nothing else
  // here needs. Writes to it that wait in the outbox still go.
  private static func remove(
    _ key: RecordKey,
    _ db: Database,
    in definition: SyncDefinition
  ) throws {
    guard let record = try RecordColumns.fetch(key.type, id: key.id, in: db) else { return }
    try RecordColumns.delete(key, in: db)
    for photo in record.photos { try HeldPhotos.release(photo, db, in: definition) }
  }

  // Pushes the oldest records that wait apart from the feeds, in a push of their own, and returns
  // whether more are ready to go. Nothing else hangs on them, so whatever stops this says nothing
  // of whether the phone syncs, and is left for the push after a later cycle.
  public func pushApart() async -> Bool {
    guard let apart else { return false }
    do {
      // A write waits its turn behind what the app is still queueing, which a read would miss.
      let next = try await store.writer.write { [store] db -> (member: UUID, batch: ApartBatch)? in
        guard let member = try store.member(db), let phone = try SyncState.fetch(db)?.phoneID,
          let batch = try apart.next(from: member, on: phone, in: db)
        else { return nil }
        return (member, batch)
      }
      guard let (member, batch) = next else { return false }
      if !batch.push.isEmpty {
        let body = try SyncJSON.encode(batch.push.request)
        let (data, _) = try await send(
          server.request("POST", SyncAPI.Path.records, member: member, body: body)
        )
        let answer = try decode(PushResponse.self, data, path: SyncAPI.Path.records)
        for rejection in answer.rejections {
          report(.rejected(type: rejection.type, reason: rejection.reason.rawValue))
        }
      }
      try await store.writer.write { db in try apart.remove(batch, in: db) }
      return batch.more
    } catch is Interruption {
      return false
    } catch {
      if !Task.isCancelled { report(.failure(error.reportedName)) }
      return false
    }
  }

  private func deleteUnusedPhotos() async throws {
    let definition = store.definition
    let hasUnused = try await store.writer.read { db in
      try HeldPhotos.hasUnused(db, in: definition)
    }
    guard hasUnused else { return }
    try await store.writer.write { db in try HeldPhotos.deleteUnused(db, in: definition) }
  }

  // Moves one photo, whatever cycle is running: uploads the first one waiting, or fetches one that
  // a live record names. A call made while a photo is on its way in that direction waits for that
  // one. It returns what that came to, unless it failed: that try began earlier, perhaps on a
  // connection the phone has since lost, so the call then makes one of its own.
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
      guard let member = try await person() else { return .idle }
      switch direction {
      case .upload:
        let waiting = try await store.writer.read { [store] db in
          try HeldPhotos.waiting(db, in: store.definition)
        }
        for address in leastTried(waiting) where !refusedPhotos.contains(address) {
          if try await upload(address, member: member) { return .moved }
        }
      case .download:
        let missing = try await store.writer.read { [store] db in
          try HeldPhotos.missing(db, in: store.definition)
        }
        for address in leastTried(missing) where unavailablePhotos[address] != changes {
          if try await fetch(address, member: member) { return .moved }
        }
      }
      return .idle
    } catch is Interruption {
      return .failed
    } catch {
      report(.failure(error.reportedName))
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
    let jpeg = try await store.writer.read { db in try HeldPhotos.jpeg(address, in: db) }
    guard let jpeg else { return false }
    let transfer = Transfer(.upload, start: now())
    photoTries[address, default: 0] += 1
    let request = server.request(
      "PUT",
      SyncAPI.Path.photo(address),
      member: member,
      body: jpeg,
      contentType: "image/jpeg",
      timeout: SyncServer.photoTimeout
    )
    let (data, response) = try await sendPhoto(request, transfer, allowing: [400, 413])
    guard response.statusCode < 400 else {
      record(transfer, bytes: jpeg.count, failure: "status \(response.statusCode)")
      refusedPhotos.insert(address)
      reportRefusal(response, data)
      return false
    }
    record(transfer, bytes: jpeg.count)
    try await store.writer.write { db in try HeldPhotos.markUploaded(address, in: db) }
    return true
  }

  // Fetches a photo the phone lacks, and returns whether the server had it.
  private func fetch(_ address: String, member: UUID) async throws -> Bool {
    let asked = changes
    let transfer = Transfer(.download, start: now())
    photoTries[address, default: 0] += 1
    let request = server.request(
      "GET",
      SyncAPI.Path.photo(address),
      member: member,
      timeout: SyncServer.photoTimeout
    )
    let (jpeg, response) = try await sendPhoto(request, transfer, allowing: [404])
    if response.statusCode == 404 {
      record(transfer, failure: "status 404")
      unavailablePhotos[address] = asked
      return false
    }
    guard PhotoAddress.of(jpeg) == address else {
      record(transfer, bytes: jpeg.count, failure: "unreadable")
      unavailablePhotos[address] = asked
      report(.unreadable(path: SyncAPI.Path.photos))
      return false
    }
    record(transfer, bytes: jpeg.count)
    try await store.writer.write { [store] db in
      try HeldPhotos.save(downloaded: jpeg, address: address, db, in: store.definition)
    }
    return true
  }

  // Sends a photo's request, and reports one that never got an answer to act on.
  private func sendPhoto(
    _ request: URLRequest,
    _ transfer: Transfer,
    allowing allowed: Set<Int>
  ) async throws -> (Data, HTTPURLResponse) {
    do {
      return try await send(request, allowing: allowed)
    } catch let interruption as Interruption {
      record(transfer, bytes: request.httpBody?.count, failure: interruption.failure)
      throw interruption
    }
  }

  private func record(_ transfer: Transfer, bytes: Int? = nil, failure: String? = nil) {
    observer?
      .photoMoved(
        PhotoReport(
          direction: transfer.direction,
          took: now() - transfer.start,
          bytes: bytes,
          failure: failure
        )
      )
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
      throw Self.offline.contains(error.code)
        ? Interruption.offline(error.reportedName) : .failed(error.reportedName)
    }
    switch response.statusCode {
    case 200..<300, 304:
      return (data, response)
    case let status where allowed.contains(status):
      return (data, response)
    case 410:
      throw Interruption.feedReset
    case 426:
      throw Interruption.updateRequired(minimumBuild: Self.errorBody(data)?.minimumBuild)
    case let status:
      if (400..<500).contains(status) { reportRefusal(response, data) }
      throw Interruption.failed("status \(status)")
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
      throw Interruption.failed("unreadable")
    }
  }

  // Changes how far sync has come, unless the phone's person has changed since `member` to someone
  // who reads another feed.
  private func updateProgress(
    for member: UUID,
    _ change: @escaping @Sendable (inout SyncProgress) -> Void
  ) async throws {
    try await store.writer.write { [store] db in
      try Self.check(member, still: store, in: db)
      guard var progress = try SyncProgress.fetch(db) else { return }
      change(&progress)
      try progress.save(db)
    }
  }

  private func fail(_ error: any Error) -> (SyncOutcome, failure: String?) {
    let name = error.reportedName
    report(.failure(name))
    return (.failed, name)
  }

  // Reports each problem once per launch, so a failure that repeats each cycle is reported once.
  private func report(_ problem: SyncProblem) {
    guard reported.insert(problem).inserted else { return }
    reporter.report(problem)
  }

  // What one cycle moved.
  private struct Traffic {
    var pushed = 0
    var pulled = 0
    var edits: [CycleReport.Moved] = []
    var news: [CycleReport.Moved] = []
  }

  // One photo on its way.
  private struct Transfer {
    let direction: PhotoDirection
    let start: ContinuousClock.Instant

    init(_ direction: PhotoDirection, start: ContinuousClock.Instant) {
      self.direction = direction
      self.start = start
    }
  }

  // What stopped a cycle or a photo. The first two name the kind of error, without its content.
  private enum Interruption: Error {
    case offline(String)
    case failed(String)
    case feedReset
    // Someone else uses the phone than the person the cycle or the request was for.
    case personChanged
    case updateRequired(minimumBuild: Int?)

    var outcome: SyncOutcome {
      switch self {
      case .offline: .offline
      case .failed, .feedReset, .personChanged: .failed
      case .updateRequired(let minimumBuild): .updateRequired(minimumBuild: minimumBuild)
      }
    }

    var failure: String {
      switch self {
      case .offline(let name), .failed(let name): name
      case .feedReset: "status 410"
      case .personChanged: "person changed"
      case .updateRequired: "status 426"
      }
    }
  }
}
