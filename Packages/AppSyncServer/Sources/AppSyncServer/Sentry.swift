import AppSync
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Where a Sentry DSN sends events: its envelope endpoint and public key.
public struct SentryTarget: Sendable, Equatable {
  public let url: URL
  public let key: String

  // A DSN has the form https://<public key>@<host>[/<path>]/<project ID>.
  public init?(dsn: String) {
    guard let components = URLComponents(string: dsn),
      let scheme = components.scheme, ["http", "https"].contains(scheme),
      let key = components.user, !key.isEmpty,
      let host = components.host, !host.isEmpty
    else { return nil }
    var path = components.path.split(separator: "/", omittingEmptySubsequences: false)
    guard let project = path.popLast(), !project.isEmpty,
      project.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") })
    else { return nil }
    var endpoint = URLComponents()
    endpoint.scheme = scheme
    endpoint.host = host
    endpoint.port = components.port
    endpoint.path = path.joined(separator: "/") + "/api/\(project)/envelope/"
    guard let url = endpoint.url else { return nil }
    self.url = url
    self.key = key
  }
}

// Sends an envelope to Sentry. The server's sends it over HTTPS, and tests record it.
public protocol SentryTransport: Sendable {
  func send(_ envelope: Data, to target: SentryTarget) async throws
}

public enum SentryTransportError: Error {
  case status(Int)
}

public struct URLSessionSentryTransport: SentryTransport {
  // What the reports say sent them, such as "honeydo-server/1".
  private let client: String

  public init(client: String) {
    self.client = client
  }

  public func send(_ envelope: Data, to target: SentryTarget) async throws {
    var request = URLRequest(url: target.url, timeoutInterval: 10)
    request.httpMethod = "POST"
    request.setValue("application/x-sentry-envelope", forHTTPHeaderField: "Content-Type")
    request.setValue(
      "Sentry sentry_version=7, sentry_key=\(target.key), sentry_client=\(client)",
      forHTTPHeaderField: "X-Sentry-Auth"
    )
    let (_, response) = try await URLSession.shared.upload(for: request, from: envelope)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw SentryTransportError.status(status) }
  }
}

// A Sentry envelope holding one event, made without an SDK. The event holds nothing but the
// failure: its fields as the failure context, the error type as the exception type, the event as
// its value, and the environment and release. Its fingerprint is the failure's kind, so Sentry
// makes one issue of each kind; by the type and value alone, it would put every route's errors of
// a type in one.
enum SentryEnvelope {
  static func make(
    id: UUID,
    failure: Failure,
    folded: Int?,
    timestamp: Date,
    environment: String,
    release: String?
  ) throws -> Data {
    let eventID = id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let event = Event(
      eventID: eventID,
      timestamp: timestamp.timeIntervalSince1970,
      environment: environment,
      release: release,
      fingerprint: [failure.kind],
      exception: Event.Exceptions(values: [
        Event.Exception(
          type: failure.fields["error"] ?? failure.event,
          value: failure.fields["error"] == nil ? nil : failure.event
        )
      ]),
      tags: Event.Tags(event: failure.event, requestID: failure.requestID),
      contexts: ["failure": failure.record(folded: folded)]
    )
    let encoder = JSONEncoder.sorted
    var envelope = Data()
    for part in [
      try encoder.encode(["event_id": eventID]), try encoder.encode(["type": "event"]),
      try encoder.encode(event),
    ] {
      if !envelope.isEmpty { envelope.append(UInt8(ascii: "\n")) }
      envelope.append(part)
    }
    return envelope
  }

  private struct Event: Encodable {
    struct Exceptions: Encodable {
      let values: [Exception]
    }

    struct Exception: Encodable {
      struct Mechanism: Encodable {
        let type = "generic"
        let handled = true
      }

      let type: String
      let value: String?
      let mechanism = Mechanism()
    }

    struct Tags: Encodable {
      let event: String
      let requestID: String?

      private enum CodingKeys: String, CodingKey {
        case event
        case requestID = "request_id"
      }
    }

    let eventID: String
    let timestamp: Double
    let platform = "other"
    let level = "error"
    let environment: String
    let release: String?
    let fingerprint: [String]
    let exception: Exceptions
    let tags: Tags
    let contexts: [String: [String: JSONValue]]

    private enum CodingKeys: String, CodingKey {
      case eventID = "event_id"
      case timestamp
      case platform
      case level
      case environment
      case release
      case fingerprint
      case exception
      case tags
      case contexts
    }
  }
}
