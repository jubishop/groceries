import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Observation

// The app's state at the top: whether a person has chosen who uses this phone yet.
@MainActor
@Observable
public final class AppModel {
  public enum Phase: Equatable {
    case loading
    // First launch: nobody has chosen which of the two members uses this phone.
    case choosing
    case chosen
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
  // How long checked rows wait before they leave the list, or nil for as long as they should.
  public let checkedWait: Duration?
  public private(set) var phase = Phase.loading
  private let artGuesser: ArtGuesser
  // Describes the build, the phone, and its settings.
  private let traits: @MainActor () -> EventDetails
  @ObservationIgnored private var hasRecordedLaunch = false
  // How long the app has been in front, since it launched or came back there, or nil while it isn't.
  @ObservationIgnored private var session: Stopwatch?
  @ObservationIgnored private var hasOpened = false
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  // `onMember` gets the opaque ID of the member who uses the phone, once chosen.
  public convenience init(
    household: Household,
    placeSearch: NearbySearch,
    images: ItemImages,
    feedback: (any FeedbackSender)?,
    checkedWait: Duration? = nil,
    onMember: @escaping @MainActor (UUID) -> Void
  ) {
    self.init(
      household: household,
      placeSearch: placeSearch,
      images: images,
      feedback: feedback,
      checkedWait: checkedWait,
      traits: PhoneTraits.current,
      onMember: onMember
    )
  }

  init(
    household: Household,
    placeSearch: NearbySearch,
    images: ItemImages,
    feedback: (any FeedbackSender)?,
    checkedWait: Duration? = nil,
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
    self.checkedWait = checkedWait
    observation = household.store.observe(
      Household.member,
      onError: { [weak self, household] error in
        self?.phase = .failed(household.screens.describe(error))
      },
      onChange: { [weak self] member in
        guard let member else {
          self?.phase = .choosing
          return
        }
        onMember(member.id)
        self?.phase = .chosen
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

// Who uses this phone, as first launch asks and Settings changes.
@MainActor
@Observable
public final class MemberChooser {
  // One of the household's two members, by the name the app has for them.
  public struct Choice: Identifiable, Hashable, Sendable {
    fileprivate let member: Member
    public let name: String

    public var id: UUID { member.id }
  }

  public let choices: [Choice]
  // Nil until someone chooses.
  public private(set) var current: Choice?
  public var failure: String?
  private let household: Household

  public init(household: Household) {
    self.household = household
    choices = Member.allCases.map { Choice(member: $0, name: household.names[$0]) }
    do {
      let member = try household.store.read(Household.member)
      current = choices.first { $0.member == member }
    } catch {
      failure = household.screens.describe(error)
    }
  }

  public func choose(_ choice: Choice) {
    guard choice != current else { return }
    do {
      try household.choose(choice.member)
      current = choice
    } catch {
      failure = household.screens.describe(error)
    }
  }
}
