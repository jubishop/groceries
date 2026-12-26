import Foundation
import GRDB
import GroceriesSync
import Synchronization
import os

// What an event tells of. The server takes any kind, so a new one needs a change only here. The sync
// design lists what each holds.
enum EventKind: String, CaseIterable {
  // Finding the store the phone is in, and the view the list shows.
  case look, whereabouts, permission, view
  // The list.
  case checkOff, checkOffSettled, moveBack, drag, remove, clearCart, order
  // Adding items.
  case add, siri
  // Sessions, screens, and forms.
  case launch, open, leave, screenOpened, screenLeft, addressSearch, addressPick
  // How well the app works.
  case sync, photo, listShown, artGuess, artPick, error
}

// What an event holds beside its stamp. A detail without a value is left out.
typealias EventDetails = [String: JSONValue?]

// Records what happens in the app, for the household's server to keep and its owner to analyze. Every
// event is stamped with when it happened, its place in the session, and where the app last found the
// phone. The app never waits for one or fails because of one: an event about an edit is written with
// the edit, and any other off the calling thread. They wait in a table of their own, so nothing that
// follows the edits waiting to sync notices them.
public final class EventLog: Sendable {
  private struct Stamp {
    let session: UUID
    let number: Int
    let time: Int
    let location: EventDetails?
  }

  private struct State {
    var session = UUID()
    var events = 0
    var fix: (place: PhoneFix, time: Int)?
  }

  private static let logger = Logger(
    subsystem: "com.artisanalsoftware.Groceries",
    category: "events"
  )
  // From the launch on.
  let sinceLaunch = Stopwatch()
  private let writer: any DatabaseWriter
  private let time: TimeSource
  private let state = Mutex(State())

  init(writer: any DatabaseWriter, time: TimeSource) {
    self.writer = writer
    self.time = time
  }

  // Begins another session, as when the app comes back to the front. The first begins with the app.
  func startSession() {
    state.withLock { state in
      state.session = UUID()
      state.events = 0
    }
  }

  // Keeps where a look found the phone, which the events from now on hold.
  func found(_ fix: PhoneFix) {
    let now = time.milliseconds
    state.withLock { $0.fix = (fix, now) }
  }

  // Records an event that is no part of an edit.
  func record(_ kind: EventKind, _ details: EventDetails = [:]) {
    record(kind) { _ in details }
  }

  // The same, with details to read from the database, as it is once every earlier edit is in.
  func record(
    _ kind: EventKind,
    reading details: @escaping @Sendable (Database) throws -> EventDetails
  ) {
    let stamp = stamp()
    writer.asyncWriteWithoutTransaction { db in Self.write(kind, stamp, in: db) { try details(db) }
    }
  }

  // Records an event about an edit, in the edit's transaction.
  func write(_ kind: EventKind, _ details: EventDetails, in db: Database) {
    Self.write(kind, stamp(), in: db) { details }
  }

  // How long ago a time was, in milliseconds, by the app's clock.
  func milliseconds(since time: Int) -> Int { self.time.milliseconds - time }

  private func stamp() -> Stamp {
    let now = time.milliseconds
    return state.withLock { state in
      state.events += 1
      return Stamp(
        session: state.session,
        number: state.events,
        time: now,
        location: state.fix.map { fix in
          [
            // Six decimals tell places a tenth of a meter apart.
            "latitude": .number((fix.place.coordinate.latitude * 1e6).rounded() / 1e6),
            "longitude": .number((fix.place.coordinate.longitude * 1e6).rounded() / 1e6),
            "accuracy": .number(fix.place.error.rounded()),
            "age": .integer(now - fix.time),
          ]
        }
      )
    }
  }

  // An event that can't be written is lost, and the edit it was part of isn't. The log says only what
  // kind of error it was, since events hold where the phone was.
  private static func write(
    _ kind: EventKind,
    _ stamp: Stamp,
    in db: Database,
    _ details: () throws -> EventDetails
  ) {
    do {
      try db.inSavepoint {
        try WaitingEvents.append(
          kind: kind.rawValue,
          session: stamp.session,
          number: stamp.number,
          time: stamp.time,
          location: stamp.location,
          details: try details(),
          in: db
        )
        return .commit
      }
    } catch {
      let error = error as NSError
      logger.error("Lost an event: \(error.domain, privacy: .public) \(error.code)")
    }
  }
}

