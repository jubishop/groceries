import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

struct RecordColumnsTests {
  private let clock = SyncClock(time: 1_765_931_234_567, counter: 2, member: otherMember)
  private let storeID = uuid("6C000000-0000-4000-8000-000000000001")
  private let storeIDs = [
    uuid("6C000000-0000-4000-8000-000000000002"), uuid("6C000000-0000-4000-8000-000000000003"),
  ]

  // Each type's columns are the shared schema's fields: a pushed field the schema doesn't know is
  // refused as unknown, and any other is read or refused for its value.
  @Test(arguments: RecordType.inFeed)
  func coverTheSharedSchema(type: RecordType) {
    let columns = Set(RecordColumns.fields(type).map(\.key))
    for field in FieldName.allCases {
      let wire = WireRecord(
        type: type.rawValue,
        id: UUID().uuidString,
        fields: [field.rawValue: WireField(value: .null, clock: clock.description)]
      )
      var known = true
      do {
        _ = try SyncRecord(pushed: wire)
      } catch {
        known = error != .unknownField
      }
      #expect(known == columns.contains(field), "\(type).\(field)")
    }
  }

  @Test func keepEveryKindOfValueAndItsClock() throws {
    try withHousehold(named: false) { household, _ in
      let item = record(
        .item,
        RecordID.item(name: "Milk"),
        clock,
        [
          .name: .string("Milk"), .stores: .ids(storeIDs), .note: .string("2%"),
          .art: .string("milk"),
          .photo: .null, .renamedTo: .renames([clock: storeID]), .deleted: .bool(false),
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
        .zero(member: otherMember),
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
      let dragInAll = record(
        .drag,
        RecordID.drag(of: item.id, in: nil),
        clock,
        [.itemID: .id(item.id), .draggedIn: .null, .order: .ids([item.id]), .seen: .clocks([])]
      )
      let sighting = record(
        .sighting,
        RecordID.sighting(of: otherMember, in: storeID, at: 1_765_931_234_000),
        .zero(member: otherMember),
        [
          .storeID: .id(storeID), .memberID: .id(otherMember),
          .foundAt: .integer(1_765_931_234_000),
        ]
      )
      try household.receive(item, entry, store, purchase, drag, dragInAll, sighting)
      for saved in [item, entry, store, purchase, drag, dragInAll, sighting] {
        #expect(try household.record(saved.type, saved.id) == saved)
      }
      // The kinds that may also be null, with values.
      let later = SyncClock(time: clock.time + 1, counter: 0, member: otherMember)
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

  @Test func leaveFieldsNeverWrittenAbsent() throws {
    try withHousehold(named: false) { household, _ in
      let store = record(.store, storeID, clock, [.name: .string("Costco")])
      try household.receive(store)
      let saved = try #require(try household.record(.store, storeID))
      #expect(saved == store)
      #expect(saved.fields[.deleted] == nil)
      #expect(saved.value(.latitude) == .null)
    }
  }

  @Test func mergeWithTheSharedRule() throws {
    try withHousehold(named: false) { household, _ in
      let later = SyncClock(time: clock.time + 1, counter: 0, member: otherMember)
      try household.receive(
        record(.store, storeID, later, [.name: .string("Later")]),
        record(.store, storeID, clock, [.name: .string("Earlier"), .deleted: .bool(false)])
      )
      let store = try #require(try household.record(.store, storeID))
      #expect(store.string(.name) == "Later")
      #expect(store.fields[.deleted] == SyncField(.bool(false), clock: clock))
      let unchanged = try household.database.writer.write { db in
        try RecordColumns.merge(record(.store, storeID, clock, [.name: .string("Earlier")]), in: db)
      }
      #expect(unchanged == nil)
      let renamed = SyncClock(time: later.time + 1, counter: 0, member: otherMember)
      let name = [FieldName.name: SyncField(.string("Latest"), clock: renamed)]
      let changed = try household.database.writer.write { db in
        try RecordColumns.merge(
          SyncRecord(type: .store, id: storeID, fields: store.fields.merging(name) { $1 }),
          in: db
        )
      }
      #expect(changed?.fields == name)
    }
  }

  @Test func refuseAValueOfTheWrongKind() throws {
    try withHousehold(named: false) { household, _ in
      #expect(throws: RecordColumns.Failure.wrongValue(type: .store, field: .name)) {
        try household.receive(record(.store, storeID, clock, [.name: .bool(true)]))
      }
    }
  }
}
