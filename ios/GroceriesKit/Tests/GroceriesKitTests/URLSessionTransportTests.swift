import Foundation
import Network
import Testing

@testable import GroceriesKit

// URLSession's own timers, against a server on this machine that moves bytes slowly. The limits are the
// app's scaled down, with room for a busy Mac to pause for a second or two.
@Suite(.timeLimit(.minutes(1)))
struct URLSessionTransportTests {
  // How long a photo's request can go without progress. The photo takes longer.
  private let stallLimit: TimeInterval = 6
  // How long a request that the server holds can take, which is less than a photo's stall.
  private let heldLimit: TimeInterval = 5
  private let photo = pattern(bytes: SlowServer.slowBytes + 1_000_000)
  private let transport = URLSessionTransport(timeout: 1, heldTimeout: 5, photoTimeLimit: 60)

  @Test(arguments: ["PUT", "GET"]) func aSlowPhotoOutlastsTheStallLimit(
    method: String
  ) async throws {
    let server = SlowServer(photo: photo)
    try await server.run { url in
      let start = ContinuousClock.now
      let (jpeg, response) = try await transport.send(request(method, url, photo))
      #expect(ContinuousClock.now - start > .seconds(stallLimit))
      #expect(response.statusCode == 200)
      #expect(jpeg == (method == "GET" ? photo : Data()))
    }
  }

  @Test(arguments: ["PUT", "GET"]) func aStalledPhotoFailsAtTheStallLimit(
    method: String
  ) async throws {
    let server = SlowServer(photo: photo, stopsAfter: SlowServer.bytesPerSecond)
    try await server.run { url in
      let start = ContinuousClock.now
      let error = await #expect(throws: URLError.self) {
        try await transport.send(request(method, url, photo))
      }
      let elapsed = ContinuousClock.now - start
      #expect(error?.code == .timedOut)
      #expect(elapsed > .seconds(stallLimit) && elapsed < .seconds(30))
    }
  }

  // A pull that the server holds outlasts other requests' limit. One that is never answered, as on a
  // connection that dies silently, fails at its own.
  @Test func aHeldRequestHasALongerLimit() async throws {
    try await SlowServer(photo: Data(), answersAfter: .seconds(2))
      .run { url in
        let held = URLRequest(url: url, timeoutInterval: heldLimit)
        let (_, response) = try await transport.send(held)
        #expect(response.statusCode == 200)
      }
    try await SlowServer(photo: Data(), answersAfter: .seconds(3_600))
      .run { url in
        for limit in [1, heldLimit] {
          let start = ContinuousClock.now
          let error = await #expect(throws: URLError.self) {
            try await transport.send(URLRequest(url: url, timeoutInterval: limit))
          }
          let elapsed = ContinuousClock.now - start
          #expect(error?.code == .timedOut)
          #expect(elapsed > .seconds(limit * 0.9) && elapsed < .seconds(30))
        }
      }
  }

  // As when the person leaves the app.
  @Test func cancellingDropsAHeldRequest() async throws {
    let server = SlowServer(photo: Data(), answersAfter: .seconds(3_600))
    try await server.run { url in
      let held = Task { try await transport.send(URLRequest(url: url, timeoutInterval: heldLimit)) }
      try await Task.sleep(for: .milliseconds(200))
      held.cancel()
      let error = await #expect(throws: URLError.self) { try await held.value }
      #expect(error?.code == .cancelled)
    }
  }

  // As URLSession sends it after a redirect.
  @Test func anUploadSentAgainCarriesTheWholePhoto() async throws {
    let photo = pattern(bytes: 200_000)
    let server = SlowServer(photo: photo)
    try await server.run { url in
      let moved = url.deletingLastPathComponent().appending(path: SlowServer.movedPath)
      let (_, response) = try await transport.send(request("PUT", moved, photo))
      #expect(response.statusCode == 200)
    }
  }

  private func request(_ method: String, _ url: URL, _ photo: Data) -> URLRequest {
    var request = URLRequest(url: url, timeoutInterval: stallLimit)
    request.httpMethod = method
    if method == "PUT" { request.httpBody = photo }
    return request
  }
}

