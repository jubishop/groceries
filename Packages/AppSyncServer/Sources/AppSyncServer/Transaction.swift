import AppSync
import Foundation
import SQLiteNIO
import Synchronization

// The statements a store transaction runs. An app's own code reads and erases records and uses its
// own tables through it.
public final class Transaction: Sendable {
  let feeds: SyncFeeds
  let definition: SyncDefinition
  // Tells the app of a record erased.
  let recordErased: ErasureHook
  private let connection: SQLiteConnection
  private let moved = Mutex<Set<String>>([])

  typealias ErasureHook = @Sendable (RecordErasure, Transaction) async throws -> Void

  init(
    connection: SQLiteConnection,
    definition: SyncDefinition,
    recordErased: @escaping ErasureHook
  ) {
    self.connection = connection
    self.definition = definition
    self.recordErased = recordErased
    feeds = definition.feeds
  }

  @discardableResult
  public func execute(_ statement: String, _ binds: [SQLiteData] = []) async throws -> [SQLiteRow] {
    try await connection.query(statement, binds)
  }

  // The server's copy of a record, or nil when it has none.
  public func record(_ type: RecordType, _ id: UUID) async throws -> SyncRecord? {
    let row =
      try await execute(
        "SELECT id, fields FROM records WHERE type = ? AND id = ?",
        [.text(type.rawValue), .text(id.uuidString)]
      )
      .first
    return try row.map { try record(type, $0) }
  }

  // The server's copy of every record of a type, deleted ones included, by ID.
  public func records(_ type: RecordType) async throws -> [SyncRecord] {
    try await execute(
      "SELECT id, fields FROM records WHERE type = ? ORDER BY id",
      [.text(type.rawValue)]
    )
    .map { try record(type, $0) }
  }

  private func record(_ type: RecordType, _ row: SQLiteRow) throws -> SyncRecord {
    guard let id = row.column("id")?.string else { throw StoreError.unreadableRecord }
    let wire = try Self.wire(type: type.rawValue, id: id, fields: row.column("fields"))
    let record: SyncRecord?
    do {
      record = try SyncRecord(pulled: wire, in: definition)
    } catch {
      throw StoreError.unreadableRecord
    }
    guard let record else { throw StoreError.unreadableRecord }
    return record
  }

  static func wire(type: String, id: String, fields: SQLiteData?) throws -> WireRecord {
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

  // The rows that statements have changed since the connection opened.
  func totalChanges() async throws -> Int {
    try await execute("SELECT total_changes() AS changes").first?.column("changes")?.integer ?? 0
  }

  // The names of the feeds whose `head` the transaction has moved.
  var movedFeeds: Set<String> { moved.withLock { $0 } }

  func markMoved(_ feed: String) {
    moved.withLock { _ = $0.insert(feed) }
  }
}

extension Transaction {
  // The address of every photo that a record names, live or deleted, whichever feeds carry it.
  func photoAddresses() async throws -> Set<String> {
    var addresses: Set<String> = []
    for type in definition.types {
      for field in type.photoFields {
        let rows = try await execute(
          """
          SELECT DISTINCT json_extract(fields, '$.\(field.rawValue).value') AS photo FROM records
          WHERE type = ? AND json_type(fields, '$.\(field.rawValue).value') = 'text'
          """,
          [.text(type.rawValue)]
        )
        addresses.formUnion(rows.compactMap { $0.column("photo")?.string })
      }
    }
    return addresses
  }

  // Whether a feed of an app with a rule carries a record that names a photo.
  func carriesPhoto(_ address: String, in feed: String) async throws -> Bool {
    for type in definition.types {
      for field in type.photoFields {
        let rows = try await execute(
          """
          SELECT 1 FROM entries JOIN records USING (type, id)
          WHERE feed = ? AND removed = 0 AND type = ?
            AND json_extract(fields, '$.\(field.rawValue).value') = ? LIMIT 1
          """,
          [.text(feed), .text(type.rawValue), .text(address)]
        )
        if !rows.isEmpty { return true }
      }
    }
    return false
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
