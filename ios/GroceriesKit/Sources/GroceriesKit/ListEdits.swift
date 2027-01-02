import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// What adding an item to the list did.
public enum AddOutcome: Equatable, Sendable {
  // The item's entry is on the list, new or back from the cart.
  case added(UUID)
  // The item was already on the list, unchecked, so only a note, stores, or image given with the add
  // changed. Its name is the item's.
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
  // Adds an item to the list by name, and sets its note, stores, and image when they are given. An
  // item the household remembers keeps its note, image, and stores; one it has forgotten starts
  // fresh, but for its art, which still suits its name; and one it has never seen is written as a
  // guess that never overwrites an edit another phone made to it. Added in the view of the store
  // `viewed`, an item the household doesn't remember is marked with that store unless its stores are
  // given.
  @discardableResult
  public func add(
    _ text: String,
    note noteText: String? = nil,
    stores chosen: Set<UUID>? = nil,
    image: ImageEdit = ImageEdit(),
    viewing viewed: UUID? = nil,
    from source: AddSource? = nil
  ) throws -> AddOutcome {
    let name = try Self.itemName(text)
    var note: String?
    if let noteText { note = try Self.itemNote(noteText) }
    return try edit { edit in
      try Self.add(
        name,
        note: note,
        stores: chosen,
        image: image,
        viewing: viewed,
        from: source,
        at: edit.now,
        &edit
      )
    }
  }

  // Adds items to the list by name in one edit, as one request to Siri does, each as `add` does on
  // the Main List. A name given again, whatever its case, is added once, and an invalid one keeps
  // every other off the list too.
  func add(_ texts: [String]) throws -> AddedItems {
    var seen: Set<UUID> = []
    let names = try texts.map(Self.itemName)
      .filter { name in
        seen.insert(RecordID.item(name: name)).inserted
      }
    return try edit { edit in
      var added: [String] = []
      var alreadyOnList: [String] = []
      for (position, name) in names.enumerated() {
        let item = try edit.fetch(.item, RecordID.item(name: name))
        // A millisecond apart, so the list shows them in the order they were given.
        let source = AddSource(method: .siri)
        switch try Self.add(name, from: source, at: edit.now + position, &edit) {
        case .added:
          // An item the household remembers keeps its own name.
          if let item, !item.deleted {
            added.append(item.string(.name))
          } else {
            added.append(name)
          }
        case .alreadyOnList(let name):
          alreadyOnList.append(name)
        }
      }
      return AddedItems(added: added, alreadyOnList: alreadyOnList)
    }
  }

  // Makes the writes that add one item, as of `time`, in milliseconds since the Unix epoch.
  private static func add(
    _ name: String,
    note: String? = nil,
    stores chosen: Set<UUID>? = nil,
    image: ImageEdit = ImageEdit(),
    viewing viewed: UUID? = nil,
    from source: AddSource?,
    at time: Int,
    _ edit: inout Edit
  ) throws -> AddOutcome {
    let id = RecordID.item(name: name)
    let item = try edit.fetch(.item, id)
    let entry = try edit.fetch(.entry, id)
    let live = item?.deleted == false
    // The stores the item has before this add, as the add's fresh start leaves them.
    let current = live ? Set(item?.ids(.stores) ?? []) : []
    var stores: Set<UUID>?
    if let chosen { stores = try Self.storesToWrite(chosen, for: live ? item : nil, in: edit.db) }
    let onList = live && entry?.deleted == false && entry?.bool(.checked) == false
    if let source {
      edit.record(
        .add,
        source.details.adding([
          "item": .id(id), "view": viewed.map(JSONValue.id), "remembered": .bool(live),
          "alreadyOnList": .bool(onList),
        ])
      )
    }
    if onList, let item {
      if let note, note != item.string(.note) { edit.write(.item, id, [.note: .string(note)]) }
      if let stores, stores != current { edit.write(.item, id, [.stores: .idSet(stores)]) }
      try edit.write(image, to: id, replacing: item)
      return .alreadyOnList(name: item.string(.name))
    }
    if item == nil {
      edit.write(.item, id, [.name: .string(name)], clock: edit.zero)
    } else if !live {
      edit.write(
        .item,
        id,
        [.name: .string(name), .stores: .ids([]), .note: .string(""), .photo: .null]
      )
    }
    // A later write of the note, stores, or photo in this action replaces the fresh start's.
    if let note, note != (live ? item?.string(.note) ?? "" : "") {
      edit.write(.item, id, [.note: .string(note)])
    }
    if let stores {
      // For an item never seen, choosing no stores is written too, so it outranks a guess another
      // phone made.
      if item == nil || stores != current {
        edit.write(.item, id, [.stores: .idSet(stores)])
      }
    } else if !live, let viewed, let store = try edit.fetch(.store, viewed), !store.deleted {
      // For an item never seen, the store is a guess like its name.
      edit.write(.item, id, [.stores: .idSet([viewed])], clock: item == nil ? edit.zero : nil)
    }
    try edit.write(image, to: id, replacing: item)
    edit.write(.item, id, [.deleted: .bool(false)])
    edit.write(
      .entry,
      id,
      [
        .checked: .bool(false), .addedBy: .id(edit.member.id), .addedAt: .integer(time),
        .deleted: .bool(false),
      ]
    )
    return .added(id)
  }

