import AppSyncPhone
import Foundation
import GRDB
import Observation

// An opened visit to a store: what the household bought, and who checked each item off.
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

  // The visit's day, as of now.
  public var title: String { RelativeDay(day, now: household.time.now()).text }
}
