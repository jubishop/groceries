import Foundation
import GroceriesSync

// Typed reads of a record's fields, where a field never written, or holding another kind of value,
// reads as empty.
extension SyncRecord {
  func string(_ field: FieldName) -> String {
    guard case .string(let text) = value(field) else { return "" }
    return text
  }

  func bool(_ field: FieldName) -> Bool {
    guard case .bool(let flag) = value(field) else { return false }
    return flag
  }

  func integer(_ field: FieldName) -> Int? {
    guard case .integer(let number) = value(field) else { return nil }
    return number
  }

  func number(_ field: FieldName) -> Double? {
    guard case .number(let number) = value(field) else { return nil }
    return number
  }

  func id(_ field: FieldName) -> UUID? {
    guard case .id(let id) = value(field) else { return nil }
    return id
  }

  func ids(_ field: FieldName) -> [UUID] {
    guard case .ids(let ids) = value(field) else { return [] }
    return ids
  }

  func renames(_ field: FieldName) -> [SyncClock: UUID] {
    guard case .renames(let renames) = value(field) else { return [:] }
    return renames
  }

  var deleted: Bool { bool(.deleted) }
}
