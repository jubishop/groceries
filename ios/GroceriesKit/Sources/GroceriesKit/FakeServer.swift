import Foundation
import GroceriesSync

// An in-process stand-in for the server, which Groceries Dev uses in place of the network when a UI
// test asks for one.
public enum FakeServer: String, Sendable, CaseIterable {
  // Accepts every request and holds no other phone's changes.
  case accepting
  // Accepts every request, and holds Milk, which another member, Sam, put on the list.
  case anotherMember = "another-member"
  // The phone has no network connection.
  case offline
  // Accepts every request but a photo's, which times out, as on a weak signal.
  case photosTimingOut = "photos-timing-out"
  // The server no longer serves this build.
  case updateRequired = "update-required"

  // The feed the accepting server's cursors name.
  static let feedID = UUID(uuid: (0x0F, 0xEE, 0xD0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))

  public var transport: any HTTPTransport { FakeServerTransport(server: self) }

  // Every record on the server.
  var records: [SyncRecord] {
    guard self == .anotherMember else { return [] }
    let sam = UUID(uuid: (0x5A, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
    // Noon in San Francisco on June 1, 2026.
    let clock = SyncClock(time: 1_780_340_400_000, counter: 0, member: sam)
    let milk = RecordID.item(name: "Milk")
    let writes: [(RecordType, UUID, [FieldName: FieldValue])] = [
      (.member, sam, [.name: .string("Sam")]),
      (.item, milk, [.name: .string("Milk"), .deleted: .bool(false)]),
      (
        .entry, milk,
        [
          .checked: .bool(false), .addedBy: .id(sam), .addedAt: .integer(clock.time),
          .deleted: .bool(false),
        ]
      ),
    ]
    return writes.map { type, id, values in
      SyncRecord(type: type, id: id, fields: values.mapValues { SyncField($0, clock: clock) })
    }
  }
}

struct FakeServerTransport: HTTPTransport {
  let server: FakeServer

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw URLError(.badURL) }
    switch server {
    case .offline:
      throw URLError(.notConnectedToInternet)
    case .updateRequired:
      let body = ErrorResponse(
        error: "Update Groceries to continue.",
        code: .updateRequired,
        minimumBuild: 1_000_000
      )
      return try respond(426, body, to: url)
    case .photosTimingOut where url.path().hasPrefix(SyncAPI.Path.photos):
      throw URLError(.timedOut)
    case .accepting, .anotherMember, .photosTimingOut:
      if request.httpMethod == "POST" {
        return try respond(200, PushResponse(rejections: []), to: url)
      }
      if request.httpMethod == "GET", url.path().hasPrefix(SyncAPI.Path.photos) {
        return try respond(404, ErrorResponse(error: "Not found.", code: .notFound), to: url)
      }
      if request.httpMethod == "GET" {
        let head = FeedCursor(feedID: FakeServer.feedID, seq: 0)
        if request.value(forHTTPHeaderField: "If-None-Match") == head.entityTag {
          if let wait = Self.wait(url) { try await Task.sleep(for: .seconds(wait)) }
          return (Data(), try response(304, to: url))
        }
        return try respond(
          200,
          PullResponse(
            changes: server.records.map { WireRecord($0) },
            cursor: head.description,
            more: false
          ),
          to: url
        )
      }
      return try respond(200, EmptyResponse(), to: url)
    }
  }

  // The seconds the phone asks the server to hold a pull, or nil for one to answer at once.
  private static func wait(_ url: URL) -> Int? {
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    guard let text = query?.first(where: { $0.name == SyncAPI.Path.wait })?.value else {
      return nil
    }
    return Int(text)
  }

  private func respond(
    _ status: Int,
    _ body: some Encodable,
    to url: URL
  ) throws -> (Data, HTTPURLResponse) {
    (try SyncJSON.encode(body), try response(status, to: url))
  }

  private func response(_ status: Int, to url: URL) throws -> HTTPURLResponse {
    guard
      let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json"]
      )
    else { throw URLError(.badServerResponse) }
    return response
  }
}
