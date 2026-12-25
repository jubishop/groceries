import Foundation

// The typical time between an item's purchases, or the visits to a store: the median gap between one
// and the next, in whole days under two weeks, then in weeks under about two months, then in months.
public enum PurchaseGap: Hashable, Sendable {
  case days(Int)
  case weeks(Int)
  case months(Int)

  // The gap between these times, or nil for fewer than two.
  public init?(_ times: [Date]) {
    let sorted = times.sorted()
    let gaps = zip(sorted, sorted.dropFirst()).map { $1.timeIntervalSince($0) }.sorted()
    guard !gaps.isEmpty else { return nil }
    let middle = gaps.count / 2
    let median =
      gaps.count.isMultiple(of: 2) ? (gaps[middle - 1] + gaps[middle]) / 2 : gaps[middle]
    let days = max(1, Int((median / 86_400).rounded()))
    if days < 14 {
      self = .days(days)
    } else if days < 60 {
      self = .weeks(Int((Double(days) / 7).rounded()))
    } else {
      self = .months(Int((Double(days) / 30).rounded()))
    }
  }

  public var text: String {
    switch self {
    case .days(1): "About every day"
    case .days(let days): "About every \(days) days"
    case .weeks(let weeks): "About every \(weeks) weeks"
    case .months(let months): "About every \(months) months"
    }
  }
}
