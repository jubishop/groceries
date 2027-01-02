import AppSync
import Foundation
import GroceriesSync

// Where the list shows an entry as the person acts on it, which the event about that holds.
struct ShownEntry {
  // The store whose view the list shows, or nil for the Main List.
  let view: UUID?
  // Its place from the top of its section, the list or the cart, and how many entries that shows.
  let place: Int
  let count: Int

  var details: EventDetails {
    ["view": view.map(JSONValue.id), "place": .integer(place), "count": .integer(count)]
  }
}

// How an item came to be added, and what the add field showed then, for the event about it.
public struct AddSource: Sendable {
  enum Method: String {
    // The person typed its whole name, picked a suggestion, filled in the details form, or asked Siri.
    case typed, suggested, details, siri
  }

  let method: Method
  // What the add field held.
  var typed: String?
  // The items it suggested, in order, and the place of the one picked.
  var suggestions: [UUID] = []
  var picked: Int?

  var details: EventDetails {
    [
      "how": .string(method.rawValue), "typed": typed.map(JSONValue.string),
      "suggestions": suggestions.isEmpty ? nil : .ids(suggestions),
      "picked": picked.map(JSONValue.integer),
    ]
  }
}

// What named the store that a move into the cart counts for.
enum StoreRule: String {
  // The store whose view the list showed.
  case view
  // On the Main List, the store the phone was in, or the last one it was in, until the time for
  // that ends.
  case inStore, lastStore
  // On the Main List before the app had found the phone, which settles it later.
  case waiting
  // Nothing: the phone was in no store, and in none before in time.
  case none
}

extension EventDetails {
  // These details and others, which replace any of the same name.
  func adding(_ others: EventDetails) -> EventDetails { merging(others) { $1 } }
}
