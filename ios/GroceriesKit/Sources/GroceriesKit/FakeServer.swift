import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync

// An in-process stand-in for the server, which Groceries Dev uses in place of the network when a UI
// test asks for one.
public enum FakeServer: String, Sendable, CaseIterable {
  // Accepts every request and holds no other phone's changes.
  case accepting
  // Accepts every request, and holds Milk, which the second member put on the list.
  case anotherMember = "another-member"
  // Accepts every request, and holds the made-up household of the app's screenshots, with its photo.
  case showcase
  // The phone has no network connection.
  case offline
  // Accepts every request but a photo's, which times out, as on a weak signal.
  case photosTimingOut = "photos-timing-out"
  // The server no longer serves this build.
  case updateRequired = "update-required"

  // The transport to it, whose showcase is recent at `now`.
  func transport(at now: Date) -> any HTTPTransport {
    switch self {
    case .accepting, .anotherMember: FakeServerTransport(.accepting, holding: records)
    case .showcase: ShowcaseTransport(at: now)
    case .offline: FakeServerTransport(.offline)
    case .photosTimingOut: FakeServerTransport(.photosTimingOut)
    case .updateRequired: FakeServerTransport(.updateRequired)
    }
  }

  // Every record on the server, but for the showcase's.
  private var records: [SyncRecord] {
    guard self == .anotherMember else { return [] }
    let phone = UUID(uuid: (0x5A, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1))
    // Noon in San Francisco on June 1, 2026.
    let clock = SyncClock(time: 1_780_340_400_000, counter: 0, phone: phone)
    let milk = RecordID.item(name: "Milk")
    let writes: [(RecordType, UUID, [FieldName: FieldValue])] = [
      (.item, milk, [.name: .string("Milk"), .deleted: .bool(false)]),
      (
        .entry, milk,
        [
          .checked: .bool(false), .addedBy: .id(Member.second.id), .addedAt: .integer(clock.time),
          .deleted: .bool(false),
        ]
      ),
    ]
    return writes.map { type, id, values in
      SyncRecord(type: type, id: id, fields: values.mapValues { SyncField($0, clock: clock) })
    }
  }
}

// Answers requests for the showcase's photo itself, and leaves the rest to sync's own stand-in.
private struct ShowcaseTransport: HTTPTransport {
  private let sync: FakeServerTransport
  private let photo: Data?

  init(at now: Date) {
    photo = ShowcasePhoto.jpeg
    sync = FakeServerTransport(
      .accepting,
      holding: ShowcaseHousehold.records(at: now, photo: photo)
    )
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let photo, let url = request.url, request.httpMethod == "GET",
      url.path() == SyncAPI.Path.photo(PhotoAddress.of(photo))
    else { return try await sync.send(request) }
    guard
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "image/jpeg"]
      )
    else { throw URLError(.badServerResponse) }
    return (photo, response)
  }
}
