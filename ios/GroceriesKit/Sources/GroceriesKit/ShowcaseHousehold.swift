import AppSync
import Foundation
import GroceriesSync

// A made-up household for the app's screenshots, with something in everything they show: three stores,
// a quarter of a year of trips to them, which teach each its route and give every item a history, and a
// list for this week that both members have added to.
struct ShowcaseHousehold {
  private enum Shop: UInt8 {
    case valley = 1
    case corner
    case bakery

    var id: UUID {
      UUID(uuid: (0x5C, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, rawValue))
    }
  }

  private struct Item {
    let name: String
    let art: String
    var note = ""
    // The stores it is marked with. One with none shows in Valley Grocers, which includes those.
    let shops: [Shop]
    // Bought on every trip of this many to the first of its stores, counting back from the last one.
    let every: Int
    var skipping = 0
  }

  private struct Trip {
    let shop: Shop
    let days: Int
    let hour: Int
    let members: [Member]
  }

  // The time that the household is recent at, whose calendar and days are the phone's.
  private let now: Date
  private let calendar: Calendar
  private let photo: Data?

  static func records(at now: Date, photo: Data?, calendar: Calendar = .current) -> [SyncRecord] {
    ShowcaseHousehold(now: now, calendar: calendar, photo: photo).records
  }

  private var records: [SyncRecord] { stores + remembered + entries + trips.flatMap(records) }

  // Each store's in the order that the household picks them up there.
  private static let items = [
    Item(name: "Bananas", art: "bananas", shops: [.valley], every: 1),
    Item(
      name: "Avocados",
      art: "avocados",
      note: "Two ripe, two firm",
      shops: [.valley],
      every: 2,
      skipping: 1
    ),
    Item(name: "Cherry tomatoes", art: "cherry-tomatoes", shops: [.valley], every: 2),
    Item(name: "Spinach", art: "spinach", shops: [.valley], every: 2, skipping: 1),
    Item(name: "Strawberries", art: "strawberries", shops: [.valley], every: 3),
    Item(name: "Lemons", art: "lemons", shops: [.valley], every: 4),
    Item(name: "Garlic", art: "garlic", shops: [.valley], every: 4, skipping: 2),
    Item(
      name: coffee,
      art: "coffee",
      note: "The dark roast, whole beans",
      shops: [.valley],
      every: 2,
      skipping: 1
    ),
    Item(name: "Granola", art: "granola", shops: [.valley], every: 3),
    Item(name: "Chicken breast", art: "chicken-breast", shops: [.valley], every: 2, skipping: 1),
    Item(name: "Salmon", art: "salmon", shops: [.valley], every: 3, skipping: 1),
    Item(
      name: "Greek yogurt",
      art: "greek-yogurt",
      note: "Plain, the big tub",
      shops: [.valley],
      every: 1
    ),
    Item(name: "Milk", art: "milk", shops: [.valley, .corner], every: 1),
    Item(name: "Eggs", art: "eggs", shops: [.valley], every: 2, skipping: 1),
    Item(name: "Cheddar", art: "cheese", shops: [.valley], every: 2),
    Item(name: "Butter", art: "butter", shops: [.valley], every: 4, skipping: 1),
    Item(name: "Tortillas", art: "tortillas", shops: [.valley], every: 3, skipping: 1),
    Item(name: "Chickpeas", art: "chickpeas", shops: [.valley], every: 5, skipping: 2),
    Item(
      name: "Pasta",
      art: "pasta",
      note: "Rigatoni or penne",
      shops: [.valley],
      every: 3,
      skipping: 2
    ),
    Item(name: "Olive oil", art: "olive-oil", shops: [.valley], every: 6, skipping: 3),
    Item(name: "Frozen berries", art: "frozen-berries", shops: [.valley], every: 4, skipping: 3),
    Item(name: "Ice cream", art: "ice-cream", shops: [.valley], every: 5, skipping: 1),
    Item(name: "Dish soap", art: "dish-soap", shops: [], every: 6, skipping: 5),
    Item(name: "Paper towels", art: "paper-towels", shops: [], every: 5, skipping: 2),
    Item(name: "Chocolate", art: "chocolate", shops: [.corner], every: 2),
    Item(name: "Cat food", art: "cat-food", shops: [.corner], every: 1),
    Item(name: "Toothpaste", art: "toothpaste", shops: [.corner], every: 3, skipping: 1),
    Item(name: "Batteries", art: "batteries", shops: [.corner], every: 4, skipping: 2),
    Item(name: "Sourdough", art: "bread", note: "Sliced", shops: [.bakery], every: 1),
    Item(name: "Croissants", art: "croissants", shops: [.bakery], every: 2),
    Item(name: "Bagels", art: "bagels", shops: [.bakery], every: 2, skipping: 1),
  ]

  // The one with a photo.
  private static let coffee = "Coffee"

  // This week's list: who added each item, how many days ago, and at what hour.
  private static let list: [(name: String, member: Member, days: Int, hour: Int)] = [
    ("Milk", .second, 2, 8), ("Eggs", .second, 2, 8), ("Sourdough", .owner, 2, 19),
    ("Bananas", .second, 1, 7), ("Coffee", .owner, 1, 7), ("Chicken breast", .second, 1, 17),
    ("Spinach", .second, 1, 17), ("Pasta", .owner, 1, 18), ("Cat food", .second, 1, 20),
    ("Greek yogurt", .owner, 0, 7), ("Avocados", .owner, 0, 7), ("Frozen berries", .second, 0, 8),
    ("Dish soap", .owner, 0, 8), ("Toothpaste", .second, 1, 20), ("Batteries", .owner, 0, 8),
  ]

