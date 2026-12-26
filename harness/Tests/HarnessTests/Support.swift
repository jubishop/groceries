import AppSync
import AppSyncHarness
import AppSyncPhone
import AppSyncServer
import Foundation
import GRDB
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Synchronization
import Testing

@testable import GroceriesKit

typealias TestServer = HarnessServer<GroceriesServer>

// What the phones' builds call the two members.
private let names = MemberNames(owner: "Ann", second: "Ben")

// One phone: its own database in a temporary directory, its time, its link to the server, and its
// sync engine.
final class TestPhone: HarnessPhone {
  let directory: URL
  // What iOS identifies the phone by.
  let device: UUID
  let time: PhoneTime
  let link: ServerLink
  let reporter = RecordingReporter()
  let household: Household
  let engine: SyncEngine
  // The Groceries-Client header of the phone's build.
  let client: ClientHeader

  // A phone on a new database that this member uses, or nobody has chosen who does for nil.
  convenience init(
    of member: Member?,
    build: Int = 10,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) throws {
    try self.init(
      directory: Self.newDirectory(),
      device: UUID(),
      time: PhoneTime(),
      link: ServerLink(),
      build: build,
      now: now
    )
    if let member { try household.choose(member) }
  }

  // The same phone, its database and link kept, updated to another build.
  convenience init(updating phone: TestPhone, toBuild build: Int) throws {
    try self.init(
      directory: phone.directory,
      device: phone.device,
      time: phone.time,
      link: phone.link,
      build: build
    )
  }

  // Another phone, set up from this one's backup, which copies its database.
  convenience init(fromBackupOf phone: TestPhone) throws {
    let directory = Self.newDirectory()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = directory.appending(path: "Groceries.sqlite").path(percentEncoded: false)
    let copy = try DatabaseQueue(path: path)
    try phone.store.writer.backup(to: copy)
    try copy.close()
    try self.init(
      directory: directory,
      device: UUID(),
      time: PhoneTime(),
      link: ServerLink(),
      build: 10
    )
  }

  private init(
    directory: URL,
    device: UUID,
    time: PhoneTime,
    link: ServerLink,
    build: Int,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) throws {
    self.directory = directory
    self.device = device
    self.time = time
    self.link = link
    let database = try AppDatabase(directory: directory)
    household = try Household(
      database: database,
      device: device,
      time: time.source,
      names: names
    )
    guard let client = ClientHeader(version: "1.0", build: build) else {
      fatalError("The harness's build can't name itself to the server")
    }
    self.client = client
    engine = household.syncEngine(
      server: .harness(groceries, client: client),
      transport: link,
      reporter: reporter,
      now: now
    )
  }

  private static func newDirectory() -> URL {
    URL.temporaryDirectory.appending(path: "GroceriesHarness-\(UUID().uuidString)")
  }

  var store: PhoneStore { household.store }

  // The ID of the member who uses the phone.
  var member: UUID {
    get throws { try #require(try store.member()) }
  }

  // The phone's own ID, which its clocks carry.
  var phoneID: UUID {
    get throws { try #require(try id()) }
  }

  var pendingEdits: Int {
    get throws { try outbox().pendingEdits }
  }

  // What a person sees on the phone: the list, the cart, and the remembered items.
  func visible() throws -> ListContents {
    try store.read(household.contents)
  }

  // The item's purchases, newest first, or nil when the item is forgotten or unknown.
  func history(of id: UUID) throws -> PurchaseHistory? {
    try store.read { db in try household.history(of: id, in: db) }
  }

  // Makes writes through the one path every local edit takes, so a test can write any fields of
  // any record.
  func write(_ body: (inout Edit) throws -> Void) throws {
    try household.edit(body)
  }

  func remove() {
    do {
      try FileManager.default.removeItem(at: directory)
    } catch {
      Issue.record(error, "Could not remove \(directory)")
    }
  }
}

// Runs `body` with a new server and two phones, Ann's and Ben's or the given members', removing
// their files after.
func withPhones(
  of members: (Member, Member) = (.owner, .second),
  _ body: @Sendable (TestServer, TestPhone, TestPhone) async throws -> Void
) async throws {
  let server = TestServer(GroceriesServer())
  let ann = try TestPhone(of: members.0)
  let ben = try TestPhone(of: members.1)
  ben.time.set(1)
  defer {
    server.remove()
    ann.remove()
    ben.remove()
  }
  try await body(server, ann, ben)
}

// Syncs the first phone, the second, then the first again, then checks that both phones show the
// same list and hold the same records as the server.
func converge(
  _ first: TestPhone,
  _ second: TestPhone,
  on server: TestServer,
  sourceLocation: SourceLocation = #_sourceLocation
) async throws {
  let differences = try await server.settle(first, second)
  #expect(differences.isEmpty, sourceLocation: sourceLocation)
  #expect(try first.visible() == second.visible(), sourceLocation: sourceLocation)
}

extension TestPhone {
  // The names of the entries on the list and in the cart.
  func entries() throws -> (onList: [String], inCart: [String]) {
    let contents = try visible()
    return (contents.onList.map(\.name), contents.inCart.map(\.name))
  }

  // The remembered item with this ID, or nil when it is forgotten or unknown.
  func remembered(_ id: UUID) throws -> RememberedItem? {
    try visible().remembered.first { $0.id == id }
  }

  // Adds an item to the list by name and returns its ID, which derives from the name.
  func add(_ name: String) throws -> UUID {
    try household.add(name)
    return RecordID.item(name: name)
  }

  // Opens the app at a place until its first look ends, and returns its finder, still open.
  @MainActor
  func open(at place: String) async -> StoreFinder {
    let finder = StoreFinder(household: household, location: SampleLocation(place)) { duration in
      // The rest after a look ends the looking.
      if duration == StoreFinder.interval { throw CancellationError() }
      try await Task.sleep(for: duration)
    }
    finder.open()
    await finder.work?.value
    return finder
  }

  // What the event about the phone's last cycle that moved something or failed holds, before it is
  // sent.
  func lastSync() throws -> [String: JSONValue] {
    // A write waits its turn behind the events recorded so far.
    let payload = try store.writer.write { db in
      try String.fetchOne(
        db,
        sql: "SELECT payload FROM waitingEvent WHERE kind = 'sync' ORDER BY seq DESC"
      )
    }
    return try JSONDecoder()
      .decode(
        [String: JSONValue].self,
        from: Data(try #require(payload).utf8)
      )
  }
}

// What a `sync` event holds of one record that took this many seconds to arrive, as its only one.
func arrival(_ type: RecordType, _ id: UUID, took seconds: Int) -> JSONValue {
  .array([
    .details(["type": .string(type.rawValue), "id": .id(id), "took": .integer(seconds * 1_000)])
  ])
}
