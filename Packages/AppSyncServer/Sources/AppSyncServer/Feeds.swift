import AppSync
import Foundation
import SQLiteNIO

// A feed's position: its ID and `head`, the last sequence number it gave.
struct Feed {
  let id: UUID
  let head: Int

  // The ETag of a pull whose page read this position.
  var entityTag: String { FeedCursor(feedID: id, seq: head).entityTag }

  // Whether a pull can continue from `cursor`, which it can't after the feed restarted, for another
  // feed's, or for a position past `head`, as after a restore that skipped rotating the feeds.
  func continues(_ cursor: FeedCursor) -> Bool {
    cursor.feedID == id && cursor.seq <= head
  }
}

// What a feed says of one record, at its place in the feed.
struct FeedEntry {
  enum Content {
    case record(WireRecord)
    case removal(WireKey)
  }

  let content: Content
  let seq: Int
}

// The feeds' statements. An app with one feed keeps its position in `metadata` and each record's
// place beside the record. An app with a rule keeps both in `feeds` and `entries`.
extension Transaction {
  // Makes the feeds that the database lacks.
  func makeFeeds() async throws {
    guard feeds.haveRule else {
      try await execute(
        "INSERT OR IGNORE INTO metadata (singleton, feed_id, head) VALUES (1, ?, 0)",
        [.text(UUID().uuidString)]
      )
      return
    }
    for name in feeds.names {
      try await execute(
        "INSERT OR IGNORE INTO feeds (name, id, head) VALUES (?, ?, 0)",
        [.text(name), .text(UUID().uuidString)]
      )
    }
  }

  func feed(_ name: String) async throws -> Feed {
    let rows =
      feeds.haveRule
      ? try await execute("SELECT id, head FROM feeds WHERE name = ?", [.text(name)])
      : try await execute("SELECT feed_id AS id, head FROM metadata WHERE singleton = 1")
    guard let row = rows.first, let text = row.column("id")?.string,
      let id = UUID(uuidString: text),
      let head = row.column("head")?.integer
    else { throw StoreError.missingFeed }
    return Feed(id: id, head: head)
  }

  // Gives every feed a new ID, returning them by the feeds' names.
  func rotateFeeds() async throws -> [(name: String, id: UUID)] {
    var rotated: [(name: String, id: UUID)] = []
    for name in feeds.names {
      let id = UUID()
      if feeds.haveRule {
        try await execute(
          "UPDATE feeds SET id = ? WHERE name = ?",
          [.text(id.uuidString), .text(name)]
        )
      } else {
        try await execute(
          "UPDATE metadata SET feed_id = ? WHERE singleton = 1",
          [.text(id.uuidString)]
        )
      }
      rotated.append((name, id))
    }
    return rotated
  }

  // Saves a record that a merge changed, and gives it the next place in each feed that carries it.
  // A feed that carried it and no longer does gets its removal instead.
  func save(_ record: SyncRecord) async throws {
    let fields = SQLiteData.text(
      String(decoding: try JSONEncoder.sorted.encode(WireRecord(record).fields), as: UTF8.self)
    )
    let key: [SQLiteData] = [.text(record.type.rawValue), .text(record.id.uuidString)]
    guard feeds.haveRule else {
      try await execute(
        """
        INSERT INTO records (type, id, fields, seq) VALUES (?, ?, ?, ?)
        ON CONFLICT (type, id) DO UPDATE SET fields = excluded.fields, seq = excluded.seq
        """,
        key + [fields, .integer(try await nextPlace(in: feeds.names[0]))]
      )
      return
    }
    try await execute(
      """
      INSERT INTO records (type, id, fields) VALUES (?, ?, ?)
      ON CONFLICT (type, id) DO UPDATE SET fields = excluded.fields
      """,
      key + [fields]
    )
    for feed in feeds.names {
      if feeds.carries(record, in: feed) {
        try await enter(record.key, in: feed, removed: false)
      } else if try await entry(of: record.key, in: feed)?.removed == false {
        try await enter(record.key, in: feed, removed: true)
      }
    }
  }

  // Erases records for good, from the server and, as each syncs, from every phone. Each feed that
  // carries one gets its removal instead, which stays, so that when a phone pushes the record again,
  // the server stores nothing. The app hears of each. Nothing comes of a record that the server
  // doesn't have. It needs a write transaction, and an app with a rule for its feeds.
  public func erase(_ keys: [RecordKey]) async throws {
    try await erase(keys, askedBy: nil)
  }

  func erase(_ keys: [RecordKey], askedBy arrival: Arrival?) async throws {
    guard feeds.haveRule else { throw StoreError.cannotErase }
    var erased: [SyncRecord] = []
    for key in keys {
      guard let record = try await record(key.type, key.id) else { continue }
      let name: [SQLiteData] = [.text(key.type.rawValue), .text(key.id.uuidString)]
      // Every feed that the database has, since one that this release doesn't know, as after a
      // deployment that rolled back, would be left with an entry for a record that is gone.
      let carriers = try await execute(
        """
        SELECT feed FROM entries
        WHERE feed IN (SELECT name FROM feeds) AND type = ? AND id = ? AND removed = 0
        """,
        name
      )
      for row in carriers {
        guard let feed = row.column("feed")?.string else { throw StoreError.unreadableRecord }
        try await enter(key, in: feed, removed: true)
      }
      try await execute("DELETE FROM records WHERE type = ? AND id = ?", name)
      erased.append(record)
    }
    for record in erased {
      try await recordErased(RecordErasure(record: record, arrival: arrival), self)
    }
  }

