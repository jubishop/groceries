import AppSync
import Foundation
import HTTPTypes
import Hummingbird
import ServiceLifecycle

// Push and pull: the requests that move records between phones and the server.
struct SyncRoutes<App: ServerApp>: Sendable {
  let app: App
  let store: Store
  let photos: PhotoStore
  let clock: any ServerClock
  let reporter: FailureReporter

  // POST /v1/records: validates each record, merges the valid ones, and then erases what the phone
  // erased and the app lets go, all in one transaction, answering with the rejections and with what
  // came of each erasure.
  func push(_ request: Request, context: ServerContext) async throws -> Response {
    let body = try await request.json(PushRequest.self, limit: SyncLimits.pushBytes)
    let units = body.erasures ?? []
    guard body.records.count <= SyncLimits.pushRecords,
      units.reduce(0, { $0 + $1.records.count }) <= SyncLimits.pushRecords
    else { throw APIError.tooLarge }
    var cursor: FeedCursor?
    if let text = body.cursor {
      guard let parsed = FeedCursor(text) else {
        throw APIError.badRequest("The cursor is malformed.")
      }
      cursor = parsed
    }
    let feed = try context.feed(of: store.feeds)
    let arrival = try context.arrival(at: clock.milliseconds)
    var accepted: [SyncRecord] = []
    let answer = try await store.write { transaction in
      // After a restore, a phone reconciles before it pushes edits to records the server lost.
      if let cursor, try await !transaction.feed(feed).continues(cursor) {
        throw APIError.feedReset
      }
      var rejections: [Rejection] = []
      // What the server lacked until this push.
      var added: Set<RecordKey> = []
      for wire in body.records where !app.retiredTypes.contains(wire.type) {
        let record: SyncRecord
        let current: SyncRecord?
        do {
          record = try SyncRecord(pushed: wire, in: app.definition)
          current = try await transaction.record(record.type, record.id)
          // Before the checks, since a refusal could have the phone upload the record's photo again.
          if current == nil, try await transaction.wasErased(record.key) {
            try await transaction.remove(record.key, from: feed, pulledTo: cursor)
            continue
          }
          let isSeen = current.map { store.feeds.carries($0, in: feed) } ?? true
          try record.validate(against: current, isSeen: isSeen)
          guard record.photos.allSatisfy(photos.contains) else {
            throw RejectionReason.photoMissing
          }
          if record.type.isApart {
            try await app.keep(record, from: arrival, in: transaction)
          }
        } catch let reason as RejectionReason {
          rejections.append(try await rejection(of: wire, for: reason, in: feed, transaction))
          continue
        }
        accepted.append(record)
        if record.type.isApart { continue }
        // Saved from here on, so whatever the app's hook throws, even a reason to reject, has to
        // roll back the push.
        let merged = try await merge(record, from: arrival, current: current, transaction)
        if current == nil { added.insert(record.key) }
        if !store.feeds.carries(merged, in: feed) {
          try await transaction.remove(record.key, from: feed, pulledTo: cursor)
        }
      }
      // With one feed, nothing could tell the other phones, so the server says nothing of erasures,
      // as one that knows nothing of them does.
      guard body.erasures != nil, store.feeds.haveRule else {
        return PushResponse(rejections: rejections)
      }
      let refused = rejections.compactMap {
        RecordKey(type: $0.type, id: $0.id, in: app.definition)
      }
      var answers: [ErasureAnswer?] = []
      for unit in units {
        // The app has to see the phone's writes, such as the one that deleted the record, so a unit
        // waits when this push had one refused, which the phone settles first.
        guard let keys = keys(of: unit), Set(keys).isDisjoint(with: refused) else {
          answers.append(nil)
          continue
        }
        answers.append(
          try await erase(
            keys,
            added: added,
            from: arrival,
            in: feed,
            pulledTo: cursor,
            transaction
          )
        )
      }
      return PushResponse(rejections: rejections, erasures: answers)
    }
    reportClockAhead(in: accepted, requestID: context.requestID)
    return try Response.json(answer)
  }

