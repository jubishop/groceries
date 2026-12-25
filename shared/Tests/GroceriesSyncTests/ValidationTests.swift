import Foundation
import GroceriesSync
import Testing

struct ValidationTests {
  private static let store = uuid("30000000-0000-4000-8000-000000000001")
  private static let otherStore = uuid("30000000-0000-4000-8000-000000000002")
  private static let milk = RecordID.item(name: "Milk")
  private static let oatMilk = RecordID.item(name: "Oat milk")
  private static let clockText = "5:0:1A000000-0000-4000-8000-000000000000"
  private static let photo = PhotoAddress.of("jpeg".utf8)
  private static let purchase = RecordID.purchase(itemID: milk, boughtBy: memberA, at: 1_765)

  // One record of each type with every field set.
  private static let everyType: [SyncRecord] = [
    record(.member, memberA, clock(5), [.name: .string("Justin")]),
    record(
      .store,
      store,
      clock(5),
      [
        .name: .string("Costco"), .address: .string("1 Main St"), .latitude: .number(37.5),
        .longitude: .number(-122.25), .includesItemsWithoutStores: .bool(true),
        .deleted: .bool(false),
      ]
    ),
    record(.store, store, clock(5), [.latitude: .null, .longitude: .null]),
    record(
      .item,
      milk,
      clock(5),
      [
        .name: .string("Milk"), .stores: .idSet([store, otherStore]), .note: .string("2%"),
        .art: .string("milk"), .photo: .string(photo),
        .renamedTo: .renames([clock(4): oatMilk, clock(5): milk]),
        .deleted: .bool(false),
      ]
    ),
    record(.item, milk, clock(5), [.photo: .null]),
    record(
      .entry,
      milk,
      clock(5),
      [
        .checked: .bool(true), .addedBy: .id(memberA), .addedAt: .integer(1_765_931_234_567),
        .cartedBy: .id(memberB), .cartedAt: .integer(1_765_931_234_999), .cartedIn: .id(store),
        .deleted: .bool(false),
      ]
    ),
    record(.entry, milk, clock(5), [.cartedIn: .null]),
    record(
      .purchase,
      purchase,
      .zero(member: memberA),
      [
        .itemID: .id(milk), .boughtBy: .id(memberA), .boughtAt: .integer(1_765),
        .boughtIn: .id(store), .addedBy: .id(memberB), .addedAt: .integer(1_764),
      ]
    ),
    record(
      .drag,
      RecordID.drag(of: milk, in: store),
      clock(5),
      [
        .itemID: .id(milk), .draggedIn: .id(store), .order: .ids([oatMilk, milk]),
        .seen: .clocks([clock(4), clock(3, 1, memberB)]),
      ]
    ),
    record(
      .drag,
      RecordID.drag(of: milk, in: nil),
      clock(5),
      [.draggedIn: .null, .seen: .clocks([])]
    ),
    record(
      .sighting,
      RecordID.sighting(of: memberA, in: store, at: 1_765),
      .zero(member: memberA),
      [.storeID: .id(store), .memberID: .id(memberA), .foundAt: .integer(1_765)]
    ),
    event(number: 3, kind: "tap", location: ["latitude": .number(1.5)]),
    event(number: 4, kind: "tap", location: nil),
  ]

  // An event in a session, as a phone writes it.
  private static func event(
    number: Int,
    kind: String,
    location: [String: JSONValue]?
  ) -> SyncRecord {
    var values: [FieldName: FieldValue] = [
      .session: .id(store), .number: .integer(number), .memberID: .id(memberA),
      .happenedAt: .integer(1_765), .kind: .string(kind),
      .payload: .object(["item": .string("milk"), "nested": .object(["counts": .array([.null])])]),
    ]
    if let location { values[.location] = .object(location) }
    return record(
      .event,
      RecordID.event(in: store, number: number),
      .zero(member: memberA),
      values
    )
  }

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

  // Lists, sections, and their orders are not records, and checked is a field of an entry, not of
  // an item.
  @Test(arguments: ["list", "section", "storeOrder", "household"])
  func refusesARemovedType(_ type: String) {
    #expect(Self.reason(Self.wire(type, UUID().uuidString, [:])) == .unknownType)
  }

  @Test(arguments: ["colour", "checked", "listID", "sectionID", "formerIDs", "Name", ""])
  func refusesAnUnknownField(_ field: String) {
    #expect(Self.reason(Self.item([field: .string("x")])) == .unknownField)
  }

