import AppSync
import AppSyncServer
import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import NIOCore
import SQLiteNIO
import Synchronization
import Testing

let appKey = "test-app-key"

func uuid(_ text: String) -> UUID {
  guard let id = UUID(uuidString: text) else { fatalError("\(text) is not a UUID") }
  return id
}

func header(_ name: String) -> HTTPField.Name {
  guard let field = HTTPField.Name(name) else { fatalError("\(name) is not a header name") }
  return field
}

extension SQLiteConnection {
  // Closes the connection even once a test's time limit has cancelled its task, since a cancelled
  // task runs nothing on the connection, and SQLiteNIO crashes when one is never closed.
  func closeEvenIfCancelled() async throws {
    try await Task { try await close() }.value
  }
}

// Runs `body` against a new test server.
func withServer(
  _ body: @Sendable (any TestClientProtocol) async throws -> Void
) async throws {
  try await TestServer().run(body)
}

// A server on its own temporary directory, with a clock and Sentry transport the test controls.
struct TestServer {
  let directory: URL
  let clock: ManualClock
  let transport: RecordingTransport
  let configuration: ServerConfiguration

  var databasePath: String { configuration.databasePath }

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appending(path: "groceries-server-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    clock = ManualClock(now: Date(timeIntervalSince1970: 1_765_931_234))
    transport = RecordingTransport()
    configuration = ServerConfiguration(
      databasePath: directory.appending(path: "groceries.sqlite").path,
      photosDirectory: directory.appending(path: "photos").path,
      appKey: appKey,
      clock: clock,
      reporter: FailureReporter(
        sentry: SentryTarget(dsn: "https://public@sentry.example/42"),
        release: "test-revision",
        environment: "test",
        transport: transport,
        clock: clock
      )
    )
  }

  // Runs `body` against the server's application in process, then removes its directory.
  func run(_ body: @Sendable (any TestClientProtocol) async throws -> Void) async throws {
    defer { remove() }
    try await runKeepingFiles(body)
  }

  func runKeepingFiles(_ body: @Sendable (any TestClientProtocol) async throws -> Void)
    async throws
  {
    try await buildApplication(GroceriesServer(), configuration).test(.router, body)
  }

  func remove() {
    do {
      try FileManager.default.removeItem(at: directory)
    } catch {
      Issue.record("Couldn't remove \(directory.path): \(error)")
    }
  }
}

// A phone's requests, with the headers every request but the health check needs.
struct Phone: Sendable {
  let client: any TestClientProtocol
  var member = Member.owner
  // The phone's own ID, which its clocks carry.
  var id = UUID()
  var build = 10

  var headers: HTTPFields {
    var headers = HTTPFields()
    headers[header(groceries.headers.appKey)] = appKey
    headers[header(groceries.headers.client)] = "ios/1.0.0/\(build)"
    headers[header(groceries.headers.member)] = member.id.uuidString
    return headers
  }

  // A clock of this phone's at `time`.
  func clock(_ time: Int, counter: Int = 0) -> SyncClock {
    SyncClock(time: time, counter: counter, phone: id)
  }

  func push(_ records: [SyncRecord], cursor: String? = nil) async throws -> TestResponse {
    try await push(wire: records.map(WireRecord.init), cursor: cursor)
  }

  func push(wire records: [WireRecord], cursor: String? = nil) async throws -> TestResponse {
    try await send(.post, SyncAPI.Path.records, json: PushRequest(cursor: cursor, records: records))
  }

  func pull(after cursor: String? = nil) async throws -> TestResponse {
    let query = cursor.map { "?\(SyncAPI.Path.after)=\($0)" } ?? ""
    return try await client.execute(
      uri: SyncAPI.Path.changes + query,
      method: .get,
      headers: headers
    )
  }

  func send(
    _ method: HTTPRequest.Method,
    _ uri: String,
    json: some Encodable
  ) async throws -> TestResponse {
    try await send(method, uri, body: ByteBuffer(bytes: JSONEncoder().encode(json)))
  }

  func send(
    _ method: HTTPRequest.Method,
    _ uri: String,
    body: ByteBuffer? = nil,
    headers extra: HTTPFields = [:]
  ) async throws -> TestResponse {
    var headers = headers
    headers.append(contentsOf: extra)
    return try await client.execute(uri: uri, method: method, headers: headers, body: body)
  }
}

extension TestResponse {
  func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
    try JSONDecoder().decode(type, from: Data(body.readableBytesView))
  }

  var text: String { String(buffer: body) }

  var errorCode: SyncErrorCode? {
    do {
      return try decode(ErrorResponse.self).code
    } catch {
      return nil
    }
  }
}

// Records as phones write them.
enum Records {
  static let storeID = uuid("6A3F1B2C-4D5E-4F60-8172-93A4B5C6D7E8")

  static func store(_ id: UUID = storeID, name: String, clock: SyncClock) -> SyncRecord {
    SyncRecord(type: .store, id: id, fields: [.name: SyncField(.string(name), clock: clock)])
  }

