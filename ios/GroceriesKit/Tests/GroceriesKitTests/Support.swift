import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

// A time source the test sets.
final class FakeTime: Sendable {
  private let date: Mutex<Date>

  init(_ date: Date = Date(timeIntervalSince1970: 1_765_931_234)) {
    self.date = Mutex(date)
  }

  var source: TimeSource { TimeSource { [self] in date.withLock { $0 } } }

  var now: Date { date.withLock { $0 } }

  func advance(by seconds: TimeInterval) {
    date.withLock { $0 += seconds }
  }

  // Moves to an hour of the day, by the phone's calendar, on the day this many after today.
  func wait(until hour: Int, on days: Int) throws {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: now)
    let day = try #require(calendar.date(byAdding: .day, value: days, to: today))
    let time = try #require(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day))
    date.withLock { $0 = time }
  }
}

// Runs `body` with a directory that it removes afterward.
@discardableResult
func withTemporaryDirectory<Result>(_ body: (URL) throws -> Result) throws -> Result {
  let directory = temporaryDirectory()
  defer { remove(directory) }
  return try body(directory)
}

@discardableResult
func withAsyncTemporaryDirectory<Result>(
  _ body: (URL) async throws -> Result
) async throws -> Result {
  let directory = temporaryDirectory()
  defer { remove(directory) }
  return try await body(directory)
}

private func temporaryDirectory() -> URL {
  URL.temporaryDirectory.appending(path: "GroceriesKitTests-\(UUID().uuidString)")
}

private func remove(_ directory: URL) {
  guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else {
    return
  }
  do {
    try FileManager.default.removeItem(at: directory)
  } catch {
    Issue.record(error, "Could not remove \(directory)")
  }
}

// The device that a test's phone is on, each time it opens, unless the test gives another.
let testDevice = UUID()

// The names the tests' builds have for the two members.
let testNames = MemberNames(owner: "Alex", second: "Sam")

// Runs `body` with a household on a fresh database, on a phone that Alex uses unless `member` says
// otherwise. With nil, nobody has chosen who uses it.
@discardableResult
func withHousehold<Result>(
  member: Member? = .owner,
  _ body: (Household, FakeTime) throws -> Result
) throws -> Result {
  try withTemporaryDirectory { directory in
    let time = FakeTime()
    let household = try Household(database: AppDatabase(directory: directory), time: time.source)
    if let member { try household.choose(member) }
    return try body(household, time)
  }
}

// Runs `body` with two phones' households, Alex's and Sam's, each on a fresh database with its own
// time, as two phones that sync only when a test says.
@discardableResult
func withTwoPhones<Result>(
  _ body: (TestPhone, TestPhone) throws -> Result
) throws -> Result {
  try withHousehold { alex, alexTime in
    try withHousehold(member: .second) { sam, samTime in
      try body(TestPhone(alex, alexTime), TestPhone(sam, samTime))
    }
  }
}

// One phone: its household and its time.
struct TestPhone {
  let household: Household
  let time: FakeTime

  init(_ household: Household, _ time: FakeTime) {
    self.household = household
    self.time = time
  }

  // Merges every record the other phone holds, as both phones syncing through the server would.
  func sync(with other: TestPhone) throws {
    let records = try other.household.store.read { db in
      try groceries.typesInFeeds.flatMap { type in try RecordColumns.fetchAll(type, in: db) }
    }
    try household.receive(records)
  }
}

// Syncs both phones, so each holds every record either wrote.
func sync(_ first: TestPhone, _ second: TestPhone) throws {
  try first.sync(with: second)
  try second.sync(with: first)
}

// The second member, whose records arrive as sync would merge them. Their phone, from before phones
// had IDs of their own, has the same ID.
let otherMember = Member.second.id

func uuid(_ text: String) -> UUID {
  guard let id = UUID(uuidString: text) else { fatalError("\(text) is not a UUID") }
  return id
}

extension Household {
  init(database: AppDatabase, device: UUID? = testDevice, time: TimeSource) throws {
    try self.init(database: database, device: device, time: time, names: testNames)
  }

  // Merges records as if another phone's writes had arrived, raising `latest` as sync does.
  func receive(_ records: SyncRecord...) throws {
    try receive(records)
  }

  func receive(_ records: [SyncRecord]) throws {
    try store.receive(records)
  }

  func record(_ type: RecordType, _ id: UUID) throws -> SyncRecord? {
    try store.read { db in try RecordColumns.fetch(type, id: id, in: db) }
  }

  func syncState() throws -> SyncState? {
    try store.read { db in try SyncState.fetch(db) }
  }

  func memberName() throws -> String? {
    try store.read(Household.member).map { names[$0] }
  }

  func contents() throws -> ListContents {
    try store.read(contents)
  }

  func history(of id: UUID) throws -> PurchaseHistory? {
    try store.read { db in try history(of: id, in: db) }
  }

  func purchases() throws -> [SyncRecord] {
    try store.read { db in try RecordColumns.fetchAll(.purchase, in: db) }
  }

  func sightings() throws -> [SyncRecord] {
    try self.store.read { db in try RecordColumns.fetchAll(.sighting, in: db) }
  }

  // The visits to a store, newest first.
  func visits(to store: UUID) throws -> [Visit] {
    try #require(try self.store.read { db in try visits(to: store, in: db) }).visits
  }

  // The ID of the member who uses this phone.
  func member() throws -> UUID { try #require(try syncState()?.member) }

  // This phone's own ID, which its clocks carry.
  func phone() throws -> UUID { try #require(try syncState()).phoneID }
}

// Milliseconds since the Unix epoch, as records hold time.
func milliseconds(_ date: Date) -> Int {
  Int((date.timeIntervalSince1970 * 1000).rounded(.down))
}

func record(
  _ type: RecordType,
  _ id: UUID,
  _ clock: SyncClock,
  _ values: [FieldName: FieldValue]
) -> SyncRecord {
  SyncRecord(type: type, id: id, fields: values.mapValues { SyncField($0, clock: clock) })
}

// A seeded generator, so a generated case that fails fails the same way on every run.
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) {
    state = seed
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}