  @Test(
    arguments: [
      ("name", JSONValue.integer(1)), ("name", .null), ("note", .bool(true)),
      ("deleted", .integer(1)),
      ("deleted", .string("true")), ("renamedTo", .string("milk")), ("renamedTo", .null),
      ("renamedTo", .array([.string(oatMilk.uuidString)])),
      ("renamedTo", .object([clockText: .string("milk")])),
      ("renamedTo", .object([clockText: .integer(5)])),
      ("renamedTo", .object(["5:0": .string(oatMilk.uuidString)])),
      (
        "renamedTo",
        .object([
          clockText: .string(oatMilk.uuidString),
          clockText.lowercased(): .string(oatMilk.uuidString),
        ])
      ),
      ("stores", .string("")), ("stores", .array([.integer(1)])),
      ("stores", .array([.string("milk")])), ("photo", .string("abc")), ("photo", .bool(false)),
      ("art", .null), ("art", .integer(1)),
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
    let carted = Self.wire("entry", Self.milk.uuidString, ["cartedAt": value])
    #expect(Self.reason(carted) == .invalidValue)
  }

  // An entry's store may be none, while a purchase without one leaves it out.
  @Test(arguments: [JSONValue.string("Costco"), .integer(1), .null])
  func refusesAStoreThatIsNotAnID(_ value: JSONValue) {
    let carted = Self.wire("entry", Self.milk.uuidString, ["cartedIn": value])
    #expect(Self.reason(carted) == (value == .null ? nil : .invalidValue))
    let bought = Self.wire("purchase", Self.purchase.uuidString, ["boughtIn": value])
    #expect(Self.reason(bought) == .invalidValue)
  }

  @Test(arguments: [JSONValue.string("37.5"), .bool(true), .array([])])
  func refusesACoordinateThatIsNotANumber(_ value: JSONValue) {
    let wire = Self.wire("store", Self.store.uuidString, ["latitude": value])
    #expect(Self.reason(wire) == .invalidValue)
  }

  // JSON writes a whole number of degrees without a fraction.
  @Test func readsAWholeCoordinateAsANumber() throws {
    let wire = Self.wire("store", Self.store.uuidString, ["longitude": .integer(-122)])
    #expect(try SyncRecord(pushed: wire).value(.longitude) == .number(-122))
  }

  @Test(
    arguments: [
      ("latitude", 90.0, true), ("latitude", -90.0, true), ("latitude", 90.5, false),
      ("latitude", -91.0, false), ("longitude", 180.0, true), ("longitude", -180.0, true),
      ("longitude", 180.25, false), ("longitude", -200.0, false),
    ]
  )
  func checksCoordinateRanges(_ field: String, _ degrees: Double, _ allowed: Bool) {
    let wire = Self.wire("store", Self.store.uuidString, [field: .number(degrees)])
    #expect(Self.reason(wire) == (allowed ? nil : .outsideLimits))
  }

  @Test func refusesStoresThatAreUnsortedOrRepeated() {
    let sorted = [Self.otherStore, Self.store].sorted { $0.uuidString < $1.uuidString }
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
      ("store", "name", String(repeating: "\u{1F96C}", count: 60), true),
      ("store", "name", String(repeating: "a", count: 61), false),
      ("store", "address", "", true),
      ("store", "address", String(repeating: "a", count: 300), true),
      ("store", "address", String(repeating: "a", count: 301), false),
      ("item", "name", String(repeating: "a", count: 100), true),
      ("item", "name", String(repeating: "a", count: 101), false),
      ("item", "note", "", true),
      ("item", "note", String(repeating: "a", count: 1_000), true),
      ("item", "note", String(repeating: "a", count: 1_001), false),
      ("item", "art", "", true),
      ("item", "art", "a-drawing-only-a-newer-build-has", true),
      ("item", "art", String(repeating: "a", count: 60), true),
      ("item", "art", String(repeating: "a", count: 61), false),
    ]
  )
  func checksTextLimits(_ type: String, _ field: String, _ text: String, _ allowed: Bool) {
    let id = type == "item" ? Self.milk : UUID()
    let reason = Self.reason(Self.wire(type, id.uuidString, [field: .string(text)]))
    #expect(reason == (allowed ? nil : .outsideLimits))
  }

  @Test func refusesAChangedImmutableField() {
    let fields: [FieldName: FieldValue] = [
      .itemID: .id(Self.milk), .boughtBy: .id(memberA), .boughtAt: .integer(1_765),
    ]
    let current = record(.purchase, Self.purchase, .zero(member: memberA), fields)
    let moved = record(.purchase, Self.purchase, clock(9), [.boughtBy: .id(memberB)])
    #expect(Self.reason(moved, against: current) == .immutableChanged)
    let again = record(.purchase, Self.purchase, .zero(member: memberB), fields)
    #expect(Self.reason(again, against: current) == nil)
  }