  // Valley Grocers each week, and the others every other week, from the last trip back.
  private var trips: [Trip] {
    let both = Member.allCases
    let valley = (1...13)
      .map { week in
        Trip(shop: .valley, days: 7 * week, hour: 10, members: week % 4 == 3 ? [.second] : both)
      }
    let corner = (0..<6)
      .map { trip in
        Trip(shop: .corner, days: 3 + 14 * trip, hour: 17, members: trip == 2 ? both : [.second])
      }
    let bakery = (0..<6)
      .map { trip in
        Trip(shop: .bakery, days: 6 + 14 * trip, hour: 9, members: trip % 3 == 1 ? [.owner] : both)
      }
    return valley + corner + bakery
  }

  // Both made-up places that address searches find, and one more.
  private var stores: [SyncRecord] {
    let bakery = Place(
      name: "Hilltop Bakery",
      address: StoreAddress(text: "5 Hilltop Lane, Springfield", latitude: 40.02, longitude: -100)
    )
    return zip([Shop.corner, .valley, .bakery], SamplePlaceSearch.places + [bakery])
      .map { shop, place in
        record(
          .store,
          shop.id,
          [
            .name: .string(place.name), .address: .string(place.address.text),
            .latitude: place.address.latitude.map(FieldValue.number) ?? .null,
            .longitude: place.address.longitude.map(FieldValue.number) ?? .null,
            .includesItemsWithoutStores: .bool(shop == .valley), .deleted: .bool(false),
          ]
        )
      }
  }

  private var remembered: [SyncRecord] {
    Self.items.map { item in
      var fields: [FieldName: FieldValue] = [
        .name: .string(item.name), .note: .string(item.note), .art: .string(item.art),
        .stores: .idSet(item.shops.map(\.id)), .deleted: .bool(false),
      ]
      if item.name == Self.coffee, let photo { fields[.photo] = .string(PhotoAddress.of(photo)) }
      return record(.item, RecordID.item(name: item.name), fields)
    }
  }

  private var entries: [SyncRecord] {
    Self.list.enumerated()
      .map { index, entry in
        record(
          .entry,
          RecordID.item(name: entry.name),
          [
            .checked: .bool(false), .addedBy: .id(entry.member.id),
            .addedAt: .integer(time(daysAgo: entry.days, hour: entry.hour, minute: index)),
            .deleted: .bool(false),
          ]
        )
      }
  }

  // Whose phones were found in the store, and what they bought there: an item every 40 seconds.
  private func records(of trip: Trip) -> [SyncRecord] {
    let sightings = trip.members.enumerated()
      .map { index, member in
        let foundAt = time(daysAgo: trip.days, hour: trip.hour, minute: 2 + index)
        return record(
          .sighting,
          RecordID.sighting(of: member.id, in: trip.shop.id, at: foundAt),
          [.storeID: .id(trip.shop.id), .memberID: .id(member.id), .foundAt: .integer(foundAt)]
        )
      }
    let number = trips.filter { $0.shop == trip.shop && $0.days < trip.days }.count
    let bought = Self.items.filter { item in
      (item.shops.first ?? .valley) == trip.shop && number % item.every == item.skipping
    }
    let purchases = bought.enumerated()
      .map { index, item in
        let buyer = trip.members[(index / 3 + number) % trip.members.count]
        let boughtAt =
          time(daysAgo: trip.days, hour: trip.hour, minute: 6) + index * 40_000
        // Added up to three days before, by either member.
        let daysBefore = (index + number) % 4
        let adder = Member.allCases[(index + number / 2) % 2]
        let addedAt = time(
          daysAgo: trip.days + daysBefore,
          hour: daysBefore == 0 ? trip.hour - 1 : 18,
          minute: index
        )
        let id = RecordID.item(name: item.name)
        return record(
          .purchase,
          RecordID.purchase(itemID: id, boughtBy: buyer.id, at: boughtAt),
          [
            .itemID: .id(id), .boughtBy: .id(buyer.id), .boughtAt: .integer(boughtAt),
            .boughtIn: .id(trip.shop.id), .addedBy: .id(adder.id), .addedAt: .integer(addedAt),
          ]
        )
      }
    return sightings + purchases
  }

  // A time on the day this many before today, by the phone's calendar.
  private func time(daysAgo days: Int, hour: Int, minute: Int) -> Int {
    let today = calendar.startOfDay(for: now)
    guard let day = calendar.date(byAdding: .day, value: -days, to: today),
      let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    else { fatalError("The calendar has no such day") }
    return time.milliseconds
  }

  // As if the other member's phone had written it all an hour ago.
  private func record(
    _ type: RecordType,
    _ id: UUID,
    _ values: [FieldName: FieldValue]
  ) -> SyncRecord {
    let clock = SyncClock(
      time: now.milliseconds - 3_600_000,
      counter: 0,
      phone: UUID(uuid: (0x5C, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 0))
    )
    return SyncRecord(type: type, id: id, fields: values.mapValues { SyncField($0, clock: clock) })
  }
}