  // The records that a unit names, each once, or nil when it names one of a type that this release
  // doesn't know, which it may still store for a later release whose deployment rolled back.
  private func keys(of unit: WireErasure) -> [RecordKey]? {
    var keys: [RecordKey] = []
    var seen: Set<RecordKey> = []
    for wire in unit.records where !app.retiredTypes.contains(wire.type) {
      guard let key = RecordKey(type: wire.type, id: wire.id, in: app.definition) else {
        return nil
      }
      if seen.insert(key).inserted { keys.append(key) }
    }
    return keys
  }

  // Erases what the app lets go of the records that a phone erased as one unit, and answers with the
  // rest. The phone can erase what its feed carries, and what its own push has just added, which
  // nobody else has seen, so no feed but its own keeps a removal of that. A record that the server
  // doesn't have stays unknown to it: a removal would have it drop the record when another phone
  // brings it back after a restore, though the app never let it go.
  private func erase(
    _ keys: [RecordKey],
    added: Set<RecordKey>,
    from arrival: Arrival,
    in feed: String,
    pulledTo cursor: FeedCursor?,
    _ transaction: Transaction
  ) async throws -> ErasureAnswer {
    var records: [SyncRecord] = []
    for key in keys {
      guard let record = try await transaction.record(key.type, key.id) else { continue }
      if added.contains(key) || store.feeds.carries(record, in: feed) {
        records.append(record)
      } else {
        try await transaction.remove(key, from: feed, pulledTo: cursor)
      }
    }
    guard !records.isEmpty else { return ErasureAnswer() }
    let request = ErasureRequest(asked: keys, records: records, arrival: arrival)
    let chosen = Set(try await app.recordsToErase(request, in: transaction).map(\.key))
    let going = records.map(\.key).filter(chosen.contains)
    try await transaction.erase(going, askedBy: arrival)
    for key in going where added.contains(key) {
      try await transaction.forget(key, exceptIn: feed)
    }
    let kept = records.filter { !chosen.contains($0.key) && store.feeds.carries($0, in: feed) }
    return ErasureAnswer(kept: kept.map { WireRecord($0) })
  }

  // GET /v1/changes?after=<cursor>&wait=<seconds>: up to a page of the entries after the cursor in
  // the member's feed, in order, or 304 while the phone's ETag still names the feed's head. With a
  // wait, the server holds a 304 for that long, up to its limit.
  func pull(_ request: Request, context: ServerContext) async throws -> Response {
    let feed = try context.feed(of: store.feeds)
    var after: FeedCursor?
    if let text = request.uri.queryParameters[SyncAPI.Path.after[...]] {
      guard let cursor = FeedCursor(String(text)) else {
        throw APIError.badRequest("The cursor is malformed.")
      }
      after = cursor
    }
    var wait = 0
    if let text = request.uri.queryParameters[SyncAPI.Path.wait[...]] {
      guard let seconds = Int(text), seconds >= 0 else {
        throw APIError.badRequest("The wait isn't a number of seconds.")
      }
      wait = min(seconds, SyncLimits.pullWait)
    }
    let match = request.headers[.ifNoneMatch]
    guard wait > 0 else { return try await page(of: feed, after: after, unless: match) }
    // Only this feed's commits, so nothing in the answer or its timing tells of another's.
    return try await hold(for: .seconds(wait), on: store.commits(to: feed)) {
      try await page(of: feed, after: after, unless: match)
    }
  }

  // Answers with `page`, but holds a 304 until a commit makes it something else, `wait` is over, or
  // the server shuts down. A phone that drops its request leaves it held until then, which costs
  // next to nothing and fails nothing.
  func hold(
    for wait: Duration,
    on commits: CommitSignal,
    _ page: () async throws -> Response
  ) async throws -> Response {
    // Listening starts before `page` first reads `head`, or a commit between the two would go
    // unnoticed until the wait is over.
    let (commits, listener) = commits.listen()
    defer { listener.finish() }
    var response = try await page()
    guard response.status == .notModified else { return response }
    let timer = Task {
      try await clock.sleep(for: wait)
      listener.finish()
    }
    defer { timer.cancel() }
    return try await withGracefulShutdownHandler {
      var iterator = commits.makeAsyncIterator()
      while response.status == .notModified, await iterator.next() != nil {
        response = try await page()
      }
      return response
    } onGracefulShutdown: {
      listener.finish()
    }
  }

