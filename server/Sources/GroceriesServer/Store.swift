import Foundation
import GroceriesSync
import Logging
import SQLiteNIO
import Synchronization

// The server's SQLite database: every record, keyed by type and ID, with its fields and clocks as
// JSON and its feed sequence number, a metadata row with the feed ID and `head`, and what happened in
// the app, for analysis. One connection serves every request, one transaction at a time.
final class Store: Sendable {
  // Sent once each transaction that moved the feed's `head` has committed.
  let commits = CommitSignal()
  private let connection: SQLiteConnection
  private let lock = AsyncLock()

  private init(connection: SQLiteConnection) {
    self.connection = connection
  }

  // Opens the database at `path`, creating it if needed, and brings its schema up to date.
  static func open(path: String) async throws -> Store {
    let connection = try await SQLiteConnection.open(
      storage: .file(path: path),
      logger: Logger(label: "groceries-server.sqlite")
    )
    let store = Store(connection: connection)
    do {
      try await store.prepare()
    } catch {
      try await connection.close()
      throw error
    }
    return store
  }

  // In a task of its own, since a cancelled task runs nothing on the connection.
  func close() async throws {
    try await Task { try await connection.close() }.value
  }

  // Runs `body` in a write transaction, which no other transaction overlaps, and commits it, or
  // rolls it back when `body` throws.
  func write<Value>(_ body: (Transaction) async throws -> Value) async throws -> Value {
    let (value, movedHead) = try await transaction(begin: "BEGIN IMMEDIATE") { transaction in
      (try await body(transaction), transaction.movedHead)
    }
    if movedHead { commits.send() }
    return value
  }

  // Runs `body` in a read transaction, which sees one consistent copy of the database.
  func read<Value>(_ body: (Transaction) async throws -> Value) async throws -> Value {
    try await transaction(begin: "BEGIN", body)
  }

  // Gives the feed a new ID, so every phone's cursor gets 410 and the phone reconciles, as after
  // restoring a backup.
  func rotateFeed() async throws -> UUID {
    let feedID = UUID()
    try await write { transaction in
      try await transaction.execute(
        "UPDATE metadata SET feed_id = ? WHERE singleton = 1",
        [.text(feedID.uuidString)]
      )
    }
    return feedID
  }

  private func prepare() async throws {
    // A write-ahead log lets backups read while the server writes, and FULL syncs each commit, so
    // a push a phone saw succeed survives a power loss.
    _ = try await connection.query("PRAGMA journal_mode = WAL")
    _ = try await connection.query("PRAGMA synchronous = FULL")
    _ = try await connection.query("PRAGMA busy_timeout = 5000")
    let version = try await connection.query("PRAGMA user_version").first?.column("user_version")?
      .integer
    guard let version else { throw StoreError.missingVersion }
    // A version past this release's migrations is the next release's, whose deployment failed and
    // rolled back to this one, so serve it rather than leave production down.
    for (index, statements) in Migrations.all.enumerated() where index >= version {
      try await write { transaction in
        for statement in statements {
          try await transaction.execute(statement)
        }
        try await transaction.execute("PRAGMA user_version = \(index + 1)")
      }
    }
    try await write { transaction in
      try await transaction.execute(
        "INSERT OR IGNORE INTO metadata (singleton, feed_id, head) VALUES (1, ?, 0)",
        [.text(UUID().uuidString)]
      )
    }
  }

  private func transaction<Value>(
    begin: String,
    _ body: (Transaction) async throws -> Value
  ) async throws -> Value {
    try await lock.withLock {
      _ = try await connection.query(begin)
      let value: Value
      do {
        value = try await body(Transaction(connection: connection))
        _ = try await connection.query("COMMIT")
      } catch {
        await rollBack()
        throw error
      }
      return value
    }
  }

  // In a task of its own, since a cancelled task runs nothing on the connection, which would leave the
  // transaction open for the next one to fail in.
  private func rollBack() async {
    do {
      try await Task { _ = try await connection.query("ROLLBACK") }.value
    } catch {
      // SQLite has already rolled the transaction back after some errors, such as a full disk,
      // which fails this ROLLBACK. The error that ended the transaction is the one to report.
    }
  }
}

enum StoreError: Error {
  case missingVersion
  case missingMetadata
  case unreadableRecord
}

// The feed's position: its ID and `head`, the last sequence number it gave.
struct Feed {
  let id: UUID
  let head: Int

  // The ETag of a pull whose page read this position.
  var entityTag: String { FeedCursor(feedID: id, seq: head).entityTag }

  // Whether a pull can continue from `cursor`, which it can't after the feed restarted or for a
  // position past `head`, as after a restore that skipped rotating the feed.
  func continues(_ cursor: FeedCursor) -> Bool {
    cursor.feedID == id && cursor.seq <= head
  }
}

// A record as the feed returns it, with its sequence number.
struct FeedRecord {
  let record: WireRecord
  let seq: Int
}

// Who sent a request, by the member and build its headers name, and when it arrived, in milliseconds
// since the Unix epoch.
struct Arrival {
  let member: String
  let client: String
  let time: Int
}

// The statements a store transaction runs.
final class Transaction: Sendable {
  private let connection: SQLiteConnection
  private let setsHead = Mutex(false)

  init(connection: SQLiteConnection) {
    self.connection = connection
  }

  // Whether the transaction has moved the feed's `head`.
  var movedHead: Bool { setsHead.withLock { $0 } }

  func execute(_ statement: String, _ binds: [SQLiteData] = []) async throws {
    _ = try await connection.query(statement, binds)
  }

