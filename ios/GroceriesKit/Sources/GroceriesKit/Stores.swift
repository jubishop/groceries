import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// A store's address, as an Apple Maps search found it.
public struct StoreAddress: Hashable, Sendable {
  public let text: String
  // Degrees, or nil for an address that came without them.
  public let latitude: Double?
  public let longitude: Double?

  public init(text: String, latitude: Double?, longitude: Double?) {
    self.text = text
    self.latitude = latitude
    self.longitude = longitude
  }

  public var coordinate: Coordinate? {
    guard let latitude, let longitude else { return nil }
    return Coordinate(latitude: latitude, longitude: longitude)
  }
}

// A store the household shops at. Its view shows the items marked with it, and the items with no
// store when it includes them.
public struct Store: Identifiable, Hashable, Sendable, Named {
  public let id: UUID
  public let name: String
  public let address: StoreAddress?
  public let includesItemsWithoutStores: Bool

  init(_ record: SyncRecord) {
    id = record.id
    name = record.string(.name)
    let text = record.string(.address)
    if text.isEmpty {
      address = nil
    } else {
      address = StoreAddress(
        text: text,
        latitude: record.number(.latitude),
        longitude: record.number(.longitude)
      )
    }
    includesItemsWithoutStores = record.bool(.includesItemsWithoutStores)
  }

  // Whether the store's view shows an item with these effective stores.
  func shows(_ stores: Set<UUID>) -> Bool {
    stores.isEmpty ? includesItemsWithoutStores : stores.contains(id)
  }

  public var draft: StoreDraft {
    StoreDraft(
      name: name,
      address: address,
      includesItemsWithoutStores: includesItemsWithoutStores
    )
  }
}

extension [Store] {
  // Whether the Main List shows an item with these effective stores: one with none, or with at least
  // one store whose view includes the items with no store.
  func mainListShows(_ itemStores: Set<UUID>) -> Bool {
    itemStores.isEmpty || contains { $0.includesItemsWithoutStores && $0.shows(itemStores) }
  }
}

// A store as its form edits it.
public struct StoreDraft: Equatable, Sendable {
  public var name: String
  public var address: StoreAddress?
  public var includesItemsWithoutStores: Bool

  public init(name: String, address: StoreAddress?, includesItemsWithoutStores: Bool) {
    self.name = name
    self.address = address
    self.includesItemsWithoutStores = includesItemsWithoutStores
  }

  // A new store, whose view includes items with no store.
  public static let new = StoreDraft(name: "", address: nil, includesItemsWithoutStores: true)

  var isValid: Bool {
    guard SyncLimits.storeName.contains(SyncText.trimmed(name).count) else { return false }
    guard let address else { return true }
    return address.text.count <= SyncLimits.address
      && Self.within(address.latitude, -90...90) && Self.within(address.longitude, -180...180)
  }

  private static func within(_ degrees: Double?, _ range: ClosedRange<Double>) -> Bool {
    guard let degrees else { return true }
    return range.contains(degrees)
  }
}

extension Household {
  // Adds a store and returns its ID.
  @discardableResult
  public func addStore(_ draft: StoreDraft) throws -> UUID {
    let name = try Self.storeName(draft)
    let id = UUID()
    try edit { edit in
      edit.write(
        .store,
        id,
        [
          .name: .string(name),
          .includesItemsWithoutStores: .bool(draft.includesItemsWithoutStores),
        ]
      )
      if let address = draft.address { edit.write(.store, id, Self.addressFields(address)) }
    }
    return id
  }

  // Saves the fields of a store that the person changed from `original`, so an edit another phone
  // made to a field left alone stays. A changed address writes its text and both coordinates.
  public func editStore(_ id: UUID, from original: StoreDraft, to draft: StoreDraft) throws {
    let name = try Self.storeName(draft)
    try edit { edit in
      guard let store = try edit.fetch(.store, id), !store.deleted else {
        throw Failure.storeMissing
      }
      if name != SyncText.trimmed(original.name) { edit.write(.store, id, [.name: .string(name)]) }
      if draft.address != original.address {
        edit.write(.store, id, Self.addressFields(draft.address))
      }
      if draft.includesItemsWithoutStores != original.includesItemsWithoutStores {
        edit.write(
          .store,
          id,
          [.includesItemsWithoutStores: .bool(draft.includesItemsWithoutStores)]
        )
      }
    }
  }

  // Deletes a store, which removes it from every item: readers leave deleted stores out.
  public func deleteStore(_ id: UUID) throws {
    try edit { edit in
      guard let store = try edit.fetch(.store, id), !store.deleted else {
        throw Failure.storeMissing
      }
      edit.write(.store, id, [.deleted: .bool(true)])
    }
  }

  // Shows the list in the view the person picked: a store's, or the Main List for nil. Only this
  // phone remembers it.
  public func showStore(_ id: UUID?) throws {
    try store.writer.write { db in
      var settings = try PhoneSettings.fetch(db)
      events.write(
        .view,
        [
          "from": settings.listStore.map(JSONValue.id), "to": id.map(JSONValue.id),
          "why": .string("picked"),
        ],
        in: db
      )
      settings.listStore = id
      settings.viewPick = .new
      try settings.save(db)
    }
  }

  // The household's stores, by name.
  static func stores(_ db: Database) throws -> [Store] {
    try RecordColumns.fetchAll(.store, in: db).filter { !$0.deleted }.map(Store.init)
      .sorted(by: byName)
  }

  // The store whose view the list shows, or nil for the Main List, as when the store was deleted.
  static func listStore(_ db: Database, among stores: [Store]) throws -> Store? {
    guard let id = try PhoneSettings.fetch(db).listStore else { return nil }
    return stores.first { $0.id == id }
  }

  // An item's stores, leaving out those deleted or unknown.
  static func effectiveStores(of item: SyncRecord, among stores: [Store]) -> Set<UUID> {
    Set(item.ids(.stores)).intersection(stores.map(\.id))
  }

  // The stores to write for an item when the person picks `chosen` among the stores this phone
  // shows. Stores this phone doesn't know yet, as when another phone's store hasn't arrived, stay.
  static func storesToWrite(
    _ chosen: Set<UUID>,
    for item: SyncRecord?,
    in db: Database
  ) throws -> Set<UUID> {
    guard let item else { return chosen }
    let known = Set(try RecordColumns.fetchAll(.store, in: db).map(\.id))
    return chosen.union(item.ids(.stores).filter { !known.contains($0) })
  }

  private static func storeName(_ draft: StoreDraft) throws -> String {
    let name = SyncText.trimmed(draft.name)
    guard SyncLimits.storeName.contains(name.count) else { throw Failure.invalidName }
    guard draft.isValid else { throw Failure.invalidAddress }
    return name
  }

  private static func addressFields(_ address: StoreAddress?) -> [FieldName: FieldValue] {
    var latitude = FieldValue.null
    if let degrees = address?.latitude { latitude = .number(degrees) }
    var longitude = FieldValue.null
    if let degrees = address?.longitude { longitude = .number(degrees) }
    return [.address: .string(address?.text ?? ""), .latitude: latitude, .longitude: longitude]
  }
}
