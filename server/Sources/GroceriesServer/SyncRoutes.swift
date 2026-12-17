import Foundation
import GroceriesSync
import HTTPTypes
import Hummingbird

// Registration, push, and pull: the requests that move records between phones and the server.
struct SyncRoutes: Sendable {
  let store: Store
  let photos: PhotoStore
  let clock: any ServerClock
  let reporter: FailureReporter

  // PUT /v1/members/<member ID>: merges the member's record like any pushed one, so a retry is
  // harmless. The record must name the member.
  func register(_ request: Request, context: ServerContext) async throws -> Response {
    guard let id = context.parameters.get("member", as: UUID.self) else {
      throw APIError.badRequest("The member ID is malformed.")
    }
    let body = try await request.json(RegistrationRequest.self, limit: SyncLimits.pushBytes)
    guard body.fields[FieldName.name.rawValue] != nil else {
      throw APIError.badRequest("A registration needs the member's name.")
    }
    let record = try await store.write { transaction in
      let record: SyncRecord
      let current = try await transaction.record(.member, id)
      do throws(RejectionReason) {
        record = try SyncRecord(
          pushed: WireRecord(
            type: RecordType.member.rawValue,
            id: id.uuidString,
            fields: body.fields
          )
        )
        try record.validate(against: current)
      } catch {
        throw APIError.badRequest("The member record was rejected: \(error.rawValue).")
      }
      let head = try await transaction.feed().head
      var next = head
      try await merge(record, current: current, head: &next, transaction)
      if next != head { try await transaction.setHead(next) }
      return record
    }
    reportClockAhead(in: [record], requestID: context.requestID)
    return try Response.json(EmptyResponse())
  }

  // POST /v1/records: validates each record and merges the valid ones in one transaction,
  // answering with the rejections.
  func push(_ request: Request, context: ServerContext) async throws -> Response {
    let body = try await request.json(PushRequest.self, limit: SyncLimits.pushBytes)
    guard body.records.count <= SyncLimits.pushRecords else { throw APIError.tooLarge }
    var cursor: FeedCursor?
    if let text = body.cursor {
      guard let parsed = FeedCursor(text) else {
        throw APIError.badRequest("The cursor is malformed.")
      }
      cursor = parsed
    }
    var accepted: [SyncRecord] = []
    let rejections = try await store.write { transaction in
      let feed = try await transaction.feed()
      // After a restore, a phone reconciles before it pushes edits to records the server lost.
      if let cursor, !feed.continues(cursor) { throw APIError.feedReset }
      var head = feed.head
      var rejections: [Rejection] = []
      for wire in body.records {
        do {
          let record = try SyncRecord(pushed: wire)
          let current = try await transaction.record(record.type, record.id)
          try record.validate(against: current)
          if case .string(let address)? = record.fields[.photo]?.value,
            !photos.contains(address)
          {
            throw RejectionReason.photoMissing
          }
          try await merge(record, current: current, head: &head, transaction)
          accepted.append(record)
        } catch let reason as RejectionReason {
          var current: WireRecord?
          if let type = RecordType(rawValue: wire.type), let id = UUID(uuidString: wire.id),
            let record = try await transaction.record(type, id)
          {
            current = WireRecord(record)
          }
          rejections.append(
            Rejection(type: wire.type, id: wire.id, reason: reason, current: current)
          )
        }
      }
      if head != feed.head { try await transaction.setHead(head) }
      return rejections
    }
    reportClockAhead(in: accepted, requestID: context.requestID)
    return try Response.json(PushResponse(rejections: rejections))
  }

  // GET /v1/changes?after=<cursor>: up to a page of whole records changed after the cursor, in
  // feed order, or 304 while the phone's ETag still names the feed's head.
  func pull(_ request: Request, context: ServerContext) async throws -> Response {
    var after: FeedCursor?
    if let text = request.uri.queryParameters[SyncAPI.Path.after[...]] {
      guard let cursor = FeedCursor(String(text)) else {
        throw APIError.badRequest("The cursor is malformed.")
      }
      after = cursor
    }
    let match = request.headers[.ifNoneMatch]
    return try await store.read { transaction in
      let feed = try await transaction.feed()
      if let match, Self.matches(match, feed.entityTag) {
        return Response(status: .notModified, headers: [.eTag: feed.entityTag])
      }
      if let after, !feed.continues(after) { throw APIError.feedReset }
      let rows = try await transaction.changes(
        after: after?.seq ?? 0,
        limit: SyncLimits.pullRecords + 1
      )
      let page = rows.prefix(SyncLimits.pullRecords)
      let more = rows.count > page.count
      // A last page names the head this transaction read, never a newer one, which would skip a
      // push that committed after the read.
      let seq = more ? page.last?.seq ?? feed.head : feed.head
      var response = try Response.json(
        PullResponse(
          changes: page.map(\.record),
          cursor: FeedCursor(feedID: feed.id, seq: seq).description,
          more: more
        )
      )
      response.headers[.eTag] = feed.entityTag
      return response
    }
  }

  // Merges a record into the server's copy, giving it the feed's next sequence number when the
  // merge changes anything.
  private func merge(
    _ record: SyncRecord,
    current: SyncRecord?,
    head: inout Int,
    _ transaction: Transaction
  ) async throws {
    var merged = current ?? SyncRecord(type: record.type, id: record.id)
    guard merged.merge(record.fields) else { return }
    head += 1
    try await transaction.save(merged, seq: head)
  }

  // The server never makes clocks, but reports a phone's clock more than an hour ahead of its
  // own, which would let that phone's writes win over later ones.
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
