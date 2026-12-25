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
  // Describes the build, the phone, and its settings.
  private let traits: @MainActor () -> EventDetails
  @ObservationIgnored private var hasRecordedLaunch = false
  // How long the app has been in front, since it launched or came back there, or nil while it isn't.
  @ObservationIgnored private var session: Stopwatch?
  @ObservationIgnored private var hasOpened = false
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  // `onMember` gets the member's opaque ID once the person has a name.
  public convenience init(
    household: Household,
    placeSearch: NearbySearch,
    images: ItemImages,
    feedback: (any FeedbackSender)?,
    onMember: @escaping @MainActor (UUID) -> Void
  ) {
    self.init(
      household: household,
      placeSearch: placeSearch,
      images: images,
      feedback: feedback,
      traits: PhoneTraits.current,
      onMember: onMember
    )
  }

  init(
    household: Household,
    placeSearch: NearbySearch,
    images: ItemImages,
    feedback: (any FeedbackSender)?,
    traits: @escaping @MainActor () -> EventDetails,
    onMember: @escaping @MainActor (UUID) -> Void
  ) {
    self.household = household
    self.traits = traits
    self.placeSearch = placeSearch
    storeFinder = StoreFinder(household: household, location: placeSearch.location)
    self.images = images
    artGuesser = ArtGuesser(household: household, picker: images.picker)
    self.feedback = feedback
    observation = household.observe(
      Household.member,
      onError: { [weak self, household] error in
        self?.phase = .failed(household.screens.describe(error))
      },
      onChange: { [weak self] member in
        guard let member else {
          self?.phase = .naming
          return
        }
        onMember(member.id)
        self?.phase = .named(member.name)
      }
    )
    // The system can describe the phone only once the launch is over.
    Task { [weak self] in self?.recordLaunch() }
  }

  // Follows whether the app is active, which is when it picks art for the items without any and
  // starts finding the store the phone is in.
  public func setActive(_ active: Bool) {
    if active, session == nil { beginSession() }
    artGuesser.setActive(active)
    if active { storeFinder.open() }
  }

  public func enterBackground() {
    storeFinder.close()
    guard let session else { return }
    self.session = nil
    recordSession(.leave, ["took": session.elapsed])
  }

  private func recordLaunch() {
    guard !hasRecordedLaunch else { return }
    hasRecordedLaunch = true
    recordSession(.launch, traits())
  }

  // Records the app coming to the front. Each time but the first since it launched begins a session.
  private func beginSession() {
    recordLaunch()
    if hasOpened { household.events.startSession() }
    hasOpened = true
    session = Stopwatch()
    let details: EventDetails = [
      "sinceLaunch": household.events.sinceLaunch.elapsed,
      "locationPermission": .string(storeFinder.permission.rawValue),
    ]
    recordSession(.open, details.adding(traits()))
  }

  // Records an event that tells how many entries are on the list and in the cart then.
  private func recordSession(_ kind: EventKind, _ details: EventDetails) {
    household.events.record(kind) { db in
      let counts = try Household.entryCounts(db)
      return details.adding(["onList": .integer(counts.onList), "inCart": .integer(counts.inCart)])
    }
  }
}

extension Household {
  // How many entries are on the list and in the cart, whichever view shows them.
  fileprivate static func entryCounts(_ db: Database) throws -> (onList: Int, inCart: Int) {
    let row = try Row.fetchOne(
      db,
      sql: """
        SELECT COUNT(*) FILTER (WHERE entry.checked IS NOT 1) AS onList,
          COUNT(*) FILTER (WHERE entry.checked IS 1) AS inCart
        FROM entry JOIN item ON item.id = entry.id
        WHERE entry.deleted IS NOT 1 AND item.deleted IS NOT 1
        """
    )
    return (row?["onList"] ?? 0, row?["inCart"] ?? 0)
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
      failure = household.screens.describe(error)
      return false
    }
  }
}
