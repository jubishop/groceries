import AppSync
import Foundation
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Testing

struct ChecksTests {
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
      headers[header(groceries.headers.member)] = stranger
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

      headers[header(groceries.headers.member)] = "not-a-member"
      let malformed = try await client.execute(
        uri: SyncAPI.Path.changes,
        method: .get,
        headers: headers
      )
      #expect(malformed.status == .badRequest)
    }
  }
}
