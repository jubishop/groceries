import Foundation
import GRDB
import GroceriesSync

// The household's list on this phone: what the app reads from its database, and the person's edits
// to it. Each edit is one user action, which stamps its writes with one clock and merges them
// into the record tables with the shared merge in one transaction.
public struct Household: Sendable {
  public enum Failure: Error, Equatable, LocalizedError {
    // Nobody has chosen who uses this phone, so it has no member to credit edits to.
    case noMember
    case invalidName
    case invalidNote
    case invalidAddress
    // The item was forgotten or its entry removed or cleared, as by another phone, or neither ever
    // existed.
    case missing
    // The store was deleted, as by another phone, or never existed.
    case storeMissing

    public var errorDescription: String? {
      switch self {
      case .noMember: "Choose who you are first."
      case .invalidName: "That name is empty or too long."
      case .invalidNote: "That note is too long."
      case .invalidAddress: "That address is too long."
      case .missing: "That item is no longer there."
      case .storeMissing: "That store is no longer there."
      }
    }
  }

  let database: AppDatabase
  let time: TimeSource
  // What the app calls each member.
  public let names: MemberNames
  // What happens in the app from its launch on.
  public let events: EventLog
  public let screens: ScreenTrail

  public init(database: AppDatabase, time: TimeSource, names: MemberNames) {
    self.database = database
    self.time = time
    self.names = names
    events = EventLog(writer: database.writer, time: time)
    screens = ScreenTrail(events: events)
  }

  // Observes a value the app reads from the database, sending it at once and again whenever it
  // changes. GRDB tracks the tables `fetch` reads. The observation lasts until the cancellable it
  // returns is released.
  @MainActor
  func observe<Value: Equatable & Sendable>(
    _ fetch: @escaping @Sendable (Database) throws -> Value,
    onError: @escaping @MainActor (any Error) -> Void,
    onChange: @escaping @MainActor (Value) -> Void
  ) -> AnyDatabaseCancellable {
    ValueObservation.tracking(fetch).removeDuplicates()
      .start(in: database.writer, scheduling: .immediate, onError: onError, onChange: onChange)
  }

  func read<Value>(_ fetch: (Database) throws -> Value) throws -> Value {
    try database.writer.read(fetch)
  }

  // Who uses this phone, or nil before anyone chooses.
  static func member(_ db: Database) throws -> Member? {
    try SyncState.fetch(db)?.member
  }

  // Sets who uses this phone, whom its edits from then on credit. The first choice gives the phone its
  // ID.
  public func choose(_ member: Member) throws {
    try database.writer.write { db in
      var state =
        try SyncState.fetch(db) ?? SyncState(phoneID: UUID(), member: nil, latest: LatestClock())
      state.member = member
      try state.save(db)
    }
  }

  // Runs one user action in one transaction: it stamps a new clock, lets `body` read the database
  // and make the action's writes, merges them into the record tables, appends them to the outbox
  // for sync to push, raises `latest`, and writes the events `body` recorded. Every local edit, of any
  // record type, goes through here, so each reaches the server. One no person made, such as a guess at
  // an item's art, isn't counted among the edits that wait to sync.
  @discardableResult
  func edit<Result>(
    byPerson: Bool = true,
    _ body: (inout Edit) throws -> Result
  ) throws -> Result {
    let now = time.milliseconds
    return try database.writer.write { db in
      guard var state = try SyncState.fetch(db), let member = state.member else {
        throw Failure.noMember
      }
      let clock = state.latest.next(now: now, phone: state.phoneID)
      var edit = Edit(db: db, clock: clock, member: member, now: now)
      let result = try body(&edit)
      let writes = edit.writes
      for write in writes {
        try RecordColumns.merge(write, in: db)
        state.latest.observe(write)
      }
      if !writes.isEmpty { try state.save(db) }
      try Outbox.append(writes, byPerson: byPerson, in: db)
      for event in edit.events { events.write(event.kind, event.details, in: db) }
      return result
    }
  }
}

// One user action's writes, all stamped with its clock except those it writes with the zero clock,
// immutable fields and first-seen guesses, guesses at an item's art, and those that keep an earlier
// write's clock.
struct Edit {
  let db: Database
  let clock: SyncClock
  // Who made the edit.
  let member: Member
  // Milliseconds since the Unix epoch when the action began, as `addedAt` holds.
  let now: Int
  // What to record of the action, in the order it happened.
  private(set) var events: [(kind: EventKind, details: EventDetails)] = []
  private var order: [RecordKey] = []
  private var records: [RecordKey: SyncRecord] = [:]

  init(db: Database, clock: SyncClock, member: Member, now: Int) {
    self.db = db
    self.clock = clock
    self.member = member
    self.now = now
  }

  // The phone the edit was made on.
  var phone: UUID { clock.phone }

  var zero: SyncClock { .zero(phone: phone) }

  // The action's writes, one per record, in the order the action first wrote each record.
  var writes: [SyncRecord] { order.compactMap { records[$0] } }

  // Writes fields of a record, with the action's clock unless another is given. A later write of
  // the same field in one action replaces the earlier one.
  mutating func write(
    _ type: RecordType,
    _ id: UUID,
    _ values: [FieldName: FieldValue],
    clock: SyncClock? = nil
  ) {
    let key = RecordKey(type: type, id: id)
    let stamp = clock ?? self.clock
    var record = records[key] ?? SyncRecord(type: type, id: id)
    if records[key] == nil { order.append(key) }
    for (field, value) in values {
      record.fields[field] = SyncField(value, clock: stamp)
    }
    records[key] = record
  }

  mutating func record(_ kind: EventKind, _ details: EventDetails) {
    events.append((kind, details))
  }

  func fetch(_ type: RecordType, _ id: UUID) throws -> SyncRecord? {
    try RecordColumns.fetch(type, id: id, in: db)
  }
}

struct RecordKey: Hashable {
  let type: RecordType
  let id: UUID
}
