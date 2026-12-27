import Foundation

// One item of a field that holds items, such as a line of a checklist, which the field keeps by
// the item's random ID. The first write to an item adds it, and each of its fields then merges by
// its own clock, as a record's do. A removal is for good: it wins over every other write to the
// item, earlier or later, and leaves only its clock.
public enum SyncItem: Hashable, Sendable {
  case held([FieldName: SyncField])
  case removed(SyncClock)

  public var isRemoved: Bool {
    switch self {
    case .held: false
    case .removed: true
    }
  }

  // The greatest clock in the item, or nil for one without a field.
  var latest: SyncClock? {
    switch self {
    case .held(let fields): fields.values.map(\.clock).max()
    case .removed(let clock): clock
    }
  }

  // Merges a copy of this item, or a write to it, and returns whether anything changed.
  mutating func merge(_ incoming: SyncItem) -> Bool {
    switch (self, incoming) {
    case (.held(var fields), .held(let others)):
      guard fields.merge(others) else { return false }
      self = .held(fields)
    case (.removed, .held):
      return false
    case (.removed(let own), .removed(let other)) where other <= own:
      return false
    case (_, .removed):
      self = incoming
    }
    return true
  }

  // What this item holds that `earlier`, a copy of it from before a merge, doesn't, or nil for
  // nothing.
  func changes(since earlier: SyncItem?) -> SyncItem? {
    guard case .held(let fields) = self, case .held(let before)? = earlier else {
      return self == earlier ? nil : self
    }
    let changed = fields.changes(since: before)
    return changed.isEmpty ? nil : .held(changed)
  }

  // What of this item the writes with these clocks set, or nil for nothing.
  func writes(where isIncluded: (SyncClock) -> Bool) -> SyncItem? {
    switch self {
    case .held(let fields):
      let included = fields.writes(where: isIncluded)
      return included.isEmpty ? nil : .held(included)
    case .removed(let clock):
      return isIncluded(clock) ? self : nil
    }
  }
}

extension SyncItem: FieldHolder {
  // None for a removed item.
  public var fields: [FieldName: SyncField] {
    switch self {
    case .held(let fields): fields
    case .removed: [:]
    }
  }

  // A field's value, or null for a field never written.
  public func value(_ name: FieldName) -> FieldValue { fields[name]?.value ?? .null }
}
