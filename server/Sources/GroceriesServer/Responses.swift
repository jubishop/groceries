import Foundation
import GroceriesSync
import HTTPTypes
import Hummingbird
import NIOCore

// Each request's context, with the request ID its response echoes and its failures carry.
struct ServerContext: RequestContext {
  var coreContext: CoreRequestContextStorage
  var requestID = ""

  init(source: ApplicationRequestContextSource) {
    coreContext = .init(source: source)
  }
}

extension HTTPField.Name {
  static let groceriesAppKey = named(SyncAPI.Header.appKey)
  static let groceriesClient = named(SyncAPI.Header.client)
  static let groceriesMember = named(SyncAPI.Header.member)
  static let groceriesRequestID = named(SyncAPI.Header.requestID)

  private static func named(_ name: String) -> Self {
    guard let field = Self(name) else { preconditionFailure("\(name) is not a header name") }
    return field
  }
}

// A request the server refuses, as its status and an error body.
struct APIError: Error {
  let status: HTTPResponse.Status
  var body: ErrorResponse

  init(_ status: HTTPResponse.Status, _ code: SyncErrorCode, _ message: String) {
    self.status = status
    body = ErrorResponse(error: message, code: code)
  }

  static func badRequest(_ message: String) -> APIError {
    APIError(.badRequest, .badRequest, message)
  }

  static let appKeyInvalid = APIError(
    .unauthorized,
    .appKeyInvalid,
    "The app key is missing or wrong."
  )
  static let memberNotRegistered = APIError(
    .forbidden,
    .memberNotRegistered,
    "Register this member first."
  )
  static let notFound = APIError(.notFound, .notFound, "Not found.")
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

  static func updateRequired(minimumBuild: Int) -> APIError {
    var error = APIError(.upgradeRequired, .updateRequired, "Update Groceries to continue.")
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
  static func json(_ value: some Encodable, status: HTTPResponse.Status = .ok) throws -> Response {
    let body = try JSONEncoder.sorted.encode(value)
    return Response(
      status: status,
      headers: [.contentType: "application/json; charset=utf-8"],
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
