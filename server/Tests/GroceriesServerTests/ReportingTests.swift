import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ReportingTests {
  @Test func serverFailuresReportOncePerKindPerHour() async throws {
    let server = try TestServer()
    let photo = jpeg()
    let second = jpeg(width: 10)
    // A file where a photo's folder belongs makes its upload fail.
    for blocked in [photo, second] {
      let folder = server.photoFile(blocked).deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: folder.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try Data().write(to: folder)
    }
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      await server.clock.waitForSleepers(1)

      var named = HTTPFields()
      named[header(SyncAPI.Header.requestID)] = "first-upload"
      let failed = try await phone.send(
        .put,
        SyncAPI.Path.photo(PhotoAddress.of(photo)),
        body: ByteBuffer(bytes: photo),
        headers: named
      )
      #expect(failed.status == .internalServerError)
      #expect(failed.errorCode == SyncErrorCode(rawValue: "SERVER_ERROR"))

      let first = try await RecordingTransport.event(server.transport.next())
      #expect(first["release"] as? String == "test-revision")
      #expect(first["environment"] as? String == "test")
      let tags = try #require(first["tags"] as? [String: String])
      #expect(tags == ["event": "request failed", "request_id": "first-upload"])
      let failure = try #require(
        (first["contexts"] as? [String: Any])?["failure"] as? [String: Any]
      )
      #expect(failure["route"] as? String == "/v1/photos/{address}")
      #expect(failure["method"] as? String == "PUT")
      #expect(failure["folded"] == nil)
      #expect(
        !String(decoding: try JSONSerialization.data(withJSONObject: first), as: UTF8.self)
          .contains(PhotoAddress.of(photo))
      )

      // The same failure in the hour waits for the hour's end.
      named[header(SyncAPI.Header.requestID)] = "second-upload"
      _ = try await phone.send(
        .put,
        SyncAPI.Path.photo(PhotoAddress.of(second)),
        body: ByteBuffer(bytes: second),
        headers: named
      )
      // The sweep's day and the failure's hour.
      await server.clock.waitForSleepers(2)
      server.clock.advance(by: .seconds(3_600))
      let folded = try await RecordingTransport.event(server.transport.next())
      #expect((folded["tags"] as? [String: String])?["request_id"] == "second-upload")
      let foldedFailure = (folded["contexts"] as? [String: Any])?["failure"] as? [String: Any]
      #expect(foldedFailure?["folded"] as? Int == 1)
    }
  }

  // Sentry makes one issue of each fingerprint.
  @Test func eachKindOfFailureHasItsOwnFingerprint() async throws {
    let clock = ManualClock(now: Date(timeIntervalSince1970: 1_765_931_234))
    let transport = RecordingTransport()
    let sentry = try #require(SentryTarget(dsn: "https://public@sentry.example/42"))
    let reporter = FailureReporter(sentry: sentry, transport: transport, clock: clock)

    func fail(_ reporter: FailureReporter, route: String, status: Int, requestID: String) {
      reporter.report(
        "request failed",
        fields: ["method": "GET", "route": route],
        error: SentryTransportError.status(status),
        requestID: requestID
      )
    }
    func next() async throws -> (fingerprint: [String], folded: Int?) {
      let event = try await RecordingTransport.event(transport.next())
      let failure = (event["contexts"] as? [String: Any])?["failure"] as? [String: Any]
      return (try #require(event["fingerprint"] as? [String]), failure?["folded"] as? Int)
    }

    fail(reporter, route: "/v1/changes", status: 500, requestID: "first")
    let first = try await next()
    fail(reporter, route: "/v1/photos/{address}", status: 500, requestID: "other-route")
    let otherRoute = try await next()
    fail(reporter, route: "/v1/changes", status: 503, requestID: "other-code")
    let otherCode = try await next()
    #expect(Set([first, otherRoute, otherCode].map(\.fingerprint)).count == 3)

    // A repeat in the hour is folded into the report that ends it.
    fail(reporter, route: "/v1/changes", status: 500, requestID: "repeat")
    await clock.waitForSleepers(3)
    clock.advance(by: .seconds(3_600))
    let folded = try await next()
    #expect(folded.folded == 1)
    #expect(folded.fingerprint == first.fingerprint)

    // A restarted server reports a repeat at once.
    let restarted = FailureReporter(sentry: sentry, transport: transport, clock: clock)
    fail(restarted, route: "/v1/changes", status: 500, requestID: "after-restart")
    let repeated = try await next()
    #expect(repeated.folded == nil)
    #expect(repeated.fingerprint == first.fingerprint)
  }

  @Test func clocksFarAheadAreReportedWithoutContent() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      let now = Int(server.clock.now.timeIntervalSince1970 * 1_000)

      // An hour ahead is within the allowance.
      let near = Records.store(name: "Costco", clock: phone.clock(now + 3_600_000))
      #expect(try await phone.push([near]).status == .ok)
      let ahead = Records.item(name: "Secret Sauce", clock: phone.clock(now + 3_600_001))
      #expect(try await phone.push([ahead]).status == .ok)

      let envelope = try await server.transport.next()
      let event = try RecordingTransport.event(envelope)
      #expect((event["tags"] as? [String: String])?["event"] == "clock ahead")
      let text = String(decoding: envelope, as: UTF8.self)
      #expect(!text.contains("Secret Sauce"))
      #expect(!text.contains(ahead.id.uuidString))
    }
  }

  @Test func dsnsNameTheirEnvelopeEndpoint() throws {
    let target = try #require(SentryTarget(dsn: "https://abc123@o1.ingest.sentry.io/4507"))
    #expect(target.url.absoluteString == "https://o1.ingest.sentry.io/api/4507/envelope/")
    #expect(target.key == "abc123")
    let nested = try #require(SentryTarget(dsn: "http://key@localhost:9000/sentry/7"))
    #expect(nested.url.absoluteString == "http://localhost:9000/sentry/api/7/envelope/")
    for dsn in [
      "https://o1.ingest.sentry.io/4507", "https://abc@o1.ingest.sentry.io/", "ftp://k@host/1",
      "https://k@host/project",
    ] {
      #expect(SentryTarget(dsn: dsn) == nil, "\(dsn)")
    }
  }

}
