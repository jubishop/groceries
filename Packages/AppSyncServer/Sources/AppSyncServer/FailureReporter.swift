import AppSync
import Foundation
import SQLiteNIO
import Synchronization

// Prints each failure as one JSON line on standard error, which the journal keeps, and with a
// Sentry target also reports it to Sentry. Failures carry nothing of the records and no error
// messages, which can quote the values that failed: the event, fields that say where it happened,
// the error's type and code, and the request ID.
//
// A kind of failure is its event and fields without the request ID. Sentry gets the first failure
// of a kind at once, which opens an hour for that kind. Later failures in the hour are folded:
// each still prints its line, and when the hour ends, Sentry gets the latest of them with
// `folded`, their number, and another hour opens. An hour that folds nothing closes, so the kind's
// next failure reports at once. A restart drops a pending count; the journal still has every line.
public final class FailureReporter: Sendable {
  private struct Fold {
    var count = 0
    var latest: Failure?
    // Ends the kind's hour; keeping it lets the hour's state own its wait.
    var window: Task<Void, Never>?
  }

  private let sentry: SentryTarget?
  private let release: String?
  private let environment: String
  private let transport: any SentryTransport
  private let clock: any ServerClock
  private let folds = Mutex<[String: Fold]>([:])
  // Reports still on their way to Sentry.
  private let sends = Mutex<[UUID: Task<Void, Never>]>([:])

  // Without a Sentry target, it only prints. Reports go through a transport that says what sent
  // them, such as "honeydo-server/1".
  public init(
    sentry: SentryTarget? = nil,
    release: String? = nil,
    environment: String = "production",
    transport: any SentryTransport = URLSessionSentryTransport(client: "app-sync-server/1"),
    clock: any ServerClock = SystemClock()
  ) {
    self.sentry = sentry
    self.release = release
    self.environment = environment
    self.transport = transport
    self.clock = clock
  }

  // Reports a failure: `event` names what failed and `fields` say where, such as the route.
  public func report(
    _ event: String,
    fields: [String: String] = [:],
    error: (any Error)? = nil,
    requestID: String? = nil
  ) {
    var fields = fields
    if let error {
      fields.merge(Self.describe(error)) { _, described in described }
    }
    let failure = Failure(event: event, fields: fields, requestID: requestID)
    writeLine(failure.record(folded: nil))
    guard sentry != nil else { return }
    let opened = folds.withLock { folds in
      if var fold = folds[failure.kind] {
        fold.count += 1
        fold.latest = failure
        folds[failure.kind] = fold
        return false
      }
      folds[failure.kind] = Fold(window: closeAfterAnHour(failure.kind))
      return true
    }
    if opened { send(failure, folded: nil) }
  }

  // Waits for the reports still on their way to Sentry, each of which ends within 10 seconds, so
  // a process can send them before it exits.
  public func flush() async {
    for send in sends.withLock({ Array($0.values) }) {
      await send.value
    }
  }

  private func closeAfterAnHour(_ kind: String) -> Task<Void, Never> {
    Task {
      do {
        try await clock.sleep(for: .seconds(3600))
      } catch {
        return
      }
      close(kind)
    }
  }

  private func close(_ kind: String) {
    let folded = folds.withLock { folds -> (Failure, Int)? in
      guard let fold = folds.removeValue(forKey: kind), let latest = fold.latest else { return nil }
      folds[kind] = Fold(window: closeAfterAnHour(kind))
      return (latest, fold.count)
    }
    if let (failure, count) = folded { send(failure, folded: count) }
  }

  private func send(_ failure: Failure, folded: Int?) {
    guard let sentry else { return }
    let id = UUID()
    let envelope: Data
    do {
      envelope = try SentryEnvelope.make(
        id: id,
        failure: failure,
        folded: folded,
        timestamp: clock.now,
        environment: environment,
        release: release
      )
    } catch {
      writeLine(
        Failure(event: "sentry report failed", fields: Self.describe(error)).record(folded: nil)
      )
      return
    }
    sends.withLock { sends in
      sends[id] = Task {
        do {
          try await transport.send(envelope, to: sentry)
        } catch {
          writeLine(
            Failure(event: "sentry report failed", fields: Self.describe(error)).record(folded: nil)
          )
        }
        _ = self.sends.withLock { $0.removeValue(forKey: id) }
      }
    }
  }

  private func writeLine(_ record: [String: JSONValue]) {
    do {
      var line = try JSONEncoder.sorted.encode(record)
      line.append(UInt8(ascii: "\n"))
      FileHandle.standardError.write(line)
    } catch {
      FileHandle.standardError.write(Data("{\"event\":\"failure line unwritable\"}\n".utf8))
    }
  }

  // An error's type and code, without its message.
  static func describe(_ error: any Error) -> [String: String] {
    var fields = ["error": String(reflecting: type(of: error))]
    switch error {
    case let error as SQLiteError:
      fields["code"] = String(describing: error.reason)
    case let error as StoreError:
      fields["code"] = String(describing: error)
    case let error as SentryTransportError:
      fields["code"] = String(describing: error)
    default:
      let error = error as NSError
      fields["code"] = "\(error.domain) \(error.code)"
    }
    return fields
  }
}

// One failure, as its line and report carry it.
struct Failure {
  let event: String
  let fields: [String: String]
  var requestID: String?

  // What folds failures together: the event and the fields, but not the request ID.
  var kind: String {
    ([event] + fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
      .joined(separator: "\n")
  }

  func record(folded: Int?) -> [String: JSONValue] {
    var record = fields.mapValues { JSONValue.string($0) }
    record["event"] = .string(event)
    if let requestID { record["requestId"] = .string(requestID) }
    if let folded { record["folded"] = .integer(folded) }
    return record
  }
}