  // Moves an entry to the cart, crediting this phone's member at this time, or back to the list.
  // `store` is the one whose route the move teaches, or nil for none or when it isn't known, and
  // `rule` what named it. A waiting move into the cart waits for `nameWaitingMoves` to settle that.
  // Returns the edit's clock.
  @discardableResult
  func setInCart(
    _ id: UUID,
    _ inCart: Bool,
    in store: UUID? = nil,
    by rule: StoreRule = .none,
    from shown: ShownEntry? = nil
  ) throws -> SyncClock {
    try edit { edit in
      guard try Self.liveEntry(id, edit) != nil else { throw Failure.missing }
      guard inCart else {
        edit.write(.entry, id, [.checked: .bool(false), .cartedIn: .null])
        edit.record(.moveBack, (shown?.details ?? [:]).adding(["item": .id(id)]))
        return edit.clock
      }
      edit.write(
        .entry,
        id,
        [.checked: .bool(true), .cartedBy: .id(edit.member.id), .cartedAt: .integer(edit.now)]
      )
      if let store { edit.write(.entry, id, [.cartedIn: .id(store)]) }
      if rule == .waiting {
        try CartMove(entry: id, clock: edit.clock, time: edit.now).save(edit.db)
      }
      edit.record(
        .checkOff,
        (shown?.details ?? [:])
          .adding([
            "item": .id(id), "store": store.map(JSONValue.id), "rule": .string(rule.rawValue),
          ])
      )
      return edit.clock
    }
  }

  // Settles which store each waiting move counts for, which ends its wait: the one it was made in, or
  // for nil, the last one the phone was in before, if in time. It records the store with the move's own
  // clock, as if the move had written it. A move that Clear cart has recorded as a purchase meanwhile
  // gives that its store. Those made at `end` or later, in milliseconds since the Unix epoch, wait on.
  func nameWaitingMoves(madeBefore end: Int = .max, madeIn: (CartMove) -> UUID?) throws {
    let waiting = try store.read(CartMove.fetchAll).filter { $0.time < end }
    guard !waiting.isEmpty else { return }
    let last = try lastStay()
    try edit(byPerson: false) { edit in
      for move in waiting {
        try move.delete(edit.db)
        let found = madeIn(move)
        let store = found ?? last?.store(at: move.time)
        var rule = StoreRule.none
        if store != nil { rule = found == nil ? .lastStore : .inStore }
        // What took the store. A move undone or made again since gives it to nothing.
        var takers: [RecordType] = []
        if let store { takers = try Self.name(store, for: move, &edit) }
        edit.record(
          .checkOffSettled,
          [
            "item": .id(move.entry), "madeAt": .integer(move.time),
            "waited": .integer(edit.now - move.time), "store": store.map(JSONValue.id),
            "rule": .string(rule.rawValue), "takenBy": .strings(takers.map(\.rawValue)),
          ]
        )
      }
    }
  }

