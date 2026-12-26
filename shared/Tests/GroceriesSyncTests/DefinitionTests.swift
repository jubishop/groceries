import AppSync
import Foundation
import GroceriesSync
import Testing

// What Groceries gives the bundle to sync, which phones and a server that have shipped rely on.
struct DefinitionTests {
  @Test func namesTheHeaders() {
    #expect(groceries.headers.appKey == "Groceries-App-Key")
    #expect(groceries.headers.client == "Groceries-Client")
    #expect(groceries.headers.member == "Groceries-Member")
    #expect(groceries.headers.requestID == "Groceries-Request-Id")
  }

  // Only events stay out of the feed.
  @Test func namesTheTypes() {
    #expect(
      groceries.typesInFeeds.map(\.rawValue) == [
        "store", "item", "entry", "purchase", "drag", "sighting",
      ]
    )
    #expect(groceries.types.map(\.rawValue) == groceries.typesInFeeds.map(\.rawValue) + ["event"])
  }

  @Test func readsAFieldNeverWrittenAsEmpty() {
    let expected: [(RecordType, [FieldName: FieldValue])] = [
      (
        .store,
        [
          .name: .string(""), .address: .string(""), .latitude: .null, .longitude: .null,
          .includesItemsWithoutStores: .bool(false), .deleted: .bool(false),
        ]
      ),
      (
        .item,
        [
          .name: .string(""), .stores: .ids([]), .note: .string(""), .art: .string(""),
          .photo: .null, .renamedTo: .idsByClock([:]), .deleted: .bool(false),
        ]
      ),
      (
        .entry,
        [
          .checked: .bool(false), .addedBy: .null, .addedAt: .null, .cartedBy: .null,
          .cartedAt: .null, .cartedIn: .null, .deleted: .bool(false),
        ]
      ),
      (
        .purchase,
        [
          .itemID: .null, .boughtBy: .null, .boughtAt: .null, .boughtIn: .null, .addedBy: .null,
          .addedAt: .null,
        ]
      ),
      (.drag, [.itemID: .null, .draggedIn: .null, .order: .ids([]), .seen: .clocks([])]),
      (.sighting, [.storeID: .null, .memberID: .null, .foundAt: .null]),
      (
        .event,
        [
          .session: .null, .number: .null, .memberID: .null, .happenedAt: .null,
          .kind: .string(""), .payload: .object([:]), .location: .null,
        ]
      ),
    ]
    #expect(expected.map(\.0) == groceries.types)
    for (type, fields) in expected {
      #expect(Set(fields.keys) == Set(type.fieldNames), "\(type)")
      let record = SyncRecord(type: type, id: memberA)
      for (field, value) in fields { #expect(record.value(field) == value, "\(type) \(field)") }
    }
  }
}
