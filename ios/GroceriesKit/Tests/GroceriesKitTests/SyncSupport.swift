import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

let testServer = SyncServer(
  groceries,
  url: url("https://groceries.test"),
  appKey: "test-app-key",
  client: clientHeader(build: 7)
)

func url(_ text: String) -> URL {
  guard let url = URL(string: text) else { fatalError("\(text) is not a URL") }
  return url
}

func clientHeader(build: Int) -> ClientHeader {
  guard let header = ClientHeader(version: "1.0", build: build) else {
    fatalError("ios/1.0/\(build) is not a client header")
  }
  return header
}

// The waits on these doubles are streams that carry nothing and end once finished. They end too once
// their task is cancelled, as by a test's time limit, so a test that fails doesn't leave its process
// running.

// Holds whatever passes through it until the test opens it.
final class Gate: Sendable {
  private struct State {
    var opened = false
    var held: [AsyncStream<Void>.Continuation] = []
    var arrivals: [AsyncStream<Void>.Continuation] = []
  }

  private let state = Mutex(State())

  func pass() async {
    let (opened, open) = AsyncStream.makeStream(of: Void.self)
    let ready = state.withLock { state in
      if state.opened { return [open] }
      state.held.append(open)
      defer { state.arrivals = [] }
      return state.arrivals
    }
    for waiter in ready { waiter.finish() }
    for await _ in opened {}
  }

  // Returns once something is held.
  func arrival() async {
    let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
    state.withLock { state in
      if state.held.isEmpty { state.arrivals.append(arrive) } else { arrive.finish() }
    }
    for await _ in arrived {}
  }

  func open() {
    let held = state.withLock { state in
      state.opened = true
      defer { state.held = [] }
      return state.held
    }
    for waiter in held { waiter.finish() }
  }
}

// A transport that answers each request with its handler, by default as a server holding nothing
// else would, and keeps the requests.
final class ScriptedTransport: HTTPTransport {
  typealias Handler = @Sendable (URLRequest) throws -> (status: Int, body: Data)

  private struct State {
    var requests: [URLRequest] = []
    var handler: Handler
    // The gates that hold calls' answers, or nil once nothing is held any more.
    var slow: [String: Gate]? = [:]
  }

  private let state: Mutex<State>

  init(_ handler: @escaping Handler = ScriptedTransport.accepting) {
    state = Mutex(State(handler: handler))
  }

  var requests: [URLRequest] { state.withLock { $0.requests } }

  // Each request as "<method> <path>".
  var calls: [String] { requests.map(Self.call) }

  private static func call(_ request: URLRequest) -> String {
    "\(request.httpMethod ?? "") \(request.url?.path() ?? "")"
  }

  func answer(_ handler: @escaping Handler) {
    state.withLock { $0.handler = handler }
  }

  // Holds the answers to each `call`, a "<method> <path>", at the gate, as a weak signal would.
  func hold(_ call: String, at gate: Gate) {
    state.withLock { $0.slow?[call] = gate }
  }

  // Lets through every answer it holds, and each one after.
  func release() {
    let gates = state.withLock { state in
      defer { state.slow = nil }
      return state.slow ?? [:]
    }
    for gate in gates.values { gate.open() }
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (handler, slow) = state.withLock { state in
      state.requests.append(request)
      return (state.handler, state.slow?[Self.call(request)])
    }
    let (status, body) = try handler(request)
    if let slow { await slow.pass() }
    guard
      let url = request.url,
      let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: nil
      )
    else { throw URLError(.badURL) }
    return (body, response)
  }

  static let feed = uuid("FEED0000-0000-4000-8000-000000000000")

  // Takes every push and photo, holds no photo, and has no changes after the first page.
  static let accepting: Handler = { request in
    switch request.httpMethod {
    case "PUT": return (204, Data())
    case "POST": return (200, try JSONEncoder().encode(PushResponse(rejections: [])))
    case _ where request.url?.path().hasPrefix(SyncAPI.Path.photos) == true:
      return (404, try JSONEncoder().encode(ErrorResponse(error: "Not found.", code: .notFound)))
    default:
      let cursor = FeedCursor(feedID: feed, seq: 1)
      if request.value(forHTTPHeaderField: "If-None-Match") == cursor.entityTag {
        return (304, Data())
      }
      return (
        200,
        try JSONEncoder().encode(PullResponse(changes: [], cursor: cursor.description, more: false))
      )
    }
  }

  // The records every push so far carried.
  func pushed() throws -> [SyncRecord] {
    try requests.filter { $0.httpMethod == "POST" }.flatMap(Self.pushed)
  }

  // The records a push request carried.
  static func pushed(_ request: URLRequest) throws -> [SyncRecord] {
    let body = try #require(request.httpBody)
    return try JSONDecoder().decode(PushRequest.self, from: body).records
      .map { wire in
        try #require(try SyncRecord(pulled: wire, in: groceries))
      }
  }
}

final class RecordingReporter: SyncReporter {
  private let problems = Mutex<[SyncProblem]>([])