  func feed() async throws -> Feed {
    let row =
      try await connection.query(
        "SELECT feed_id, head FROM metadata WHERE singleton = 1"
      )
      .first
    guard let text = row?.column("feed_id")?.string, let id = UUID(uuidString: text),
      let head = row?.column("head")?.integer
    else { throw StoreError.missingMetadata }
    return Feed(id: id, head: head)
  }

  func setHead(_ head: Int) async throws {
    try await execute("UPDATE metadata SET head = ? WHERE singleton = 1", [.integer(head)])
    setsHead.withLock { $0 = true }
  }

  func record(_ type: RecordType, _ id: UUID) async throws -> SyncRecord? {
    let row =
      try await connection.query(
        "SELECT fields FROM records WHERE type = ? AND id = ?",
        [.text(type.rawValue), .text(id.uuidString)]
      )
      .first
    guard let row else { return nil }
    let wire = try Self.wire(type: type.rawValue, id: id.uuidString, fields: row.column("fields"))
    let record: SyncRecord?
    do {
      record = try SyncRecord(pulled: wire)
    } catch {
      throw StoreError.unreadableRecord
    }
    guard let record else { throw StoreError.unreadableRecord }
    return record
  }

  // Writes a record whole, at feed position `seq`.
  func save(_ record: SyncRecord, seq: Int) async throws {
    let fields = try JSONEncoder.sorted.encode(WireRecord(record).fields)
    try await execute(
      """
      INSERT INTO records (type, id, fields, seq) VALUES (?, ?, ?, ?)
      ON CONFLICT (type, id) DO UPDATE SET fields = excluded.fields, seq = excluded.seq
      """,
      [
        .text(record.type.rawValue), .text(record.id.uuidString),
        .text(String(decoding: fields, as: UTF8.self)), .integer(seq),
      ]
    )
  }

  func isMember(_ id: UUID) async throws -> Bool {
    try await
      !connection.query(
        "SELECT 1 FROM records WHERE type = ? AND id = ?",
        [.text(RecordType.member.rawValue), .text(id.uuidString)]
      )
      .isEmpty
  }

  // Up to `limit` records changed after feed position `seq`, in feed order.
  func changes(after seq: Int, limit: Int) async throws -> [FeedRecord] {
    let rows = try await connection.query(
      "SELECT type, id, fields, seq FROM records WHERE seq > ? ORDER BY seq LIMIT ?",
      [.integer(seq), .integer(limit)]
    )
    return try rows.map { row in
      guard let type = row.column("type")?.string, let id = row.column("id")?.string,
        let seq = row.column("seq")?.integer
      else { throw StoreError.unreadableRecord }
      return FeedRecord(
        record: try Self.wire(type: type, id: id, fields: row.column("fields")),
        seq: seq
      )
    }
  }

  // The address of every photo an item record names, live or deleted.
  func photoAddresses() async throws -> Set<String> {
    let rows = try await connection.query(
      """
      SELECT DISTINCT json_extract(fields, '$.photo.value') AS photo FROM records
      WHERE type = ? AND json_type(fields, '$.photo.value') = 'text'
      """,
      [.text(RecordType.item.rawValue)]
    )
    return Set(rows.compactMap { $0.column("photo")?.string })
  }

  // Keeps an event a phone recorded, once, however often it is pushed.
  func save(_ event: SyncRecord, received: Int) async throws {
    guard case .id(let session) = event.value(.session),
      case .integer(let number) = event.value(.number),
      case .id(let member) = event.value(.memberID),
      case .integer(let time) = event.value(.happenedAt),
      case .string(let kind) = event.value(.kind)
    else { throw StoreError.unreadableRecord }
    var location = SQLiteData.null
    if let known = event.fields[.location] { location = try Self.json(known.value) }
    try await execute(
      """
      INSERT OR IGNORE INTO events
        (session, number, member, time, kind, location, payload, received)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      """,
      [
        .text(session.uuidString), .integer(number), .text(member.uuidString), .integer(time),
        .text(kind), location, try Self.json(event.value(.payload)), .integer(received),
      ]
    )
  }

  // Keeps a write that a merge took, as it arrived.
  func keep(_ write: SyncRecord, from arrival: Arrival) async throws {
    let fields = try JSONEncoder.sorted.encode(WireRecord(write).fields)
    try await execute(
      "INSERT INTO writes (received, member, client, type, id, fields) VALUES (?, ?, ?, ?, ?, ?)",
      [
        .integer(arrival.time), .text(arrival.member), .text(arrival.client),
        .text(write.type.rawValue), .text(write.id.uuidString),
        .text(String(decoding: fields, as: UTF8.self)),
      ]
    )
  }

  // Drops the events and writes received before `cutoff`, in milliseconds since the Unix epoch.
  func dropHistory(receivedBefore cutoff: Int) async throws {
    for table in ["events", "writes"] {
      try await execute("DELETE FROM \(table) WHERE received < ?", [.integer(cutoff)])
    }
  }

  private static func json(_ value: FieldValue) throws -> SQLiteData {
    .text(String(decoding: try JSONEncoder.sorted.encode(JSONValue(value)), as: UTF8.self))
  }

  private static func wire(type: String, id: String, fields: SQLiteData?) throws -> WireRecord {
    guard let text = fields?.string else { throw StoreError.unreadableRecord }
    do {
      return WireRecord(
        type: type,
        id: id,
        fields: try JSONDecoder().decode([String: WireField].self, from: Data(text.utf8))
      )
    } catch {
      throw StoreError.unreadableRecord
    }
  }
}

extension JSONEncoder {
  // An encoder whose output is the same for the same value.
  static var sorted: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }
}
