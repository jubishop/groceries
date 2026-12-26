import AppSync
import Foundation
import GroceriesSync
import Testing

// IDs of members, and of the phones their clocks come from, whose uppercase strings sort A, then B,
// then C.
let memberA = uuid("1A000000-0000-4000-8000-000000000000")
let memberB = uuid("2B000000-0000-4000-8000-000000000000")
let memberC = uuid("3C000000-0000-4000-8000-000000000000")

func uuid(_ text: String) -> UUID {
  guard let id = UUID(uuidString: text) else { fatalError("\(text) is not a UUID") }
  return id
}

func clock(_ time: Int, _ counter: Int = 0, _ phone: UUID = memberA) -> SyncClock {
  SyncClock(time: time, counter: counter, phone: phone)
}

func record(
  _ type: RecordType,
  _ id: UUID,
  _ clock: SyncClock,
  _ values: [FieldName: FieldValue]
) -> SyncRecord {
  SyncRecord(type: type, id: id, fields: values.mapValues { SyncField($0, clock: clock) })
}

func json<Value: Encodable>(_ value: Value) throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  return String(decoding: try encoder.encode(value), as: UTF8.self)
}

func decode<Value: Decodable>(_ type: Value.Type, _ text: String) throws -> Value {
  try JSONDecoder().decode(type, from: Data(text.utf8))
}

// A seeded generator, so a generated case that fails fails the same way on every run.
struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) {
    state = seed
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }

  mutating func uuid() -> UUID {
    let high = next()
    let low = next()
    let bytes =
      (0..<8).map { UInt8(truncatingIfNeeded: high >> ($0 * 8)) }
      + (0..<8).map { UInt8(truncatingIfNeeded: low >> ($0 * 8)) }
    return UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8],
        bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      )
    )
  }
}

// A phone's or the server's copy of the records, each merged with the shared rule.
struct Replica: Equatable {
  struct Key: Hashable {
    let type: RecordType
    let id: UUID
  }

  private(set) var records: [Key: SyncRecord] = [:]

  subscript(type: RecordType, id: UUID) -> SyncRecord? {
    records[Key(type: type, id: id)]
  }

  @discardableResult
  mutating func apply(_ incoming: SyncRecord) -> Bool {
    let key = Key(type: incoming.type, id: incoming.id)
    var record = records[key] ?? SyncRecord(type: incoming.type, id: incoming.id)
    let changed = record.merge(incoming.fields)
    records[key] = record
    return changed
  }

  mutating func apply(_ incoming: [SyncRecord]) {
    for record in incoming {
      apply(record)
    }
  }
}

// Two phones that each made writes offline push them, the first phone first or the second, then
// both pull everything. It returns the server's copy once every copy matches.
func sync(_ first: [SyncRecord], _ second: [SyncRecord], firstPushesFirst: Bool) -> Replica {
  var phone1 = Replica()
  var phone2 = Replica()
  var server = Replica()
  phone1.apply(first)
  phone2.apply(second)
  let pushes = firstPushesFirst ? [phone1, phone2] : [phone2, phone1]
  for phone in pushes {
    server.apply(Array(phone.records.values))
  }
  phone1.apply(Array(server.records.values))
  phone2.apply(Array(server.records.values))
  #expect(phone1 == server)
  #expect(phone2 == server)
  return server
}
