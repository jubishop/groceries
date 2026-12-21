import Foundation
import GRDB
import GroceriesSync

// Local writes waiting to reach the server, oldest first. Each edit appends its writes in the
// transaction that makes them, numbered by the edit, so the app can count the edits that wait.
// A push removes the rows it carried once the server answers.
enum Outbox {
  enum Failure: Error, Equatable {
    case unreadableRow(seq: Int64)
  }

  // What the outbox holds: how many edits wait, and its newest row, which a new edit raises.
  struct Summary: Equatable, Sendable {
    var pendingEdits: Int
    var newest: Int64
  }

  static func append(_ writes: [SyncRecord], in db: Database) throws {
    guard !writes.isEmpty else { return }
    let edit = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(edit), 0) + 1 FROM outbox") ?? 1
    for write in writes {
      let record = String(decoding: try SyncJSON.encode(WireRecord(write)), as: UTF8.self)
      try db.execute(
        sql: "INSERT INTO outbox (edit, record) VALUES (?, ?)",
        arguments: [edit, record]
      )
    }
  }

  static func summary(_ db: Database) throws -> Summary {
    let row = try Row.fetchOne(
      db,
      sql: "SELECT COUNT(DISTINCT edit) AS edits, COALESCE(MAX(seq), 0) AS newest FROM outbox"
    )
    return Summary(pendingEdits: row?["edits"] ?? 0, newest: row?["newest"] ?? 0)
  }

  // The oldest writes that fit in one push, with the last row they include, or nil when the outbox
  // is empty.
  static func nextBatch(_ db: Database, cursor: String?) throws -> (PushBatch, through: Int64)? {
    let rows = try Row.fetchCursor(db, sql: "SELECT seq, record FROM outbox ORDER BY seq")
    var batch = try PushBatch(cursor: cursor)
    var through: Int64?
    while let row = try rows.next() {
      let seq: Int64 = row["seq"]
      let text: String = row["record"]
      let wire = try SyncJSON.decode(WireRecord.self, from: Data(text.utf8))
      guard let write = try SyncRecord(pulled: wire) else {
        throw Failure.unreadableRow(seq: seq)
      }
      guard try batch.add(write) else { break }
      through = seq
    }
    guard let through else { return nil }
    return (batch, through)
  }

  // Removes the rows a push carried, which are every row up to and including `seq`.
  static func remove(through seq: Int64, in db: Database) throws {
    try db.execute(sql: "DELETE FROM outbox WHERE seq <= ?", arguments: [seq])
  }
}

// The records of one push, within the server's limits of records and bytes, with writes to the
// same record merged into one by the shared merge.
struct PushBatch {
  let cursor: String?
  private var order: [RecordKey] = []
  private var records: [RecordKey: SyncRecord] = [:]
  private var sizes: [RecordKey: Int] = [:]
  // The encoded request's size so far.
  private var bytes: Int

  init(cursor: String?) throws {
    self.cursor = cursor
    bytes = try SyncJSON.encode(PushRequest(cursor: cursor, records: [])).count
  }

  var isEmpty: Bool { order.isEmpty }

  var request: PushRequest {
    PushRequest(cursor: cursor, records: order.compactMap { records[$0] }.map(WireRecord.init))
  }

  func record(_ type: RecordType, _ id: UUID) -> SyncRecord? {
    records[RecordKey(type: type, id: id)]
  }

  // Adds a write, merging it into the batch's copy of its record, and returns whether it fit. An
  // empty batch takes any write, so a write too large for a push still reaches the server, which
  // refuses it.
  mutating func add(_ write: SyncRecord) throws -> Bool {
    let key = RecordKey(type: write.type, id: write.id)
    var merged = records[key] ?? SyncRecord(type: write.type, id: write.id)
    merged.merge(write.fields)
    let size = try SyncJSON.encode(WireRecord(merged)).count
    let previous = sizes[key]
    // Records after the first are separated by a comma.
    let added = previous == nil ? size + (order.isEmpty ? 0 : 1) : size - (previous ?? 0)
    let count = order.count + (previous == nil ? 1 : 0)
    if !order.isEmpty,
      count > SyncLimits.pushRecords || bytes + added > SyncLimits.pushBytes
    {
      return false
    }
    if previous == nil { order.append(key) }
    records[key] = merged
    sizes[key] = size
    bytes += added
    return true
  }
}

// The JSON the phone sends and stores, encoded as the server's limits count its bytes.
enum SyncJSON {
  static func encode(_ value: some Encodable) throws -> Data {
    try JSONEncoder().encode(value)
  }

  static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
    try JSONDecoder().decode(type, from: data)
  }
}
