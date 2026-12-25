import Foundation
import GroceriesSync

// The last time someone dragged an item in a view, All or a store's, with the order the view showed
// once they had. Items are numbers, as `ListOrders` counts them.
struct Drag: Equatable, Sendable {
  let item: Int
  let clock: SyncClock
  // The items on the list, the dragged one included.
  let order: [Int]
  // The latest drag of each member that the view had taken up by then.
  let seen: [UUID: SyncClock]

  // Whether the order shows what the drag with this clock did: it is this one, or an earlier one
  // that the view had taken up.
  func reflects(_ other: SyncClock) -> Bool {
    if other == clock { return true }
    guard other < clock, let last = seen[other.member] else { return false }
    return other <= last
  }
}
