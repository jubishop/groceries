import Foundation
import GroceriesSync
import HTTPTypes
import Hummingbird

// The outermost middleware: it names each request, echoes the name on every response, and turns
// every error into an error body, reporting the ones that aren't the client's.
struct ResponseMiddleware: RouterMiddleware {
  let reporter: FailureReporter

  func handle(
    _ request: Request,
    context: ServerContext,
    next: @concurrent (Request, ServerContext) async throws -> Response
  ) async throws -> Response {
    var context = context
    if let sent = request.headers[.groceriesRequestID], SyncAPI.isRequestID(sent) {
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
    response.headers[.groceriesRequestID] = context.requestID
    return response
  }
}

// Checks the app key, then the client header and minimum build, on every request but the health
// check.
struct ClientCheck: RouterMiddleware {
  typealias Context = ServerContext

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
    guard let key = request.headers[.groceriesAppKey], Self.equal(key, appKey) else {
      throw APIError.appKeyInvalid
    }
    guard let text = request.headers[.groceriesClient], let client = ClientHeader(text) else {
      throw APIError.badRequest("The Groceries-Client header is missing or malformed.")
    }
    if let minimumBuild, client.build < minimumBuild {
      throw APIError.updateRequired(minimumBuild: minimumBuild)
    }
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

// Requires one of the household's two members, for every request but the health check.
struct MemberCheck: RouterMiddleware {
  typealias Context = ServerContext

  func handle(
    _ request: Request,
    context: ServerContext,
    next: @concurrent (Request, ServerContext) async throws -> Response
  ) async throws -> Response {
    guard let text = request.headers[.groceriesMember], let id = UUID(uuidString: text) else {
      throw APIError.badRequest("The Groceries-Member header is missing or malformed.")
    }
    guard Member(id: id) != nil else { throw APIError.memberUnknown }
    return try await next(request, context)
  }
}
