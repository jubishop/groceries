import Foundation
import GroceriesSync
import Testing

struct SyncAPITests {
  @Test func namesThePaths() {
    let member = uuid("5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718")
    #expect(SyncAPI.Path.health == "/health")
    #expect(SyncAPI.Path.member(member) == "/v1/members/5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718")
    #expect(SyncAPI.Path.records == "/v1/records")
    #expect(SyncAPI.Path.changes == "/v1/changes")
    #expect(SyncAPI.Path.after == "after")
    let address = PhotoAddress.of("jpeg".utf8)
    #expect(SyncAPI.Path.photo(address) == "/v1/photos/\(address)")
  }

  @Test func namesTheHeaders() {
    #expect(SyncAPI.Header.appKey == "Groceries-App-Key")
    #expect(SyncAPI.Header.client == "Groceries-Client")
    #expect(SyncAPI.Header.member == "Groceries-Member")
    #expect(SyncAPI.Header.requestID == "Groceries-Request-Id")
  }

  @Test func readsAndWritesTheClientHeader() throws {
    let client = try #require(ClientHeader("ios/1.4.0/42"))
    #expect(client.version == "1.4.0")
    #expect(client.build == 42)
    #expect(client.description == "ios/1.4.0/42")
    #expect(ClientHeader(version: "1.0-beta_2", build: 0)?.description == "ios/1.0-beta_2/0")
    #expect(ClientHeader("ios/1.0/999999999999999")?.build == 999_999_999_999_999)
  }

  @Test(
    arguments: [
      "", "ios", "ios/1.0", "ios/1.0/", "ios//1", "android/1.0/1", "IOS/1.0/1", "ios/1.0/1/2",
      "ios/1 0/1", "ios/1.0/one", "ios/1.0/-1", "ios/1.0/+1", "ios/1.0/1000000000000000",
      "ios/1.\u{E9}/1",
    ]
  )
  func refusesAMalformedClientHeader(_ text: String) {
    #expect(ClientHeader(text) == nil)
  }

  @Test func refusesAnUnusableClientVersionOrBuild() {
    #expect(ClientHeader(version: "", build: 1) == nil)
    #expect(ClientHeader(version: "1/0", build: 1) == nil)
    #expect(ClientHeader(version: "1.0", build: -1) == nil)
  }

  @Test(
    arguments: [
      ("a", true), ("5F0E1C2A-9B3D-4E8F-A1B2-C3D4E5F60718", true), ("req_1-x", true),
      (String(repeating: "a", count: 64), true), ("", false),
      (String(repeating: "a", count: 65), false),
      ("has space", false), ("caf\u{E9}", false), ("a.b", false), ("a/b", false),
    ]
  )
  func checksARequestID(_ text: String, _ valid: Bool) {
    #expect(SyncAPI.isRequestID(text) == valid)
  }

  @Test func readsAndWritesAFeedCursor() throws {
    let feed = uuid("6A000000-0000-4000-8000-000000000000")
    let cursor = try #require(FeedCursor("6A000000-0000-4000-8000-000000000000:42"))
    #expect(cursor == FeedCursor(feedID: feed, seq: 42))
    #expect(cursor.description == "6A000000-0000-4000-8000-000000000000:42")
    #expect(cursor.entityTag == #""6A000000-0000-4000-8000-000000000000:42""#)
    #expect(FeedCursor(feedID: feed, seq: 0).description.hasSuffix(":0"))
  }

  @Test(
    arguments: [
      "", "6A000000-0000-4000-8000-000000000000", "6A000000-0000-4000-8000-000000000000:",
      "6A000000-0000-4000-8000-000000000000:-1", "6A000000-0000-4000-8000-000000000000:1:2",
      "feed:1", "\"6A000000-0000-4000-8000-000000000000:1\"",
    ]
  )
  func refusesAMalformedFeedCursor(_ text: String) {
    #expect(FeedCursor(text) == nil)
  }

  @Test func setsTheLimits() {
    #expect(SyncLimits.pushRecords == 500)
    #expect(SyncLimits.pushBytes == 1_048_576)
    #expect(SyncLimits.pullRecords == 500)
    #expect(SyncLimits.photoBytes == 1_048_576)
    #expect(SyncLimits.photoEdge == 1_600)
  }
}
