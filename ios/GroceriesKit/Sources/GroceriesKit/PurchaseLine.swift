import Foundation

// A line of a purchase in its item's history: what happened, such as "Added by Sam", and the day.
public struct PurchaseLine: Hashable, Sendable {
  public let text: String
  public let day: RelativeDay
}

extension Purchase {
  // Who added the item and who checked it off, each on a line with its day, or in one sentence when
  // both were on one day. Without a recorded add, only who checked it off.
  public func lines(now: Date, calendar: Calendar = .current) -> [PurchaseLine] {
    let buyer = boughtBy ?? "someone"
    let checkedOff = PurchaseLine(
      text: "Checked off by \(buyer)",
      day: RelativeDay(boughtAt, now: now, calendar: calendar)
    )
    guard let added else { return [checkedOff] }
    let adder = added.by ?? "someone"
    guard calendar.isDate(added.at, inSameDayAs: boughtAt) else {
      let day = RelativeDay(added.at, now: now, calendar: calendar)
      return [PurchaseLine(text: "Added by \(adder)", day: day), checkedOff]
    }
    let text =
      added.byBuyer
      ? "Added and checked off by \(buyer)" : "Added by \(adder), checked off by \(buyer)"
    return [PurchaseLine(text: text, day: checkedOff.day)]
  }
}
