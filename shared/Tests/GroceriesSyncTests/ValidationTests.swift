import Foundation
import GroceriesSync
import Testing

struct ValidationTests {
  private static let list = uuid("10000000-0000-4000-8000-000000000001")
  private static let store = uuid("30000000-0000-4000-8000-000000000001")
  private static let milk = RecordID.item(listID: list, name: "Milk")
  private static let clockText = "5:0:1A000000-0000-4000-8000-000000000000"
  private static let photo = PhotoAddress.of("jpeg".utf8)

  // One record of each type with every field set.
  private static let everyType: [SyncRecord] = [
    record(.member, memberA, clock(5), [.name: .string("Justin")]),
    record(.household, RecordID.household, clock(5), [.listOrder: .ids([list, store])]),
    record(
      .list,
      list,
      clock(5),
      [.name: .string("Groceries"), .sectionOrder: .ids([store]), .deleted: .bool(false)]
    ),
    record(
      .section,
      store,
      clock(5),
      [.listID: .id(list), .name: .string("Dairy"), .deleted: .bool(true)]
    ),
    record(.store, store, clock(5), [.name: .string("Costco"), .deleted: .bool(false)]),
    record(
      .storeOrder,
      RecordID.storeOrder(listID: list, storeID: store),
      clock(5),
      [
        .listID: .id(list), .storeID: .id(store), .sectionOrder: .ids([store, list]),
        .deleted: .bool(false),
      ]
    ),
    record(
      .item,
      milk,
      clock(5),
      [
        .listID: .id(list), .name: .string("Milk"), .sectionID: .id(store),
        .stores: .idSet([list, store]), .note: .string("2%"), .photo: .string(photo),
        .deleted: .bool(false),
      ]
    ),
    record(.item, milk, clock(5), [.sectionID: .null, .photo: .null]),
    record(
      .entry,
      milk,
      clock(5),
      [
        .listID: .id(list), .checked: .bool(true), .addedBy: .id(memberA),
        .addedAt: .integer(1_765_931_234_567), .deleted: .bool(false),
      ]
    ),
  ]

  private static func wire(_ type: String, _ id: String, _ fields: [String: JSONValue])
    -> WireRecord
  {
    WireRecord(
      type: type,
      id: id,
      fields: fields.mapValues { WireField(value: $0, clock: clockText) }
    )
  }

  private static func item(_ fields: [String: JSONValue]) -> WireRecord {
    wire("item", milk.uuidString, fields)
  }

  private static func reason(_ wire: WireRecord) -> RejectionReason? {
    do {
      _ = try SyncRecord(pushed: wire)
      return nil
    } catch {
      return error
    }
  }

  private static func reason(_ incoming: SyncRecord, against current: SyncRecord?)
    -> RejectionReason?
  {
    do {
      try incoming.validate(against: current)
      return nil
    } catch {
      return error
    }
  }

  @Test(arguments: everyType)
  func readsEveryFieldOfEveryType(_ record: SyncRecord) throws {
    #expect(try SyncRecord(pushed: WireRecord(record)) == record)
    #expect(try SyncRecord(pulled: WireRecord(record)) == record)
  }

  @Test func refusesAnUnknownType() {
    #expect(Self.reason(Self.wire("coupon", UUID().uuidString, [:])) == .unknownType)
  }

  @Test(arguments: ["", "milk", "40808DA4-A3A0-8261-9481-2A6FDD954DB"])
  func refusesAMalformedID(_ id: String) {
    #expect(Self.reason(Self.wire("item", id, [:])) == .invalidID)
  }

  @Test func refusesAHouseholdWithAnotherID() {
    #expect(Self.reason(Self.wire("household", UUID().uuidString, [:])) == .invalidID)
    #expect(Self.reason(Self.wire("household", RecordID.household.uuidString, [:])) == nil)
  }

  // listOrder is a field of the household, not of an item.
  @Test(arguments: ["colour", "listOrder", "Name", ""])
  func refusesAnUnknownField(_ field: String) {
    #expect(Self.reason(Self.item([field: .string("x")])) == .unknownField)
  }

