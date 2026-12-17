import Foundation
import GroceriesSync
import Testing

// Each row of the design's merge outcomes, and the item identity rules that rest on the merge: two
// phones make their writes offline, then sync, pushing in either order, and every copy holds the
// outcome. Rules that readers apply, such as an item in a deleted section showing in Unsorted, read
// the merged records these tests check.
struct MergeOutcomeTests {
  private static let list = uuid("10000000-0000-4000-8000-000000000001")
  private static let section = uuid("20000000-0000-4000-8000-000000000001")
  private static let otherSection = uuid("20000000-0000-4000-8000-000000000002")
  private static let store = uuid("30000000-0000-4000-8000-000000000001")
  private static let milk = RecordID.item(listID: list, name: "Milk")

  // A live list with two sections and a store, and Milk on it, unchecked, as both phones hold them.
  private static let base: [SyncRecord] = [
    record(
      .list,
      list,
      clock(1),
      [.name: .string("Groceries"), .sectionOrder: .ids([section, otherSection])]
    ),
    record(.section, section, .zero(member: memberA), [.listID: .id(list)]),
    record(.section, section, clock(1), [.name: .string("Dairy")]),
    record(.section, otherSection, .zero(member: memberA), [.listID: .id(list)]),
    record(.section, otherSection, clock(1), [.name: .string("Produce")]),
    record(.store, store, clock(1), [.name: .string("Costco")]),
    record(.item, milk, .zero(member: memberA), [.listID: .id(list), .name: .string("Milk")]),
    record(.item, milk, clock(1), [.deleted: .bool(false), .note: .string("2%")]),
    record(.entry, milk, .zero(member: memberA), [.listID: .id(list)]),
    record(
      .entry,
      milk,
      clock(1),
      [
        .deleted: .bool(false), .checked: .bool(false), .addedBy: .id(memberA),
        .addedAt: .integer(1),
      ]
    ),
  ]