  // Drops the entries of an erased record from every feed but one, whose removal goes on saying that
  // it was erased. Only for a record that no phone can have pulled from the others.
  func forget(_ key: RecordKey, exceptIn feed: String) async throws {
    try await execute(
      """
      DELETE FROM entries
      WHERE feed IN (SELECT name FROM feeds WHERE name != ?) AND type = ? AND id = ?
      """,
      [.text(feed), .text(key.type.rawValue), .text(key.id.uuidString)]
    )
  }

  // Whether a record that isn't stored was erased, which leaves its removal in each feed that carried
  // it. A record that the server never held, or that a restored backup lacks, has no entry in any
  // feed, and one that a feed only stopped carrying is still stored. With one feed, nothing tells.
  func wasErased(_ key: RecordKey) async throws -> Bool {
    guard feeds.haveRule else { return false }
    let entries = try await execute(
      """
      SELECT 1 FROM entries WHERE feed IN (SELECT name FROM feeds) AND type = ? AND id = ? LIMIT 1
      """,
      [.text(key.type.rawValue), .text(key.id.uuidString)]
    )
    return !entries.isEmpty
  }

  // Makes sure a phone hears that its feed doesn't carry a record it pushed, since it may hold a
  // copy. The feed gets a removal unless it has one that the phone's next pull brings.
  func remove(_ key: RecordKey, from feed: String, pulledTo cursor: FeedCursor?) async throws {
    if let entry = try await entry(of: key, in: feed), entry.removed, entry.seq > cursor?.seq ?? 0 {
      return
    }
    try await enter(key, in: feed, removed: true)
  }

  // Up to `limit` entries after place `seq` in a feed, in order.
  func entries(in feed: String, after seq: Int, limit: Int) async throws -> [FeedEntry] {
    let rows =
      feeds.haveRule
      ? try await execute(
        """
        SELECT type, id, fields, seq, removed FROM entries LEFT JOIN records USING (type, id)
        WHERE feed = ? AND seq > ? ORDER BY seq LIMIT ?
        """,
        [.text(feed), .integer(seq), .integer(limit)]
      )
      : try await execute(
        """
        SELECT type, id, fields, seq, 0 AS removed FROM records WHERE seq > ? ORDER BY seq LIMIT ?
        """,
        [.integer(seq), .integer(limit)]
      )
    return try rows.map { row in
      guard let type = row.column("type")?.string, let id = row.column("id")?.string,
        let seq = row.column("seq")?.integer, let removed = row.column("removed")?.integer
      else { throw StoreError.unreadableRecord }
      return FeedEntry(
        content: removed == 0
          ? .record(try Self.wire(type: type, id: id, fields: row.column("fields")))
          : .removal(WireKey(type: type, id: id)),
        seq: seq
      )
    }
  }

  // Adds the entries that the feeds' rule asks for and doesn't have, over every stored record.
  func applyFeedRule() async throws {
    guard feeds.haveRule else { return }
    try await makeFeeds()
    for type in definition.typesInFeeds {
      for record in try await records(type) {
        for feed in feeds.names {
          let isCarried = try await entry(of: record.key, in: feed)?.removed == false
          let isCarriedNow = feeds.carries(record, in: feed)
          if isCarried != isCarriedNow {
            try await enter(record.key, in: feed, removed: !isCarriedNow)
          }
        }
      }
    }
  }

  private func entry(
    of key: RecordKey,
    in feed: String
  ) async throws -> (removed: Bool, seq: Int)? {
    let row =
      try await execute(
        "SELECT removed, seq FROM entries WHERE feed = ? AND type = ? AND id = ?",
        [.text(feed), .text(key.type.rawValue), .text(key.id.uuidString)]
      )
      .first
    guard let row else { return nil }
    guard let removed = row.column("removed")?.integer, let seq = row.column("seq")?.integer else {
      throw StoreError.unreadableRecord
    }
    return (removed != 0, seq)
  }

  // Puts a record or its removal at a feed's next place, in place of its entry there.
  private func enter(_ key: RecordKey, in feed: String, removed: Bool) async throws {
    try await execute(
      """
      INSERT INTO entries (feed, type, id, seq, removed) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT (feed, type, id) DO UPDATE SET seq = excluded.seq, removed = excluded.removed
      """,
      [
        .text(feed), .text(key.type.rawValue), .text(key.id.uuidString),
        .integer(try await nextPlace(in: feed)), .integer(removed ? 1 : 0),
      ]
    )
  }

  // Moves a feed's `head` on by one and returns it.
  private func nextPlace(in feed: String) async throws -> Int {
    let rows =
      feeds.haveRule
      ? try await execute(
        "UPDATE feeds SET head = head + 1 WHERE name = ? RETURNING head",
        [.text(feed)]
      )
      : try await execute(
        "UPDATE metadata SET head = head + 1 WHERE singleton = 1 RETURNING head"
      )
    guard let head = rows.first?.column("head")?.integer else { throw StoreError.missingFeed }
    markMoved(feed)
    return head
  }
}
