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

let appKey = "harness-app-key"

func uuid(_ text: String) -> UUID {
  guard let id = UUID(uuidString: text) else { fatalError("\(text) is not a UUID") }
  return id
}

// What a phone's link to the server does to a request.
enum Fault: Equatable, Sendable {
  // The phone has no network connection, so the request never leaves it.
  case offline
  // The server handles the request, but its response never arrives.
  case lostResponse
  // The link answers with this status, as a failing proxy would, and the server never sees it.
  case status(Int)
}

// A phone's connection to the server running in process, through the test client of the session
// that is running, with the faults the test sets.
final class ServerLink: HTTPTransport {
  private struct State {
    var client: (any TestClientProtocol)?
    // The fault every request shows, such as being offline.
    var steady: Fault?
    // Faults the next requests show, in order, before the steady one applies again.
    var next: [Fault?] = []
    // Each request the phone made.
    var made: [URLRequest] = []
    // "<method> <path>" of each request the server handled.
    var handled: [String] = []
    // Fields that the phone's build doesn't know, so it neither sends nor reads them. It skips every
    // record of a type without any it knows.
    var unknown: [RecordType: Set<FieldName>] = [:]
  }

  private let state = Mutex(State())

  var client: (any TestClientProtocol)? { state.withLock { $0.client } }

  var made: [URLRequest] { state.withLock { $0.made } }

  var handled: [String] { state.withLock { $0.handled } }

  func connect(_ client: (any TestClientProtocol)?) {
    state.withLock { $0.client = client }
  }

  func goOffline() {
    state.withLock { $0.steady = .offline }
  }

  // Makes the phone one of a build that doesn't know these fields, or knows them all again.
  func hide(_ fields: [RecordType: Set<FieldName>]) {
    state.withLock { $0.unknown = fields }
  }

  // Makes the phone one of a build that doesn't know a type of record.
  func hide(_ type: RecordType) {
    hide([type: Set(FieldName.allCases)])
  }

  func reconnect() {
    state.withLock { $0.steady = nil }
  }

  // Applies `faults` to the next requests, one each, where nil lets a request through.
  func fail(_ faults: Fault?...) {
    state.withLock { $0.next = faults }
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url, let method = HTTPRequest.Method(request.httpMethod ?? "GET")
    else { throw URLError(.badURL) }
    let (client, fault, unknown) = state.withLock { state in
      state.made.append(request)
      return (
        state.client, state.next.isEmpty ? state.steady : state.next.removeFirst(), state.unknown
      )
    }
    switch fault {
    case .offline:
      throw URLError(.notConnectedToInternet)
    case .status(let status):
      return (Data(), try Self.response(url, status: status, headers: [:]))
    case .lostResponse, nil:
      break
    }
    // Between sessions, as while the server restarts, nothing answers.
    guard let client else { throw URLError(.cannotConnectToHost) }
    var uri = url.path(percentEncoded: true)
    if let query = url.query(percentEncoded: true) { uri += "?" + query }
    var headers = HTTPFields()
    for (name, value) in request.allHTTPHeaderFields ?? [:] {
      guard let field = HTTPField.Name(name) else { continue }
      headers[field] = value
    }
    var body: ByteBuffer?
    if var data = request.httpBody {
      if !unknown.isEmpty, url.path() == SyncAPI.Path.records {
        let push = try JSONDecoder().decode(PushRequest.self, from: data)
        data = try JSONEncoder()
          .encode(
            PushRequest(cursor: push.cursor, records: push.records.map { $0.without(unknown) })
          )
      }
      body = ByteBuffer(bytes: data)
    }
    let answer = try await client.executeRequest(
      uri: uri,
      method: method,
      headers: headers,
      body: body
    )
    state.withLock { $0.handled.append("\(method.rawValue) \(url.path(percentEncoded: false))") }
    if fault == .lostResponse { throw URLError(.networkConnectionLost) }
    // The phone dropped the request while the server held it.
    if Task.isCancelled { throw URLError(.cancelled) }
    var fields: [String: String] = [:]
    for field in answer.headers { fields[field.name.rawName] = field.value }
    var data = Data(answer.body.readableBytesView)
    if !unknown.isEmpty, url.path() == SyncAPI.Path.changes, answer.status == .ok {
      let page = try JSONDecoder().decode(PullResponse.self, from: data)
      data = try JSONEncoder()
        .encode(
          PullResponse(
            changes: page.changes.map { $0.without(unknown) },
            cursor: page.cursor,
            more: page.more
          )
        )
    }
    return (data, try Self.response(url, status: Int(answer.status.code), headers: fields))
  }

  private static func response(
    _ url: URL,
    status: Int,
    headers: [String: String]
  ) throws -> HTTPURLResponse {
    guard
      let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: headers
      )
    else { throw URLError(.badServerResponse) }
    return response
  }
}

