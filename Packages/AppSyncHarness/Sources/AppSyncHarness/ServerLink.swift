import AppSync
import AppSyncPhone
import Foundation
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Synchronization

// What a phone's link to the server does to a request.
public enum LinkFault: Equatable, Sendable {
  // The phone has no network connection, so the request never leaves it.
  case offline
  // The server handles the request, but its response never arrives.
  case lostResponse
  // The link answers with this status, as a failing proxy would, and the server never sees it.
  case status(Int)
}

// A phone's connection to the server running in process, through the test client of the session
// that is running, with the faults the test sets.
public final class ServerLink: HTTPTransport {
  private struct State {
    var client: (any TestClientProtocol)?
    // The fault every request shows, such as being offline.
    var steady: LinkFault?
    // Faults the next requests show, in order, before the steady one applies again.
    var next: [LinkFault?] = []
    // Each request the phone made.
    var made: [URLRequest] = []
    // "<method> <path>" of each request the server handled.
    var handled: [String] = []
    // Fields that the phone's build doesn't know, so it neither sends nor reads them. It skips
    // every record of a type without any it knows.
    var unknown: [RecordType: Set<FieldName>] = [:]
  }

  private let state = Mutex(State())

  public init() {}

  public var client: (any TestClientProtocol)? { state.withLock { $0.client } }

  // Each request the phone made, oldest first.
  public var made: [URLRequest] { state.withLock { $0.made } }

  // "<method> <path>" of each request the server handled, oldest first.
  public var handled: [String] { state.withLock { $0.handled } }

  // The harness's server links its phones itself while it runs.
  public func connect(_ client: (any TestClientProtocol)?) {
    state.withLock { $0.client = client }
  }

  public func goOffline() {
    state.withLock { $0.steady = .offline }
  }

  // Makes the phone one of a build that doesn't know these fields, or knows them all again.
  public func hide(_ fields: [RecordType: Set<FieldName>]) {
    state.withLock { $0.unknown = fields }
  }

  // Makes the phone one of a build that doesn't know a type of record.
  public func hide(_ type: RecordType) {
    hide([type: Set(type.fieldNames)])
  }

  public func reconnect() {
    state.withLock { $0.steady = nil }
  }

  // Applies `faults` to the next requests, one each, where nil lets a request through.
  public func fail(_ faults: LinkFault?...) {
    state.withLock { $0.next = faults }
  }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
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
            removed: page.removed,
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
    guard let hidden = unknown.first(where: { $0.key.rawValue == type })?.value else { return self }
    let known = fields.filter { name, _ in !hidden.contains { $0.rawValue == name } }
    // The phone knows every type the server does, so another name stands for one it doesn't.
    return WireRecord(type: known.isEmpty ? "unknown" : type, id: id, fields: known)
  }
}
