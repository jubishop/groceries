import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Testing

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

      let first = try RecordingTransport.event(await server.transport.next())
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
      let folded = try RecordingTransport.event(await server.transport.next())
      #expect((folded["tags"] as? [String: String])?["request_id"] == "second-upload")
      let foldedFailure = (folded["contexts"] as? [String: Any])?["failure"] as? [String: Any]
      #expect(foldedFailure?["folded"] as? Int == 1)
    }
  }

  @Test func clocksFarAheadAreReportedWithoutContent() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      let now = Int(server.clock.now.timeIntervalSince1970 * 1_000)

      // An hour ahead is within the allowance.
      let near = Records.list(name: "Groceries", clock: phone.clock(now + 3_600_000))
      #expect(try await phone.push([near]).status == .ok)
      let ahead = Records.item(name: "Secret Sauce", clock: phone.clock(now + 3_600_001))
      #expect(try await phone.push([ahead]).status == .ok)

      let envelope = await server.transport.next()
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
