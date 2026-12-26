import AppSync
import AppSyncPhone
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

  // The records, and the edits to them that wait to sync.
  public let store: PhoneStore
  // What the app calls each member.
  public let names: MemberNames
  // What happens in the app from its launch on.
  public let events: EventLog
  public let screens: ScreenTrail

  // `device` is what iOS identifies this phone by, or nil when it gives nothing, by which the store
  // tells a database copied from another phone.
  public init(
    database: AppDatabase,
    device: UUID?,
    time: TimeSource,
    names: MemberNames
  ) throws {
    store = try PhoneStore(groceries, writer: database.writer, device: device, time: time)
    self.names = names
    events = EventLog(writer: database.writer, time: time)
    screens = ScreenTrail(events: events)
  }

  var time: TimeSource { store.time }

  // Who uses this phone, or nil before anyone chooses.
  static func member(_ db: Database) throws -> Member? {
    try SyncState.fetch(db)?.member.flatMap { Member(id: $0) }
  }

  // Sets who uses this phone, whom its edits from then on credit.
  public func choose(_ member: Member) throws {
    try store.choose(member.id)
  }

  // Runs one user action in one transaction, as `PhoneStore.edit` does, with the events `body`
  // recorded.
  @discardableResult
  func edit<Result>(
    byPerson: Bool = true,
    _ body: (inout Edit) throws -> Result
  ) throws -> Result {
    do {
      return try store.edit(byPerson: byPerson) { records in
        guard let member = Member(id: records.member) else { throw Failure.noMember }
        var edit = Edit(records: records, member: member)
        let result = try body(&edit)
        for event in edit.events { events.write(event.kind, event.details, in: edit.db) }
        records = edit.records
        return result
      }
    } catch PhoneStore.Failure.noMember {
      throw Failure.noMember
    }
  }
}

// One user action: its writes, and what to record of it.
struct Edit {
  fileprivate(set) var records: RecordEdit
  // Who made the edit.
  let member: Member
  // What to record of the action, in the order it happened.
  private(set) var events: [(kind: EventKind, details: EventDetails)] = []

  init(records: RecordEdit, member: Member) {
    self.records = records
    self.member = member
  }

  var db: Database { records.db }
  var clock: SyncClock { records.clock }
  var now: Int { records.now }
  var phone: UUID { records.phone }
  var zero: SyncClock { records.zero }

  // Writes fields of a record, with the action's clock unless another is given.
  mutating func write(
    _ type: RecordType,
    _ id: UUID,
    _ values: [FieldName: FieldValue],
    clock: SyncClock? = nil
  ) {
    records.write(type, id, values, clock: clock)
  }

  mutating func record(_ kind: EventKind, _ details: EventDetails) {
    events.append((kind, details))
  }

  func fetch(_ type: RecordType, _ id: UUID) throws -> SyncRecord? {
    try records.fetch(type, id)
  }
}