extension WireRecord {
  fileprivate func without(_ unknown: [RecordType: Set<FieldName>]) -> WireRecord {
    guard let recordType = RecordType(rawValue: type), let hidden = unknown[recordType] else {
      return self
    }
    let known = fields.filter { name, _ in !hidden.contains { $0.rawValue == name } }
    // The phone knows every type the server does, so another name stands for one it doesn't.
    return WireRecord(type: known.isEmpty ? "unknown" : type, id: id, fields: known)
  }
}

// A phone's time, which the test sets: seconds after a fixed start.
final class PhoneTime: Sendable {
  static let start = Date(timeIntervalSince1970: 1_765_931_234)

  private let date = Mutex(PhoneTime.start)

  var source: TimeSource { TimeSource { [self] in date.withLock { $0 } } }

  func set(_ seconds: Int) {
    date.withLock { $0 = Self.start.addingTimeInterval(TimeInterval(seconds)) }
  }
}

final class RecordingReporter: SyncReporter {
  private let problems = Mutex<[SyncProblem]>([])

  var reported: [SyncProblem] { problems.withLock { $0 } }

  func report(_ problem: SyncProblem) {
    problems.withLock { $0.append(problem) }
  }
}

// What the phones' builds call the two members.
private let names = MemberNames(owner: "Ann", second: "Ben")

