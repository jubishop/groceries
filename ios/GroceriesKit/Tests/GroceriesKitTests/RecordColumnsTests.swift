import Foundation
import GRDB
import GroceriesSync
import Testing

@testable import GroceriesKit

struct RecordColumnsTests {
  private let clock = SyncClock(time: 1_765_931_234_567, counter: 2, member: otherMember)
  private let listID = uuid("6C000000-0000-4000-8000-000000000001")
  private let storeIDs = [
    uuid("6C000000-0000-4000-8000-000000000002"), uuid("6C000000-0000-4000-8000-000000000003"),
  ]

  // Each type's columns are the shared schema's fields: a pushed field the schema doesn't know is
  // refused as unknown, and any other is read or refused for its value.
  @Test(arguments: RecordType.allCases)
  func coverTheSharedSchema(type: RecordType) {
    let columns = Set(RecordColumns.fields(type).map(\.key))
    for field in FieldName.allCases {
      let wire = WireRecord(
        type: type.rawValue,
        id: RecordID.household.uuidString,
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
        RecordID.item(listID: listID, name: "Milk"),
        clock,
        [
          .listID: .id(listID), .name: .string("Milk"), .sectionID: .null, .stores: .ids(storeIDs),
          .note: .string("2%"), .photo: .null, .deleted: .bool(false),
        ]
      )
      let entry = record(
        .entry,
        item.id,
        clock,
        [
          .listID: .id(listID), .checked: .bool(true), .addedBy: .id(otherMember),
          .addedAt: .integer(1_765_931_234_000), .deleted: .bool(false),
        ]
      )
      try household.receive(item, entry)
      #expect(try household.record(.item, item.id) == item)
      #expect(try household.record(.entry, entry.id) == entry)
      // The kinds that may also be null, with values.
      let later = SyncClock(time: clock.time + 1, counter: 0, member: otherMember)
      let sectionID = uuid("6C000000-0000-4000-8000-000000000004")
      let photo = String(repeating: "a", count: 64)
      var placed = item
      placed.merge(
        [
          .sectionID: SyncField(.id(sectionID), clock: later),
          .photo: SyncField(.string(photo), clock: later),
        ]
      )
      try household.receive(placed)
      #expect(try household.record(.item, item.id) == placed)
    }
  }

  @Test func leaveFieldsNeverWrittenAbsent() throws {
    try withHousehold(named: false) { household, _ in
      let list = record(.list, listID, clock, [.name: .string("Groceries")])
      try household.receive(list)
      let saved = try #require(try household.record(.list, listID))
      #expect(saved == list)
      #expect(saved.fields[.deleted] == nil)
      #expect(saved.value(.sectionOrder) == .ids([]))
    }
  }

  @Test func mergeWithTheSharedRule() throws {
    try withHousehold(named: false) { household, _ in
      let later = SyncClock(time: clock.time + 1, counter: 0, member: otherMember)
      try household.receive(
        record(.list, listID, later, [.name: .string("Later")]),
        record(.list, listID, clock, [.name: .string("Earlier"), .deleted: .bool(false)])
      )
      let list = try #require(try household.record(.list, listID))
      #expect(list.string(.name) == "Later")
      #expect(list.fields[.deleted] == SyncField(.bool(false), clock: clock))
      let unchanged = try household.database.writer.write { db in
        try RecordColumns.merge(record(.list, listID, clock, [.name: .string("Earlier")]), in: db)
      }
      #expect(!unchanged)
    }
  }

  @Test func refuseAValueOfTheWrongKind() throws {
    try withHousehold(named: false) { household, _ in
      #expect(throws: RecordColumns.Failure.wrongValue(type: .list, field: .name)) {
        try household.receive(record(.list, listID, clock, [.name: .bool(true)]))
      }
    }
  }
}
