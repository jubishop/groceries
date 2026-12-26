import AppSync
import Foundation
import HTTPTypes
import Hummingbird

// The outermost middleware: it names each request, echoes the name on every response, and turns
// every error into an error body, reporting the ones that aren't the client's.
struct ResponseMiddleware: RouterMiddleware {
  let headers: HeaderNames
  let reporter: FailureReporter

  func handle(
    _ request: Request,
    context: ServerContext,
    next: @concurrent (Request, ServerContext) async throws -> Response
  ) async throws -> Response {
    var context = context
    if let sent = request.headers[headers.requestID], SyncAPI.isRequestID(sent) {
      context.requestID = sent
    } else {
      context.requestID = UUID().uuidString
    }
    var response: Response
    do {
      response = try await next(request, context)
    } catch let error as APIError {
      response = try error.response
    } catch let error as any HTTPResponseError where error.status == .notFound {
      // No route matches the path and method.
      response = try APIError.notFound.response
    } catch {
      // Nobody waits for a cancelled request's answer, so what stopped it isn't a failure.
      if !Task.isCancelled {
        reporter.report(
          "request failed",
          fields: ["method": request.method.rawValue, "route": context.endpointPath ?? "unknown"],
          error: error,
          requestID: context.requestID
        )
      }
      response = try APIError.serverFailed.response
    }
    response.headers[headers.requestID] = context.requestID
    return response
  }
}

// Checks the app key, then the client header and minimum build, on every request but the health
// check.
struct ClientCheck: RouterMiddleware {
  typealias Context = ServerContext

  let app: String
  let headers: HeaderNames
  let appKey: String
  let minimumBuild: Int?

  func handle(
    _ request: Request,
    context: ServerContext,
    next: @concurrent (Request, ServerContext) async throws -> Response
  ) async throws -> Response {
    if request.method == .get, request.uri.path == SyncAPI.Path.health {
      return try await next(request, context)
    }
    guard let key = request.headers[headers.appKey], Self.equal(key, appKey) else {
      throw APIError.appKeyInvalid
    }
    guard let text = request.headers[headers.client], let client = ClientHeader(text) else {
      throw APIError.badRequest("The \(headers.client) header is missing or malformed.")
    }
    if let minimumBuild, client.build < minimumBuild {
      throw APIError.updateRequired(app, minimumBuild: minimumBuild)
    }
    var context = context
    context.client = client
    return try await next(request, context)
  }

  // Compares in time that depends only on the lengths, so a wrong key's timing doesn't reveal how
  // much of it matched.
  static func equal(_ given: String, _ expected: String) -> Bool {
    let given = Array(given.utf8)
    let expected = Array(expected.utf8)
    var difference: UInt8 = given.count == expected.count ? 0 : 1
    for index in 0..<max(given.count, expected.count) {
      let left = index < given.count ? given[index] : 0
      let right = index < expected.count ? expected[index] : 0
      difference |= left ^ right
    }
    return difference == 0
  }
}

// Requires one of the app's members, for every request but the health check and those of the app's
// own that need none.
struct MemberCheck: RouterMiddleware {
  typealias Context = ServerContext

  let headers: HeaderNames
  let members: Set<UUID>

  func handle(
    _ request: Request,
    context: ServerContext,
    next: @concurrent (Request, ServerContext) async throws -> Response
  ) async throws -> Response {
    guard let text = request.headers[headers.member], let id = UUID(uuidString: text) else {
      throw APIError.badRequest("The \(headers.member) header is missing or malformed.")
    }
    guard members.contains(id) else { throw APIError.memberUnknown }
    var context = context
    context.member = id
    return try await next(request, context)
  }
}