  // Gives a move's store to its entry, while that still holds the move, and to its purchase, and
  // returns which of them took it.
  private static func name(
    _ store: UUID,
    for move: CartMove,
    _ edit: inout Edit
  ) throws -> [RecordType] {
    var takers: [RecordType] = []
    if let entry = try edit.fetch(.entry, move.entry), entry.bool(.checked),
      entry.fields[.cartedAt]?.clock == move.clock
    {
      edit.write(.entry, move.entry, [.cartedIn: .id(store)], clock: move.clock)
      takers.append(.entry)
    }
    // Whoever used the phone when the move was made bought it, who needn't be who does now.
    for member in Member.allCases {
      let purchase = RecordID.purchase(itemID: move.entry, boughtBy: member.id, at: move.time)
      guard let record = try edit.fetch(.purchase, purchase), record.id(.boughtIn) == nil else {
        continue
      }
      edit.write(.purchase, purchase, [.boughtIn: .id(store)], clock: edit.zero)
      takers.append(.purchase)
    }
    return takers
  }

  // Takes an entry off the list or out of the cart without recording a purchase. The household still
  // remembers its item. An entry already gone, as when another phone removed it, stays gone.
  public func removeEntry(_ id: UUID) throws { try removeEntry(id, from: nil) }

  func removeEntry(_ id: UUID, from shown: ShownEntry?) throws {
    try edit { edit in
      guard let entry = try Self.liveEntry(id, edit) else { return }
      edit.write(.entry, id, [.deleted: .bool(true)])
      edit.record(
        .remove,
        (shown?.details ?? [:])
          .adding(["item": .id(id), "inCart": .bool(entry.bool(.checked))])
      )
    }
  }

  // Removes these entries from the cart, as Clear cart does for the ones it shows, and records a
  // purchase of each, crediting whoever moved it into the cart, at the time they did, in the store
  // that move named, and keeping who added it and when. The household still remembers their items. It
  // ends the trip, so every view takes its order up again. `viewed` is the store whose view the list
  // shows, or nil for the Main List, and `left` the entries it shows on the list.
  public func clearCart(_ ids: [UUID], viewing viewed: UUID? = nil, leaving left: [UUID] = [])
    throws
  {
    try edit { edit in
      try ViewOrder.deleteAll(edit.db)
      var cleared: [UUID] = []
      for id in ids {
        guard let entry = try Self.liveEntry(id, edit), entry.bool(.checked) else { continue }
        cleared.append(id)
        edit.write(.entry, id, [.deleted: .bool(true)])
        let member = entry.id(.cartedBy) ?? edit.member.id
        let time = entry.integer(.cartedAt) ?? edit.now
        let purchase = RecordID.purchase(itemID: id, boughtBy: member, at: time)
        edit.write(
          .purchase,
          purchase,
          [.itemID: .id(id), .boughtBy: .id(member), .boughtAt: .integer(time)],
          clock: edit.zero
        )
        // A purchase whose store isn't known leaves it out, so it can't hide the store that another
        // phone's copy of the same purchase names.
        if let store = entry.cartedIn {
          edit.write(.purchase, purchase, [.boughtIn: .id(store)], clock: edit.zero)
        }
        // With the entry's own clocks, so when another phone clears the same entry holding another
        // add of it, the later add wins here as it does on the entry.
        for field in [FieldName.addedBy, .addedAt] {
          guard let added = entry.fields[field] else { continue }
          edit.write(.purchase, purchase, [field: added.value], clock: added.clock)
        }
      }
      edit.record(
        .clearCart,
        ["view": viewed.map(JSONValue.id), "cleared": .ids(cleared), "left": .ids(left)]
      )
    }
  }

