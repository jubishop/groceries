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

  func clocks(_ field: FieldName) -> [SyncClock] {
    guard case .clocks(let clocks) = value(field) else { return [] }
    return clocks
  }

  var deleted: Bool { bool(.deleted) }

  // The clock of the latest edit among these fields, which says when someone made it, or nil when none
  // says. A write that no person made says nothing of when it was: a guess or a sighting has a clock
  // without a time, and a store settled for a check-off has the check-off's own, so `cartedIn` never
  // counts. Any edit that writes it writes another field too. A purchase says nothing either, since it
  // keeps the clocks of the add it records.
  var latestEdit: SyncClock? {
    guard type != .purchase else { return nil }
    let clocks = fields.filter { $0.key != .cartedIn }.values.map(\.clock)
    guard let latest = clocks.max(), latest.time > 0 else { return nil }
    return latest
  }

  // The store an entry's move into the cart named, or nil for none. It counts only with the clock of
  // the move `cartedAt` tells of: a later move that named no store, as an older build's, leaves an
  // earlier one's store behind.
  var cartedIn: UUID? {
    guard let store = fields[.cartedIn], store.clock == fields[.cartedAt]?.clock else { return nil }
    return id(.cartedIn)
  }
}
