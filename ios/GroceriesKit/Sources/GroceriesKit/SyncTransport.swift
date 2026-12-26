import Foundation
import GroceriesSync

// Sends one HTTP request. The app uses URLSession; tests, the two-phone harness, and Groceries Dev's
// fake servers answer requests in process.
public protocol HTTPTransport: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

// Sends requests through URLSession. A request gives up once nothing has moved for its
// `timeoutInterval`, and in any case after 10 seconds, 35 for one the server holds, or 10 minutes for a
// photo.
public struct URLSessionTransport: HTTPTransport {
  private let timeout: TimeInterval
  private let heldTimeout: TimeInterval
  private let session: URLSession
  private let heldSession: URLSession
  private let photoSession: URLSession

  public init() {
    self.init(
      timeout: SyncServer.timeout,
      heldTimeout: SyncServer.heldTimeout,
      photoTimeLimit: SyncServer.photoTimeLimit
    )
  }

  // Tests scale the limits down.
  init(timeout: TimeInterval, heldTimeout: TimeInterval, photoTimeLimit: TimeInterval) {
    self.timeout = timeout
    self.heldTimeout = heldTimeout
    session = Self.session(timeLimit: timeout)
    heldSession = Self.session(timeLimit: heldTimeout)
    photoSession = Self.session(timeLimit: photoTimeLimit)
  }

  private static func session(timeLimit: TimeInterval) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = timeLimit
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    // Sync keeps its own copy, so URLSession caches nothing, and a pull's 304 reaches the engine.
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    // The engine waits for a network path itself.
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    // Each kind of request has a longer timeout than the last, which tells them apart.
    let (data, response) =
      switch request.timeoutInterval {
      case ...timeout: try await session.data(for: request)
      case ...heldTimeout: try await heldSession.data(for: request)
      default: try await sendPhoto(request)
      }
    guard let response = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    return (data, response)
  }

  private func sendPhoto(_ request: URLRequest) async throws -> (Data, URLResponse) {
    guard let photo = request.httpBody else { return try await photoSession.data(for: request) }
    let body = UploadBody(photo)
    defer { body.stop() }
    guard let stream = body.stream() else { throw URLError(.requestBodyStreamExhausted) }
    var request = request
    request.httpBodyStream = stream
    request.setValue(String(photo.count), forHTTPHeaderField: "Content-Length")
    return try await photoSession.data(for: request, delegate: body)
  }
}

// Streams an upload's body to URLSession in small pieces, as fast as the network takes them, each of
// which counts as progress. A photo given whole can count only once, as it leaves for a buffer the
// network has yet to empty, so a slow upload would time out as if it had stalled.
//
// Unchecked, since its state is used only on its queue, where the stream it writes to also calls it.
private final class UploadBody: NSObject, URLSessionTaskDelegate, StreamDelegate,
  @unchecked Sendable
{
  private static let pieceBytes = 16_384
  private let body: Data
  private let queue = DispatchQueue(label: "com.artisanalsoftware.Groceries.upload")
  private var output: OutputStream?
  private var written = 0

  init(_ body: Data) {
    self.body = body
  }

  // The body from its first byte, for URLSession to read.
  func stream() -> InputStream? {
    queue.sync {
      close()
      var input: InputStream?
      unsafe Stream.getBoundStreams(
        withBufferSize: Self.pieceBytes,
        inputStream: &input,
        outputStream: &output
      )
      written = 0
      guard let output else { return nil }
      unsafe output.delegate = self
      CFWriteStreamSetDispatchQueue(output, queue)
      output.open()
      return input
    }
  }

  // Ends the stream once the request is over, before this object goes, since the stream doesn't keep
  // its delegate alive.
  func stop() {
    queue.async { self.close() }
  }

  private func close() {
    unsafe output?.delegate = nil
    output?.close()
    output = nil
  }

  func stream(_ stream: Stream, handle event: Stream.Event) {
    guard event == .hasSpaceAvailable, let output else { return }
    let piece = [UInt8](body.dropFirst(written).prefix(Self.pieceBytes))
    let count = unsafe output.write(piece, maxLength: piece.count)
    // URLSession closes its end if the request ends early, which fails the write.
    guard count > 0 else { return close() }
    written += count
    if written == body.count { close() }
  }

  // URLSession needs the body from its start when it sends the request again, as after a redirect.
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void
  ) {
    completionHandler(stream())
  }
}

// The server the engine syncs with, and how the app names itself to it.
public struct SyncServer: Sendable {
  // Seconds before a request gives up.
  static let timeout: TimeInterval = 10
  // Seconds before a pull that the server holds gives up: the wait it asks for, and the time any other
  // request has.
  static let heldTimeout = TimeInterval(SyncLimits.pullWait) + timeout
  // Seconds without progress before a photo's gives up, and seconds it can take in all, since a photo
  // can move steadily but slowly on a weak signal.
  static let photoTimeout: TimeInterval = 60
  static let photoTimeLimit: TimeInterval = 600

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
    member: Member,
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
    request.setValue(member.id.uuidString, forHTTPHeaderField: SyncAPI.Header.member)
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
