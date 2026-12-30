import AppSync
import Foundation

// An in-process stand-in for the server, which a build for UI tests uses in place of the network.
public struct FakeServerTransport: HTTPTransport {
  public enum Behavior: Sendable {
    // Accepts every request, and gives the records it holds to whoever asks.
    case accepting
    // The phone has no network connection.
    case offline
    // Accepts every request but a photo's, which times out, as on a weak signal.
    case photosTimingOut
    // The server no longer serves this build.
    case updateRequired
  }

  // The feed the accepting server's cursors name.
  static let feedID = UUID(uuid: (0x0F, 0xEE, 0xD0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))

  private let behavior: Behavior
  private let records: [SyncRecord]

  public init(_ behavior: Behavior, holding records: [SyncRecord] = []) {
    self.behavior = behavior
    self.records = records
  }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw URLError(.badURL) }
    switch behavior {
    case .offline:
      throw URLError(.notConnectedToInternet)
    case .updateRequired:
      let body = ErrorResponse(
        error: "Update the app to continue.",
        code: .updateRequired,
        minimumBuild: 1_000_000
      )
      return try respond(426, body, to: url)
    case .photosTimingOut where url.path().hasPrefix(SyncAPI.Path.photos):
      throw URLError(.timedOut)
    case .accepting, .photosTimingOut:
      if request.httpMethod == "POST" {
        var response = PushResponse(rejections: [])
        if url.path() == SyncAPI.Path.records, let body = request.httpBody {
          // It lets go of whatever a phone erases.
          response.erasures = try SyncJSON.decode(PushRequest.self, from: body).erasures?
            .map { _ in ErasureAnswer() }
        }
        return try respond(200, response, to: url)
      }
      if request.httpMethod == "GET", url.path().hasPrefix(SyncAPI.Path.photos) {
        return try respond(404, ErrorResponse(error: "Not found.", code: .notFound), to: url)
      }
      if request.httpMethod == "GET" { return try await pull(request, from: url) }
      return (Data(), try response(204, to: url))
    }
  }

  private func pull(_ request: URLRequest, from url: URL) async throws -> (Data, HTTPURLResponse) {
    let head = FeedCursor(feedID: Self.feedID, seq: 0)
    guard request.value(forHTTPHeaderField: "If-None-Match") != head.entityTag else {
      if let wait = Self.wait(url) { try await Task.sleep(for: .seconds(wait)) }
      return (Data(), try response(304, to: url))
    }
    return try respond(
      200,
      PullResponse(
        changes: records.map { WireRecord($0) },
        cursor: head.description,
        more: false
      ),
      to: url
    )
  }

  // The seconds the phone asks the server to hold a pull, or nil for one to answer at once.
  private static func wait(_ url: URL) -> Int? {
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    return query?.first { $0.name == SyncAPI.Path.wait }?.value.flatMap(Int.init)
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
