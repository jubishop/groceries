import AppSync
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

// Each request's context, with the request ID its response echoes and its failures carry.
struct ServerContext: RequestContext {
  var coreContext: CoreRequestContextStorage
  var requestID = ""
  // What the client header says, once checked, on every request but the health check.
  var client: ClientHeader?
  // Who sent it, once checked, on a route that needs a member.
  var member: UUID?

  init(source: ApplicationRequestContextSource) {
    coreContext = .init(source: source)
  }

  // The feed that the request's member reads, which nothing the phone sends chooses.
  func feed(of feeds: SyncFeeds) throws -> String {
    guard let member, let feed = feeds.name(for: member) else { throw APIError.memberUnknown }
    return feed
  }

  func arrival(at time: Int) throws -> Arrival {
    guard let member, let client else { throw APIError.memberUnknown }
    return Arrival(member: member, client: client, time: time)
  }
}

// The app's own header names, as the server reads them.
struct HeaderNames: Sendable {
  let appKey: HTTPField.Name
  let client: HTTPField.Name
  let member: HTTPField.Name
  let requestID: HTTPField.Name

  init(_ headers: SyncHeaders) {
    appKey = Self.named(headers.appKey)
    client = Self.named(headers.client)
    member = Self.named(headers.member)
    requestID = Self.named(headers.requestID)
  }

  private static func named(_ name: String) -> HTTPField.Name {
    guard let field = HTTPField.Name(name) else {
      preconditionFailure("\(name) is not a header name")
    }
    return field
  }
}

// A request the server refuses, as its status and an error body.
public struct APIError: Error {
  let status: HTTPResponse.Status
  var body: ErrorResponse

  // An app's own refusal, with a code its phones know and a message for whoever reads the exchange.
  public init(status: Int, code: SyncErrorCode, _ message: String) {
    self.init(HTTPResponse.Status(code: status), code, message)
  }

  init(_ status: HTTPResponse.Status, _ code: SyncErrorCode, _ message: String) {
    self.status = status
    body = ErrorResponse(error: message, code: code)
  }

  public static func badRequest(_ message: String) -> APIError {
    APIError(.badRequest, .badRequest, message)
  }

  static let appKeyInvalid = APIError(
    .unauthorized,
    .appKeyInvalid,
    "The app key is missing or wrong."
  )
  static let memberUnknown = APIError(
    .forbidden,
    .memberUnknown,
    "Only the app's members can sync."
  )
  public static let notFound = APIError(.notFound, .notFound, "Not found.")
  static let feedReset = APIError(
    .gone,
    .feedReset,
    "The feed restarted. Push every record, then pull from the beginning."
  )
  static let tooLarge = APIError(.contentTooLarge, .tooLarge, "The request is too large.")
  static let serverFailed = APIError(
    .internalServerError,
    SyncErrorCode(rawValue: "SERVER_ERROR"),
    "The server failed. Try again later."
  )

  static func updateRequired(_ app: String, minimumBuild: Int) -> APIError {
    var error = APIError(.upgradeRequired, .updateRequired, "Update \(app) to continue.")
    error.body.minimumBuild = minimumBuild
    return error
  }

  var response: Response {
    get throws {
      try Response.json(body, status: status)
    }
  }
}

extension Response {
  static let jsonType = "application/json; charset=utf-8"

  static func json(_ value: some Encodable, status: HTTPResponse.Status = .ok) throws -> Response {
    let body = try JSONEncoder.sorted.encode(value)
    return Response(
      status: status,
      headers: [.contentType: jsonType],
      body: .init(byteBuffer: ByteBuffer(bytes: body))
    )
  }
}

extension Request {
  // Reads the body as JSON of `type`, refusing a body over `limit` bytes with 413 and one that
  // doesn't decode with 400.
  func json<Value: Decodable>(_ type: Value.Type, limit: Int) async throws -> Value {
    let body = try await collected(limit: limit)
    do {
      return try JSONDecoder().decode(type, from: Data(body.readableBytesView))
    } catch {
      throw APIError.badRequest("The body isn't valid JSON for this request.")
    }
  }

  // The body, refusing one over `limit` bytes with 413.
  func collected(limit: Int) async throws -> ByteBuffer {
    do {
      return try await body.collect(upTo: limit)
    } catch is NIOTooManyBytesError {
      throw APIError.tooLarge
    }
  }
}
