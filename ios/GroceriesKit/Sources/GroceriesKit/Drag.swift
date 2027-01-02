import AppSync
import Foundation
import GroceriesSync

// The last time someone dragged an item in a view, the Main List or a store's, with the order the
// view showed once they had. Items are numbers, as `ListOrders` counts them.
struct Drag: Comparable, Sendable {
  let item: Int
  let clock: SyncClock
  // The items on the list, the dragged one included.
  let order: [Int]
  // The latest drag of each phone that the view had taken up by then.
  let seen: [UUID: SyncClock]

  // Whether the order shows what the drag with this clock did: it is this one, or an earlier one
  // that the view had taken up.
  func reflects(_ other: SyncClock) -> Bool {
    if other == clock { return true }
    guard other < clock, let last = seen[other.phone] else { return false }
    return other <= last
  }

  // By when they were made. One made before a rename counts for two items once the old name comes back,
  // so those go by the item, for every phone to take them in the same order.
  static func < (lhs: Drag, rhs: Drag) -> Bool {
    (lhs.clock, lhs.item) < (rhs.clock, rhs.item)
  }
}
