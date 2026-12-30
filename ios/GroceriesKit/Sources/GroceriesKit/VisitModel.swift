import AppSyncPhone
import Foundation
import GRDB
import Observation

// An opened visit to a store: what the household bought, who checked each item off, and when.
@MainActor
@Observable
public final class VisitModel {
  public enum State: Equatable {
    case loading
    case shown(Visit)
    // The store was deleted, as by another phone, which ended its history.
    case missing
  }

  public private(set) var state = State.loading
  public var failure: String?
  private let household: Household
  private let storeID: UUID
  // When the visit's day started.
  private let day: Date
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household, storeID: UUID, day: Date) {
    self.household = household
    self.storeID = storeID
    self.day = day
  }

  // Starts showing the visit, once.
  public func start() {
    guard observation == nil else { return }
    observation = household.store.observe(
      { [household, storeID, day] db in
        try household.visits(to: storeID, in: db)?.visits.first { $0.day == day }
      },
      onError: { [weak self, household] error in
        self?.failure = household.screens.describe(error)
      },
      onChange: { [weak self] visit in
        if let visit { self?.state = .shown(visit) } else { self?.state = .missing }
      }
    )
  }

  // The visit's day, as of now, and the time of its arrival, or the day alone while no visit shows.
  public var title: String {
    guard case .shown(let visit) = state else {
      return RelativeDay(day, now: household.time.now()).text()
    }
    return household.rowTimes.text(visit.arrival)
  }

  // The time an item was checked off, with its day only when that isn't the visit's.
  public func when(_ item: VisitItem, in visit: Visit) -> String {
    household.rowTimes.text(item.checkedOffAt, beside: visit.arrival)
  }
}
