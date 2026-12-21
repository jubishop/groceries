import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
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
      let response = try await phone.register()
      #expect(response.status == .upgradeRequired)
      let body = try response.decode(ErrorResponse.self)
      #expect(body.code == .updateRequired)
      #expect(body.minimumBuild == 12)

      phone.build = 12
      #expect(try await phone.register().status == .ok)
    }
  }

  @Test func memberMustBeRegistered() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      let unregistered = try await phone.pull()
      #expect(unregistered.status == .forbidden)
      #expect(unregistered.errorCode == .memberNotRegistered)

      var headers = phone.headers
      headers[header(SyncAPI.Header.member)] = "not-a-member"
      let malformed = try await client.execute(
        uri: SyncAPI.Path.changes,
        method: .get,
        headers: headers
      )
      #expect(malformed.status == .badRequest)

      try await phone.register()
      #expect(try await phone.pull().status == .ok)
    }
  }

  @Test func requestIDIsEchoed() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      var named = HTTPFields()
      named[header(SyncAPI.Header.requestID)] = "sync-42_A"
      let echoed = try await phone.send(.get, SyncAPI.Path.changes, headers: named)
      #expect(echoed.status == .forbidden)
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
      try await phone.register()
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
