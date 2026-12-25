import Foundation

// One trip to a store: the items picked up there, from the first to the last, each only the first
// time. Items are numbers, as `ListOrders` counts them.
struct Trip: Equatable, Sendable {
  // One move into the cart that names the store, of the items that count its purchase: none once they
  // are forgotten, and more than one when a renamed item's old name came back.
  struct Pickup: Equatable, Sendable {
    // Milliseconds since the Unix epoch.
    let time: Int
    let items: [Int]
  }

  // The longest one trip goes without a pickup, in milliseconds.
  static let longestPause = 2 * 60 * 60 * 1000

  let store: UUID
  // Those picked up at the very same time are one pickup, since they have no order between them. A
  // pickup of forgotten items is still part of the trip.
  let pickups: [Pickup]
  // When the first and last items were picked up, in milliseconds since the Unix epoch.
  let start: Int
  let end: Int

  // The trips that the pickups in one store make, from first to last.
  static func trips(to store: UUID, _ pickups: [Pickup]) -> [Trip] {
    var trips: [Trip] = []
    var steps: [Pickup] = []
    var seen: Set<Int> = []
    func finish() {
      guard let first = steps.first, let last = steps.last else { return }
      trips.append(Trip(store: store, pickups: steps, start: first.time, end: last.time))
      steps = []
      seen = []
    }
    for pickup in pickups.sorted(by: { $0.time < $1.time }) {
      if let last = steps.last, pickup.time - last.time > longestPause { finish() }
      // Sorted, so phones with the same pickups do the same sums in the same order.
      let new = Set(pickup.items).subtracting(seen).sorted()
      seen.formUnion(new)
      if let last = steps.last, last.time == pickup.time {
        steps[steps.count - 1] = Pickup(time: last.time, items: (last.items + new).sorted())
      } else {
        steps.append(Pickup(time: pickup.time, items: new))
      }
    }
    finish()
    return trips
  }

  // When the item was picked up, or nil if it wasn't.
  func time(of item: Int) -> Int? {
    pickups.first { $0.items.contains(item) }?.time
  }
}