// One phone: its own database in a temporary directory, its time, its link to the server, and its
// sync engine.
final class TestPhone: Sendable {
  let directory: URL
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
    let directory = URL.temporaryDirectory.appending(path: "GroceriesHarness-\(UUID().uuidString)")
    try self.init(
      directory: directory,
      time: PhoneTime(),
      link: ServerLink(),
      build: build,
      now: now
    )
    if let member { try household.choose(member) }
  }

  // The same phone, its database and link kept, updated to another build.
  convenience init(updating phone: TestPhone, toBuild build: Int) throws {
    try self.init(directory: phone.directory, time: phone.time, link: phone.link, build: build)
  }

  private init(
    directory: URL,
    time: PhoneTime,
    link: ServerLink,
    build: Int,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) throws {
    self.directory = directory
    self.time = time
    self.link = link
    let database = try AppDatabase(directory: directory)
    household = Household(database: database, time: time.source, names: names)
    guard let client = ClientHeader(version: "1.0", build: build),
      let url = URL(string: "https://groceries.test")
    else { fatalError("The harness's server settings are invalid") }
    self.client = client
    engine = SyncEngine(
      database: database,
      server: SyncServer(url: url, appKey: appKey, client: client),
      transport: link,
      reporter: reporter,
      events: household.events,
      now: now
    )
  }

  // Runs a cycle, then uploads photos until none is left or one fails, with another cycle after each,
  // then fetches photos the same way. Returns what the last cycle came to.
  func sync() async -> SyncOutcome {
    var outcome = await engine.sync()
    while outcome == .synced, await engine.movePhoto(.upload) == .moved {
      outcome = await engine.sync()
    }
    while outcome == .synced, await engine.movePhoto(.download) == .moved {}
    return outcome
  }

  // The ID of the member who uses the phone.
  var member: UUID {
    get throws { try #require(try household.read(Household.member)).id }
  }

  // The phone's own ID, which its clocks carry.
  var id: UUID {
    get throws { try #require(try household.read(SyncState.fetch)).phoneID }
  }

  var progress: SyncProgress? {
    get throws { try household.read { db in try SyncProgress.fetch(db) } }
  }

  var pendingEdits: Int {
    get throws { try household.read { db in try Outbox.summary(db).pendingEdits } }
  }

  // What a person sees on the phone: the list, the cart, and the remembered items.
  func visible() throws -> ListContents {
    try household.read(household.contents)
  }

  // The item's purchases, newest first, or nil when the item is forgotten or unknown.
  func history(of id: UUID) throws -> PurchaseHistory? {
    try household.read { db in try household.history(of: id, in: db) }
  }

  func record(_ type: RecordType, _ id: UUID) throws -> SyncRecord? {
    try household.read { db in try RecordColumns.fetch(type, id: id, in: db) }
  }

  // Every record the phone holds, by type and ID.
  func records() throws -> [SyncRecord] {
    try household.read { db in
      try RecordType.inFeed.flatMap { type in try RecordColumns.fetchAll(type, in: db) }
    }
    .sorted(by: byKey)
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

enum HarnessFailure: Error {
  case noSession
}

func byKey(_ lhs: SyncRecord, _ rhs: SyncRecord) -> Bool {
  (lhs.type.rawValue, lhs.id.uuidString) < (rhs.type.rawValue, rhs.id.uuidString)
}

// The sync server on its own temporary directory, which tests run in process, restart, back up,
// and restore.
struct TestServer: Sendable {
  let directory = URL.temporaryDirectory.appending(
    path: "GroceriesHarnessServer-\(UUID().uuidString)"
  )

  var databaseFiles: [String] {
    ["groceries.sqlite", "groceries.sqlite-wal", "groceries.sqlite-shm"]
  }

  var databasePath: String {
    directory.appending(path: "groceries.sqlite").path(percentEncoded: false)
  }

  // Runs `body` while the server runs, with each phone linked to it, as one run of the server
  // between starting and stopping.
  func session<Value: Sendable>(
    _ phones: [TestPhone],
    minimumBuild: Int? = nil,
    clock: any ServerClock = SystemClock(),
    _ body: @Sendable () async throws -> Value
  ) async throws -> Value {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configuration = ServerConfiguration(
      databasePath: databasePath,
      photosDirectory: directory.appending(path: "photos").path(percentEncoded: false),
      appKey: appKey,
      minimumBuild: minimumBuild,
      clock: clock
    )
    return try await buildApplication(configuration)
      .test(.router) { client in
        for phone in phones { phone.link.connect(client) }
        defer { for phone in phones { phone.link.connect(nil) } }
        return try await body()
      }
  }

  // Copies the stopped server's database aside.
  func backUp() throws {
    let backup = directory.appending(path: "backup")
    try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    for name in databaseFiles {
      let file = directory.appending(path: name)
      guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
        continue
      }
      try FileManager.default.copyItem(at: file, to: backup.appending(path: name))
    }
  }

  // Restores the stopped server's database from the backup and gives it a new feed ID, as a
  // restore does.
  func restore() async throws {
    let backup = directory.appending(path: "backup")
    for name in databaseFiles {
      let file = directory.appending(path: name)
      if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
        try FileManager.default.removeItem(at: file)
      }
      let saved = backup.appending(path: name)
      guard FileManager.default.fileExists(atPath: saved.path(percentEncoded: false)) else {
        continue
      }
      try FileManager.default.copyItem(at: saved, to: file)
    }
    _ = try await rotateFeed(databasePath: databasePath)
  }

  func remove() {
    do {
      try FileManager.default.removeItem(at: directory)
    } catch {
      Issue.record(error, "Could not remove \(directory)")
    }
  }

  // Every record the server holds, as a pull from the beginning reads them, asked for as the
  // phone's member during a session.
  func records(asking phone: TestPhone) async throws -> [SyncRecord] {
    var records: [SyncRecord] = []
    var cursor: String?
    repeat {
      var uri = SyncAPI.Path.changes
      if let cursor { uri += "?\(SyncAPI.Path.after)=\(cursor)" }
      let response = try await pull(uri, asking: phone)
      try #require(response.status == .ok)
      let page = try JSONDecoder()
        .decode(PullResponse.self, from: Data(response.body.readableBytesView))
      for wire in page.changes {
        records.append(try #require(try SyncRecord(pulled: wire)))
      }
      cursor = page.more ? page.cursor : nil
    } while cursor != nil
    return records.sorted(by: byKey)
  }

  // The ETag of a pull from the beginning, which names the feed's head.
  func feedTag(asking phone: TestPhone) async throws -> String? {
    try await pull(SyncAPI.Path.changes, asking: phone).headers[.eTag]
  }

  // A pull as the phone's member and build, which bypasses the phone's link and its faults.
  private func pull(_ uri: String, asking phone: TestPhone) async throws -> TestResponse {
    guard let client = phone.link.client else { throw HarnessFailure.noSession }
    var headers = HTTPFields()
    for (name, value) in [
      SyncAPI.Header.appKey: appKey, SyncAPI.Header.client: phone.client.description,
      SyncAPI.Header.member: try phone.member.uuidString,
    ] {
      guard let field = HTTPField.Name(name) else { continue }
      headers[field] = value
    }
    return try await client.executeRequest(uri: uri, method: .get, headers: headers, body: nil)
  }
}

// Runs `body` with a new server and two phones, Ann's and Ben's or the given members', removing
// their files after.
func withPhones(
  of members: (Member, Member) = (.owner, .second),
  _ body: @Sendable (TestServer, TestPhone, TestPhone) async throws -> Void
) async throws {
  let server = TestServer()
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
  for phone in [first, second, first] {
    #expect(await phone.sync() == .synced, sourceLocation: sourceLocation)
  }
  #expect(try first.visible() == second.visible(), sourceLocation: sourceLocation)
  let records = try first.records()
  #expect(try second.records() == records, sourceLocation: sourceLocation)
  #expect(try await server.records(asking: first) == records, sourceLocation: sourceLocation)
  #expect(try first.pendingEdits == 0, sourceLocation: sourceLocation)
  #expect(try second.pendingEdits == 0, sourceLocation: sourceLocation)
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
    let payload = try household.database.writer.write { db in
      try String.fetchOne(
        db,
        sql: "SELECT payload FROM waitingEvent WHERE kind = 'sync' ORDER BY seq DESC"
      )
    }
    return try SyncJSON.decode(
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
