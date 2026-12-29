import AppSync
import AppSyncPhone
import Foundation
import Sentry
import Synchronization
import Testing

// Answers the Sentry SDK's requests in process, so a test reads what Sentry would have been sent.
// The app starts the global SDK, so tests that use this run one at a time and close it.
final class SentryCapture: Sendable {
  struct Item: Sendable {
    let type: String
    let filename: String?
    let payload: Data

    func json() throws -> [String: Any] {
      try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
    }

    var text: String { String(decoding: payload, as: UTF8.self) }
  }

  struct Timeout: Error {}

  private let host = "\(UUID().uuidString.lowercased()).invalid"
  private let cache = URL.temporaryDirectory.appending(path: "SentryCapture-\(UUID().uuidString)")

  init() {
    CapturingURLProtocol.listen(for: host)
  }

  var dsn: String { "https://public@\(host)/1" }

  func configure(_ options: Options) {
    let session = URLSessionConfiguration.ephemeral
    session.protocolClasses = [CapturingURLProtocol.self]
    options.urlSession = URLSession(configuration: session)
    options.cacheDirectoryPath = cache.path(percentEncoded: false)
    options.sendClientReports = false
    options.enableAutoSessionTracking = false
    options.enableCrashHandler = false
    options.enableAppHangTracking = false
  }

  // What Sentry sent so far, once it holds `count` items of this type, since Sentry sends from
  // background queues.
  func items(ofType type: String, count: Int = 1) async throws -> [Item] {
    let deadline = ContinuousClock.now + .seconds(300)
    while ContinuousClock.now < deadline {
      let found = try sent().filter { $0.type == type }
      if found.count >= count { return found }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw Timeout()
  }

  // Everything Sentry was asked to send.
  func sent() throws -> [Item] {
    SentrySDK.flush(timeout: 10)
    return try CapturingURLProtocol.bodies(for: host).flatMap(Self.items(in:))
  }

  func close() {
    SentrySDK.close()
    CapturingURLProtocol.forget(host)
    guard FileManager.default.fileExists(atPath: cache.path(percentEncoded: false)) else { return }
    do {
      try FileManager.default.removeItem(at: cache)
    } catch {
      Issue.record(error, "Could not remove \(cache)")
    }
  }

  // An envelope's items: after its header line, each has a header line, then a payload of the
  // length the header gives.
  private static func items(in body: Data) throws -> [Item] {
    let envelope = try gunzip(body)
    var cursor = try #require(envelope.firstIndex(of: 0x0A)) + 1
    var items: [Item] = []
    while cursor < envelope.endIndex, let end = envelope[cursor...].firstIndex(of: 0x0A) {
      let header = try #require(
        try JSONSerialization.jsonObject(with: envelope[cursor..<end]) as? [String: Any]
      )
      let start = end + 1
      let length = try #require(header["length"] as? Int)
      items.append(
        Item(
          type: header["type"] as? String ?? "",
          filename: header["filename"] as? String,
          payload: Data(envelope[start..<(start + length)])
        )
      )
      cursor = start + length + 1
    }
    return items
  }

  // Sentry gzips an envelope with no optional header fields: 10 header bytes, a raw DEFLATE
  // stream, and an 8-byte trailer.
  private static func gunzip(_ data: Data) throws -> Data {
    guard data.starts(with: [0x1F, 0x8B, 0x08, 0x00]) else { return data }
    let deflated = Data(data.dropFirst(10).dropLast(8))
    return try (deflated as NSData).decompressed(using: .zlib) as Data
  }
}

// Answers every request with an empty success and keeps its body, by host.
private final class CapturingURLProtocol: URLProtocol {
  private static let inboxes = Mutex<[String: [Data]]>([:])

  static func listen(for host: String) {
    inboxes.withLock { $0[host] = [] }
  }

  static func bodies(for host: String) -> [Data] {
    inboxes.withLock { $0[host] ?? [] }
  }

  static func forget(_ host: String) {
    _ = inboxes.withLock { $0.removeValue(forKey: host) }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host(),
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    // URLSession hands a protocol the body as a stream.
    let body = request.httpBodyStream.map(Self.read) ?? request.httpBody ?? Data()
    Self.inboxes.withLock { $0[host]?.append(body) }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  private static func read(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while stream.hasBytesAvailable {
      let count = unsafe stream.read(&buffer, maxLength: buffer.count)
      guard count > 0 else { break }
      data.append(contentsOf: buffer[..<count])
    }
    return data
  }
}
