import Foundation
import GroceriesSync

// Sends one HTTP request. The app uses URLSession; tests, the two-phone harness, and Groceries Dev's
// fake servers answer requests in process.
public protocol HTTPTransport: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

// Sends requests through URLSession, which gives up on one after 10 seconds, or 60 for a photo.
public struct URLSessionTransport: HTTPTransport {
  private let session = Self.session(timeout: SyncServer.timeout)
  private let photoSession = Self.session(timeout: SyncServer.photoTimeout)

  public init() {}

  private static func session(timeout: TimeInterval) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    // Sync keeps its own copy, so URLSession caches nothing, and a poll's 304 reaches the engine.
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    // The engine waits for a network path itself.
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let session = request.timeoutInterval > SyncServer.timeout ? photoSession : session
    let (data, response) = try await session.data(for: request)
    guard let response = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    return (data, response)
  }
}

// The server the engine syncs with, and how the app names itself to it.
public struct SyncServer: Sendable {
  // Seconds before a request gives up.
  static let timeout: TimeInterval = 10
  // A photo's, which can take longer than any other request on a weak signal.
  static let photoTimeout: TimeInterval = 60

  public let url: URL
  public let appKey: String
  public let client: ClientHeader

  public init(url: URL, appKey: String, client: ClientHeader) {
    self.url = url
    self.appKey = appKey
    self.client = client
  }

  // The build's server, or nil when its version can't name it in the Groceries-Client header.
  public init?(configuration: AppConfiguration) {
    guard let client = ClientHeader(version: configuration.version, build: configuration.build)
    else { return nil }
    self.init(url: configuration.serverURL, appKey: configuration.appKey, client: client)
  }

  // A request to `path`, with the headers every request carries.
  func request(
    _ method: String,
    _ path: String,
    member: UUID,
    query: [URLQueryItem] = [],
    body: Data? = nil,
    contentType: String = "application/json",
    timeout: TimeInterval = SyncServer.timeout
  ) -> URLRequest {
    var url = url.appending(path: path)
    if !query.isEmpty { url.append(queryItems: query) }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = method
    request.setValue(appKey, forHTTPHeaderField: SyncAPI.Header.appKey)
    request.setValue(client.description, forHTTPHeaderField: SyncAPI.Header.client)
    request.setValue(member.uuidString, forHTTPHeaderField: SyncAPI.Header.member)
    request.setValue(UUID().uuidString, forHTTPHeaderField: SyncAPI.Header.requestID)
    if let body {
      request.httpBody = body
      request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    }
    return request
  }
}

// Keeps the process running while work that already started finishes, after the person leaves the
// app, for as long as iOS allows, about half a minute. The app pushes its outbox this way as it
// goes to the background; tests record theirs.
public protocol BackgroundActivity: Sendable {
  // Runs `work`, asking iOS for time to finish it named by `reason`.
  func keepRunning<Value>(
    _ reason: String,
    during work: () async throws -> Value
  ) async rethrows -> Value
}

// iOS's expiring activity. iOS runs its block on a queue of its own and suspends the process only
// after the block returns, so the block waits for the work. If iOS's time runs out first, it calls
// the block again with `expired`, and the first call returns at once; the work goes on until the
// suspension stops it.
public struct ProcessActivity: BackgroundActivity {
  public init() {}

  public func keepRunning<Value>(
    _ reason: String,
    during work: () async throws -> Value
  ) async rethrows -> Value {
    #if os(iOS)
    let finished = DispatchSemaphore(value: 0)
    ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
      if expired {
        finished.signal()
      } else {
        finished.wait()
      }
    }
    defer { finished.signal() }
    #else
    // macOS, where only GroceriesKit's tests run, suspends no process.
    #endif
    return try await work()
  }
}
