import AppSync
import AppSyncPhone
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

  fileprivate static func event(
    _ row: Row,
    from member: UUID,
    on phone: UUID
  ) -> SyncRecord? {
    guard let session = UUID(uuidString: row["session"]), let payload = object(row["payload"])
    else { return nil }
    let number: Int = row["number"]
    var values: [FieldName: FieldValue] = [
      .session: .id(session), .number: .integer(number), .memberID: .id(member),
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
    String(decoding: try JSONEncoder().encode(details.compactMapValues(\.self)), as: UTF8.self)
  }

  private static func object(_ text: String) -> [String: JSONValue]? {
    do {
      return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    } catch {
      return nil
    }
  }
}

// Sends the events that wait.
extension EventLog: ApartQueue {
  public func next(from member: UUID, on phone: UUID, in db: Database) throws -> ApartBatch? {
    let waiting = try Row.fetchCursor(db, sql: "SELECT * FROM waitingEvent ORDER BY seq")
    var batch = try PushBatch(bytes: WaitingEvents.pushBytes)
    var rows: [Int64] = []
    while let row = try waiting.next() {
      // A row that can't be read goes with the rest, or it would hold them up for good.
      if let event = WaitingEvents.event(row, from: member, on: phone), try !batch.add(event) {
        return ApartBatch(push: batch, rows: rows, more: true)
      }
      rows.append(row["seq"])
    }
    return rows.isEmpty ? nil : ApartBatch(push: batch, rows: rows, more: false)
  }

  public func remove(_ batch: ApartBatch, in db: Database) throws {
    let delete = try db.makeStatement(sql: "DELETE FROM waitingEvent WHERE seq = ?")
    for seq in batch.rows { try delete.execute(arguments: [seq]) }
  }
}

// Records what sync did.
extension EventLog: SyncObserver {
  // How many arrivals the event about a cycle lists.
  private static let mostArrivals = 100

  // A cycle that moved nothing and didn't fail says nothing.
  public func cycleEnded(_ report: CycleReport) {
    guard report.failure != nil || report.pushed > 0 || report.pulled > 0 else { return }
    // How long the oldest edit had waited once it was through, and how long other phones' edits took
    // to get here, each by when it made the latest among what changed in its record.
    let waited = report.edits.compactMap { edit in
      edit.record.latestEdit.map { edit.at - $0.time }
    }
    let arrivals = report.news
      .compactMap { news in
        news.record.latestEdit.map { latest in
          JSONValue.details([
            "type": .string(news.record.type.rawValue), "id": .id(news.record.id),
            "took": .integer(news.at - latest.time),
          ])
        }
      }
      .prefix(Self.mostArrivals)
    record(
      .sync,
      [
        "cause": .string(report.cause.rawValue), "took": .milliseconds(report.took),
        "pushed": .integer(report.pushed), "pulled": .integer(report.pulled),
        "oldestEditWaited": waited.max().map(JSONValue.integer),
        "arrivals": arrivals.isEmpty ? nil : .array(Array(arrivals)),
        "failure": report.failure.map(JSONValue.string),
      ]
    )
  }

  public func photoMoved(_ report: PhotoReport) {
    record(
      .photo,
      [
        "direction": .string(report.direction.rawValue), "took": .milliseconds(report.took),
        "bytes": report.bytes.map(JSONValue.integer),
        "failure": report.failure.map(JSONValue.string),
      ]
    )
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
