import AppSync
import Foundation
import GRDB

// Local writes waiting to reach the server, oldest first. Each edit appends its writes in the
// transaction that makes them, numbered by the edit, so the app can count the edits that wait.
// A push removes the rows it carried once the server answers. The server refuses a record naming a
// photo it lacks, so a write that sets a photo this phone hasn't uploaded waits in a row of its own
// until it has, and holds up nothing else. When feeds differ, the server holds no photo there until
// then.
public enum Outbox {
  enum Failure: Error, Equatable {
    case unreadableRow(seq: Int64)
  }

  // What the outbox holds: how many edits wait, how many photos its rows wait for, its newest row,
  // which a new write raises, and the newest that a person's edit wrote.
  public struct Summary: Equatable, Sendable {
    public internal(set) var pendingEdits: Int
    public internal(set) var waitingPhotos: Int
    var newest: Int64
    var newestEdit: Int64

    // Whether nothing waits, from a person or not.
    public var isEmpty: Bool { newest == 0 }
  }

  // Appends one edit's writes. Those that no person made, such as a guess the app filled in, are
  // edit 0, which the app leaves out of the count and syncs with less urgency. Other phones still
  // need them, so they go with everything else as the person leaves the app.
  static func append(
    _ writes: [SyncRecord],
    byPerson: Bool = true,
    in db: Database,
    of definition: SyncDefinition
  ) throws {
    guard !writes.isEmpty else { return }
    var edit = 0
    if byPerson {
      edit = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(edit), 0) + 1 FROM outbox") ?? 1
    }
    for write in writes {
      var rest = write
      var waiting: [(address: String, write: SyncRecord)] = []
      for name in write.type.photoFields {
        guard let field = write.fields[name], case .string(let address) = field.value,
          try HeldPhotos.isWaiting(address, in: db)
        else { continue }
        rest.fields[name] = placeholder(for: name, in: write, definition)
        waiting.append((address, SyncRecord(type: write.type, id: write.id, fields: [name: field])))
      }
      if !rest.fields.isEmpty { try insert(rest, edit: edit, photo: nil, in: db) }
      for (address, write) in waiting { try insert(write, edit: edit, photo: address, in: db) }
    }
  }

  // What the server gets in place of a photo it lacks, until that uploads, or nil for nothing. With
  // one feed, the photo being replaced stays, which everyone has seen. When feeds differ, the field
  // is cleared, since the record can be shared before the new photo uploads, and the server would
  // then show someone the photo it had while it was hidden from them. The clear's clock is the one
  // before the photo's, which `PhoneStore.edit` leaves unused, so the photo replaces it.
  static func placeholder(
    for photo: FieldName,
    in write: SyncRecord,
    _ definition: SyncDefinition
  ) -> SyncField? {
    guard definition.feeds.haveRule, write.type.rule(photo)?.isImmutable == false,
      let clock = write.fields[photo]?.clock, clock.counter > 0
    else { return nil }
    return SyncField(
      .null,
      clock: SyncClock(time: clock.time, counter: clock.counter - 1, phone: clock.phone)
    )
  }

  private static func insert(
    _ write: SyncRecord,
    edit: Int,
    photo: String?,
    in db: Database
  ) throws {
    let record = String(decoding: try SyncJSON.encode(WireRecord(write)), as: UTF8.self)
    try db.execute(
      sql: "INSERT INTO outbox (edit, record, photo) VALUES (?, ?, ?)",
      arguments: [edit, record, photo]
    )
  }

  // The photos whose upload rows wait for.
  private static let waitingPhotos = "(SELECT address FROM photo WHERE NOT uploaded)"

  public static func summary(_ db: Database) throws -> Summary {
    let row = try Row.fetchOne(
      db,
      sql: """
        SELECT COUNT(DISTINCT NULLIF(edit, 0)) AS edits, COALESCE(MAX(seq), 0) AS newest,
          COALESCE(MAX(seq) FILTER (WHERE edit != 0), 0) AS newestEdit,
          COUNT(DISTINCT photo) FILTER (WHERE photo IN \(waitingPhotos)) AS photos
        FROM outbox
        """
    )
    return Summary(
      pendingEdits: row?["edits"] ?? 0,
      waitingPhotos: row?["photos"] ?? 0,
      newest: row?["newest"] ?? 0,
      newestEdit: row?["newestEdit"] ?? 0
    )
  }

  // The newest row, or 0 when there are none.
  static func newest(_ db: Database) throws -> Int64 {
    try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM outbox") ?? 0
  }

  // The oldest writes that wait for no photo and fit in one push.
  struct Batch {
    var push: PushBatch
    // The rows the writes come from.
    var rows: [Int64] = []
    // Those that a person made, as they made them.
    var edits: [SyncRecord] = []
  }

  // The next batch through the row `newest`, or nil when there are no writes.
  static func nextBatch(
    _ db: Database,
    in definition: SyncDefinition,
    through newest: Int64,
    cursor: String?
  ) throws -> Batch? {
    let ready = try Row.fetchCursor(
      db,
      sql: """
        SELECT seq, edit, record FROM outbox
        WHERE seq <= ? AND (photo IS NULL OR photo NOT IN \(waitingPhotos))
        ORDER BY seq
        """,
      arguments: [newest]
    )
    var batch = Batch(push: try PushBatch(cursor: cursor))
    while let row = try ready.next() {
      let seq: Int64 = row["seq"]
      let write = try write(row, in: definition)
      guard try batch.push.add(write) else { break }
      batch.rows.append(seq)
      if row["edit"] != 0 { batch.edits.append(write) }
    }
    return batch.rows.isEmpty ? nil : batch
  }

  private static func write(_ row: Row, in definition: SyncDefinition) throws -> SyncRecord {
    let text: String = row["record"]
    let wire = try SyncJSON.decode(WireRecord.self, from: Data(text.utf8))
    guard let write = try SyncRecord(pulled: wire, in: definition) else {
      throw Failure.unreadableRow(seq: row["seq"])
    }
    return write
  }

  // The writes that set this photo, each with its row.
  static func writes(
    naming photo: String,
    _ db: Database,
    in definition: SyncDefinition
  ) throws -> [(row: Int64, write: SyncRecord)] {
    try Row.fetchAll(
      db,
      sql: "SELECT seq, record FROM outbox WHERE photo = ? ORDER BY seq",
      arguments: [photo]
    )
    .map { ($0["seq"], try write($0, in: definition)) }
  }

  // Removes the rows a push carried, and no other: a photo that uploads during a push readies older
  // rows that the push left out.
  static func remove(_ rows: [Int64], in db: Database) throws {
    let delete = try db.makeStatement(sql: "DELETE FROM outbox WHERE seq = ?")
    for seq in rows { try delete.execute(arguments: [seq]) }
  }

  // Removes a record's writes that wait for no photo, and returns them merged into one.
  static func takeReady(
    for key: RecordKey,
    _ db: Database,
    in definition: SyncDefinition
  ) throws -> SyncRecord {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT seq, record FROM outbox
        WHERE (photo IS NULL OR photo NOT IN \(waitingPhotos))
          AND json_extract(record, '$.type') = ? AND json_extract(record, '$.id') = ?
        ORDER BY seq
        """,
      arguments: [key.type.rawValue, key.id.uuidString]
    )
    var taken = SyncRecord(type: key.type, id: key.id)
    for row in rows { taken.merge(try write(row, in: definition).fields) }
    try remove(rows.map { $0["seq"] }, in: db)
    return taken
  }

  // Removes the writes that set a record's photos.
  static func removePhotos(of key: RecordKey, in db: Database) throws {
    try db.execute(
      sql: """
        DELETE FROM outbox WHERE photo IS NOT NULL
          AND json_extract(record, '$.type') = ? AND json_extract(record, '$.id') = ?
        """,
      arguments: [key.type.rawValue, key.id.uuidString]
    )
  }
}

// The records of one push, within the server's limits of records and bytes, with writes to the
// same record merged into one by the shared merge.
public struct PushBatch: Sendable {
  let cursor: String?
  private let byteLimit: Int
  private var order: [RecordKey] = []
  private var records: [RecordKey: SyncRecord] = [:]
  private var sizes: [RecordKey: Int] = [:]
  // The encoded request's size so far.
  private var bytes: Int

  // A batch of records kept apart from the feeds, which no cursor bears on. A smaller limit than
  // the server's lets a weak signal get the push through before it times out.
  public init(bytes byteLimit: Int = SyncLimits.pushBytes) throws {
    try self.init(cursor: nil, bytes: byteLimit)
  }

  init(cursor: String?, bytes byteLimit: Int = SyncLimits.pushBytes) throws {
    self.cursor = cursor
    self.byteLimit = byteLimit
    bytes = try SyncJSON.encode(PushRequest(cursor: cursor, records: [])).count
  }

  public var isEmpty: Bool { order.isEmpty }

  public var count: Int { order.count }

  public var request: PushRequest {
    PushRequest(cursor: cursor, records: order.compactMap { records[$0] }.map(WireRecord.init))
  }

  func record(_ key: RecordKey) -> SyncRecord? { records[key] }

  // Adds a write, merging it into the batch's copy of its record, and returns whether it fit. An
  // empty batch takes any write, so a write too large for a push still reaches the server, which
  // refuses it.
  public mutating func add(_ write: SyncRecord) throws -> Bool {
    let key = write.key
    var merged = records[key] ?? SyncRecord(type: write.type, id: write.id)
    merged.merge(write.fields)
    let size = try SyncJSON.encode(WireRecord(merged)).count
    let previous = sizes[key]
    // Records after the first are separated by a comma.
    let added = previous == nil ? size + (order.isEmpty ? 0 : 1) : size - (previous ?? 0)
    let count = order.count + (previous == nil ? 1 : 0)
    if !order.isEmpty,
      count > SyncLimits.pushRecords || bytes + added > byteLimit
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