  // Saves a remembered item's name, note, stores, and image, each only when it is given, so an edit
  // another phone made to one left out stays. A new name that matches the old regardless of case
  // and surrounding whitespace keeps the item; any other moves the item's fields, and its entry
  // when it has one, to the new name's item, and links the old item to it with the edit's clock, so
  // the purchases in the old item's history by then count toward it. Art moves only when a person
  // chose it, since a guess suited the old name. When that item is already remembered, the move
  // replaces its fields, so it waits for `merging`.
  public func editItem(
    _ id: UUID,
    name text: String? = nil,
    note noteText: String? = nil,
    stores chosen: Set<UUID>? = nil,
    image: ImageEdit = ImageEdit(),
    merging: Bool = false
  ) throws -> ItemEditOutcome {
    var givenName: String?
    if let text { givenName = try Self.itemName(text) }
    var givenNote: String?
    if let noteText { givenNote = try Self.itemNote(noteText) }
    return try edit { edit in
      guard let item = try edit.fetch(.item, id), !item.deleted else { throw Failure.missing }
      let name = givenName ?? item.string(.name)
      let note = givenNote ?? item.string(.note)
      var stores: FieldValue?
      if let chosen {
        let written = try Self.storesToWrite(chosen, for: item, in: edit.db)
        if written != Set(item.ids(.stores)) { stores = .idSet(written) }
      }
      let newID = RecordID.item(name: name)
      if newID == id {
        if item.string(.name) != name { edit.write(.item, id, [.name: .string(name)]) }
        if item.string(.note) != note { edit.write(.item, id, [.note: .string(note)]) }
        if let stores { edit.write(.item, id, [.stores: stores]) }
        try edit.write(image, to: id, replacing: item)
        return .saved(id)
      }
      let target = try edit.fetch(.item, newID)
      if let target, !target.deleted, !merging {
        return .needsMerge(into: target.string(.name))
      }
      edit.write(
        .item,
        newID,
        [
          .name: .string(name), .stores: stores ?? item.value(.stores), .note: .string(note),
          .photo: item.value(.photo), .deleted: .bool(false),
        ]
      )
      if let art = item.fields[.art], !art.clock.isGuess {
        edit.write(.item, newID, [.art: art.value])
      }
      try edit.write(image, to: newID, replacing: item)
      var renames = item.idsByClock(.renamedTo)
      renames[edit.clock] = newID
      edit.write(.item, id, [.deleted: .bool(true), .renamedTo: .idsByClock(renames)])
      if let entry = try edit.fetch(.entry, id), !entry.deleted {
        edit.write(.entry, id, [.deleted: .bool(true)])
        let movedFields: [FieldName] = [.checked, .addedBy, .addedAt, .cartedBy, .cartedAt]
        var moved = entry.fields.filter { movedFields.contains($0.key) }.mapValues(\.value)
        moved[.deleted] = .bool(false)
        if let store = entry.cartedIn { moved[.cartedIn] = .id(store) }
        edit.write(.entry, newID, moved)
      }
      return .saved(newID)
    }
  }

  // Forgets a remembered item, which takes its entry off the list too. Its purchases stay, and
  // adding the name again starts the item fresh with them.
  public func forgetItem(_ id: UUID) throws {
    try edit { edit in
      guard let item = try edit.fetch(.item, id), !item.deleted else { throw Failure.missing }
      edit.write(.item, id, [.deleted: .bool(true)])
      if let entry = try edit.fetch(.entry, id), !entry.deleted {
        edit.write(.entry, id, [.deleted: .bool(true)])
      }
    }
  }

  // The entry, while it and its item are live.
  static func liveEntry(_ id: UUID, _ edit: Edit) throws -> SyncRecord? {
    guard let entry = try edit.fetch(.entry, id), !entry.deleted,
      let item = try edit.fetch(.item, id), !item.deleted
    else { return nil }
    return entry
  }

  static func itemName(_ text: String) throws -> String {
    let name = SyncText.trimmed(text)
    guard SyncLimits.itemName.contains(name.count) else { throw Failure.invalidName }
    return name
  }

  static func itemNote(_ text: String) throws -> String {
    let note = SyncText.trimmed(text)
    guard note.count <= SyncLimits.note else { throw Failure.invalidNote }
    return note
  }
}
