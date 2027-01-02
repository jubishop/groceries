import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// The phone's tables hold every field of every type.
struct RecordColumnsTests {
  private let clock = SyncClock(time: 1_765_931_234_567, counter: 2, phone: otherMember)
  private let storeID = uuid("6C000000-0000-4000-8000-000000000001")
  private let storeIDs = [
    uuid("6C000000-0000-4000-8000-000000000002"), uuid("6C000000-0000-4000-8000-000000000003"),
  ]

  @Test func keepEveryKindOfValueAndItsClock() throws {
    try withHousehold(member: nil) { household, _ in
      let item = record(
        .item,
        RecordID.item(name: "Milk"),
        clock,
        [
          .name: .string("Milk"), .stores: .ids(storeIDs), .note: .string("2%"),
          .art: .string("milk"),
          .photo: .null, .renamedTo: .idsByClock([clock: storeID]), .deleted: .bool(false),
        ]
      )
      let entry = record(
        .entry,
        item.id,
        clock,
        [
          .checked: .bool(true), .addedBy: .id(otherMember), .addedAt: .integer(1_765_931_234_000),
          .cartedBy: .id(otherMember), .cartedAt: .integer(1_765_931_234_500), .cartedIn: .null,
          .deleted: .bool(false),
        ]
      )
      let store = record(
        .store,
        storeID,
        clock,
        [
          .name: .string("Costco"), .address: .string("1 Main St"), .latitude: .null,
          .longitude: .null, .includesItemsWithoutStores: .bool(true), .deleted: .bool(false),
        ]
      )
      let purchase = record(
        .purchase,
        RecordID.purchase(itemID: item.id, boughtBy: otherMember, at: 1_765_931_234_500),
        .zero(phone: otherMember),
        [
          .itemID: .id(item.id), .boughtBy: .id(otherMember),
          .boughtAt: .integer(1_765_931_234_500), .boughtIn: .id(storeID),
          .addedBy: .id(otherMember), .addedAt: .integer(1_765_931_234_000),
        ]
      )
      let drag = record(
        .drag,
        RecordID.drag(of: item.id, in: storeID),
        clock,
        [
          .itemID: .id(item.id), .draggedIn: .id(storeID), .order: .ids([storeID, item.id]),
          .seen: .clocks([clock]),
        ]
      )
      let dragOnMainList = record(
        .drag,
        RecordID.drag(of: item.id, in: nil),
        clock,
        [.itemID: .id(item.id), .draggedIn: .null, .order: .ids([item.id]), .seen: .clocks([])]
      )
      let sighting = record(
        .sighting,
        RecordID.sighting(of: otherMember, in: storeID, at: 1_765_931_234_000),
        .zero(phone: otherMember),
        [
          .storeID: .id(storeID), .memberID: .id(otherMember),
          .foundAt: .integer(1_765_931_234_000),
        ]
      )
      try household.receive(item, entry, store, purchase, drag, dragOnMainList, sighting)
      for saved in [item, entry, store, purchase, drag, dragOnMainList, sighting] {
        #expect(try household.record(saved.type, saved.id) == saved)
      }
      // The kinds that may also be null, with values.
      let later = SyncClock(time: clock.time + 1, counter: 0, phone: otherMember)
      let photo = String(repeating: "a", count: 64)
      var pictured = item
      pictured.merge([.photo: SyncField(.string(photo), clock: later)])
      var located = store
      located.merge(
        [
          .latitude: SyncField(.number(37.774_929_5), clock: later),
          .longitude: SyncField(.number(-122), clock: later),
        ]
      )
      var carted = entry
      carted.merge([.cartedIn: SyncField(.id(storeID), clock: later)])
      try household.receive(pictured, located, carted)
      #expect(try household.record(.item, item.id) == pictured)
      #expect(try household.record(.store, storeID) == located)
      #expect(try household.record(.entry, entry.id) == carted)
    }
  }
}