// The events that wait to reach the server, oldest first.
enum WaitingEvents {
  // How many the phone keeps, dropping the oldest. A phone makes a few hundred on a busy day.
  static let limit: Int64 = 20_000
  // The bytes of one push, which a weak signal gets through well before the push times out.
  static let pushBytes = 64 * 1024

  static func append(
    kind: String,
    session: UUID,
    number: Int,
    time: Int,
    location: EventDetails?,
    details: EventDetails,
    in db: Database
  ) throws {
    let insert = try db.cachedStatement(
      sql: """
        INSERT INTO waitingEvent (session, number, time, kind, location, payload)
        VALUES (?, ?, ?, ?, ?, ?)
        """
    )
    try insert.execute(arguments: [
      session.uuidString, number, time, kind, try location.map(json), try json(details),
    ])
    let trim = try db.cachedStatement(sql: "DELETE FROM waitingEvent WHERE seq <= ?")
    try trim.execute(arguments: [db.lastInsertedRowID - limit])
  }

  // The oldest events as one push, by who uses this phone, with the rows they come from and whether
  // more wait after them, or nil when none waits.
  static func nextBatch(
    _ db: Database,
    from member: Member,
    on phone: UUID
  ) throws -> (batch: PushBatch, rows: [Int64], more: Bool)? {
    let waiting = try Row.fetchCursor(db, sql: "SELECT * FROM waitingEvent ORDER BY seq")
    var batch = try PushBatch(cursor: nil, bytes: pushBytes)
    var rows: [Int64] = []
    while let row = try waiting.next() {
      // A row that can't be read goes with the rest, or it would hold them up for good.
      if let event = event(row, from: member, on: phone), try !batch.add(event) {
        return (batch, rows, true)
      }
      rows.append(row["seq"])
    }
    return rows.isEmpty ? nil : (batch, rows, false)
  }

  static func remove(_ rows: [Int64], in db: Database) throws {
    let delete = try db.makeStatement(sql: "DELETE FROM waitingEvent WHERE seq = ?")
    for seq in rows { try delete.execute(arguments: [seq]) }
  }

  private static func event(
    _ row: Row,
    from member: Member,
    on phone: UUID
  ) -> SyncRecord? {
    guard let session = UUID(uuidString: row["session"]), let payload = object(row["payload"])
    else { return nil }
    let number: Int = row["number"]
    var values: [FieldName: FieldValue] = [
      .session: .id(session), .number: .integer(number), .memberID: .id(member.id),
      .happenedAt: .integer(row["time"]), .kind: .string(row["kind"]), .payload: .object(payload),
    ]
    if let text: String = row["location"] {
      guard let location = object(text) else { return nil }
      values[.location] = .object(location)
    }
    return SyncRecord(
      type: .event,
      id: RecordID.event(in: session, number: number),
      fields: values.mapValues { SyncField($0, clock: .zero(phone: phone)) }
    )
  }

  private static func json(_ details: EventDetails) throws -> String {
    String(decoding: try SyncJSON.encode(details.compactMapValues(\.self)), as: UTF8.self)
  }

  private static func object(_ text: String) -> [String: JSONValue]? {
    do {
      return try SyncJSON.decode([String: JSONValue].self, from: Data(text.utf8))
    } catch {
      return nil
    }
  }
}

extension JSONValue {
  static func id(_ id: UUID) -> JSONValue { .string(id.uuidString) }

  static func ids(_ ids: some Sequence<UUID>) -> JSONValue { .array(ids.map(id)) }

  static func strings(_ strings: some Sequence<String>) -> JSONValue {
    .array(strings.map(JSONValue.string))
  }

  static func details(_ details: EventDetails) -> JSONValue {
    .object(details.compactMapValues(\.self))
  }

  // An error by its domain and code, which name what went wrong without saying to what.
  static func failure(_ error: any Error) -> JSONValue {
    let error = error as NSError
    return .string("\(error.domain) \(error.code)")
  }

  // Milliseconds, to a tenth.
  static func milliseconds(_ duration: Duration) -> JSONValue {
    .number((duration / .milliseconds(1) * 10).rounded() / 10)
  }
}

// How long something takes.
struct Stopwatch {
  private let start = ContinuousClock.now

  var elapsed: JSONValue { .milliseconds(ContinuousClock.now - start) }
}
