import AppSync
import AppSyncServer
import Foundation
import GroceriesSync
import SQLiteNIO

// The household's server: the shared lists, and what happened in the app, for the owner to analyze.
public struct GroceriesServer: ServerApp {
  // How long events and writes stay, enough to compare a season with the year before.
  static let historyDays = 400

  public let definition = groceries

  // The records that held members' names, which builds through 23 push. Every later build holds the
  // names itself. An older one would ask for its person's name again if the server rejected them.
  public let retiredTypes: Set<String> = ["member"]

  public let migrations: [Migration] = [
    .syncTables,
    // `events` as phones recorded them, and `writes`, each write that a merge took, as it arrived.
    // Times are in milliseconds since the Unix epoch, and `received` is the server's.
    Migration(
      """
      CREATE TABLE events (
        session TEXT NOT NULL,
        number INTEGER NOT NULL,
        member TEXT NOT NULL,
        time INTEGER NOT NULL,
        kind TEXT NOT NULL,
        location TEXT,
        payload TEXT NOT NULL,
        received INTEGER NOT NULL,
        PRIMARY KEY (session, number)
      ) WITHOUT ROWID
      """,
      """
      CREATE TABLE writes (
        received INTEGER NOT NULL,
        member TEXT NOT NULL,
        client TEXT NOT NULL,
        type TEXT NOT NULL,
        id TEXT NOT NULL,
        fields TEXT NOT NULL
      )
      """
    ),
    // The members are fixed, and the app holds their names, so no record does. This also drops the
    // members that checks of production's server made. Should a deployment roll back, each phone
    // registers its member again.
    Migration("DELETE FROM records WHERE type = 'member'"),
  ]

  public init() {}

  // Keeps a write that a merge took, as it arrived.
  public func recordChanged(_ change: RecordChange, in transaction: Transaction) async throws {
    let (write, arrival) = (change.pushed, change.arrival)
    try await transaction.execute(
      "INSERT INTO writes (received, member, client, type, id, fields) VALUES (?, ?, ?, ?, ?, ?)",
      [
        .integer(arrival.time), .text(arrival.member.uuidString),
        .text(arrival.client.description), .text(write.type.rawValue), .text(write.id.uuidString),
        try Self.json(WireRecord(write).fields),
      ]
    )
  }

  // Keeps an event as its phone recorded it. One pushed again adds nothing.
  public func keep(
    _ event: SyncRecord,
    from arrival: Arrival,
    in transaction: Transaction
  ) async throws {
    guard let session = event.id(.session), let number = event.integer(.number),
      let member = event.id(.memberID), let time = event.integer(.happenedAt)
    else { throw RejectionReason.invalidValue }
    var location = SQLiteData.null
    if let known = event.fields[.location] { location = try Self.json(JSONValue(known.value)) }
    try await transaction.execute(
      """
      INSERT OR IGNORE INTO events
        (session, number, member, time, kind, location, payload, received)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      """,
      [
        .text(session.uuidString), .integer(number), .text(member.uuidString), .integer(time),
        .text(event.string(.kind)), location, try Self.json(JSONValue(event.value(.payload))),
        .integer(arrival.time),
      ]
    )
  }

  // Each day, drops the events and writes past their time.
  public func services(on server: Server) -> [ServerService] {
    [
      .daily("history sweep", on: server) {
        let cutoff = server.clock.milliseconds - Self.historyDays * 86_400_000
        try await server.write { transaction in
          for table in ["events", "writes"] {
            try await transaction.execute(
              "DELETE FROM \(table) WHERE received < ?",
              [.integer(cutoff)]
            )
          }
        }
      }
    ]
  }

  private static func json(_ value: some Encodable) throws -> SQLiteData {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return .text(String(decoding: try encoder.encode(value), as: UTF8.self))
  }
}
