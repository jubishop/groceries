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
  // The phone has no network connection.
  case offline
  // Accepts every request but a photo's, which times out, as on a weak signal.
  case photosTimingOut = "photos-timing-out"
  // The server no longer serves this build.
  case updateRequired = "update-required"

  public var transport: any HTTPTransport {
    switch self {
    case .accepting, .anotherMember: FakeServerTransport(.accepting, holding: records)
    case .offline: FakeServerTransport(.offline)
    case .photosTimingOut: FakeServerTransport(.photosTimingOut)
    case .updateRequired: FakeServerTransport(.updateRequired)
    }
  }

  // Every record on the server.
  var records: [SyncRecord] {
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