// Bytes that differ from one piece of a photo to the next.
private func pattern(bytes count: Int) -> Data {
  let stretch = Data((0..<65_521).map { UInt8(truncatingIfNeeded: $0 / 7) })
  var data = Data(capacity: count)
  while data.count < count { data += stretch.prefix(count - data.count) }
  return data
}

// An HTTP server on this machine that takes its photo and serves it, both slowly, and refuses an upload
// of anything else. It can stop partway through, as a signal that drops would.
private struct SlowServer {
  // The pace of a photo's first `slowBytes`. The rest goes at once, since a connection within one machine
  // buffers more of an upload's end than a network does, where URLSession can't see it move.
  static let bytesPerSecond = 250_000
  static let slowBytes = bytesPerSecond * 8
  // Sends an upload on to another path once it has arrived.
  static let movedPath = "moved"

  let photo: Data
  var stopsAfter = Int.max
  // How long it holds each request before answering.
  var answersAfter = Duration.zero

  // Calls `body` with the URL of a photo while the server runs.
  func run(_ body: (URL) async throws -> Void) async throws {
    let listener = try NetworkListener(
      using: .parameters { TCP() }.localEndpoint(.hostPort(host: .ipv4(.loopback), port: .any))
    )
    let (states, state) = AsyncStream.makeStream(of: NetworkListener<TCP>.State.self)
    listener.onStateUpdate { _, new in state.yield(new) }
    let serving = Task { try await listener.run { connection in try await serve(connection) } }
    defer { serving.cancel() }
    for await new in states where new != .setup { break }
    let port = try #require(listener.port)
    try await body(url("http://127.0.0.1:\(port.rawValue)/photo"))
  }

  private func serve(_ connection: NetworkConnection<TCP>) async throws {
    while let request = try await head(connection) {
      try await Task.sleep(for: answersAfter)
      guard request.hasPrefix("PUT") else {
        try await connection.send(answerHead("200 OK", bytes: photo.count))
        try await move(photo.count) { sent, most in
          let piece = photo.dropFirst(sent).prefix(most)
          try await connection.send(piece)
          return piece.count
        }
        continue
      }
      var received = Data()
      let length = try #require(request.firstMatch(of: /(?i)content-length: (\d+)/)?.1)
      try await move(try #require(Int(length))) { _, most in
        let piece = try await connection.receive(atMost: most).content
        received += piece
        return piece.count
      }
      if request.hasPrefix("PUT /\(Self.movedPath) ") {
        try await connection.send(
          answerHead("307 Temporary Redirect", "Location: /photo", bytes: 0)
        )
      } else {
        let status = received == photo ? "200 OK" : "400 Bad Request"
        try await connection.send(answerHead(status, bytes: 0))
      }
    }
  }

  // A request's line and headers, or nil once the client has closed the connection.
  private func head(_ connection: NetworkConnection<TCP>) async throws -> String? {
    var head = Data()
    while !head.suffix(4).elementsEqual("\r\n\r\n".utf8) {
      let byte = try await connection.receive(atMost: 1).content
      guard !byte.isEmpty else { return nil }
      head += byte
    }
    return String(decoding: head, as: UTF8.self)
  }

  private func answerHead(_ status: String, _ headers: String..., bytes: Int) -> Data {
    let lines = ["HTTP/1.1 \(status)", "Content-Length: \(bytes)"] + headers
    return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
  }

  // Moves `total` bytes of a photo at the server's pace. `piece` moves some, given how many have moved
  // and the most it can move, and returns how many it did.
  private func move(_ total: Int, piece: (Int, Int) async throws -> Int) async throws {
    let start = ContinuousClock.now
    var moved = 0
    while moved < total {
      if moved >= stopsAfter { try await Task.sleep(for: .seconds(3_600)) }
      let count = try await piece(moved, min(total - moved, 16_384))
      guard count > 0 else { throw URLError(.networkConnectionLost) }
      moved += count
      let due = Double(min(moved, Self.slowBytes)) / Double(Self.bytesPerSecond)
      try await Task.sleep(until: start + .seconds(due), clock: .continuous)
    }
  }
}
