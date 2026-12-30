import AppSync
import Foundation
import GRDB

// The app's records on this phone: what the app reads from its database, and the person's edits to
// it. Each edit is one user action, which stamps its writes with one clock and merges them into the
// record tables with the shared merge in one transaction.
public struct PhoneStore: Sendable {
  public enum Failure: Error, Equatable {
    // Nobody has chosen who uses this phone, so it has no member to credit edits to.
    case noMember
    // The ID isn't one of the app's members.
    case unknownMember
    // The phone can't change to a member who reads another feed before a sync has sent everything
    // it holds that the server may lack.
    case unsynced
  }

  public let definition: SyncDefinition
  public let writer: any DatabaseWriter
  public let time: TimeSource
  private let device: UUID?

  // Opens on a database that the app's migrations have brought up to date, and throws a
  // SyncTablesMismatch when they left out something the definition needs. `device` is what
  // `UIDevice.current.identifierForVendor` gives, which no other device has. iPhone backups and
  // phone-to-phone transfers copy the database, so when the phone's ID was made on another device,
  // or nothing recorded where, the phone gets a new one and keeps everything else. That is always
  // safe, since clocks already made keep the ID they have. With no `device`, as before the phone's
  // first unlock after a restart, it keeps its ID until an opening that has one.
  public init(
    _ definition: SyncDefinition,
    writer: any DatabaseWriter,
    device: UUID?,
    time: TimeSource = .system
  ) throws {
    self.definition = definition
    self.writer = writer
    self.device = device
    self.time = time
    let needsNewID = try writer.read { db in
      try SyncTables.check(definition, in: db)
      return try SyncState.fetch(db)?.needsNewPhoneID(on: device) ?? false
    }
    if needsNewID { try writer.write { db in try SyncState.renewPhoneID(on: device, in: db) } }
  }

