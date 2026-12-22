import Foundation
import GroceriesSync
import Testing

struct MergeTests {
  private static let item = uuid("4D000000-0000-4000-8000-000000000000")
  private let item = Self.item

  @Test func takesAFieldTheRecordLacks() {
    var copy = record(.item, item, clock(1), [.name: .string("Milk")])
    let incoming = record(.item, item, clock(1, 0, memberB), [.note: .string("2%")])
    let changed = copy.merge(incoming.fields)
    #expect(changed)
    #expect(copy.value(.name) == .string("Milk"))
    #expect(copy.fields[.note] == SyncField(.string("2%"), clock: clock(1, 0, memberB)))
  }

  @Test func takesALaterClock() {
    var copy = record(.item, item, clock(1), [.note: .string("2%")])
    let changed = copy.merge(record(.item, item, clock(2), [.note: .string("Whole")]).fields)
    #expect(changed)
    #expect(copy.fields[.note] == SyncField(.string("Whole"), clock: clock(2)))
  }

  @Test func keepsItsOwnValueAgainstAnEarlierClock() {
    let original = record(.item, item, clock(2), [.note: .string("Whole")])
    var copy = original
    let changed = copy.merge(record(.item, item, clock(1), [.note: .string("2%")]).fields)
    #expect(!changed)
    #expect(copy == original)
  }

  // A clock names a single write, so an equal clock carries no news.
  @Test func keepsItsOwnValueAgainstAnEqualClock() {
    let original = record(.item, item, clock(2), [.note: .string("Whole")])
    var copy = original
    let changed = copy.merge(record(.item, item, clock(2), [.note: .string("Skim")]).fields)
    #expect(!changed)
    #expect(copy == original)
  }

  // A write with a later clock and the same value still changes the record, so every copy ends up
  // with the same clock.
  @Test func reportsANewClockForTheSameValueAsAChange() {
    var copy = record(.item, item, clock(1), [.deleted: .bool(false)])
    let changed = copy.merge(record(.item, item, clock(2), [.deleted: .bool(false)]).fields)
    #expect(changed)
    #expect(copy.fields[.deleted]?.clock == clock(2))
  }

  @Test func mergesEachFieldOnItsOwn() {
    var copy = record(.item, item, clock(2), [.name: .string("Milk"), .note: .string("2%")])
    let incoming = record(.item, item, clock(1), [.name: .string("milk"), .note: .string("Skim")])
    var later = incoming
    later.fields[.note] = SyncField(.string("Skim"), clock: clock(3))
    let changed = copy.merge(later.fields)
    #expect(changed)
    #expect(copy.value(.name) == .string("Milk"))
    #expect(copy.value(.note) == .string("Skim"))
  }

  @Test func readsAFieldNeverWrittenAsEmpty() {
    let copy = SyncRecord(type: .item, id: item)
    #expect(copy.value(.name) == .string(""))
    #expect(copy.value(.note) == .string(""))
    #expect(copy.value(.address) == .string(""))
    #expect(copy.value(.stores) == .ids([]))
    #expect(copy.value(.renamedTo) == .renames([:]))
    #expect(copy.value(.deleted) == .bool(false))
    #expect(copy.value(.checked) == .bool(false))
    #expect(copy.value(.includesItemsWithoutStores) == .bool(false))
    #expect(copy.value(.latitude) == .null)
    #expect(copy.value(.photo) == .null)
    #expect(copy.value(.addedAt) == .null)
    #expect(copy.value(.cartedBy) == .null)
    #expect(copy.value(.itemID) == .null)
  }

  // Generated writes, each with its own clock, merged in every grouping and order, as the server
  // and phones may receive them.
  @Test(arguments: 0..<50)
  func isCommutativeAssociativeAndIdempotent(seed: Int) {
    var random = SplitMix64(seed: UInt64(seed))
    let writes = Self.writes(count: 12, using: &random)
    let a = Self.merged(writes.filter { _ in Bool.random(using: &random) })
    let b = Self.merged(writes.filter { _ in Bool.random(using: &random) })
    let c = Self.merged(writes.filter { _ in Bool.random(using: &random) })

    #expect(Self.merge(a, b) == Self.merge(b, a))
    #expect(Self.merge(Self.merge(a, b), c) == Self.merge(a, Self.merge(b, c)))
    var again = a
    let changed = again.merge(a.fields)
    #expect(!changed)
    #expect(again == a)
  }

  @Test(arguments: 0..<50)
  func convergesInAnyOrder(seed: Int) {
    var random = SplitMix64(seed: UInt64(seed))
    let writes = Self.writes(count: 20, using: &random)
    let expected = Self.latestOfEachField(writes)
    for _ in 0..<5 {
      #expect(Self.merged(writes.shuffled(using: &random)) == expected)
    }
  }

  @Test(arguments: 0..<50)
  func reportsAChangeExactlyWhenTheRecordChanges(seed: Int) {
    var random = SplitMix64(seed: UInt64(seed))
    let writes = Self.writes(count: 12, using: &random)
    var copy = Self.merged(writes.filter { _ in Bool.random(using: &random) })
    for write in writes.shuffled(using: &random) {
      let before = copy
      let changed = copy.merge(write.fields)
      #expect(changed == (copy != before))
    }
  }

  private static let fields: [FieldName] = [
    .name, .note, .art, .photo, .stores, .renamedTo, .deleted,
  ]

  // Writes of one to three fields, each with a clock no other write has. Times and counters repeat
  // across writes, so members break ties.
  private static func writes(count: Int, using random: inout SplitMix64) -> [SyncRecord] {
    var clocks = Set<SyncClock>()
    while clocks.count < count {
      let member = [memberA, memberB, memberC].randomElement(using: &random) ?? memberA
      clocks.insert(
        clock(Int.random(in: 0...4, using: &random), Int.random(in: 0...2, using: &random), member)
      )
    }
    return clocks.sorted()
      .map { clock in
        var values: [FieldName: FieldValue] = [:]
        for name in fields.shuffled(using: &random).prefix(Int.random(in: 1...3, using: &random)) {
          values[name] = value(of: name, using: &random)
        }
        return record(.item, item, clock, values)
      }
  }

  private static func value(of name: FieldName, using random: inout SplitMix64) -> FieldValue {
    switch name {
    case .deleted: .bool(Bool.random(using: &random))
    case .photo:
      Bool.random(using: &random)
        ? .null : .string(PhotoAddress.of([UInt8.random(in: 0...255, using: &random)]))
    case .stores:
      .idSet((0..<Int.random(in: 0...2, using: &random)).map { _ in random.uuid() })
    case .renamedTo:
      Bool.random(using: &random)
        ? .renames([:])
        : .renames([clock(Int.random(in: 0...4, using: &random), 0, memberC): random.uuid()])
    default: .string(String(Int.random(in: 0...999, using: &random)))
    }
  }

  private static func merged(_ writes: [SyncRecord]) -> SyncRecord {
    var copy = SyncRecord(type: .item, id: item)
    for write in writes {
      copy.merge(write.fields)
    }
    return copy
  }

  private static func merge(_ first: SyncRecord, _ second: SyncRecord) -> SyncRecord {
    var copy = first
    copy.merge(second.fields)
    return copy
  }

  // Each field as the write with its greatest clock set it.
  private static func latestOfEachField(_ writes: [SyncRecord]) -> SyncRecord {
    var copy = SyncRecord(type: .item, id: item)
    for name in fields {
      let latest = writes.compactMap { $0.fields[name] }.max { $0.clock < $1.clock }
      copy.fields[name] = latest
    }
    return copy
  }
}
