import Foundation
import GRDB
import GroceriesSync
import Observation

// The app's state at the top: whether the person has entered a name on this phone yet.
@MainActor
@Observable
public final class AppModel {
  public enum Phase: Equatable {
    case loading
    // First launch: no name has been entered on this phone.
    case naming
    case named(String)
    case failed(String)
  }

  public let household: Household
  // Where store forms search for addresses.
  public let placeSearch: any PlaceSearch
  public private(set) var phase = Phase.loading
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household, placeSearch: any PlaceSearch) {
    self.household = household
    self.placeSearch = placeSearch
    observation = household.observe(
      Household.memberName,
      onError: { [weak self] error in self?.phase = .failed(error.localizedDescription) },
      onChange: { [weak self] name in
        guard let name else {
          self?.phase = .naming
          return
        }
        self?.phase = .named(name)
      }
    )
  }
}

// A draft of the member's name, as first launch asks for it and Settings changes it.
@MainActor
@Observable
public final class NameModel {
  public var draft: String
  public var failure: String?
  private let household: Household
  private var saved: String

  public init(household: Household, current: String = "") {
    self.household = household
    draft = current
    saved = current
  }

  // Whether the draft is a name, and a change.
  public var canSave: Bool {
    let name = Names.trimmed(draft)
    return SyncLimits.memberName.contains(name.count) && name != saved
  }

  // Saves the draft, and returns whether it did.
  @discardableResult
  public func save() -> Bool {
    guard canSave else { return false }
    do {
      try household.setName(draft)
      saved = Names.trimmed(draft)
      draft = saved
      return true
    } catch {
      failure = error.localizedDescription
      return false
    }
  }
}
