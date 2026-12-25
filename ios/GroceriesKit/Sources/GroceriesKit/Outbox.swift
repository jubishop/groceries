import Foundation
import GRDB
import GroceriesSync

// Local writes waiting to reach the server, oldest first. Each edit appends its writes in the
// transaction that makes them, numbered by the edit, so the app can count the edits that wait.
// A push removes the rows it carried once the server answers. The server refuses a record naming a
// photo it lacks, so a write that sets a photo this phone hasn't uploaded waits in a row of its own
// until it has, and holds up nothing else.
enum Outbox {
  enum Failure: Error, Equatable {
    case unreadableRow(seq: Int64)
  }

  // What the outbox holds: how many edits wait, how many photos its rows wait for, its newest row, which
  // a new write raises, and the newest that a person's edit wrote.
  struct Summary: Equatable, Sendable {
    var pendingEdits: Int
    var waitingPhotos: Int
    var newest: Int64
    var newestEdit: Int64
  }

  // Appends one edit's writes. Those that no person made, such as a guess at an item's art, are edit
  // 0, which the app leaves out of the count and syncs with less urgency. The other phone still needs
  // them, so they go with everything else as the person leaves the app.
  static func append(
    _ writes: [SyncRecord],
    byPerson: Bool = true,
    in db: Database
  ) throws {
    guard !writes.isEmpty else { return }
    var edit = 0
    if byPerson {
      edit = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(edit), 0) + 1 FROM outbox") ?? 1
    }
    for write in writes {
      guard let field = write.fields[.photo], case .string(let address) = field.value,
        try HeldPhotos.isWaiting(address, in: db)
      else {
        try insert(write, edit: edit, photo: nil, in: db)
        continue
      }
      var rest = write
      rest.fields[.photo] = nil
      if !rest.fields.isEmpty { try insert(rest, edit: edit, photo: nil, in: db) }
      let photo = SyncRecord(type: write.type, id: write.id, fields: [.photo: field])
      try insert(photo, edit: edit, photo: address, in: db)
    }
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

  static func summary(_ db: Database) throws -> Summary {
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

  // The oldest writes, through the row `newest`, that wait for no photo and fit in one push, with the
  // rows they come from and when the person made the oldest edit among them, in milliseconds since the
  // Unix epoch, or nil when none tells. It returns nil when there are no writes.
  static func nextBatch(
    _ db: Database,
    through newest: Int64,
    cursor: String?
  ) throws -> (batch: PushBatch, rows: [Int64], oldestEdit: Int?)? {
    let ready = try Row.fetchCursor(
      db,
      sql: """
        SELECT seq, edit, record FROM outbox
        WHERE seq <= ? AND (photo IS NULL OR photo NOT IN \(waitingPhotos))
        ORDER BY seq
        """,
      arguments: [newest]
    )
    var batch = try PushBatch(cursor: cursor)
    var rows: [Int64] = []
    var oldestEdit: Int?
    while let row = try ready.next() {
      let seq: Int64 = row["seq"]
      let text: String = row["record"]
      let wire = try SyncJSON.decode(WireRecord.self, from: Data(text.utf8))
      guard let write = try SyncRecord(pulled: wire) else {
        throw Failure.unreadableRow(seq: seq)
      }
      guard try batch.add(write) else { break }
      rows.append(seq)
      if row["edit"] != 0, let edit = write.latestEdit {
        oldestEdit = min(oldestEdit ?? edit.time, edit.time)
      }
    }
    return rows.isEmpty ? nil : (batch, rows, oldestEdit)
  }

  // Removes the rows a push carried, and no other: a photo that uploads during a push readies older
  // rows that the push left out.
  static func remove(_ rows: [Int64], in db: Database) throws {
    let delete = try db.makeStatement(sql: "DELETE FROM outbox WHERE seq = ?")
    for seq in rows { try delete.execute(arguments: [seq]) }
  }

  // Removes the writes that set this photo.
  static func remove(naming photo: String, in db: Database) throws {
    try db.execute(sql: "DELETE FROM outbox WHERE photo = ?", arguments: [photo])
  }
}

// The records of one push, within the server's limits of records and bytes, with writes to the
// same record merged into one by the shared merge.
struct PushBatch {
  let cursor: String?
  private let byteLimit: Int
  private var order: [RecordKey] = []
  private var records: [RecordKey: SyncRecord] = [:]
  private var sizes: [RecordKey: Int] = [:]
  // The encoded request's size so far.
  private var bytes: Int

  init(cursor: String?, bytes byteLimit: Int = SyncLimits.pushBytes) throws {
    self.cursor = cursor
    self.byteLimit = byteLimit
    bytes = try SyncJSON.encode(PushRequest(cursor: cursor, records: [])).count
  }

  var isEmpty: Bool { order.isEmpty }

  var count: Int { order.count }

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
