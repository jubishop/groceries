import AppSync
import Foundation
import GroceriesSync
import Testing

// Each row of the design's merge outcomes, and the item identity rules that rest on the merge: two
// phones make their writes offline, then sync, pushing in either order, and every copy holds the
// outcome. Rules that readers apply, such as an item marked with a deleted store having no store,
// read the merged records these tests check.
struct MergeOutcomeTests {
  private static let store = uuid("30000000-0000-4000-8000-000000000001")
  private static let otherStore = uuid("30000000-0000-4000-8000-000000000002")
  private static let milk = RecordID.item(name: "Milk")

  // A live store, and Milk on the list, unchecked, as both phones hold them.
  private static let base: [SyncRecord] = [
    record(
      .store,
      store,
      clock(1),
      [.name: .string("Costco"), .includesItemsWithoutStores: .bool(true)]
    ),
    record(.item, milk, .zero(phone: memberA), [.name: .string("Milk")]),
    record(.item, milk, clock(1), [.deleted: .bool(false), .note: .string("2%")]),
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
        record(.item, Self.milk, clock(10, 0, memberB), [.stores: .idSet([Self.store])])
      ],
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.note) == .string("Skim"))
    #expect(item?.value(.stores) == .ids([Self.store]))
  }

  // Each phone has no record of Eggs, so each writes its name as a first-seen guess with the zero
  // clock.
  @Test(arguments: [true, false])
  func bothAddTheSameNameOffline(firstPushesFirst: Bool) {
    let eggs = RecordID.item(name: "Eggs")
    #expect(RecordID.item(name: "  eggs\n") == eggs)
    let server = sync(
      Self.base + Self.firstAdd(name: "Eggs", member: memberA, clock: clock(20, 0, memberA)),
      Self.base + Self.firstAdd(name: "  eggs\n", member: memberB, clock: clock(10, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    var before = Replica()
    before.apply(Self.base)
    #expect(server.records.count == before.records.count + 2)
    let entry = server[.entry, eggs]
    #expect(entry?.value(.addedBy) == .id(memberA))
    #expect(entry?.value(.addedAt) == .integer(20))
    #expect(entry?.value(.deleted) == .bool(false))
    // Between two first-seen guesses the higher phone ID wins, though its add was earlier.
    #expect(server[.item, eggs]?.value(.name) == .string("  eggs\n"))
  }

  // A name written with a real clock, as by an edit, beats a first-seen guess, which leaves the
  // note, stores, and photo untouched.
  @Test(arguments: [true, false])
  func aFirstSeenGuessLosesToAnEdit(firstPushesFirst: Bool) {
    let server = sync(
      Self.base
        + [
          record(
            .item,
            Self.milk,
            clock(5, 0, memberA),
            [.name: .string("MILK"), .stores: .idSet([Self.store])]
          )
        ],
      Self.firstAdd(name: "milk", member: memberC, clock: clock(30)),
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.name) == .string("MILK"))
    #expect(item?.value(.note) == .string("2%"))
    #expect(item?.value(.stores) == .ids([Self.store]))
    #expect(server[.entry, Self.milk]?.value(.addedBy) == .id(memberC))
  }

  // The art the first phone's model guesses never replaces a drawing someone chose, whichever phone
  // syncs first, however late the guess comes, and however new its set.
  @Test(arguments: [true, false])
  func aGuessedDrawingLosesToAChosenOne(firstPushesFirst: Bool) {
    let guess = record(
      .item,
      Self.milk,
      .guess(from: 99, phone: memberC),
      [.art: .string("oat-milk")]
    )
    let choice = record(.item, Self.milk, clock(5, 0, memberA), [.art: .string("milk")])
    let server = sync(
      Self.base + [choice],
      Self.base + [guess],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.item, Self.milk]?.value(.art) == .string("milk"))
  }

  // The second phone's ID ranks higher, which counts only between guesses from one set.
  @Test(arguments: [true, false], [(2, 1, "oat-milk"), (1, 2, "milk"), (1, 1, "milk")])
  func aGuessFromTheNewerSetWins(
    firstPushesFirst: Bool,
    guesses: (first: Int, second: Int, art: String)
  ) {
    let first = SyncClock.guess(from: guesses.first, phone: memberA)
    let second = SyncClock.guess(from: guesses.second, phone: memberC)
    let server = sync(
      Self.base + [record(.item, Self.milk, first, [.art: .string("oat-milk")])],
      Self.base + [record(.item, Self.milk, second, [.art: .string("milk")])],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.item, Self.milk]?.value(.art) == .string(guesses.art))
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
            [.note: .string("Oat"), .stores: .idSet([Self.store])]
          )
        ],
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.deleted) == .bool(true))
    #expect(item?.value(.note) == .string("Oat"))
    #expect(item?.value(.stores) == .ids([Self.store]))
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
  // before, but keeps the items it was renamed to, so they still count its earlier purchases.
  @Test(arguments: [true, false])
  func addingAForgottenItemStartsFresh(firstPushesFirst: Bool) {
    let wholeMilk = RecordID.item(name: "Whole milk")
    let fresh = record(
      .item,
      Self.milk,
      clock(30, 0, memberA),
      [.name: .string("Milk"), .stores: .ids([]), .note: .string(""), .photo: .null]
    )
    let server = sync(
      Self.base
        + [
          record(
            .item,
            Self.milk,
            clock(2, 0, memberA),
            [.renamedTo: .idsByClock([clock(2, 0, memberA): wholeMilk])]
          )
        ]
        + Self.forget(Self.milk, clock: clock(20, 0, memberA)) + [fresh]
        + Self.add(Self.milk, member: memberA, clock: clock(30, 0, memberA)),
      Self.base + [record(.item, Self.milk, clock(10, 0, memberB), [.note: .string("Skim")])],
      firstPushesFirst: firstPushesFirst
    )
    let item = server[.item, Self.milk]
    #expect(item?.value(.deleted) == .bool(false))
    #expect(item?.value(.note) == .string(""))
    #expect(item?.value(.renamedTo) == .idsByClock([clock(2, 0, memberA): wholeMilk]))
  }

  // Clear cart records a purchase from the entry's cartedBy and cartedAt. The purchase stays,
  // whatever happens to the entry.
  @Test(arguments: [true, false])
  func anUncheckAfterClearCartClearedTheEntry(firstPushesFirst: Bool) {
    let carted = Self.cart(Self.milk, member: memberB, clock: clock(5, 0, memberB))
    let server = sync(
      Self.base + carted + Self.clear(Self.milk, carted: carted, clock: clock(20, 0, memberA)),
      Self.base + carted + [
        record(.entry, Self.milk, clock(30, 0, memberB), [.checked: .bool(false)])
      ],
      firstPushesFirst: firstPushesFirst
    )
    let entry = server[.entry, Self.milk]
    #expect(entry?.value(.deleted) == .bool(true))
    #expect(entry?.value(.checked) == .bool(false))
    #expect(server[.item, Self.milk]?.value(.deleted) == .bool(false))
    let purchase = RecordID.purchase(itemID: Self.milk, boughtBy: memberB, at: 5)
    #expect(server[.purchase, purchase]?.value(.boughtBy) == .id(memberB))
  }

  // Removing an entry writes only its deletion, which even a later move into the cart leaves alone.
  @Test(arguments: [true, false])
  func anEntryRemovedWhileAnotherPhoneMovesItIntoTheCart(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + [record(.entry, Self.milk, clock(20, 0, memberA), [.deleted: .bool(true)])],
      Self.base + Self.cart(Self.milk, member: memberB, clock: clock(30, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.entry, Self.milk]?.value(.deleted) == .bool(true))
    #expect(server[.item, Self.milk]?.value(.deleted) == .bool(false))
    #expect(!server.records.values.contains { $0.type == .purchase })
  }

  // Both phones clear the same carted entry, so both derive the same purchase.
  @Test(arguments: [true, false])
  func bothPhonesClearTheSameCartEntryOffline(firstPushesFirst: Bool) {
    let carted = Self.cart(Self.milk, member: memberA, clock: clock(5, 0, memberA))
    let server = sync(
      Self.base + carted + Self.clear(Self.milk, carted: carted, clock: clock(20, 0, memberA)),
      Self.base + carted + Self.clear(Self.milk, carted: carted, clock: clock(30, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    let purchases = server.records.values.filter { $0.type == .purchase }
    #expect(purchases.count == 1)
    #expect(purchases.first?.value(.itemID) == .id(Self.milk))
    #expect(purchases.first?.value(.boughtAt) == .integer(5))
  }

  // A build that doesn't know stores for purchases clears the same entry as one that does, and every
  // copy keeps the store.
  @Test(arguments: [true, false], [true, false])
  func onlyOneOfTwoPhonesThatClearAnEntryNamesItsStore(
    firstPushesFirst: Bool,
    olderMemberIsHigher: Bool
  ) {
    let (newer, older) = olderMemberIsHigher ? (memberA, memberB) : (memberB, memberA)
    let carted = Self.cart(Self.milk, member: newer, clock: clock(5, 0, newer), in: Self.store)
    let unnamed = Self.cart(Self.milk, member: newer, clock: clock(5, 0, newer))
    let server = sync(
      Self.base + carted + Self.clear(Self.milk, carted: carted, clock: clock(20, 0, newer)),
      Self.base + unnamed + Self.clear(Self.milk, carted: unnamed, clock: clock(30, 0, older)),
      firstPushesFirst: firstPushesFirst
    )
    let purchases = server.records.values.filter { $0.type == .purchase }
    #expect(purchases.map { $0.value(.boughtIn) } == [.id(Self.store)])
  }

  // The phones hold different adds of the entry both clear, or an older build records none, and every
  // copy of the purchase keeps the later one there is.
  @Test(arguments: [true, false], [true, false])
  func bothPhonesClearAnEntryHoldingDifferentAdds(
    firstPushesFirst: Bool,
    secondRecordsAdds: Bool
  ) {
    let carted = Self.cart(Self.milk, member: memberA, clock: clock(5, 0, memberA))
    let first = Self.add(Self.milk, member: memberA, clock: clock(3, 0, memberA)) + carted
    let second = Self.add(Self.milk, member: memberB, clock: clock(4, 0, memberB)) + carted
    let server = sync(
      Self.base + first + Self.clear(Self.milk, carted: first, clock: clock(20, 0, memberA)),
      Self.base + second
        + Self.clear(
          Self.milk,
          carted: secondRecordsAdds ? second : carted,
          clock: clock(30, 0, memberB)
        ),
      firstPushesFirst: firstPushesFirst
    )
    let purchases = server.records.values.filter { $0.type == .purchase }
    #expect(
      purchases.map { $0.value(.addedBy) } == [.id(secondRecordsAdds ? memberB : memberA)]
    )
    #expect(purchases.map { $0.value(.addedAt) } == [.integer(secondRecordsAdds ? 4 : 3)])
  }

  // Readers leave a deleted store out of an item's stores.
  @Test(arguments: [true, false])
  func aStoreDeletedWhileAnotherPhoneMarksAnItemWithIt(firstPushesFirst: Bool) {
    let server = sync(
      Self.base + [record(.store, Self.store, clock(20, 0, memberA), [.deleted: .bool(true)])],
      Self.base + [
        record(.item, Self.milk, clock(30, 0, memberB), [.stores: .idSet([Self.store])])
      ],
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.store, Self.store]?.value(.deleted) == .bool(true))
    #expect(server[.item, Self.milk]?.value(.stores) == .ids([Self.store]))
  }

  // Each address change writes the address and its coordinates with one clock, so they win
  // together.
  @Test(arguments: [true, false])
  func aStoresAddressChangedOnTwoPhones(firstPushesFirst: Bool) {
    let server = sync(
      Self.base
        + [
          record(
            .store,
            Self.store,
            clock(30, 0, memberA),
            [.address: .string("1 Main St"), .latitude: .number(37.5), .longitude: .number(-122)]
          )
        ],
      Self.base
        + [
          record(
            .store,
            Self.store,
            clock(20, 0, memberB),
            [.address: .string("Elm Ave"), .latitude: .null, .longitude: .null]
          )
        ],
      firstPushesFirst: firstPushesFirst
    )
    let store = server[.store, Self.store]
    #expect(store?.value(.address) == .string("1 Main St"))
    #expect(store?.value(.latitude) == .number(37.5))
    #expect(store?.value(.longitude) == .number(-122))
  }

  // Stores have random IDs, so only items have name identity.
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
  // old item and entry, and the old item records the new one in `renamedTo` with the rename's
  // clock, so the purchases it held by then count toward it. An edit another phone makes to the
  // old item meanwhile stays there.
  @Test(arguments: [true, false])
  func aRenameThatMovesTheItem(firstPushesFirst: Bool) {
    let oatMilk = RecordID.item(name: "Oat milk")
    let carted = Self.cart(Self.milk, member: memberA, clock: clock(2, 0, memberA))
    let bought = Self.clear(Self.milk, carted: carted, clock: clock(3, 0, memberA))
    let server = sync(
      Self.base + carted + bought
        + Self.rename(Self.milk, to: "Oat milk", note: "2%", clock: clock(20, 0, memberA)),
      Self.base + [record(.item, Self.milk, clock(25, 0, memberB), [.note: .string("Skim")])],
      firstPushesFirst: firstPushesFirst
    )
    let moved = server[.item, oatMilk]
    #expect(moved?.value(.note) == .string("2%"))
    #expect(moved?.value(.renamedTo) == .idsByClock([:]))
    let old = server[.item, Self.milk]
    #expect(old?.value(.deleted) == .bool(true))
    #expect(old?.value(.renamedTo) == .idsByClock([clock(20, 0, memberA): oatMilk]))
    #expect(old?.value(.note) == .string("Skim"))
    let purchase = RecordID.purchase(itemID: Self.milk, boughtBy: memberA, at: 2)
    #expect(server[.purchase, purchase]?.value(.itemID) == .id(Self.milk))
  }

  // Each phone renames a different item to one new name. Each writes the link on its own old item,
  // so both links stay, and the new item counts both old items' purchases.
  @Test(arguments: [true, false])
  func twoRenamesIntoOneName(firstPushesFirst: Bool) {
    let cream = RecordID.item(name: "Cream")
    let dairy = RecordID.item(name: "Dairy")
    let both = Self.base + Self.firstAdd(name: "Cream", member: memberA, clock: clock(1))
    let server = sync(
      both + Self.rename(Self.milk, to: "Dairy", note: "2%", clock: clock(20, 0, memberA)),
      both + Self.rename(cream, to: "Dairy", note: "", clock: clock(30, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    #expect(
      server[.item, Self.milk]?.value(.renamedTo) == .idsByClock([clock(20, 0, memberA): dairy])
    )
    #expect(server[.item, cream]?.value(.renamedTo) == .idsByClock([clock(30, 0, memberB): dairy]))
    #expect(server[.item, dairy]?.value(.deleted) == .bool(false))
    #expect(server[.item, dairy]?.value(.note) == .string(""))
  }

  // Each phone renames one item to a different name. Both new items stay, and the later rename's
  // link wins on the old item, so only its item counts the old item's purchases.
  @Test(arguments: [true, false])
  func twoRenamesOfOneItem(firstPushesFirst: Bool) {
    let oatMilk = RecordID.item(name: "Oat milk")
    let soyMilk = RecordID.item(name: "Soy milk")
    let server = sync(
      Self.base + Self.rename(Self.milk, to: "Oat milk", note: "2%", clock: clock(20, 0, memberA)),
      Self.base + Self.rename(Self.milk, to: "Soy milk", note: "2%", clock: clock(30, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    #expect(server[.item, oatMilk]?.value(.deleted) == .bool(false))
    #expect(server[.item, soyMilk]?.value(.deleted) == .bool(false))
    #expect(server[.item, Self.milk]?.value(.deleted) == .bool(true))
    #expect(
      server[.item, Self.milk]?.value(.renamedTo) == .idsByClock([clock(30, 0, memberB): soyMilk])
    )
  }

  // One phone renames an item in the cart, moving its entry with who carted it and when, while the
  // other clears the cart, recording the purchase under the old item. The moved entry stays in the
  // cart, so clearing it again records the same member and time under the new item, which readers
  // count once.
  @Test(arguments: [true, false])
  func aRenameRacingClearCart(firstPushesFirst: Bool) {
    let oatMilk = RecordID.item(name: "Oat milk")
    let carted = Self.cart(Self.milk, member: memberA, clock: clock(5, 0, memberA))
    let server = sync(
      Self.base + carted
        + Self.rename(Self.milk, to: "Oat milk", note: "2%", clock: clock(20, 0, memberA))
        + [
          record(
            .entry,
            oatMilk,
            clock(20, 0, memberA),
            [
              .deleted: .bool(false), .checked: .bool(true), .addedBy: .id(memberA),
              .addedAt: .integer(1), .cartedBy: .id(memberA), .cartedAt: .integer(5),
            ]
          )
        ],
      Self.base + carted + Self.clear(Self.milk, carted: carted, clock: clock(30, 0, memberB)),
      firstPushesFirst: firstPushesFirst
    )
    let moved = server[.entry, oatMilk]
    #expect(moved?.value(.deleted) == .bool(false))
    #expect(moved?.value(.checked) == .bool(true))
    #expect(moved?.value(.cartedAt) == .integer(5))
    #expect(server[.entry, Self.milk]?.value(.deleted) == .bool(true))
    #expect(
      server[.item, Self.milk]?.value(.renamedTo) == .idsByClock([clock(20, 0, memberA): oatMilk])
    )
    let purchase = RecordID.purchase(itemID: Self.milk, boughtBy: memberA, at: 5)
    #expect(server[.purchase, purchase]?.value(.boughtAt) == .integer(5))
  }

  // An add of a name the phone has no record of: the item's name as a guess with the zero clock,
  // and the add itself.
  private static func firstAdd(name: String, member: UUID, clock: SyncClock) -> [SyncRecord] {
    let id = RecordID.item(name: name)
    return [record(.item, id, .zero(phone: member), [.name: .string(name)])]
      + add(id, member: member, clock: clock)
  }

  // An add, which writes the item's deleted and its entry.
  private static func add(_ item: UUID, member: UUID, clock: SyncClock) -> [SyncRecord] {
    [
      record(.item, item, clock, [.deleted: .bool(false)]),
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

  // A rename that moves an item to a new name's ID: the new item with the old one's fields, and the
  // old item and entry deleted, with the old item linked to the new one at the rename's clock.
  private static func rename(
    _ item: UUID,
    to name: String,
    note: String,
    clock: SyncClock
  ) -> [SyncRecord] {
    let id = RecordID.item(name: name)
    return [
      record(
        .item,
        id,
        clock,
        [
          .name: .string(name), .deleted: .bool(false), .note: .string(note), .stores: .ids([]),
          .photo: .null,
        ]
      ),
      record(.item, item, clock, [.deleted: .bool(true), .renamedTo: .idsByClock([clock: id])]),
      record(.entry, item, clock, [.deleted: .bool(true)]),
    ]
  }

  private static func forget(_ item: UUID, clock: SyncClock) -> [SyncRecord] {
    [
      record(.item, item, clock, [.deleted: .bool(true)]),
      record(.entry, item, clock, [.deleted: .bool(true)]),
    ]
  }

  // A move into the cart, which credits the member and the time, and names the store when known.
  private static func cart(
    _ item: UUID,
    member: UUID,
    clock: SyncClock,
    in store: UUID? = nil
  ) -> [SyncRecord] {
    var write = record(
      .entry,
      item,
      clock,
      [.checked: .bool(true), .cartedBy: .id(member), .cartedAt: .integer(clock.time)]
    )
    if let store { write.fields[.cartedIn] = SyncField(.id(store), clock: clock) }
    return [write]
  }

  // Clear cart's writes for one entry: the entry's deletion and its purchase, whose immutable
  // fields take the zero clock, and whose add keeps the entry's.
  private static func clear(
    _ item: UUID,
    carted: [SyncRecord],
    clock: SyncClock
  ) -> [SyncRecord] {
    var entry = SyncRecord(type: .entry, id: item)
    for write in carted { entry.merge(write.fields) }
    guard case .id(let member) = entry.value(.cartedBy),
      case .integer(let time) = entry.value(.cartedAt)
    else { return [] }
    var purchase = record(
      .purchase,
      RecordID.purchase(itemID: item, boughtBy: member, at: time),
      .zero(phone: clock.phone),
      [.itemID: .id(item), .boughtBy: .id(member), .boughtAt: .integer(time)]
    )
    if case .id(let store) = entry.value(.cartedIn) {
      purchase.fields[.boughtIn] = SyncField(.id(store), clock: .zero(phone: clock.phone))
    }
    for field in [FieldName.addedBy, .addedAt] { purchase.fields[field] = entry.fields[field] }
    return [record(.entry, item, clock, [.deleted: .bool(true)]), purchase]
  }
}
