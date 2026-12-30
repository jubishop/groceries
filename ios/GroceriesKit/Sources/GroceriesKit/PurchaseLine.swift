import Foundation

// A line of a purchase in its item's history: what happened, such as "Added by Sam", and when.
public struct PurchaseLine: Hashable, Sendable {
  public let text: String
  public let when: String
}

extension Purchase {
  // Who added the item and who checked it off, each on a line with its day and time. The second leaves
  // out the day when both were on one. Without a recorded add, only who checked it off.
  func lines(_ times: RowTimes) -> [PurchaseLine] {
    let checkedOff = "Checked off by \(boughtBy ?? "someone")"
    guard let added else { return [PurchaseLine(text: checkedOff, when: times.text(boughtAt))] }
    return [
      PurchaseLine(text: "Added by \(added.by ?? "someone")", when: times.text(added.at)),
      PurchaseLine(text: checkedOff, when: times.text(boughtAt, beside: added.at)),
    ]
  }
}