  // A copy of a purchase that names its store adds it to one that doesn't, as an older build's, but
  // never changes it.
  @Test func addsAStoreToAPurchaseWithoutOne() {
    let zero = SyncClock.zero(member: memberA)
    let fields: [FieldName: FieldValue] = [
      .itemID: .id(Self.milk), .boughtBy: .id(memberA), .boughtAt: .integer(1_765),
    ]
    let without = record(.purchase, Self.purchase, zero, fields)
    let with = record(
      .purchase,
      Self.purchase,
      zero,
      fields.merging([.boughtIn: .id(Self.store)]) { $1 }
    )
    #expect(Self.reason(with, against: without) == nil)
    #expect(Self.reason(without, against: with) == nil)
    let elsewhere = record(.purchase, Self.purchase, zero, [.boughtIn: .id(Self.otherStore)])
    #expect(Self.reason(elsewhere, against: with) == .immutableChanged)
  }

  @Test func refusesAnItemWhoseIDDoesNotDeriveFromItsName() {
    let eggs = record(.item, Self.milk, clock(5), [.name: .string("Eggs")])
    #expect(Self.reason(eggs, against: nil) == .idNotDerived)
    let milk = record(.item, Self.milk, clock(5), [.name: .string(" MILK")])
    #expect(Self.reason(milk, against: nil) == nil)
  }

  @Test func refusesANewItemWithoutItsName() {
    let note = record(.item, Self.milk, clock(5), [.note: .string("2%")])
    #expect(Self.reason(note, against: nil) == .idNotDerived)
  }

  @Test func checksAnEditAgainstTheItemItChanges() {
    let current = record(.item, Self.milk, clock(5), [.name: .string("Milk")])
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

  // Two phones that clear one entry can hold different adds of it, so a copy may change the add, or
  // leave it out, as an older build's does.
  @Test func takesAnotherAddOfAPurchase() {
    let zero = SyncClock.zero(member: memberA)
    let fields: [FieldName: FieldValue] = [
      .itemID: .id(Self.milk), .boughtBy: .id(memberA), .boughtAt: .integer(1_765),
    ]
    let without = record(.purchase, Self.purchase, zero, fields)
    var with = without
    with.merge(
      record(.purchase, Self.purchase, clock(5), [.addedBy: .id(memberA), .addedAt: .integer(5)])
        .fields
    )
    let other = record(
      .purchase,
      Self.purchase,
      clock(6),
      [.addedBy: .id(memberB), .addedAt: .integer(6)]
    )
    #expect(Self.reason(with, against: without) == nil)
    #expect(Self.reason(without, against: with) == nil)
    #expect(Self.reason(other, against: with) == nil)
  }

  @Test func refusesAPurchaseWhoseIDDoesNotDerive() {
    let fields: [FieldName: FieldValue] = [
      .itemID: .id(Self.milk), .boughtBy: .id(memberA), .boughtAt: .integer(1_765),
    ]
    let zero = SyncClock.zero(member: memberA)
    #expect(Self.reason(record(.purchase, Self.purchase, zero, fields), against: nil) == nil)
    #expect(Self.reason(record(.purchase, UUID(), zero, fields), against: nil) == .idNotDerived)
    var later = fields
    later[.boughtAt] = .integer(1_766)
    #expect(
      Self.reason(record(.purchase, Self.purchase, zero, later), against: nil) == .idNotDerived
    )
    let partial = record(.purchase, Self.purchase, zero, [.itemID: .id(Self.milk)])
    #expect(Self.reason(partial, against: nil) == .idNotDerived)
    let current = record(.purchase, Self.purchase, zero, fields)
    #expect(Self.reason(partial, against: current) == nil)
  }

  // The order a view showed is the drag's own, whatever its IDs, but it names each item once.
  @Test func readsAnOrderAsItIsGiven() throws {
    let ids = [Self.milk, Self.oatMilk].sorted { $0.uuidString > $1.uuidString }
    func drag(_ ids: [UUID]) -> WireRecord {
      let order = JSONValue.array(ids.map { .string($0.uuidString) })
      return Self.wire("drag", Self.milk.uuidString, ["order": order])
    }
    #expect(try SyncRecord(pushed: drag(ids)).value(.order) == .ids(ids))
    #expect(try SyncRecord(pushed: drag(ids.reversed())).value(.order) == .ids(ids.reversed()))
    #expect(Self.reason(drag([ids[0], ids[0]])) == .invalidValue)
  }

  @Test(
    arguments: [
      ["5:0:1A000000-0000-4000-8000-000000000000", "4:0:1A000000-0000-4000-8000-000000000000"],
      ["5:0:2B000000-0000-4000-8000-000000000000", "4:0:1A000000-0000-4000-8000-000000000000"],
      ["5:0"],
    ]
  )
  func refusesSeenClocksThatAreMalformedOrOutOfOrder(_ clocks: [String]) {
    let seen = JSONValue.array(clocks.map { .string($0) })
    #expect(Self.reason(Self.wire("drag", UUID().uuidString, ["seen": seen])) == .invalidValue)
  }

