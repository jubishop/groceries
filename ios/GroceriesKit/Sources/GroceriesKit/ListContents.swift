import Foundation
import GRDB
import GroceriesSync

// An item's place on its list: an entry on the list, an entry in the cart, or no entry.
public enum Placement: Hashable, Sendable {
  case onList
  case inCart
  case remembered
}

// A remembered item of a list. Its section, stores, note, and photo belong to it, so adding it
// again brings them back.
public struct RememberedItem: Identifiable, Hashable, Sendable, Named {
  public let id: UUID
  public let name: String
  public let note: String
  public let placement: Placement
}

// An item's entry on its list.
public struct Entry: Identifiable, Hashable, Sendable, Named {
  // The entry's ID, which is its item's.
  public let id: UUID
  public let name: String
  public let note: String
  // The current name of the member who added it, or nil for a member this phone doesn't know.
  public let addedBy: String?
  public let addedAt: Date
}

// What a list's screen shows: the entries on the list, those in the cart, and the items the list
// remembers.
public struct ListContents: Equatable, Sendable {
  public let list: GroceryList
  public let onList: [Entry]
  public let inCart: [Entry]
  public let remembered: [RememberedItem]
}

extension Household {
  // The list's contents, or nil when the list is deleted or unknown. An entry counts only while
  // its item and the list are live, and entries show in the order they were added.
  static func contents(of listID: UUID, in db: Database) throws -> ListContents? {
    guard let list = try list(listID, in: db) else { return nil }
    let items = try RecordColumns.fetchAll(.item, listID: listID, in: db).filter { !$0.deleted }
    let entries = try RecordColumns.fetchAll(.entry, listID: listID, in: db).filter { !$0.deleted }
    let entriesByID = Dictionary(
      entries.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let names = try memberNames(db)
    var onList: [Entry] = []
    var inCart: [Entry] = []
    var remembered: [RememberedItem] = []
    for item in items {
      var placement = Placement.remembered
      if let record = entriesByID[item.id] {
        var addedBy: String?
        if let member = record.id(.addedBy) { addedBy = names[member] }
        let entry = Entry(
          id: item.id,
          name: item.string(.name),
          note: item.string(.note),
          addedBy: addedBy,
          addedAt: Date(timeIntervalSince1970: Double(record.integer(.addedAt) ?? 0) / 1000)
        )
        if record.bool(.checked) {
          placement = .inCart
          inCart.append(entry)
        } else {
          placement = .onList
          onList.append(entry)
        }
      }
      remembered.append(
        RememberedItem(
          id: item.id,
          name: item.string(.name),
          note: item.string(.note),
          placement: placement
        )
      )
    }
    return ListContents(
      list: list,
      onList: onList.sorted(by: byAddition),
      inCart: inCart.sorted(by: byAddition),
      remembered: remembered.sorted(by: byName)
    )
  }

  // The remembered item, or nil when it, or its list, is deleted or unknown.
  static func item(_ id: UUID, in db: Database) throws -> RememberedItem? {
    guard let item = try RecordColumns.fetch(.item, id: id, in: db), !item.deleted,
      let listID = item.id(.listID),
      let contents = try contents(of: listID, in: db)
    else { return nil }
    return contents.remembered.first { $0.id == id }
  }

  private static func memberNames(_ db: Database) throws -> [UUID: String] {
    var names: [UUID: String] = [:]
    for member in try RecordColumns.fetchAll(.member, in: db) {
      names[member.id] = member.string(.name)
    }
    return names
  }

  private static func byAddition(_ lhs: Entry, _ rhs: Entry) -> Bool {
    if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
    return byName(lhs, rhs)
  }
}

// What adding an item to a list did.
public enum AddOutcome: Equatable, Sendable {
  // The item's entry is on the list, new or back from the cart.
  case added(UUID)
  // The item was already on the list, unchecked, so nothing changed. Its name is the item's.
  case alreadyOnList(name: String)
}

// What saving a remembered item's edit did.
public enum ItemEditOutcome: Equatable, Sendable {
  // The edit is saved, to the item with this ID, which a rename that changes the item's identity
  // gives it.
  case saved(UUID)
  // The new name is another remembered item's, whose fields the edit would replace, so it waits
  // for the person to confirm.
  case needsMerge(into: String)
}

extension Household {
  // Adds an item to a list by name. An item the list remembers keeps its section, stores, note,
  // and photo; one it has forgotten starts fresh; and one it has never seen is written as a guess
  // that never overwrites an edit another phone made to it.
  @discardableResult
  public func add(_ text: String, to listID: UUID) throws -> AddOutcome {
    let name = try Self.itemName(text)
    return try edit { edit in
      guard try Self.list(listID, in: edit.db) != nil else { throw Failure.missing }
      let id = RecordID.item(listID: listID, name: name)
      let item = try edit.fetch(.item, id)
      let entry = try edit.fetch(.entry, id)
      if let item, !item.deleted, let entry, !entry.deleted, !entry.bool(.checked) {
        return .alreadyOnList(name: item.string(.name))
      }
      if item?.fields[.listID] == nil {
        edit.write(.item, id, [.listID: .id(listID)], clock: edit.zero)
      }
      if let item, item.deleted {
        edit.write(
          .item,
          id,
          [
            .name: .string(name), .sectionID: .null, .stores: .ids([]), .note: .string(""),
            .photo: .null,
          ]
        )
      } else if item == nil {
        edit.write(.item, id, [.name: .string(name)], clock: edit.zero)
      }
      edit.write(.item, id, [.deleted: .bool(false)])
      if entry?.fields[.listID] == nil {
        edit.write(.entry, id, [.listID: .id(listID)], clock: edit.zero)
      }
      edit.write(
        .entry,
        id,
        [
          .checked: .bool(false), .addedBy: .id(edit.member), .addedAt: .integer(edit.now),
          .deleted: .bool(false),
        ]
      )
      return .added(id)
    }
  }

