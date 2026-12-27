import Foundation

// Any JSON value. Pushed fields arrive as these, so a field of the wrong type is a rejection of its
// record rather than an unreadable request.
public enum JSONValue: Hashable, Sendable, Codable {
  case null
  case bool(Bool)
  case integer(Int)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(_ value: FieldValue) {
    switch value {
    case .null: self = .null
    case .bool(let flag): self = .bool(flag)
    case .integer(let number): self = .integer(number)
    case .number(let number): self = .number(number)
    case .string(let text): self = .string(text)
    case .id(let id): self = .string(id.uuidString)
    case .ids(let ids): self = .array(ids.map { .string($0.uuidString) })
    case .idsByClock(let ids):
      var members: [String: JSONValue] = [:]
      for (clock, id) in ids { members[clock.description] = .string(id.uuidString) }
      self = .object(members)
    case .clocks(let clocks): self = .array(clocks.map { .string($0.description) })
    case .object(let members): self = .object(members)
    case .items(let items):
      var members: [String: JSONValue] = [:]
      for (id, item) in items { members[id.uuidString] = JSONValue(item) }
      self = .object(members)
    }
  }

  // An item is an object of its fields, each as `WireField` writes one, or once it is removed, the
  // text of its removal's clock.
  private init(_ item: SyncItem) {
    switch item {
    case .held(let fields):
      var members: [String: JSONValue] = [:]
      for (name, field) in fields {
        members[name.rawValue] = .object([
          "value": JSONValue(field.value), "clock": .string(field.clock.description),
        ])
      }
      self = .object(members)
    case .removed(let clock):
      self = .string(clock.description)
    }
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let flag = Self.attempt(Bool.self, container) {
      self = .bool(flag)
    } else if let number = Self.attempt(Int.self, container) {
      self = .integer(number)
    } else if let number = Self.attempt(Double.self, container) {
      self = .number(number)
    } else if let text = Self.attempt(String.self, container) {
      self = .string(text)
    } else if let items = Self.attempt([JSONValue].self, container) {
      self = .array(items)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let flag): try container.encode(flag)
    case .integer(let number): try container.encode(number)
    case .number(let number): try container.encode(number)
    case .string(let text): try container.encode(text)
    case .array(let items): try container.encode(items)
    case .object(let members): try container.encode(members)
    }
  }

  // A JSON value of another type fails to decode as this one, which leaves the next type to try.
  // Only the last type's failure reaches the caller.
  private static func attempt<Value: Decodable>(
    _ type: Value.Type,
    _ container: any SingleValueDecodingContainer
  ) -> Value? {
    do {
      return try container.decode(type)
    } catch {
      return nil
    }
  }
}

// A field as JSON carries it: {"value": …, "clock": "<time>:<counter>:<phone ID>"}.
public struct WireField: Hashable, Sendable, Codable {
  public var value: JSONValue
  public var clock: String

  public init(value: JSONValue, clock: String) {
    self.value = value
    self.clock = clock
  }

  public init(_ field: SyncField) {
    self.init(value: JSONValue(field.value), clock: field.clock.description)
  }

  // An item's field, or nil when the JSON isn't one.
  init?(_ json: JSONValue) {
    guard case .object(let members) = json, let value = members["value"],
      case .string(let clock)? = members["clock"]
    else { return nil }
    self.init(value: value, clock: clock)
  }
}

// A record as JSON carries it: {"type": …, "id": …, "fields": {…}}. SyncRecord's pushed and pulled
// initializers read one.
public struct WireRecord: Hashable, Sendable, Codable {
  public var type: String
  public var id: String
  public var fields: [String: WireField]

  public init(type: String, id: String, fields: [String: WireField]) {
    self.type = type
    self.id = id
    self.fields = fields
  }

  public init(_ record: SyncRecord) {
    var fields: [String: WireField] = [:]
    for (name, field) in record.fields {
      fields[name.rawValue] = WireField(field)
    }
    self.init(type: record.type.rawValue, id: record.id.uuidString, fields: fields)
  }
}
