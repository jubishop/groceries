import AppSync
import Foundation

extension RecordID {
  // An item's ID, from its name alone, which matches regardless of case and surrounding
  // whitespace across the household.
  public static func item(name: String) -> UUID {
    derived(key: "item:\(Names.normalized(name))")
  }

  // A purchase's ID, from the item bought and the member who moved it into the cart and when, so
  // two phones that clear the same cart entry record one purchase.
  public static func purchase(itemID: UUID, boughtBy member: UUID, at time: Int) -> UUID {
    derived(key: "purchase:\(itemID.uuidString):\(member.uuidString):\(time)")
  }

  // A drag's ID, from the item dragged and the store whose view it was dragged in, or nil for the
  // Main List, whose key stays `all`. So dragging an item again in a view replaces its last drag
  // there.
  public static func drag(of itemID: UUID, in store: UUID?) -> UUID {
    derived(key: "drag:\(store?.uuidString ?? "all"):\(itemID.uuidString)")
  }

  // A sighting's ID, from the store a member's phone was found in, the member, and when.
  public static func sighting(of member: UUID, in store: UUID, at time: Int) -> UUID {
    derived(key: "sighting:\(store.uuidString):\(member.uuidString):\(time)")
  }

  // An event's ID, from the session it happened in and its place there, so a push made again adds none.
  public static func event(in session: UUID, number: Int) -> UUID {
    derived(key: "event:\(session.uuidString):\(number)")
  }
}