  @Test(
    arguments: [
      ("name", JSONValue.integer(1)), ("name", .null), ("note", .bool(true)),
      ("deleted", .integer(1)),
      ("deleted", .string("true")), ("listID", .string("milk")), ("listID", .null),
      ("sectionID", .string("")), ("stores", .string("")), ("stores", .array([.integer(1)])),
      ("stores", .array([.string("milk")])), ("photo", .string("abc")), ("photo", .bool(false)),
      ("name", .object(["value": .string("Milk")])), ("name", .array([.string("Milk")])),
    ]
  )
  func refusesAValueOfTheWrongType(_ field: String, _ value: JSONValue) {
    #expect(Self.reason(Self.item([field: value])) == .invalidValue)
  }

  @Test(arguments: [JSONValue.number(1.5), .string("1"), .bool(true), .null])
  func refusesAnAddedAtThatIsNotAnInteger(_ value: JSONValue) {
    let wire = Self.wire("entry", Self.milk.uuidString, ["addedAt": value])
    #expect(Self.reason(wire) == .invalidValue)
  }

  @Test func refusesStoresThatAreUnsortedOrRepeated() {
    let sorted = [Self.list, Self.store].sorted { $0.uuidString < $1.uuidString }
      .map {
        JSONValue.string($0.uuidString)
      }
    #expect(Self.reason(Self.item(["stores": .array(sorted)])) == nil)
    #expect(Self.reason(Self.item(["stores": .array(sorted.reversed())])) == .invalidValue)
    #expect(Self.reason(Self.item(["stores": .array([sorted[0], sorted[0]])])) == .invalidValue)
  }

  @Test(arguments: ["", "5:0", "5:0:1A000000", "-5:0:1A000000-0000-4000-8000-000000000000"])
  func refusesAMalformedClock(_ clock: String) {
    let wire = WireRecord(
      type: "item",
      id: Self.milk.uuidString,
      fields: ["note": WireField(value: .string("2%"), clock: clock)]
    )
    #expect(Self.reason(wire) == .invalidClock)
  }

  @Test(
    arguments: [
      ("member", "name", String(repeating: "a", count: 40), true),
      ("member", "name", String(repeating: "a", count: 41), false),
      ("member", "name", "  " + String(repeating: "a", count: 40) + "\n", true),
      ("member", "name", "", false),
      ("member", "name", " \n\t", false),
      ("list", "name", String(repeating: "\u{1F96C}", count: 60), true),
      ("list", "name", String(repeating: "a", count: 61), false),
      ("section", "name", String(repeating: "a", count: 61), false),
      ("store", "name", String(repeating: "a", count: 61), false),
      ("item", "name", String(repeating: "a", count: 100), true),
      ("item", "name", String(repeating: "a", count: 101), false),
      ("item", "note", "", true),
      ("item", "note", String(repeating: "a", count: 1_000), true),
      ("item", "note", String(repeating: "a", count: 1_001), false),
    ]
  )
  func checksNameAndNoteLimits(_ type: String, _ field: String, _ text: String, _ allowed: Bool) {
    let id = type == "item" ? Self.milk : UUID()
    let reason = Self.reason(Self.wire(type, id.uuidString, [field: .string(text)]))
    #expect(reason == (allowed ? nil : .outsideLimits))
  }

  @Test func refusesAChangedImmutableField() {
    let current = record(.section, Self.store, .zero(member: memberA), [.listID: .id(Self.list)])
    let moved = record(.section, Self.store, clock(9), [.listID: .id(Self.milk)])
    #expect(Self.reason(moved, against: current) == .immutableChanged)
    let again = record(.section, Self.store, .zero(member: memberB), [.listID: .id(Self.list)])
    #expect(Self.reason(again, against: current) == nil)
    #expect(Self.reason(moved, against: nil) == nil)
  }

