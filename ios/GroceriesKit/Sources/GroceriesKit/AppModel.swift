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
  public let placeSearch: NearbySearch
  // Finds the store the phone is in.
  public let storeFinder: StoreFinder
  // What item images draw from.
  public let images: ItemImages
  // Where the Send Feedback form sends, or nil in a build that sends none.
  public let feedback: (any FeedbackSender)?
  public private(set) var phase = Phase.loading
  private let artGuesser: ArtGuesser
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  // `onMember` gets the member's opaque ID once the person has a name.
  public init(
    household: Household,
    placeSearch: NearbySearch,
    images: ItemImages,
    feedback: (any FeedbackSender)?,
    onMember: @escaping @MainActor (UUID) -> Void
  ) {
    self.household = household
    self.placeSearch = placeSearch
    storeFinder = StoreFinder(household: household, location: placeSearch.location)
    self.images = images
    artGuesser = ArtGuesser(household: household, picker: images.picker)
    self.feedback = feedback
    observation = household.observe(
      Household.member,
      onError: { [weak self] error in self?.phase = .failed(error.localizedDescription) },
      onChange: { [weak self] member in
        guard let member else {
          self?.phase = .naming
          return
        }
        onMember(member.id)
        self?.phase = .named(member.name)
      }
    )
  }

  // Follows whether the app is active, which is when it picks art for the items without any and
  // starts finding the store the phone is in.
  public func setActive(_ active: Bool) {
    artGuesser.setActive(active)
    if active { storeFinder.open() }
  }

  public func enterBackground() {
    storeFinder.close()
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
