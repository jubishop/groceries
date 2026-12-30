import AppSync
import Foundation
import GRDB

// The photos this phone keeps in its database so they show offline: each JPEG by its address, and
// whether it has reached the server. One this phone took or picked waits to upload until then.
public enum HeldPhotos {
  // Keeps a photo the person chose, to upload, in the edit that names it in a record. `address` is
  // `PhotoAddress.of` the JPEG, which has to fit `SyncLimits.photoBytes` and `photoEdge`. One the
  // phone already holds stays as it is.
  public static func keep(_ jpeg: Data, address: String, in db: Database) throws {
    try insert(address, jpeg, uploaded: false, in: db)
  }

  public static func jpeg(_ address: String, in db: Database) throws -> Data? {
    try Data.fetchOne(db, sql: "SELECT jpeg FROM photo WHERE address = ?", arguments: [address])
  }

  // Every photo the phone holds.
  public static func addresses(_ db: Database) throws -> Set<String> {
    try String.fetchSet(db, sql: "SELECT address FROM photo")
  }

  // Keeps a photo the server sent, unless every record that named it went while it was on its way,
  // as when the person's feed stopped carrying one.
  static func save(
    downloaded jpeg: Data,
    address: String,
    _ db: Database,
    in definition: SyncDefinition
  ) throws {
    guard try isNamed(address, liveOnly: true, db, in: definition) else { return }
    try insert(address, jpeg, uploaded: true, in: db)
  }

  // Whether the phone holds this photo and the server might not yet.
  static func isWaiting(_ address: String, in db: Database) throws -> Bool {
    try Bool.fetchOne(
      db,
      sql: "SELECT NOT uploaded FROM photo WHERE address = ?",
      arguments: [address]
    ) ?? false
  }

  // The photos waiting to upload, the first kept first, but for any that waits only for records that
  // the phone erased. Those upload once the server has kept one.
  static func waiting(_ db: Database, in definition: SyncDefinition) throws -> [String] {
    let waiting = try String.fetchAll(
      db,
      sql: "SELECT address FROM photo WHERE NOT uploaded ORDER BY rowid"
    )
    let erased = try Outbox.erased(db, in: definition)
    guard !erased.isEmpty else { return waiting }
    return try waiting.filter { address in
      let writes = try Outbox.writes(naming: address, db, in: definition)
      return writes.isEmpty || writes.contains { !erased.contains($0.write.key) }
    }
  }

  static func markUploaded(_ address: String, in db: Database) throws {
    try db.execute(sql: "UPDATE photo SET uploaded = 1 WHERE address = ?", arguments: [address])
  }

  // Has a photo the server turned out to lack upload again, and returns whether the phone holds it.
  static func uploadAgain(_ address: String, in db: Database) throws -> Bool {
    try db.execute(sql: "UPDATE photo SET uploaded = 0 WHERE address = ?", arguments: [address])
    return db.changesCount > 0
  }

  // The photos that live records name and the phone doesn't hold.
  static func missing(_ db: Database, in definition: SyncDefinition) throws -> [String] {
    guard let named = named(liveOnly: true, in: definition) else { return [] }
    return try String.fetchAll(
      db,
      sql: """
        SELECT address FROM (\(named)) WHERE address NOT IN (SELECT address FROM photo)
        ORDER BY address
        """
    )
  }

  static func hasUnused(_ db: Database, in definition: SyncDefinition) throws -> Bool {
    try unnamed(db, in: definition)
      .contains { address in
        let writes = try waitingWrites(naming: address, db, in: definition)
        return try writes.needed.isEmpty || !writes.replaced.isEmpty || !isWaiting(address, in: db)
      }
  }

  // Deletes the photos that no record names, live, deleted, or waiting to be erased, with the writes
  // that wait for them to upload and that a later write has replaced. A photo stays until it uploads
  // while any other write waits for it, as after the person's feed stopped carrying the record.
  static func deleteUnused(_ db: Database, in definition: SyncDefinition) throws {
    for address in try unnamed(db, in: definition) {
      let writes = try waitingWrites(naming: address, db, in: definition)
      try Outbox.remove(writes.replaced, in: db)
      if try writes.needed.isEmpty || !isWaiting(address, in: db) { try delete(address, in: db) }
    }
  }

  // Deletes a photo of a record the phone no longer holds, unless another live record names it, one
  // that waits to be erased did, or a write waits for it to upload.
  static func release(
    _ address: String,
    _ db: Database,
    in definition: SyncDefinition
  ) throws {
    if try isNamed(address, liveOnly: true, db, in: definition)
      || Outbox.erasedPhotos(db, in: definition).contains(address)
    {
      return
    }
    if try isWaiting(address, in: db),
      try !waitingWrites(naming: address, db, in: definition).needed.isEmpty
    {
      return
    }
    try delete(address, in: db)
  }

  static func deleteAll(in db: Database) throws {
    try db.execute(sql: "DELETE FROM photo")
  }

  private static func delete(_ address: String, in db: Database) throws {
    try db.execute(sql: "DELETE FROM photo WHERE address = ?", arguments: [address])
  }

  // The writes that wait for a photo to upload: the rows of those that a later write to the same
  // field has replaced, and of those still needed.
  private static func waitingWrites(
    naming address: String,
    _ db: Database,
    in definition: SyncDefinition
  ) throws -> (replaced: [Int64], needed: [Int64]) {
    var rows: (replaced: [Int64], needed: [Int64]) = ([], [])
    for (row, write) in try Outbox.writes(naming: address, db, in: definition) {
      let held = try RecordColumns.fetch(write.type, id: write.id, in: db)
      let isReplaced = write.fields.contains { name, field in
        held?.fields[name].map { $0.clock > field.clock } ?? false
      }
      if isReplaced { rows.replaced.append(row) } else { rows.needed.append(row) }
    }
    return rows
  }

  private static func unnamed(_ db: Database, in definition: SyncDefinition) throws -> [String] {
    guard let named = named(liveOnly: false, in: definition) else { return [] }
    let erased = try Outbox.erasedPhotos(db, in: definition)
    return try String.fetchAll(
      db,
      sql: "SELECT address FROM photo WHERE address NOT IN (\(named))"
    )
    .filter { !erased.contains($0) }
  }

  private static func isNamed(
    _ address: String,
    liveOnly: Bool,
    _ db: Database,
    in definition: SyncDefinition
  ) throws -> Bool {
    guard let named = named(liveOnly: liveOnly, in: definition) else { return false }
    return try Bool.fetchOne(db, sql: "SELECT ? IN (\(named))", arguments: [address]) ?? false
  }

  // A query for the address of every photo that records name, or nil when no type has photos.
  private static func named(liveOnly: Bool, in definition: SyncDefinition) -> String? {
    let queries = definition.typesInFeeds.flatMap { type in
      type.photoFields.map { field in
        let column = field.rawValue.quotedDatabaseIdentifier
        var query = """
          SELECT \(column) AS address FROM \(RecordColumns.quotedTable(type))
          WHERE \(column) IS NOT NULL
          """
        if liveOnly, type.rule(.deleted) != nil { query += " AND deleted IS NOT 1" }
        return query
      }
    }
    return queries.isEmpty ? nil : queries.joined(separator: " UNION ")
  }

  private static func insert(
    _ address: String,
    _ jpeg: Data,
    uploaded: Bool,
    in db: Database
  ) throws {
    try db.execute(
      sql: "INSERT OR IGNORE INTO photo (address, jpeg, uploaded) VALUES (?, ?, ?)",
      arguments: [address, jpeg, uploaded]
    )
  }
}