  // Up to a page of a feed's entries after `after`, or 304 when `match` names the feed's head.
  private func page(
    of name: String,
    after: FeedCursor?,
    unless match: String?
  ) async throws -> Response {
    try await store.read { transaction in
      let feed = try await transaction.feed(name)
      if let match, Self.matches(match, feed.entityTag) {
        return Response(status: .notModified, headers: [.eTag: feed.entityTag])
      }
      if let after, !feed.continues(after) { throw APIError.feedReset }
      let rows = try await transaction.entries(
        in: name,
        after: after?.seq ?? 0,
        limit: SyncLimits.pullRecords + 1
      )
      let page = rows.prefix(SyncLimits.pullRecords)
      let more = rows.count > page.count
      // A last page names the head this transaction read, never a newer one, which would skip a
      // push that committed after the read.
      let seq = more ? page.last?.seq ?? feed.head : feed.head
      var changes: [WireRecord] = []
      var removed: [WireKey] = []
      for entry in page {
        switch entry.content {
        case .record(let record): changes.append(record)
        case .removal(let key): removed.append(key)
        }
      }
      var response = try Response.json(
        PullResponse(
          changes: changes,
          removed: removed,
          cursor: FeedCursor(feedID: feed.id, seq: seq).description,
          more: more
        )
      )
      response.headers[.eTag] = feed.entityTag
      return response
    }
  }

  // Merges a record into the server's copy, and when that changes anything, saves it and tells the
  // app.
  private func merge(
    _ record: SyncRecord,
    from arrival: Arrival,
    current: SyncRecord?,
    _ transaction: Transaction
  ) async throws -> SyncRecord {
    var merged = current ?? SyncRecord(type: record.type, id: record.id)
    // With a rule, a new record is saved even when the push sets no field of it, since the removal
    // that the pusher's feed then gets would otherwise say that the record was erased.
    let isNew = current == nil && store.feeds.haveRule
    guard merged.merge(record.fields) || isNew else { return merged }
    try await transaction.save(merged)
    try await app.recordChanged(
      RecordChange(before: current, after: merged, pushed: record, arrival: arrival),
      in: transaction
    )
    return merged
  }

  // A refusal with the server's copy of the record, or without one when it has none or the pusher's
  // feed doesn't carry it.
  private func rejection(
    of wire: WireRecord,
    for reason: RejectionReason,
    in feed: String,
    _ transaction: Transaction
  ) async throws -> Rejection {
    var current: WireRecord?
    if let type = app.definition.type(wire.type), let id = UUID(uuidString: wire.id),
      let record = try await transaction.record(type, id), store.feeds.carries(record, in: feed)
    {
      current = WireRecord(record)
    }
    return Rejection(type: wire.type, id: wire.id, reason: reason, current: current)
  }

  // The server never makes clocks, but reports a phone's clock more than an hour ahead of its
  // own, which would let that phone's writes win over later ones. No clock inside a field of items
  // is later than the field's.
  private func reportClockAhead(in records: [SyncRecord], requestID: String) {
    let limit = clock.milliseconds + 3_600_000
    guard records.contains(where: { $0.fields.values.contains { $0.clock.time > limit } }) else {
      return
    }
    reporter.report("clock ahead", requestID: requestID)
  }

  // Whether an If-None-Match header names `tag`.
  private static func matches(_ header: String, _ tag: String) -> Bool {
    header.split(separator: ",")
      .contains {
        $0.trimmingCharacters(in: .whitespaces) == tag
      }
  }
}