  // Observes a value the app reads from the database, sending it at once and again whenever it
  // changes, whether from an edit or from sync. GRDB tracks the tables `fetch` reads. The
  // observation lasts until the cancellable it returns is released.
  @MainActor
  public func observe<Value: Equatable & Sendable>(
    _ fetch: @escaping @Sendable (Database) throws -> Value,
    onError: @escaping @MainActor (any Error) -> Void,
    onChange: @escaping @MainActor (Value) -> Void
  ) -> AnyDatabaseCancellable {
    ValueObservation.tracking(fetch).removeDuplicates()
      .start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange)
  }

  public func read<Value>(_ fetch: (Database) throws -> Value) throws -> Value {
    try writer.read(fetch)
  }

  // Who uses this phone, or nil before anyone chooses.
  public func member() throws -> UUID? {
    try read { db in try member(db) }
  }

  func member(_ db: Database) throws -> UUID? {
    guard let member = try SyncState.fetch(db)?.member, definition.members.contains(member) else {
      return nil
    }
    return member
  }

  // Sets who uses this phone, whom its edits from then on credit. The first choice gives the phone
  // its ID. A change to someone who reads the same feed keeps everything. One to someone who reads
  // another throws `unsynced`, since `SyncEngine.change` has to sync first.
  public func choose(_ member: UUID) throws {
    try writer.write { db in try choose(member, in: db) }
  }

  // Sets who uses this phone, once a sync as `synced` has got through. Someone who reads another
  // feed may not see what the phone holds, so it deletes every record and photo, and the next sync
  // pulls their own from the beginning.
  func choose(_ member: UUID, synced: UUID? = nil, in db: Database) throws {
    guard definition.members.contains(member) else { throw Failure.unknownMember }
    var state =
      try SyncState.fetch(db)
      ?? SyncState(phoneID: UUID(), device: device, member: nil, latest: LatestClock())
    if let current = state.member,
      definition.feeds.name(for: current) != definition.feeds.name(for: member)
    {
      guard current == synced, try hasSentEverything(db) else { throw Failure.unsynced }
      for type in definition.typesInFeeds { try RecordColumns.deleteAll(type, in: db) }
      try HeldPhotos.deleteAll(in: db)
      try SyncProgress().save(db)
    }
    state.member = member
    try state.save(db)
  }

  // Merges records as sync does those it pulls, which nothing sends back. An app's tests and
  // samples use it to have another phone's records arrive.
  public func receive(_ records: [SyncRecord]) throws {
    _ = try writer.write { [definition] db in try Self.receive(records, in: db, of: definition) }
  }

  // Merges pulled records and raises `latest` past them, and returns those that changed anything,
  // with only what did. One that the phone erased stays gone while that waits to reach the server,
  // whose answer gives the phone its whole copy if the record is kept.
  @discardableResult
  static func receive(
    _ records: [SyncRecord],
    in db: Database,
    of definition: SyncDefinition
  ) throws -> [SyncRecord] {
    var state = try SyncState.fetch(db)
    let erased = try Outbox.erased(db, in: definition)
    var news: [SyncRecord] = []
    for record in records {
      state?.latest.observe(record)
      guard !erased.contains(record.key) else { continue }
      if let changed = try RecordColumns.merge(record, in: db) { news.append(changed) }
    }
    try state?.save(db)
    return news
  }

  // Whether the next sync pushes every record the phone holds and then pulls every one again, as
  // after the server's feed restarts, a migration that calls `SyncTables.reconcile`, or a first
  // push that no pull has followed.
  public func isReconciling() throws -> Bool {
    try read { db in try SyncProgress.fetch(db)?.reconciling == true }
  }

  // Whether no write or photo waits to be sent, and neither does the whole copy that a reconcile
  // pushes, which the outbox doesn't show.
  func hasSentEverything(_ db: Database) throws -> Bool {
    guard try Outbox.newest(db) == 0 else { return false }
    return try SyncProgress.fetch(db)?.reconciling != true
  }

  // Runs one user action in one transaction: it stamps a new clock, lets `body` read the database
  // and make the action's writes, merges them into the record tables, appends them to the outbox
  // for sync to push, and raises `latest`. Every local edit goes through here, so each reaches the
  // server. One no person made, such as a guess the app filled in, isn't counted among the edits
  // that wait to sync, and hurries nothing.
  //
  // What the action erases goes once its writes are in, and leaves out any write to a record that
  // still waits to be erased, since nothing brings one back but the server's refusal.
  @discardableResult
  public func edit<Result>(
    byPerson: Bool = true,
    _ body: (inout RecordEdit) throws -> Result
  ) throws -> Result {
    let now = time.milliseconds
    return try writer.write { db in
      guard let member = try member(db), var state = try SyncState.fetch(db) else {
        throw Failure.noMember
      }
      // When feeds differ, the clock before each edit's stays unused, for `Outbox.placeholder`.
      if definition.feeds.haveRule { _ = state.latest.next(now: now, phone: state.phoneID) }
      let clock = state.latest.next(now: now, phone: state.phoneID)
      var edit = RecordEdit(
        db: db,
        clock: clock,
        member: member,
        now: now,
        canErase: definition.feeds.haveRule
      )
      let result = try body(&edit)
      let erased = try Outbox.erased(db, in: definition)
      let writes = edit.writes.filter { !erased.contains($0.key) }
      for write in writes {
        try RecordColumns.merge(write, in: db)
        state.latest.observe(write)
      }
      if !writes.isEmpty { try state.save(db) }
      try Outbox.append(
        writes,
        erasing: edit.erasures,
        byPerson: byPerson,
        in: db,
        of: definition
      )
      // The writes to them that wait still go, since what the server lets the phone erase can hang on
      // them, such as on the one that deleted a record.
      for key in edit.erasures.joined() { try RecordColumns.delete(key, in: db) }
      return result
    }
  }
}

// One user action's writes, all stamped with its clock except those given another, such as
// immutable fields and guesses, which take the zero clock.
public struct RecordEdit {
  public enum Failure: Error, Equatable {
    // One unit can erase only so many records, `SyncLimits.pushRecords`.
    case tooManyErased
  }

  // The edit's own transaction, for reads and for the app's own tables.
  public let db: Database
  public let clock: SyncClock
  // Who made the edit.
  public let member: UUID
  // Milliseconds since the Unix epoch when the action began.
  public let now: Int
  private var order: [RecordKey] = []
  private var records: [RecordKey: SyncRecord] = [:]
  // The units of records that the action erases, in order.
  private(set) var erasures: [[RecordKey]] = []
  // Whether the app has a rule for its feeds, without which nothing would tell the other phones.
  private let canErase: Bool