  // A drag names its item and view for good, and its ID derives from both.
  @Test func refusesADragWhoseIDDoesNotDerive() {
    let zero = SyncClock.zero(member: memberA)
    let id = RecordID.drag(of: Self.milk, in: Self.store)
    let fields: [FieldName: FieldValue] = [.itemID: .id(Self.milk), .draggedIn: .id(Self.store)]
    let current = record(.drag, id, zero, fields)
    #expect(Self.reason(current, against: nil) == nil)
    #expect(Self.reason(record(.drag, UUID(), zero, fields), against: nil) == .idNotDerived)
    let inAll = record(.drag, id, zero, [.itemID: .id(Self.milk), .draggedIn: .null])
    #expect(Self.reason(inAll, against: nil) == .idNotDerived)
    #expect(Self.reason(inAll, against: current) == .immutableChanged)
    let nowhere = record(
      .drag,
      RecordID.drag(of: Self.milk, in: nil),
      zero,
      [.itemID: .id(Self.milk)]
    )
    #expect(Self.reason(nowhere, against: nil) == .idNotDerived)
    let again = record(.drag, id, clock(9), [.order: .ids([Self.milk])])
    #expect(Self.reason(again, against: nil) == .idNotDerived)
    #expect(Self.reason(again, against: current) == nil)
  }

  // A sighting names its store, member, and time for good, and its ID derives from all three.
  @Test func refusesASightingWhoseIDDoesNotDerive() {
    let zero = SyncClock.zero(member: memberA)
    let id = RecordID.sighting(of: memberA, in: Self.store, at: 1_765)
    let fields: [FieldName: FieldValue] = [
      .storeID: .id(Self.store), .memberID: .id(memberA), .foundAt: .integer(1_765),
    ]
    let current = record(.sighting, id, zero, fields)
    #expect(Self.reason(current, against: nil) == nil)
    #expect(Self.reason(current, against: current) == nil)
    #expect(Self.reason(record(.sighting, UUID(), zero, fields), against: nil) == .idNotDerived)
    let changes: [(FieldName, FieldValue)] = [
      (.storeID, .id(Self.otherStore)), (.memberID, .id(memberB)), (.foundAt, .integer(1_766)),
    ]
    for (field, value) in changes {
      var changed = fields
      changed[field] = value
      let write = record(.sighting, id, clock(9), changed)
      #expect(Self.reason(write, against: nil) == .idNotDerived, "\(field)")
      #expect(Self.reason(write, against: current) == .immutableChanged, "\(field)")
      changed[field] = nil
      let partial = record(.sighting, id, zero, changed)
      #expect(Self.reason(partial, against: nil) == .idNotDerived, "\(field)")
    }
  }

  // An event's ID derives from its session and place there, and it holds all but its location for
  // good. Its kind and payload are the phone's to choose.
  @Test func refusesAnEventThatIsNotWhole() {
    let whole = Self.event(number: 3, kind: "tap", location: nil)
    #expect(Self.reason(whole, against: nil) == nil)
    #expect(Self.reason(whole, against: whole) == nil)
    for (field, reason) in [
      (FieldName.session, RejectionReason.idNotDerived), (.number, .idNotDerived),
      (.memberID, .invalidValue), (.happenedAt, .invalidValue), (.kind, .invalidValue),
      (.payload, .invalidValue),
    ] {
      var partial = whole
      partial.fields[field] = nil
      #expect(Self.reason(partial, against: nil) == reason, "\(field)")
    }
    let moved = SyncRecord(type: .event, id: UUID(), fields: whole.fields)
    #expect(Self.reason(moved, against: nil) == .idNotDerived)
    #expect(
      Self.reason(Self.event(number: 3, kind: "drag", location: nil), against: whole)
        == .immutableChanged
    )
    let long = Self.event(number: 3, kind: String(repeating: "a", count: 61), location: nil)
    #expect(Self.reason(WireRecord(long)) == .outsideLimits)
    var listed = WireRecord(whole)
    listed.fields["payload"] = WireField(
      value: .array([]),
      clock: SyncClock.zero(member: memberA).description
    )
    #expect(Self.reason(listed) == .invalidValue)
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
        "store",
        Self.store.uuidString,
        ["name": .string(long), "colour": .string("green"), "note": .string("weekly")]
      )
    )
    #expect(pulled == record(.store, Self.store, clock(5), [.name: .string(long)]))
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
