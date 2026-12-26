import Foundation
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

let testServer = SyncServer(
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
    case "POST": return (200, try SyncJSON.encode(PushResponse(rejections: [])))
    case _ where request.url?.path().hasPrefix(SyncAPI.Path.photos) == true:
      return (404, try SyncJSON.encode(ErrorResponse(error: "Not found.", code: .notFound)))
    default:
      let cursor = FeedCursor(feedID: feed, seq: 1)
      if request.value(forHTTPHeaderField: "If-None-Match") == cursor.entityTag {
        return (304, Data())
      }
      return (
        200, try SyncJSON.encode(PullResponse(changes: [], cursor: cursor.description, more: false))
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
    return try SyncJSON.decode(PushRequest.self, from: body).records
      .map { wire in
        try #require(try SyncRecord(pulled: wire))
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
        let household = Household(database: database, time: time.source)
        if let member { try household.choose(member) }
        let reporter = RecordingReporter()
        let engine = SyncEngine(
          database: database,
          server: testServer,
          transport: transport,
          reporter: reporter,
          events: household.events,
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

extension SyncEngine {
  // Runs a cycle, then uploads photos until none is left or one fails, with another cycle after each,
  // then fetches photos the same way. Returns what the last cycle came to.
  func syncWithPhotos() async -> SyncOutcome {
    var outcome = await sync()
    while outcome == .synced, await movePhoto(.upload) == .moved { outcome = await sync() }
    while outcome == .synced, await movePhoto(.download) == .moved {}
    return outcome
  }
}

extension SyncModel {
  // Returns once `count` runs of cycles have ended and scheduled what follows.
  func runsEnded(_ count: Int) async {
    await until { self.endedRuns >= count }
  }

  // Returns once the background push has ended.
  func backgroundPush() async {
    await end(of: background)
  }
}

extension Household {
  func outbox() throws -> Outbox.Summary {
    try read { db in try Outbox.summary(db) }
  }

  func progress() throws -> SyncProgress? {
    try read { db in try SyncProgress.fetch(db) }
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

// A sync whose outcomes the test sets, counting its cycles.
final class FakeSync: Sendable {
  private struct State {
    var outcome = SyncOutcome.synced
    var cycles = 0
    var slow: Gate?
  }

  private let state = Mutex(State())

  var cycles: Int { state.withLock { $0.cycles } }

  func answer(_ outcome: SyncOutcome) {
    state.withLock { $0.outcome = outcome }
  }

  // Holds the cycles at the gate, as a slow server would.
  func hold(at gate: Gate) {
    state.withLock { $0.slow = gate }
  }

  func sync() async -> SyncOutcome {
    let (outcome, slow) = state.withLock { state in
      state.cycles += 1
      return (state.outcome, state.slow)
    }
    if let slow { await slow.pass() }
    return outcome
  }
}

// Pushes of events, each of which leaves some waiting while the test says so, with how many cycles had
// run by each.
final class FakeEventPush: Sendable {
  private let state = Mutex((left: 0, cycles: [Int]()))

  var cycles: [Int] { state.withLock { $0.cycles } }

  // Has this many pushes leave events waiting.
  func leaveSome(_ times: Int) { state.withLock { $0.left = times } }

  func push(after cycles: Int) -> Bool {
    state.withLock { state in
      state.cycles.append(cycles)
      state.left -= 1
      return state.left >= 0
    }
  }
}

// Waits on the server for a change, which last until the test answers them or the model drops them.
final class FakeServerWait: Sendable {
  private struct State {
    var count = 0
    var held: [UUID: CheckedContinuation<WaitOutcome, Never>] = [:]
    var waiting: [(count: Int, reached: AsyncStream<Void>.Continuation)] = []
  }

  private let state = Mutex(State())

  // The waits so far.
  var count: Int { state.withLock { $0.count } }

  // The waits neither answered nor dropped.
  var heldCount: Int { state.withLock { $0.held.count } }

  func wait() async -> WaitOutcome {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<WaitOutcome, Never>) in
        let (dropped, ready) = state.withLock { state in
          state.count += 1
          let count = state.count
          let ready = state.waiting.filter { $0.count <= count }.map(\.reached)
          state.waiting.removeAll { $0.count <= count }
          let dropped = Task.isCancelled
          if !dropped { state.held[id] = continuation }
          return (dropped, ready)
        }
        if dropped { continuation.resume(returning: .failed) }
        for waiter in ready { waiter.finish() }
      }
    } onCancel: {
      let dropped = state.withLock { $0.held.removeValue(forKey: id) }
      dropped?.resume(returning: .failed)
    }
  }

  // Returns once `count` waits have begun.
  func began(_ count: Int) async {
    let (begun, begin) = AsyncStream.makeStream(of: Void.self)
    state.withLock { state in
      if state.count < count { state.waiting.append((count, begin)) } else { begin.finish() }
    }
    for await _ in begun {}
  }

  // Answers the wait the server holds.
  func answer(_ outcome: WaitOutcome) {
    let held = state.withLock { state in
      defer { state.held = [:] }
      return Array(state.held.values)
    }
    for wait in held { wait.resume(returning: outcome) }
  }
}

// Photos that come to the outcomes the test lines up each way, and to idle once those run out.
final class FakePhotos: Sendable {
  private struct State {
    var outcomes: [PhotoDirection: [PhotoOutcome]] = [:]
    var moves: [PhotoDirection: Int] = [:]
    var slow: [PhotoDirection: Gate] = [:]
    var waiting:
      [(direction: PhotoDirection, count: Int, reached: AsyncStream<Void>.Continuation)] = []
  }

  private let state = Mutex(State())

  func moves(_ direction: PhotoDirection) -> Int {
    state.withLock { $0.moves[direction, default: 0] }
  }

  func answer(_ direction: PhotoDirection, _ outcomes: PhotoOutcome...) {
    state.withLock { $0.outcomes[direction] = outcomes }
  }

  // Holds the photos going that way at the gate, as a weak signal would.
  func hold(_ direction: PhotoDirection, at gate: Gate) {
    state.withLock { $0.slow[direction] = gate }
  }

  func move(_ direction: PhotoDirection) async -> PhotoOutcome {
    let (outcome, slow, ready) = state.withLock { state in
      state.moves[direction, default: 0] += 1
      let moves = state.moves[direction, default: 0]
      let ready = state.waiting.filter { $0.direction == direction && $0.count <= moves }
      state.waiting.removeAll { $0.direction == direction && $0.count <= moves }
      var outcomes = state.outcomes[direction, default: []]
      let outcome = outcomes.isEmpty ? PhotoOutcome.idle : outcomes.removeFirst()
      state.outcomes[direction] = outcomes
      return (outcome, state.slow[direction], ready)
    }
    for waiter in ready { waiter.reached.finish() }
    if let slow { await slow.pass() }
    return outcome
  }

  // Returns once `count` moves that way have been asked for.
  func asked(_ direction: PhotoDirection, _ count: Int) async {
    let (begun, begin) = AsyncStream.makeStream(of: Void.self)
    state.withLock { state in
      if state.moves[direction, default: 0] < count {
        state.waiting.append((direction, count, begin))
      } else {
        begin.finish()
      }
    }
    for await _ in begun {}
  }
}

// A network path the test turns on and off.
final class FakeNetwork: NetworkMonitor {
  private let stream: AsyncStream<Bool>
  private let continuation: AsyncStream<Bool>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
  }

  func paths() -> AsyncStream<Bool> { stream }

  func set(available: Bool) {
    continuation.yield(available)
  }
}

final class RecordingActivity: BackgroundActivity {
  private let reasons = Mutex<[String]>([])

  var recorded: [String] { reasons.withLock { $0 } }

  func keepRunning<Value>(
    _ reason: String,
    during work: () async throws -> Value
  ) async rethrows -> Value {
    reasons.withLock { $0.append(reason) }
    return try await work()
  }
}

extension Household {
  // Adds an item to the list by name and returns its ID, which derives from the name.
  func added(_ name: String) throws -> UUID {
    try add(name)
    return RecordID.item(name: name)
  }
}
