import AppSync
import Foundation

// What Groceries syncs. Everyone in the household sees everything, so one feed carries every record.
public let groceries = SyncDefinition(
  name: "Groceries",
  members: Member.allCases.map(\.id),
  types: [.store, .item, .entry, .purchase, .drag, .sighting, .event]
)

extension RecordType {
  public static let store = RecordType(
    "store",
    [
      .name: .mutable(.name(SyncLimits.storeName)),
      .address: .mutable(.text(SyncLimits.address)),
      .latitude: .mutable(.optional(.number(-90...90))),
      .longitude: .mutable(.optional(.number(-180...180))),
      .includesItemsWithoutStores: .mutable(.bool),
      .deleted: .mutable(.bool),
    ]
  )

  // Its ID derives from its name, both as pushed and once merged.
  public static let item = RecordType(
    "item",
    [
      .name: .mutable(.name(SyncLimits.itemName)),
      .stores: .mutable(.idSet),
      .note: .mutable(.text(SyncLimits.note)),
      // The server takes any key, since a newer build's clip art may hold drawings it doesn't know.
      .art: .mutable(.text(SyncLimits.art)),
      .photo: .mutable(.optional(.photo)),
      .renamedTo: .mutable(.idsByClock),
      .deleted: .mutable(.bool),
    ]
  ) { record throws(RejectionReason) in
    for copy in [record.merged, record.pushed] {
      guard let name = copy.fields[.name]?.value else {
        if copy == record.merged { throw .idNotDerived }
        continue
      }
      guard case .string(let name) = name, RecordID.item(name: name) == copy.id else {
        throw .idNotDerived
      }
    }
  }

  public static let entry = RecordType(
    "entry",
    [
      .checked: .mutable(.bool),
      .addedBy: .mutable(.id),
      .addedAt: .mutable(.integer),
      .cartedBy: .mutable(.id),
      .cartedAt: .mutable(.integer),
      .cartedIn: .mutable(.optional(.id)),
      .deleted: .mutable(.bool),
    ]
  )

  public static let purchase = RecordType(
    "purchase",
    [
      .itemID: .immutable(.id),
      .boughtBy: .immutable(.id),
      .boughtAt: .immutable(.integer),
      // Absent when no store is known, so a copy of the purchase that names one adds it.
      .boughtIn: .immutable(.id),
      // Copied from the entry with its clocks, since two phones that clear one entry can hold
      // different adds of it, of which the later wins.
      .addedBy: .mutable(.id),
      .addedAt: .mutable(.integer),
    ]
  ) { record throws(RejectionReason) in
    guard let item = record.merged.id(.itemID), let member = record.merged.id(.boughtBy),
      let time = record.merged.integer(.boughtAt),
      RecordID.purchase(itemID: item, boughtBy: member, at: time) == record.merged.id
    else { throw .idNotDerived }
  }

  public static let drag = RecordType(
    "drag",
    [
      .itemID: .immutable(.id),
      // Null for the Main List.
      .draggedIn: .immutable(.optional(.id)),
      .order: .mutable(.idList),
      .seen: .mutable(.clocks),
    ]
  ) { record throws(RejectionReason) in
    guard record.merged.fields[.draggedIn] != nil, let item = record.merged.id(.itemID),
      RecordID.drag(of: item, in: record.merged.id(.draggedIn)) == record.merged.id
    else { throw .idNotDerived }
  }

  public static let sighting = RecordType(
    "sighting",
    [
      .storeID: .immutable(.id),
      .memberID: .immutable(.id),
      .foundAt: .immutable(.integer),
    ]
  ) { record throws(RejectionReason) in
    guard let store = record.merged.id(.storeID), let member = record.merged.id(.memberID),
      let time = record.merged.integer(.foundAt),
      RecordID.sighting(of: member, in: store, at: time) == record.merged.id
    else { throw .idNotDerived }
  }

  // Something that happened in the app, which phones send and the server keeps apart from the rest.
  // It needs every field but its location.
  public static let event = RecordType(
    "event",
    [
      .session: .immutable(.id),
      // Its place in the session.
      .number: .immutable(.integer),
      .memberID: .immutable(.id),
      .happenedAt: .immutable(.integer),
      // The server takes any kind, with any payload, so a new kind needs no server change.
      .kind: .immutable(.text(SyncLimits.eventKind)),
      .payload: .immutable(.object),
      // Where the phone last was, absent before the app has found it.
      .location: .immutable(.object, absent: .null),
    ],
    isApart: true
  ) { record throws(RejectionReason) in
    guard let session = record.merged.id(.session), let number = record.merged.integer(.number),
      RecordID.event(in: session, number: number) == record.merged.id
    else { throw .idNotDerived }
    for name in [FieldName.memberID, .happenedAt, .kind, .payload]
    where record.merged.fields[name] == nil {
      throw .invalidValue
    }
  }
}

extension FieldName {
  public static let address: FieldName = "address"
  public static let latitude: FieldName = "latitude"
  public static let longitude: FieldName = "longitude"
  public static let includesItemsWithoutStores: FieldName = "includesItemsWithoutStores"
  public static let name: FieldName = "name"
  public static let stores: FieldName = "stores"
  public static let note: FieldName = "note"
  public static let art: FieldName = "art"
  public static let photo: FieldName = "photo"
  public static let renamedTo: FieldName = "renamedTo"
  public static let checked: FieldName = "checked"
  public static let addedBy: FieldName = "addedBy"
  public static let addedAt: FieldName = "addedAt"
  public static let cartedBy: FieldName = "cartedBy"
  public static let cartedAt: FieldName = "cartedAt"
  public static let cartedIn: FieldName = "cartedIn"
  public static let itemID: FieldName = "itemID"
  public static let boughtBy: FieldName = "boughtBy"
  public static let boughtAt: FieldName = "boughtAt"
  public static let boughtIn: FieldName = "boughtIn"
  public static let draggedIn: FieldName = "draggedIn"
  public static let order: FieldName = "order"
  public static let seen: FieldName = "seen"
  public static let storeID: FieldName = "storeID"
  public static let memberID: FieldName = "memberID"
  public static let foundAt: FieldName = "foundAt"
  public static let session: FieldName = "session"
  public static let number: FieldName = "number"
  public static let happenedAt: FieldName = "happenedAt"
  public static let kind: FieldName = "kind"
  public static let location: FieldName = "location"
  public static let payload: FieldName = "payload"
}
