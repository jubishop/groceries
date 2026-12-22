import Foundation
import GRDB
import GroceriesSync

// The photos this phone keeps in its database so they show offline: each JPEG by its address, and
// whether it has reached the server. One this phone took or picked waits to upload until then.
enum HeldPhotos {
  // Keeps a photo the person chose, to upload. One the phone already holds stays as it is.
  static func keep(_ photo: PreparedPhoto, in db: Database) throws {
    try insert(photo.address, photo.jpeg, uploaded: false, in: db)
  }

  // Keeps a photo the server sent.
  static func save(downloaded jpeg: Data, address: String, in db: Database) throws {
    try insert(address, jpeg, uploaded: true, in: db)
  }

  static func jpeg(_ address: String, in db: Database) throws -> Data? {
    try Data.fetchOne(db, sql: "SELECT jpeg FROM photo WHERE address = ?", arguments: [address])
  }

  static func addresses(_ db: Database) throws -> Set<String> {
    try String.fetchSet(db, sql: "SELECT address FROM photo")
  }

  // Whether the phone holds this photo and the server might not yet.
  static func isWaiting(_ address: String, in db: Database) throws -> Bool {
    try Bool.fetchOne(
      db,
      sql: "SELECT NOT uploaded FROM photo WHERE address = ?",
      arguments: [address]
    ) ?? false
  }

  // The photos waiting to upload, the first kept first.
  static func waiting(_ db: Database) throws -> [String] {
    try String.fetchAll(db, sql: "SELECT address FROM photo WHERE NOT uploaded ORDER BY rowid")
  }

  static func markUploaded(_ address: String, in db: Database) throws {
    try db.execute(sql: "UPDATE photo SET uploaded = 1 WHERE address = ?", arguments: [address])
  }

  // Has a photo the server turned out to lack upload again, and returns whether the phone holds it.
  static func uploadAgain(_ address: String, in db: Database) throws -> Bool {
    try db.execute(sql: "UPDATE photo SET uploaded = 0 WHERE address = ?", arguments: [address])
    return db.changesCount > 0
  }

  // The photos that live items name and the phone doesn't hold.
  static func missing(_ db: Database) throws -> [String] {
    try String.fetchAll(
      db,
      sql: """
        SELECT DISTINCT photo FROM item
        WHERE photo IS NOT NULL AND deleted IS NOT 1 AND photo NOT IN (SELECT address FROM photo)
        ORDER BY photo
        """
    )
  }

  // Whether the phone holds a photo that no item names, live or deleted.
  static func hasUnused(_ db: Database) throws -> Bool {
    try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM photo WHERE \(unused))") ?? false
  }

  // Deletes the photos that no item names, with the writes that wait for them to upload: a later
  // write replaced each of those.
  static func deleteUnused(_ db: Database) throws {
    for address in try String.fetchAll(db, sql: "SELECT address FROM photo WHERE \(unused)") {
      try db.execute(sql: "DELETE FROM photo WHERE address = ?", arguments: [address])
      try Outbox.remove(naming: address, in: db)
    }
  }

  private static let unused = "address NOT IN (SELECT photo FROM item WHERE photo IS NOT NULL)"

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