  @Test(arguments: [true, false])
  func twoPhonesChangeTheSameField(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + [record(.item, Self.milk, clock(10, 0, memberA), [.note: .string("Skim")])],
      Self.base + [record(.item, Self.milk, clock(20, 0, memberB), [.note: .string("Whole")])],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.item, Self.milk]?.value(.note) == .string("Whole"))
  }

  @Test(arguments: [true, false])
  func twoPhonesChangeDifferentFields(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + [record(.item, Self.milk, clock(20, 0, memberA), [.note: .string("Skim")])],
      Self.base + [
        record(.item, Self.milk, clock(10, 0, memberB), [.sectionID: .id(Self.section)])
      ],
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.note) == .string("Skim"))
    #expect(item?.value(.sectionID) == .id(Self.section))
  }

  // Each phone has no record of Eggs, so each writes its name and suggested section as first-seen
  // guesses with the zero clock.
  @Test(arguments: [true, false])
  func bothAddTheSameNameOffline(firstPushesFirst: Bool) {
    let eggs = RecordID.item(listID: Self.list, name: "Eggs")
    #expect(RecordID.item(listID: Self.list, name: "  eggs\n") == eggs)
    let server = sync(
      Self.base
        + Self.firstAdd(
          name: "Eggs",
          section: Self.section,
          member: memberA,
          clock: clock(20, 0, memberA)
        ),
      Self.base
        + Self.firstAdd(
          name: "  eggs\n",
          section: Self.otherSection,
          member: memberB,
          clock: clock(10, 0, memberB)
        ),
      firstPushesFirst: firstPushesFirst
    )
    var before = Replica()
    before.apply(Self.base)
    #expect(server.records.count == before.records.count + 2)
    let entry = server[.entry, eggs]
    #expect(entry?.value(.addedBy) == .id(memberA))
    #expect(entry?.value(.addedAt) == .integer(20))
    #expect(entry?.value(.deleted) == .bool(false))
    // Between two first-seen guesses the higher member ID wins, though its add was earlier.
    #expect(server[.item, eggs]?.value(.name) == .string("  eggs\n"))
    #expect(server[.item, eggs]?.value(.sectionID) == .id(Self.otherSection))
  }

  // A name or section written with a real clock, as by an edit, beats a first-seen guess, which
  // leaves the note, stores, and photo untouched.
  @Test(arguments: [true, false])
  func aFirstSeenGuessLosesToAnEdit(firstPushesFirst: Bool) {
    let server = sync(
      Self.base
        + [
          record(
            .item,
            Self.milk,
            clock(5, 0, memberA),
            [.name: .string("MILK"), .sectionID: .id(Self.section), .stores: .idSet([Self.store])]
          )
        ],
      Self.firstAdd(name: "milk", section: Self.otherSection, member: memberC, clock: clock(30)),
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.name) == .string("MILK"))
    #expect(item?.value(.sectionID) == .id(Self.section))
    #expect(item?.value(.note) == .string("2%"))
    #expect(item?.value(.stores) == .ids([Self.store]))
    #expect(server[.entry, Self.milk]?.value(.addedBy) == .id(memberC))
  }

  @Test(arguments: [true, false])
  func anItemEditedDuringAForget(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + Self.forget(Self.milk, clock: clock(20, 0, memberA)),
      Self.base
        + [
          record(
            .item,
            Self.milk,
            clock(30, 0, memberB),
            [.note: .string("Oat"), .sectionID: .id(Self.otherSection)]
          )
        ],
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.deleted) == .bool(true))
    #expect(item?.value(.note) == .string("Oat"))
    #expect(item?.value(.sectionID) == .id(Self.otherSection))
    #expect(server[.entry, Self.milk]?.value(.deleted) == .bool(true))
  }

  @Test(arguments: [true, false])
  func anAddLaterThanAForget(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + Self.forget(Self.milk, clock: clock(20, 0, memberA)),
      Self.base + Self.add(Self.milk, member: memberB, clock: clock(30, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.deleted) == .bool(false))
    #expect(item?.value(.note) == .string("2%"))
    let entry = server[.entry, Self.milk]
    #expect(entry?.value(.deleted) == .bool(false))
    #expect(entry?.value(.addedBy) == .id(memberB))
  }

  // A phone that adds a name it holds as forgotten starts fresh, with a real clock, over edits made
  // before.
  @Test(arguments: [true, false])
  func addingAForgottenItemStartsFresh(firstPushesFirst: Bool) {
    let fresh = record(
      .item,
      Self.milk,
      clock(30, 0, memberA),
      [
        .name: .string("Milk"), .sectionID: .id(Self.section), .stores: .ids([]),
        .note: .string(""), .photo: .null, .deleted: .bool(false),
      ]
    )
    let server = sync(
      Self.base + Self.forget(Self.milk, clock: clock(20, 0, memberA)) + [fresh]
        + Self.add(Self.milk, member: memberA, clock: clock(30, 0, memberA)),
      Self.base + [record(.item, Self.milk, clock(10, 0, memberB), [.note: .string("Skim")])],
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.deleted) == .bool(false))
    #expect(item?.value(.note) == .string(""))
    #expect(item?.value(.sectionID) == .id(Self.section))
  }

  @Test(arguments: [true, false])
  func anUncheckAfterClearCartClearedTheEntry(firstPushesFirst: Bool) {
    let checked = record(.entry, Self.milk, clock(5, 0, memberA), [.checked: .bool(true)])
    let server = sync(
      Self.base + [
        checked, record(.entry, Self.milk, clock(20, 0, memberA), [.deleted: .bool(true)]),
      ],
      Self.base + [
        checked, record(.entry, Self.milk, clock(30, 0, memberB), [.checked: .bool(false)]),
      ],
      firstPushesFirst: firstPushesFirst
    )
    let entry = server[.entry, Self.milk]
    #expect(entry?.value(.deleted) == .bool(true))
    #expect(entry?.value(.checked) == .bool(false))
    #expect(server[.item, Self.milk]?.value(.deleted) == .bool(false))
  }

  // Readers count a section, store order, item, or entry of a deleted list as deleted.
  @Test(arguments: [true, false])
  func aListDeletedWhileAnotherPhoneEditsInIt(firstPushesFirst: Bool) {
    let eggs = RecordID.item(listID: Self.list, name: "Eggs")
    let server = sync(
      Self.base + [record(.list, Self.list, clock(20, 0, memberA), [.deleted: .bool(true)])],
      Self.base
        + [
          record(
            .list,
            Self.list,
            clock(30, 0, memberB),
            [.sectionOrder: .ids([Self.otherSection])]
          ),
          record(.section, Self.section, clock(30, 0, memberB), [.name: .string("Cold")]),
          record(.item, Self.milk, clock(30, 0, memberB), [.note: .string("Skim")]),
        ]
        + Self.firstAdd(name: "Eggs", section: nil, member: memberB, clock: clock(30, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.list, Self.list]?.value(.deleted) == .bool(true))
    for (type, id) in [
      (RecordType.section, Self.section), (.item, Self.milk), (.item, eggs), (.entry, eggs),
    ] {
      #expect(server[type, id]?.value(.listID) == .id(Self.list))
    }
  }

  // Readers show an item whose section is deleted in Unsorted.
  @Test(arguments: [true, false])
  func aSectionDeletedWhileAnotherPhoneMovesAnItemIntoIt(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + [record(.section, Self.section, clock(20, 0, memberA), [.deleted: .bool(true)])],
      Self.base + [
        record(.item, Self.milk, clock(30, 0, memberB), [.sectionID: .id(Self.section)])
      ],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.section, Self.section]?.value(.deleted) == .bool(true))
    #expect(server[.item, Self.milk]?.value(.sectionID) == .id(Self.section))
  }

  // Readers leave a deleted store out of an item's stores and count its store order as deleted.
  @Test(arguments: [true, false])
  func aStoreDeletedWhileAnotherPhoneMarksAnItemWithItOrOrdersIt(firstPushesFirst: Bool) {
    let order = RecordID.storeOrder(listID: Self.list, storeID: Self.store)
    let server = sync(
      Self.base + [record(.store, Self.store, clock(20, 0, memberA), [.deleted: .bool(true)])],
      Self.base
        + [
          record(.item, Self.milk, clock(30, 0, memberB), [.stores: .idSet([Self.store])]),
          record(
            .storeOrder,
            order,
            .zero(member: memberB),
            [.listID: .id(Self.list), .storeID: .id(Self.store)]
          ),
          record(
            .storeOrder,
            order,
            clock(30, 0, memberB),
            [.sectionOrder: .ids([Self.otherSection, Self.section])]
          ),
        ],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.store, Self.store]?.value(.deleted) == .bool(true))
    #expect(server[.item, Self.milk]?.value(.stores) == .ids([Self.store]))
    #expect(server[.storeOrder, order]?.value(.storeID) == .id(Self.store))
  }

  // Creating a section appends it to the list's order in the same action; a later reorder
  // replaces the whole order, so readers show the new section after it.
  @Test(arguments: [true, false])
  func twoReordersOfOneOrder(firstPushesFirst: Bool) {
    let added = uuid("20000000-0000-4000-8000-000000000003")
    let server = sync(
      Self.base
        + [
          record(.section, added, .zero(member: memberA), [.listID: .id(Self.list)]),
          record(.section, added, clock(20, 0, memberA), [.name: .string("Bakery")]),
          record(
            .list,
            Self.list,
            clock(20, 0, memberA),
            [.sectionOrder: .ids([Self.section, Self.otherSection, added])]
          ),
        ],
      Self.base
        + [
          record(
            .list,
            Self.list,
            clock(30, 0, memberB),
            [.sectionOrder: .ids([Self.otherSection, Self.section])]
          )
        ],
      firstPushesFirst: firstPushesFirst
    )
    #expect(
      server[.list, Self.list]?.value(.sectionOrder) == .ids([Self.otherSection, Self.section])
    )
    #expect(server[.section, added]?.value(.name) == .string("Bakery"))
  }

  @Test(arguments: [true, false])
  func aListRenamedWhileAnotherPhoneDeletesIt(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + [record(.list, Self.list, clock(30, 0, memberA), [.name: .string("Weekly")])],
      Self.base + [record(.list, Self.list, clock(20, 0, memberB), [.deleted: .bool(true)])],
      firstPushesFirst: firstPushesFirst
    )
    let list = server[.list, Self.list]
    #expect(list?.value(.deleted) == .bool(true))
    #expect(list?.value(.name) == .string("Weekly"))
  }

  // Lists, sections, and stores have random IDs, so only items have name identity.
  @Test(arguments: [true, false])
  func theSameStoreNameCreatedOnTwoPhones(firstPushesFirst: Bool) {
    var random = SplitMix64(seed: 7)
    let first = random.uuid()
    let second = random.uuid()
    let server = sync(
      [record(.store, first, clock(20, 0, memberA), [.name: .string("Safeway")])],
      [record(.store, second, clock(20, 0, memberB), [.name: .string("Safeway")])],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.store, first]?.value(.name) == .string("Safeway"))
    #expect(server[.store, second]?.value(.name) == .string("Safeway"))
  }

  // A rename that changes the normalized name moves the item to the new name's ID and deletes the
  // old item and entry. An edit another phone makes to the old item meanwhile stays there.
  @Test(arguments: [true, false])
  func aRenameThatMovesTheItem(firstPushesFirst: Bool) {
    let oatMilk = RecordID.item(listID: Self.list, name: "Oat milk")
    let move = clock(20, 0, memberA)
    let server = sync(
      Self.base
        + [
          record(.item, oatMilk, .zero(member: memberA), [.listID: .id(Self.list)]),
          record(
            .item,
            oatMilk,
            move,
            [
              .name: .string("Oat milk"), .deleted: .bool(false), .note: .string("2%"),
              .sectionID: .null, .stores: .ids([]), .photo: .null,
            ]
          ),
          record(.item, Self.milk, move, [.deleted: .bool(true)]),
          record(.entry, Self.milk, move, [.deleted: .bool(true)]),
        ] + Self.add(oatMilk, member: memberA, clock: move),
      Self.base + [record(.item, Self.milk, clock(25, 0, memberB), [.note: .string("Skim")])],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.item, oatMilk]?.value(.note) == .string("2%"))
    #expect(server[.entry, oatMilk]?.value(.deleted) == .bool(false))
    let old = server[.item, Self.milk]
    #expect(old?.value(.deleted) == .bool(true))
    #expect(old?.value(.note) == .string("Skim"))
  }

  // An add of a name the phone has no record of: the item's name and suggested section as guesses
  // with the zero clock, and the add itself.
  private static func firstAdd(
    name: String,
    section: UUID?,
    member: UUID,
    clock: SyncClock
  ) -> [SyncRecord] {
    let id = RecordID.item(listID: list, name: name)
    var guesses: [FieldName: FieldValue] = [.listID: .id(list), .name: .string(name)]
    if let section {
      guesses[.sectionID] = .id(section)
    }
    return [record(.item, id, .zero(member: member), guesses)]
      + add(id, member: member, clock: clock)
  }

  // An add, which writes the item's deleted and its entry.
  private static func add(_ item: UUID, member: UUID, clock: SyncClock) -> [SyncRecord] {
    [
      record(.item, item, clock, [.deleted: .bool(false)]),
      record(.entry, item, .zero(member: member), [.listID: .id(list)]),
      record(
        .entry,
        item,
        clock,
        [
          .deleted: .bool(false), .checked: .bool(false), .addedBy: .id(member),
          .addedAt: .integer(clock.time),
        ]
      ),
    ]
  }

  private static func forget(_ item: UUID, clock: SyncClock) -> [SyncRecord] {
    [
      record(.item, item, clock, [.deleted: .bool(true)]),
      record(.entry, item, clock, [.deleted: .bool(true)]),
    ]
  }
}
