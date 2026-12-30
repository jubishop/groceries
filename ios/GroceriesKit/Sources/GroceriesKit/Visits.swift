import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// A day that the household was in a store: one that the app found a member's phone there.
public struct Visit: Identifiable, Hashable, Sendable {
  // When the day started, by the phone's calendar.
  public let day: Date
  // When a phone was first found in the store that day.
  public let arrival: Date
  // The names of the members whose phones were found, in alphabetical order.
  public let members: [String]
  // What the household checked off for the visit, in the order it did.
  public let items: [VisitItem]

  public var id: Date { day }

  // Who went, such as "Alex and Sam".
  public var who: String { members.listed }

  // How many items were bought, such as "23 items".
  public var itemCount: String {
    switch items.count {
    case 0: "No items"
    case 1: "1 item"
    case let count: "\(count) items"
    }
  }
}

// An item bought on a visit, as the household has it now.
public struct VisitItem: Identifiable, Hashable, Sendable, Named {
  // The item's ID.
  public let id: UUID
  public let name: String
  public let image: ItemImage
  // The name of the member who checked it off, or nil for anyone but the two members.
  public let checkedOffBy: String?
  public let checkedOffAt: Date
  // Whether the household still remembers it, and so has details of it to open.
  public let isRemembered: Bool

  // Its name, art, and photo, given the addresses of the photos this phone holds. A forgotten item
  // keeps only its name and art.
  fileprivate init(
    _ item: SyncRecord,
    checkedOffBy: String?,
    at checkedOffAt: Date,
    holding photos: Set<String>
  ) {
    id = item.id
    name = item.string(.name)
    image = ItemImage(item, holding: item.deleted ? [] : photos)
    self.checkedOffBy = checkedOffBy
    self.checkedOffAt = checkedOffAt
    isRemembered = !item.deleted
  }
}

// Every visit to a store, newest first.
public struct VisitHistory: Equatable, Sendable {
  public let visits: [Visit]

  // How many visits there were, such as "Visited 14 times".
  public var timesVisited: String {
    switch visits.count {
    case 0: "Not visited yet"
    case 1: "Visited once"
    case let count: "Visited \(count) times"
    }
  }

  public var typicalGap: PurchaseGap? { PurchaseGap(visits.map(\.day)) }
}

extension Household {
  // How long a member can be tapping in a store before a look first finds their phone there that day,
  // in milliseconds. Looks can fail, or end as they put the phone away, so it can take a few.
  private static let findingTime = 5 * 60 * 1000

  // Records that a look found this phone in a store, unless one already did that day.
  func recordSighting(_ stay: Stay, calendar: Calendar = .current) throws {
    try edit(byPerson: false) { edit in
      let day = Date(milliseconds: stay.time)
      let known = try RecordColumns.fetchAll(
        .sighting,
        where: .storeID,
        is: stay.store,
        in: edit.db
      )
      let isRecorded = known.contains { sighting in
        guard sighting.id(.memberID) == edit.member.id, let time = sighting.integer(.foundAt) else {
          return false
        }
        return calendar.isDate(Date(milliseconds: time), inSameDayAs: day)
      }
      if isRecorded { return }
      edit.write(
        .sighting,
        RecordID.sighting(of: edit.member.id, in: stay.store, at: stay.time),
        [.storeID: .id(stay.store), .memberID: .id(edit.member.id), .foundAt: .integer(stay.time)],
        clock: edit.zero
      )
    }
  }

  // The visits to a store, or nil when it is deleted or unknown. Each day that a member's phone was
  // found there is one, whoever checked anything off.
  func visits(
    to store: UUID,
    in db: Database,
    calendar: Calendar = .current
  ) throws -> VisitHistory? {
    guard let record = try RecordColumns.fetch(.store, id: store, in: db), !record.deleted else {
      return nil
    }
    var days: [VisitDay] = []
    for (sighting, time) in Self.timed(
      try RecordColumns.fetchAll(.sighting, where: .storeID, is: store, in: db),
      by: .foundAt
    ) {
      guard let id = sighting.id(.memberID), let member = Member(id: id) else { continue }
      let day = calendar.startOfDay(for: Date(milliseconds: time))
      if days.last?.day != day { days.append(VisitDay(day: day, start: time)) }
      days[days.count - 1].see(member, at: time)
    }

    let items = try RecordColumns.fetchAll(.item, in: db)
    let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let renames = Renames(items)
    let photos = try HeldPhotos.addresses(db)
    // The first day whose visit began after the purchase at hand.
    var next = 0
    for (purchase, time) in Self.timed(
      try RecordColumns.fetchAll(.purchase, where: .boughtIn, is: store, in: db),
      by: .boughtAt
    ) {
      while next < days.count, days[next].start <= time { next += 1 }
      let boughtBy = purchase.id(.boughtBy)
      var member: Member?
      if let boughtBy { member = Member(id: boughtBy) }
      let date = Date(milliseconds: time)
      let isUnderWay = next > 0 && calendar.isDate(days[next - 1].day, inSameDayAs: date)
      let visit: Int
      if !isUnderWay, next < days.count, let member, let found = days[next].found[member],
        found - time <= Self.findingTime
      {
        // The app was still finding the phone there, whatever visit came the day before.
        visit = next
      } else if next > 0,
        Stay(store: store, time: days[next - 1].start).store(at: time, calendar: calendar) != nil
      {
        visit = next - 1
      } else if next < days.count,
        calendar.isDate(days[next].day, inSameDayAs: date)
      {
        visit = next
      } else {
        continue
      }
      guard let bought = purchase.id(.itemID),
        let item = itemsByID[renames.present(bought, boughtAt: time)]
      else { continue }
      days[visit]
        .add(VisitItem(item, checkedOffBy: names.name(boughtBy), at: date, holding: photos))
    }
    return VisitHistory(visits: days.reversed().map { $0.visit(names) })
  }

  // The records with the time each holds, from first to last. Those of one time go by ID, so every
  // phone takes them in the same order.
  private static func timed(
    _ records: [SyncRecord],
    by field: FieldName
  ) -> [(record: SyncRecord, time: Int)] {
    var timed: [(record: SyncRecord, time: Int)] = []
    for record in records {
      if let time = record.integer(field) { timed.append((record, time)) }
    }
    return timed.sorted {
      ($0.time, $0.record.id.uuidString) < ($1.time, $1.record.id.uuidString)
    }
  }
}

// One day's visit, as its sightings and purchases are read.
private struct VisitDay {
  let day: Date
  // When a phone was first found in the store that day, in milliseconds since the Unix epoch.
  let start: Int
  // When each member's phone was first found there that day.
  private(set) var found: [Member: Int] = [:]
  private var items: [VisitItem] = []

  init(day: Date, start: Int) {
    self.day = day
    self.start = start
  }

  // Adds a sighting, which come from first to last.
  mutating func see(_ member: Member, at time: Int) {
    if found[member] == nil { found[member] = time }
  }

  // Adds an item, which counts once, by whoever checked it off first.
  mutating func add(_ item: VisitItem) {
    if items.contains(where: { $0.id == item.id }) { return }
    items.append(item)
  }

  func visit(_ names: MemberNames) -> Visit {
    Visit(
      day: day,
      arrival: Date(milliseconds: start),
      members: found.keys.map { names[$0] }.sorted(using: .localizedStandard),
      items: items.sorted {
        $0.checkedOffAt == $1.checkedOffAt
          ? byName($0, $1) : $0.checkedOffAt < $1.checkedOffAt
      }
    )
  }
}
