import Foundation
import GRDB
import GroceriesSync
import Observation

// One list's screen: its entries and cart, adding items with suggestions from what the list
// remembers, checking entries off, and Clear cart.
@MainActor
@Observable
public final class ListModel {
  public enum State: Equatable {
    case loading
    case shown(ListContents)
    // The list was deleted, as by another phone.
    case deleted
  }

  public enum Notice: Equatable {
    // Adding an item already on the list, unchecked, changed nothing.
    case alreadyOnList(String)
  }

  // The most suggestions the add field shows.
  static let suggestionLimit = 5

  public let listID: UUID
  public private(set) var state = State.loading
  // The add field's text. Editing it clears the notice.
  public var draft = "" {
    didSet { if draft != oldValue { notice = nil } }
  }
  public private(set) var notice: Notice?
  public var failure: String?
  private let household: Household
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household, listID: UUID) {
    self.household = household
    self.listID = listID
  }

  // Starts showing the list, once.
  public func start() {
    guard observation == nil else { return }
    let listID = listID
    observation = household.observe(
      { db in try Household.contents(of: listID, in: db) },
      onError: { [weak self] error in self?.failure = error.localizedDescription },
      onChange: { [weak self] contents in
        guard let contents else {
          self?.state = .deleted
          return
        }
        self?.state = .shown(contents)
      }
    )
  }

  public var canAdd: Bool {
    SyncLimits.itemName.contains(Names.trimmed(draft).count)
  }

  // The remembered items that match the draft, other than those already on the list: names that
  // start with it, then names that contain it.
  public var suggestions: [RememberedItem] {
    let typed = Names.normalized(draft)
    guard !typed.isEmpty, case .shown(let contents) = state else { return [] }
    var starting: [RememberedItem] = []
    var containing: [RememberedItem] = []
    for item in contents.remembered where item.placement != .onList {
      let name = Names.normalized(item.name)
      if name.hasPrefix(typed) {
        starting.append(item)
      } else if name.contains(typed) {
        containing.append(item)
      }
    }
    return Array((starting + containing).prefix(Self.suggestionLimit))
  }

  // Adds the draft to the list.
  public func add() {
    guard canAdd else { return }
    add(named: draft)
  }

  public func add(_ suggestion: RememberedItem) {
    add(named: suggestion.name)
  }

  public func setInCart(_ entry: Entry, _ inCart: Bool) {
    perform { try household.setInCart(entry.id, inCart) }
  }

  // Removes the entries the cart shows.
  public func clearCart() {
    guard case .shown(let contents) = state else { return }
    perform { try household.clearCart(contents.inCart.map(\.id)) }
  }

  // The day an entry was added, as of now.
  public func day(of entry: Entry) -> AddedDay {
    AddedDay(entry.addedAt, now: household.time.now())
  }

  private func add(named name: String) {
    do {
      let outcome = try household.add(name, to: listID)
      draft = ""
      switch outcome {
      case .added: notice = nil
      case .alreadyOnList(let name): notice = .alreadyOnList(name)
      }
    } catch {
      failure = error.localizedDescription
    }
  }

  private func perform(_ change: () throws -> Void) {
    do {
      try change()
    } catch {
      failure = error.localizedDescription
    }
  }
}
