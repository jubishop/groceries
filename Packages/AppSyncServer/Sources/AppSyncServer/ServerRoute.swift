import AppSync
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

// A request of an app's own that the server answers. It passes the same checks as sync's, and gets
// the same request ID, error bodies, and failure reports.
public struct ServerRoute: Sendable {
  public enum Method: Sendable {
    case get
    case post
    case put
    case delete

    var request: HTTPRequest.Method {
      switch self {
      case .get: .get
      case .post: .post
      case .put: .put
      case .delete: .delete
      }
    }
  }

  public typealias Answer = @Sendable (ServerRequest) async throws -> ServerResponse

  let method: Method
  let path: String
  let needsMember: Bool
  let answer: Answer

  // A route at a path such as "/v1/devices/:id", whose parts with a colon are parameters. Without
  // `needsMember`, it answers a phone whose person hasn't said who they are yet. An answer throws
  // an APIError to refuse a request, and any other error is a failure of the server's.
  public init(
    _ method: Method,
    _ path: String,
    needsMember: Bool = true,
    _ answer: @escaping Answer
  ) {
    self.method = method
    self.path = path
    self.needsMember = needsMember
    self.answer = answer
  }

  @concurrent
  func respond(_ request: Request, _ context: ServerContext) async throws -> Response {
    let answer = try await answer(ServerRequest(request: request, context: context))
    var headers = HTTPFields()
    if let contentType = answer.contentType { headers[.contentType] = contentType }
    return Response(
      status: .init(code: answer.status),
      headers: headers,
      body: .init(byteBuffer: ByteBuffer(bytes: answer.body))
    )
  }
}

public struct ServerRequest: Sendable {
  private let request: Request
  private let context: ServerContext

  init(request: Request, context: ServerContext) {
    self.request = request
    self.context = context
  }

  // Who sent it, or nil on a route that needs no member.
  public var member: UUID? { context.member }

  public var requestID: String { context.requestID }

  // The value of a parameter of the route's path, or nil for one it doesn't have.
  public func parameter(_ name: String) -> String? {
    context.parameters.get(name)
  }

  public func query(_ name: String) -> String? {
    request.uri.queryParameters[name[...]].map(String.init)
  }

  // The body, refusing one over `limit` bytes with 413.
  public func body(limit: Int = SyncLimits.pushBytes) async throws -> Data {
    Data(try await request.collected(limit: limit).readableBytesView)
  }

  // The body read as JSON of `type`, refusing one that doesn't decode with 400.
  public func json<Value: Decodable>(
    _ type: Value.Type,
    limit: Int = SyncLimits.pushBytes
  ) async throws -> Value {
    try await request.json(type, limit: limit)
  }
}

public struct ServerResponse: Sendable {
  public var status: Int
  public var contentType: String?
  public var body: Data

  public init(status: Int, contentType: String? = nil, body: Data = Data()) {
    self.status = status
    self.contentType = contentType
    self.body = body
  }

  public static let noContent = ServerResponse(status: 204)

  public static func json(_ value: some Encodable, status: Int = 200) throws -> ServerResponse {
    ServerResponse(
      status: status,
      contentType: Response.jsonType,
      body: try JSONEncoder.sorted.encode(value)
    )
  }
}
