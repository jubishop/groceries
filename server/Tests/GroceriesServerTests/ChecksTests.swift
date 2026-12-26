import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Testing

struct ChecksTests {
  @Test func healthNeedsNoHeaders() async throws {
    try await withServer { client in
      let response = try await client.execute(uri: SyncAPI.Path.health, method: .get)
      #expect(response.status == .ok)
      #expect(response.text == "ok")
      #expect(UUID(uuidString: try #require(response.requestID)) != nil)
    }
  }

  @Test func appKeyIsCheckedFirst() async throws {
    try await withServer { client in
      var phone = Phone(client: client)
      phone.key = "wrong-key"
      phone.build = -1
      for headers in [HTTPFields(), phone.headers] {
        let response = try await client.execute(
          uri: SyncAPI.Path.changes,
          method: .get,
          headers: headers
        )
        #expect(response.status == .unauthorized)
        #expect(response.errorCode == .appKeyInvalid)
      }
    }
  }

  @Test func clientHeaderIsRequired() async throws {
    try await withServer { client in
      for value in [nil, "ios/1.0.0", "android/1.0.0/10", "ios/1.0.0/ten"] {
        var headers = HTTPFields()
        headers[header(SyncAPI.Header.appKey)] = appKey
        if let value { headers[header(SyncAPI.Header.client)] = value }
        let response = try await client.execute(
          uri: SyncAPI.Path.changes,
          method: .get,
          headers: headers
        )
        #expect(response.status == .badRequest, "\(String(describing: value))")
        #expect(response.errorCode == .badRequest)
      }
    }
  }

  @Test func olderBuildsMustUpdate() async throws {
    try await withServer(minimumBuild: 12) { client in
      var phone = Phone(client: client)
      phone.build = 11
      let response = try await phone.pull()
      #expect(response.status == .upgradeRequired)
      let body = try response.decode(ErrorResponse.self)
      #expect(body.code == .updateRequired)
      #expect(body.minimumBuild == 12)

      phone.build = 12
      #expect(try await phone.pull().status == .ok)
    }
  }

  // Both members can sync from any phone without registering, and nobody else can, or become one.
  @Test func onlyTheTwoMembersCanSync() async throws {
    try await withServer { client in
      for member in Member.allCases {
        for _ in 1...2 {
          #expect(try await Phone(client: client, member: member).pull().status == .ok)
        }
      }

      var headers = Phone(client: client).headers
      let stranger = UUID().uuidString
      headers[header(SyncAPI.Header.member)] = stranger
      let refused = try await client.execute(
        uri: SyncAPI.Path.changes,
        method: .get,
        headers: headers
      )
      #expect(refused.status == .forbidden)
      #expect(refused.errorCode == .memberUnknown)
      let registration = try await client.execute(
        uri: "/v1/members/\(stranger)",
        method: .put,
        headers: headers,
        body: ByteBuffer(
          string: #"{"fields": {"name": {"value": "Eve", "clock": "1:0:\#(stranger)"}}}"#
        )
      )
      #expect(registration.status == .notFound)

      headers[header(SyncAPI.Header.member)] = "not-a-member"
      let malformed = try await client.execute(
        uri: SyncAPI.Path.changes,
        method: .get,
        headers: headers
      )
      #expect(malformed.status == .badRequest)
    }
  }

  @Test func requestIDIsEchoed() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      var named = HTTPFields()
      named[header(SyncAPI.Header.requestID)] = "sync-42_A"
      let echoed = try await phone.send(.get, SyncAPI.Path.changes, headers: named)
      #expect(echoed.status == .ok)
      #expect(echoed.requestID == "sync-42_A")

      var malformed = HTTPFields()
      malformed[header(SyncAPI.Header.requestID)] = "not allowed"
      let replaced = try await phone.send(.get, SyncAPI.Path.changes, headers: malformed)
      #expect(UUID(uuidString: try #require(replaced.requestID)) != nil)
    }
  }

  @Test func unknownRoutesAreNotFound() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      for (method, uri) in [
        (HTTPRequest.Method.get, "/v1/recipes"), (.delete, SyncAPI.Path.records),
      ] {
        let response = try await phone.send(method, uri)
        #expect(response.status == .notFound)
        #expect(response.errorCode == .notFound)
        #expect(response.requestID != nil)
      }
    }
  }
}