  var reported: [SyncProblem] { problems.withLock { $0 } }

  func report(_ problem: SyncProblem) {
    problems.withLock { $0.append(problem) }
  }
}

// Runs `body` with the household of Alex's phone, or `member`'s, and a sync engine on its database,
// at the priority the app runs both. At a test's own lower one, the engine's reads, which GRDB
// queues as user-initiated, would wait on the test's. The test's time limit ends whatever
// `transport` holds, and this even while `body` goes on, as when the engine's own tasks wait on
// each other.
func withEngine<Result: Sendable>(
  transport: ScriptedTransport = ScriptedTransport(),
  member: Member? = .owner,
  now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
  _ body: @escaping @Sendable (Household, SyncEngine, RecordingReporter) async throws -> Result
) async throws -> Result {
  let (results, ended) = AsyncThrowingStream.makeStream(of: Result.self)
  let run = Task(priority: .userInitiated) {
    do {
      let result = try await withAsyncTemporaryDirectory { directory in
        let time = FakeTime()
        let database = try AppDatabase(directory: directory)
        let household = try Household(database: database, time: time.source)
        if let member { try household.choose(member) }
        let reporter = RecordingReporter()
        let engine = household.syncEngine(
          server: testServer,
          transport: transport,
          reporter: reporter,
          now: now
        )
        return try await body(household, engine, reporter)
      }
      ended.yield(result)
      ended.finish()
    } catch {
      ended.finish(throwing: error)
    }
  }
  return try await withTaskCancellationHandler {
    for try await result in results { return result }
    // Only the test's time limit ends the stream without a result.
    throw CancellationError()
  } onCancel: {
    run.cancel()
    // The engine sends its requests from tasks of its own, which no cancellation reaches.
    transport.release()
  }
}

// Gives the main thread the app's priority until the caller next suspends, which puts it back. In a
// test's process it has a lower one, so the engine's reads would wait on any read made there, which
// bin/check-ios fails as a priority inversion.
@MainActor
func raiseMainThread() throws {
  try #require(pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0) == 0)
}

extension SyncModel {
  // Returns once the background push has ended.
  func backgroundPush() async {
    await end(of: background)
  }
}

extension Household {
  func outbox() throws -> Outbox.Summary {
    try store.read { db in try Outbox.summary(db) }
  }

  // The writes that wait to sync, in the order the phone made them.
  func waiting() throws -> [SyncRecord] {
    try store.read { db in try String.fetchAll(db, sql: "SELECT record FROM outbox ORDER BY seq") }
      .map { text in
        let wire = try JSONDecoder().decode(WireRecord.self, from: Data(text.utf8))
        return try #require(try SyncRecord(pulled: wire, in: groceries))
      }
  }
}

// Sleeps that the test ends, keeping every duration asked for.
final class ManualSleeper: SyncSleeper {
  private struct Sleep {
    let id: UUID
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var requested: [Duration] = []
    var pending: [Sleep] = []
    var waiting: [(count: Int, reached: AsyncStream<Void>.Continuation)] = []
  }

  private let state = Mutex(State())

  func sleep(for duration: Duration) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let (cancelled, ready) = state.withLock { state in
          state.requested.append(duration)
          let count = state.requested.count
          let ready = state.waiting.filter { $0.count <= count }.map(\.reached)
          state.waiting.removeAll { $0.count <= count }
          // Cancelled before it was pending, `onCancel` found nothing to end.
          let cancelled = Task.isCancelled
          if !cancelled { state.pending.append(Sleep(id: id, continuation: continuation)) }
          return (cancelled, ready)
        }
        if cancelled { continuation.resume(throwing: CancellationError()) }
        for waiter in ready { waiter.finish() }
      }
    } onCancel: {
      let sleep = state.withLock { state -> Sleep? in
        guard let index = state.pending.firstIndex(where: { $0.id == id }) else { return nil }
        return state.pending.remove(at: index)
      }
      sleep?.continuation.resume(throwing: CancellationError())
    }
  }

  // The first `count` durations asked for, once that many sleeps have begun.
  func requests(_ count: Int) async -> [Duration] {
    let (begun, begin) = AsyncStream.makeStream(of: Void.self)
    state.withLock { state in
      if state.requested.count < count {
        state.waiting.append((count, begin))
      } else {
        begin.finish()
      }
    }
    for await _ in begun {}
    return state.withLock { Array($0.requested.prefix(count)) }
  }

  // The sleeps so far, ended or not.
  var requestedCount: Int { state.withLock { $0.requested.count } }

  // The sleeps neither ended nor cancelled.
  var pendingCount: Int { state.withLock { $0.pending.count } }

  // Ends the newest sleep still pending.
  func wake() {
    let sleep = state.withLock { $0.pending.popLast() }
    sleep?.continuation.resume()
  }
}

extension Household {
  // Adds an item to the list by name and returns its ID, which derives from the name.
  func added(_ name: String) throws -> UUID {
    try add(name)
    return RecordID.item(name: name)
  }
}