  @Test func refusesAnItemWhoseIDDoesNotDeriveFromItsListAndName() {
    let eggs = record(
      .item,
      Self.milk,
      clock(5),
      [.listID: .id(Self.list), .name: .string("Eggs")]
    )
    #expect(Self.reason(eggs, against: nil) == .idNotDerived)
    let otherList = record(
      .item,
      Self.milk,
      clock(5),
      [.listID: .id(Self.store), .name: .string("Milk")]
    )
    #expect(Self.reason(otherList, against: nil) == .idNotDerived)
    let milk = record(
      .item,
      Self.milk,
      clock(5),
      [.listID: .id(Self.list), .name: .string(" MILK")]
    )
    #expect(Self.reason(milk, against: nil) == nil)
  }

  @Test func refusesANewItemWithoutItsListOrName() {
    let note = record(.item, Self.milk, clock(5), [.note: .string("2%")])
    #expect(Self.reason(note, against: nil) == .idNotDerived)
    let named = record(.item, Self.milk, clock(5), [.name: .string("Milk")])
    #expect(Self.reason(named, against: nil) == .idNotDerived)
  }

  @Test func checksAnEditAgainstTheItemItChanges() {
    let current = record(
      .item,
      Self.milk,
      clock(5),
      [.listID: .id(Self.list), .name: .string("Milk")]
    )
    let note = record(.item, Self.milk, clock(9), [.note: .string("2%")])
    #expect(Self.reason(note, against: current) == nil)
    let sameName = record(.item, Self.milk, clock(9), [.name: .string("milk")])
    #expect(Self.reason(sameName, against: current) == nil)
    let rename = record(.item, Self.milk, clock(9), [.name: .string("Oat milk")])
    #expect(Self.reason(rename, against: current) == .idNotDerived)
    // A name that would lose the merge still has to derive the ID.
    let stale = record(.item, Self.milk, clock(1), [.name: .string("Oat milk")])
    #expect(Self.reason(stale, against: current) == .idNotDerived)
  }

  @Test func refusesAStoreOrderWhoseIDDoesNotDerive() {
    let fields: [FieldName: FieldValue] = [.listID: .id(Self.list), .storeID: .id(Self.store)]
    let order = RecordID.storeOrder(listID: Self.list, storeID: Self.store)
    #expect(
      Self.reason(record(.storeOrder, order, .zero(member: memberA), fields), against: nil) == nil
    )
    #expect(
      Self.reason(record(.storeOrder, UUID(), .zero(member: memberA), fields), against: nil)
        == .idNotDerived
    )
    let current = record(.storeOrder, order, .zero(member: memberA), fields)
    let reorder = record(.storeOrder, order, clock(9), [.sectionOrder: .ids([Self.list])])
    #expect(Self.reason(reorder, against: current) == nil)
    #expect(Self.reason(reorder, against: nil) == .idNotDerived)
  }

  @Test func pulledSkipsATypeThisBuildDoesNotKnow() throws {
    #expect(
      try SyncRecord(pulled: Self.wire("coupon", UUID().uuidString, ["code": .string("x")])) == nil
    )
  }

  // A newer server may add fields, raise limits, or give a known field to another type.
  @Test func pulledLeavesOutFieldsThisBuildDoesNotKnowAndSkipsLimits() throws {
    let long = String(repeating: "a", count: 200)
    let pulled = try SyncRecord(
      pulled: Self.wire(
        "list",
        Self.list.uuidString,
        ["name": .string(long), "colour": .string("green"), "note": .string("weekly")]
      )
    )
    #expect(pulled == record(.list, Self.list, clock(5), [.name: .string(long)]))
  }

  @Test func pulledRefusesAMalformedKnownField() {
    #expect(throws: RejectionReason.invalidValue) {
      try SyncRecord(pulled: Self.item(["deleted": .string("yes")]))
    }
    #expect(throws: RejectionReason.invalidID) {
      try SyncRecord(pulled: Self.wire("item", "milk", [:]))
    }
  }
}
