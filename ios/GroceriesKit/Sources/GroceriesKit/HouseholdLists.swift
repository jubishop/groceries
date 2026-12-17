import Foundation
import GRDB
import GroceriesSync

public struct GroceryList: Identifiable, Hashable, Sendable, Named {
  public let id: UUID
  public let name: String
}

extension Household {
  // The household's lists in their order: `listOrder`, skipping deleted and unknown lists, then
  // the lists it leaves out, by name.
  static func lists(_ db: Database) throws -> [GroceryList] {
    let live = try RecordColumns.fetchAll(.list, in: db).filter { !$0.deleted }
    let household = try RecordColumns.fetch(.household, id: RecordID.household, in: db)
    let order = household?.ids(.listOrder) ?? []
    let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var placed: Set<UUID> = []
    var lists: [GroceryList] = []
    for id in order where !placed.contains(id) {
      guard let record = byID[id] else { continue }
      placed.insert(id)
      lists.append(GroceryList(id: id, name: record.string(.name)))
    }
    let rest = live.filter { !placed.contains($0.id) }
      .map { GroceryList(id: $0.id, name: $0.string(.name)) }
      .sorted(by: byName)
    return lists + rest
  }

  // The list, or nil when it is deleted or unknown.
  static func list(_ id: UUID, in db: Database) throws -> GroceryList? {
    guard let record = try RecordColumns.fetch(.list, id: id, in: db), !record.deleted else {
      return nil
    }
    return GroceryList(id: id, name: record.string(.name))
  }

  // Creates a list at the end of the household's order, and returns its ID.
  @discardableResult
  public func createList(named text: String) throws -> UUID {
    let name = try Self.listName(text)
    return try edit { edit in
      let id = UUID()
      let order = try Self.lists(edit.db).map(\.id)
      edit.write(.list, id, [.name: .string(name)])
      edit.write(.household, RecordID.household, [.listOrder: .ids(order + [id])])
      return id
    }
  }

  public func renameList(_ id: UUID, to text: String) throws {
    let name = try Self.listName(text)
    try edit { edit in
      guard try Self.list(id, in: edit.db) != nil else { throw Failure.missing }
      edit.write(.list, id, [.name: .string(name)])
    }
  }

  // Replaces the household's list order. Lists it leaves out follow it by name.
  public func orderLists(_ ids: [UUID]) throws {
    try edit { edit in
      edit.write(.household, RecordID.household, [.listOrder: .ids(ids)])
    }
  }

  // Deletes the list. Its sections, remembered items, and entries count as deleted with it.
  public func deleteList(_ id: UUID) throws {
    try edit { edit in
      guard try Self.list(id, in: edit.db) != nil else { throw Failure.missing }
      edit.write(.list, id, [.deleted: .bool(true)])
    }
  }

  private static func listName(_ text: String) throws -> String {
    let name = Names.trimmed(text)
    guard SyncLimits.name.contains(name.count) else { throw Failure.invalidName }
    return name
  }
}

// Orders by name as people read it, then by ID, so equal names keep one order.
func byName<Value: Identifiable<UUID>>(_ lhs: Value, _ rhs: Value) -> Bool
where Value: Named {
  switch lhs.name.localizedStandardCompare(rhs.name) {
  case .orderedAscending: true
  case .orderedDescending: false
  case .orderedSame: lhs.id.uuidString < rhs.id.uuidString
  }
}

protocol Named {
  var name: String { get }
}