  init(db: Database, clock: SyncClock, member: UUID, now: Int, canErase: Bool) {
    self.db = db
    self.clock = clock
    self.member = member
    self.now = now
    self.canErase = canErase
  }

  // The phone the edit was made on.
  public var phone: UUID { clock.phone }

  public var zero: SyncClock { .zero(phone: phone) }

  // The action's writes, one per record, in the order the action first wrote each record.
  public var writes: [SyncRecord] { order.compactMap { records[$0] } }

  // Writes fields of a record, whether or not the phone holds it, with the action's clock unless
  // another is given. A later write of the same field in one action replaces the earlier one.
  public mutating func write(
    _ type: RecordType,
    _ id: UUID,
    _ values: [FieldName: FieldValue],
    clock: SyncClock? = nil
  ) {
    let stamp = clock ?? self.clock
    change(type, id) { record in
      for (field, value) in values {
        if case .items = value { preconditionFailure("\(field.rawValue)'s items go one by one") }
        record.fields[field] = SyncField(value, clock: stamp)
      }
    }
  }

  // Writes fields of one item in a field that holds items, whether or not the phone holds the item,
  // which the first write to it adds under a random ID. Otherwise as for a record's own fields.
  // Nothing brings back an item that was removed.
  public mutating func write(
    _ type: RecordType,
    _ id: UUID,
    _ field: FieldName,
    item: UUID,
    _ values: [FieldName: FieldValue],
    clock: SyncClock? = nil
  ) {
    let stamp = clock ?? self.clock
    change(type, id, field, stamp) { items in
      guard case .held(var fields) = items[item, default: .held([:])] else { return }
      for (name, value) in values { fields[name] = SyncField(value, clock: stamp) }
      items[item] = .held(fields)
    }
  }

  // Removes an item for good, with the action's clock.
  public mutating func remove(
    _ type: RecordType,
    _ id: UUID,
    _ field: FieldName,
    item: UUID
  ) {
    change(type, id, field, clock) { [clock] items in items[item] = .removed(clock) }
  }

  // Erases records for good, whether or not the phone holds them, as one unit that the server takes
  // up in one transaction. They leave the phone with the edit, and the server and the other phones
  // once it syncs, unless the server's app refuses the unit or keeps some of it, which then comes
  // back. The app sees them in this order. Nothing can use their IDs again.
  public mutating func erase(_ unit: [RecordKey]) throws {
    precondition(canErase, "An app with one feed can't erase a record")
    var seen: Set<RecordKey> = []
    let unit = unit.filter { seen.insert($0).inserted }
    for key in unit {
      precondition(!key.type.isApart, "A \(key.type.rawValue) waits in a queue of the app's own")
    }
    guard unit.count <= SyncLimits.pushRecords else { throw Failure.tooManyErased }
    if !unit.isEmpty { erasures.append(unit) }
  }

  // Changes what the action writes of a record.
  private mutating func change(
    _ type: RecordType,
    _ id: UUID,
    _ body: (inout SyncRecord) -> Void
  ) {
    precondition(!type.isApart, "A \(type.rawValue) waits in a queue of the app's own")
    let key = RecordKey(type: type, id: id)
    var record = records[key] ?? SyncRecord(type: type, id: id)
    if records[key] == nil { order.append(key) }
    body(&record)
    records[key] = record
  }

  // Changes what the action writes of the items in a record's field, at `clock`.
  private mutating func change(
    _ type: RecordType,
    _ id: UUID,
    _ field: FieldName,
    _ clock: SyncClock,
    _ body: (inout [UUID: SyncItem]) -> Void
  ) {
    guard case .items? = type.rule(field)?.kind else {
      preconditionFailure("\(type.rawValue) holds no items in \(field.rawValue)")
    }
    change(type, id) { record in
      var items: [UUID: SyncItem] = [:]
      if case .items(let written)? = record.fields[field]?.value { items = written }
      body(&items)
      record.fields[field] = SyncField(.items(items), clock: clock)
    }
  }

  // The record as the database holds it, without this edit's writes.
  public func fetch(_ type: RecordType, _ id: UUID) throws -> SyncRecord? {
    try RecordColumns.fetch(type, id: id, in: db)
  }
}
