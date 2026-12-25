import Foundation
import GRDB
import GroceriesSync

// The household's list on this phone: what the app reads from its database, and the person's edits
// to it. Each edit is one user action, which stamps its writes with one clock and merges them
// into the record tables with the shared merge in one transaction.
public struct Household: Sendable {
  public enum Failure: Error, Equatable, LocalizedError {
    // No name has been entered on this phone, so it has no member to stamp clocks with.
    case unnamed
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
      case .unnamed: "Enter your name first."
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
  // What happens in the app from its launch on.
  public let events: EventLog
  public let screens: ScreenTrail

  public init(database: AppDatabase, time: TimeSource) {
    self.database = database
    self.time = time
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

  // This phone's member, or nil before the person enters a name.
  static func member(_ db: Database) throws -> Member? {
    guard let state = try SyncState.fetch(db),
      let record = try RecordColumns.fetch(.member, id: state.memberID, in: db)
    else { return nil }
    return Member(id: state.memberID, name: record.string(.name))
  }

  // Sets the member's name. The first name entered on this phone makes its member.
  public func setName(_ text: String) throws {
    let name = Names.trimmed(text)
    guard SyncLimits.memberName.contains(name.count) else { throw Failure.invalidName }
    try edit(makingMember: true) { edit in
      edit.write(.member, edit.member, [.name: .string(name)])
    }
  }

  // Runs one user action in one transaction: it stamps a new clock, lets `body` read the database
  // and make the action's writes, merges them into the record tables, appends them to the outbox
  // for sync to push, raises `latest`, and writes the events `body` recorded. Every local edit, of any
  // record type, goes through here, so each reaches the server. One no person made, such as a guess at
  // an item's art, isn't counted among the edits that wait to sync.
  @discardableResult
  func edit<Result>(
    makingMember: Bool = false,
    byPerson: Bool = true,
    _ body: (inout Edit) throws -> Result
  ) throws -> Result {
    let now = time.milliseconds
    return try database.writer.write { db in
      var state: SyncState
      if let saved = try SyncState.fetch(db) {
        state = saved
      } else if makingMember {
        state = SyncState(memberID: UUID(), latest: LatestClock())
      } else {
        throw Failure.unnamed
      }
      let clock = state.latest.next(now: now, member: state.memberID)
      var edit = Edit(db: db, clock: clock, member: state.memberID, now: now)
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

// The person this phone belongs to: their opaque ID and the name the household sees.
struct Member: Equatable {
  let id: UUID
  let name: String
}

// One user action's writes, all stamped with its clock except those it writes with the zero clock,
// immutable fields and first-seen guesses, guesses at an item's art, and those that keep an earlier
// write's clock.
struct Edit {
  let db: Database
  let clock: SyncClock
  let member: UUID
  // Milliseconds since the Unix epoch when the action began, as `addedAt` holds.
  let now: Int
  // What to record of the action, in the order it happened.
  private(set) var events: [(kind: EventKind, details: EventDetails)] = []
  private var order: [RecordKey] = []
  private var records: [RecordKey: SyncRecord] = [:]

  init(db: Database, clock: SyncClock, member: UUID, now: Int) {
    self.db = db
    self.clock = clock
    self.member = member
    self.now = now
  }

  var zero: SyncClock { .zero(member: member) }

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