  static func item(name: String, clock: SyncClock, deleted: Bool = false) -> SyncRecord {
    SyncRecord(
      type: .item,
      id: RecordID.item(name: name),
      fields: [
        .name: SyncField(.string(name), clock: clock),
        .deleted: SyncField(.bool(deleted), clock: clock),
      ]
    )
  }

  // An event as a phone records it, at a made-up place unless `location` is nil.
  static func event(
    _ number: Int,
    in session: UUID,
    by member: UUID,
    kind: String = "drag",
    location: [String: JSONValue]? = ["latitude": .number(12.345678), "longitude": .number(-65.5)],
    payload: [String: JSONValue] = ["from": .integer(4), "to": .integer(1)]
  ) -> SyncRecord {
    var values: [FieldName: FieldValue] = [
      .session: .id(session), .number: .integer(number), .memberID: .id(member),
      .happenedAt: .integer(1_765_931_000_000 + number), .kind: .string(kind),
      .payload: .object(payload),
    ]
    if let location { values[.location] = .object(location) }
    return SyncRecord(
      type: .event,
      id: RecordID.event(in: session, number: number),
      fields: values.mapValues { SyncField($0, clock: .zero(phone: UUID())) }
    )
  }
}

// A time source whose time and waits the test moves forward.
final class ManualClock: ServerClock {
  private struct Sleeper {
    let deadline: Date
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var now: Date
    var sleepers: [UUID: Sleeper] = [:]
    var waiting: [(id: UUID, count: Int, continuation: CheckedContinuation<Void, Never>)] = []
  }

  private let state: Mutex<State>

  init(now: Date) {
    state = Mutex(State(now: now))
  }

  var now: Date { state.withLock { $0.now } }

  func sleep(for duration: Duration) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        guard let ready = add(id, sleeping: duration, continuation) else {
          continuation.resume(throwing: CancellationError())
          return
        }
        for waiter in ready { waiter.resume() }
      }
    } onCancel: {
      let sleeper = state.withLock { $0.sleepers.removeValue(forKey: id) }
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  // Adds a sleeper, returning the waits for sleepers it satisfies, or nil when its task was cancelled
  // first, as `onCancel` then found nothing to end.
  private func add(
    _ id: UUID,
    sleeping duration: Duration,
    _ continuation: CheckedContinuation<Void, any Error>
  ) -> [CheckedContinuation<Void, Never>]? {
    state.withLock { (state: inout State) -> [CheckedContinuation<Void, Never>]? in
      guard !Task.isCancelled else { return nil }
      let deadline = state.now.addingTimeInterval(Double(duration.components.seconds))
      state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
      let count = state.sleepers.count
      let ready = state.waiting.filter { $0.count <= count }.map(\.continuation)
      state.waiting.removeAll { $0.count <= count }
      return ready
    }
  }

  // Moves the time forward, ending the waits it passes.
  func advance(by duration: Duration) {
    let due = state.withLock { state in
      state.now = state.now.addingTimeInterval(Double(duration.components.seconds))
      let due = state.sleepers.filter { $0.value.deadline <= state.now }
      for id in due.keys { state.sleepers.removeValue(forKey: id) }
      return Array(due.values)
    }
    for sleeper in due { sleeper.continuation.resume() }
  }

  // Returns once at least `count` tasks wait on this clock, or the test's time is up.
  func waitForSleepers(_ count: Int) async {
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let ready = state.withLock { state in
          guard state.sleepers.count < count, !Task.isCancelled else { return true }
          state.waiting.append((id, count, continuation))
          return false
        }
        if ready { continuation.resume() }
      }
    } onCancel: {
      let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
        guard let index = state.waiting.firstIndex(where: { $0.id == id }) else { return nil }
        return state.waiting.remove(at: index).continuation
      }
      continuation?.resume()
    }
  }
}

// Keeps every envelope the reporter sends, for the test to read in order.
actor RecordingTransport: SentryTransport {
  private(set) var received: [Data] = []
  private let unread: AsyncStream<Data>
  private let arrival: AsyncStream<Data>.Continuation

  init() {
    (unread, arrival) = AsyncStream.makeStream(of: Data.self)
  }

  func send(_ envelope: Data, to target: SentryTarget) async throws {
    received.append(envelope)
    arrival.yield(envelope)
  }

  // The next envelope the test hasn't read, once it is sent.
  func next() async throws -> Data {
    for await envelope in unread { return envelope }
    // Only the test's time limit ends the stream.
    throw CancellationError()
  }

  // The event an envelope carries.
  nonisolated static func event(_ envelope: Data) throws -> [String: Any] {
    let lines = envelope.split(separator: UInt8(ascii: "\n"))
    try #require(lines.count == 3)
    return try #require(JSONSerialization.jsonObject(with: Data(lines[2])) as? [String: Any])
  }
}