  // Moves an entry to the cart or back to the list.
  public func setInCart(_ id: UUID, _ inCart: Bool) throws {
    try edit { edit in
      guard try Self.liveEntry(id, edit) != nil else { throw Failure.missing }
      edit.write(.entry, id, [.checked: .bool(inCart)])
    }
  }

  // Removes these entries from the cart, as Clear cart does for the ones it shows. The list still
  // remembers their items.
  public func clearCart(_ ids: [UUID]) throws {
    try edit { edit in
      for id in ids {
        guard let entry = try Self.liveEntry(id, edit), entry.bool(.checked) else { continue }
        edit.write(.entry, id, [.deleted: .bool(true)])
      }
    }
  }

  // Saves a remembered item's name and note. A new name that matches the old regardless of case
  // and surrounding whitespace keeps the item; any other moves the item's fields, and its entry
  // when it has one, to the new name's item. When that item is already remembered, the move
  // replaces its fields, so it waits for `merging`.
  public func editItem(
    _ id: UUID,
    name text: String,
    note noteText: String,
    merging: Bool = false
  ) throws -> ItemEditOutcome {
    let name = try Self.itemName(text)
    let note = Names.trimmed(noteText)
    guard note.count <= SyncLimits.note else { throw Failure.invalidNote }
    return try edit { edit in
      guard let item = try edit.fetch(.item, id), !item.deleted, let listID = item.id(.listID),
        try Self.list(listID, in: edit.db) != nil
      else { throw Failure.missing }
      let newID = RecordID.item(listID: listID, name: name)
      if newID == id {
        if item.string(.name) != name { edit.write(.item, id, [.name: .string(name)]) }
        if item.string(.note) != note { edit.write(.item, id, [.note: .string(note)]) }
        return .saved(id)
      }
      let target = try edit.fetch(.item, newID)
      if let target, !target.deleted, !merging {
        return .needsMerge(into: target.string(.name))
      }
      if target?.fields[.listID] == nil {
        edit.write(.item, newID, [.listID: .id(listID)], clock: edit.zero)
      }
      edit.write(
        .item,
        newID,
        [
          .name: .string(name), .sectionID: item.value(.sectionID), .stores: item.value(.stores),
          .note: .string(note), .photo: item.value(.photo), .deleted: .bool(false),
        ]
      )
      edit.write(.item, id, [.deleted: .bool(true)])
      if let entry = try edit.fetch(.entry, id), !entry.deleted {
        edit.write(.entry, id, [.deleted: .bool(true)])
        if try edit.fetch(.entry, newID)?.fields[.listID] == nil {
          edit.write(.entry, newID, [.listID: .id(listID)], clock: edit.zero)
        }
        var moved = entry.fields.filter { [.checked, .addedBy, .addedAt].contains($0.key) }
          .mapValues(\.value)
        moved[.deleted] = .bool(false)
        edit.write(.entry, newID, moved)
      }
      return .saved(newID)
    }
  }

  // Forgets a remembered item, which takes its entry off the list too. Adding the name again
  // starts the item fresh.
  public func forgetItem(_ id: UUID) throws {
    try edit { edit in
      guard let item = try edit.fetch(.item, id), !item.deleted else { throw Failure.missing }
      edit.write(.item, id, [.deleted: .bool(true)])
      if let entry = try edit.fetch(.entry, id), !entry.deleted {
        edit.write(.entry, id, [.deleted: .bool(true)])
      }
    }
  }

  // The entry, while it, its item, and its list are live.
  private static func liveEntry(_ id: UUID, _ edit: Edit) throws -> SyncRecord? {
    guard let entry = try edit.fetch(.entry, id), !entry.deleted,
      let item = try edit.fetch(.item, id), !item.deleted, let listID = item.id(.listID),
      try list(listID, in: edit.db) != nil
    else { return nil }
    return entry
  }

  private static func itemName(_ text: String) throws -> String {
    let name = Names.trimmed(text)
    guard SyncLimits.itemName.contains(name.count) else { throw Failure.invalidName }
    return name
  }
}
