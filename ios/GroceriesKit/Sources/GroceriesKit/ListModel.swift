import Foundation
import GRDB
import GroceriesSync
import Observation

// The household's list: its entries and cart, adding items by name with suggestions from what the
// household remembers or through a details form, checking entries off, and Clear cart.
@MainActor
@Observable
public final class ListModel {
  public enum State: Equatable {
    case loading
    case shown(ListContents)
  }

  public enum Notice: Equatable {
    // Adding an item already on the list, unchecked, didn't add it again.
    case alreadyOnList(String)
  }

  // The most suggestions the add field shows.
  static let suggestionLimit = 5

  public private(set) var state = State.loading
  // The add field's text. Editing it clears the notice.
  public var draft = "" {
    didSet { if draft != oldValue { notice = nil } }
  }
  public private(set) var notice: Notice?
  // The details form for an item being added, while it is open.
  public var details: AddItemModel?
  public var failure: String?
  private let household: Household
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household) {
    self.household = household
  }

  // Starts showing the list, once.
  public func start() {
    guard observation == nil else { return }
    observation = household.observe(
      Household.contents,
      onError: { [weak self] error in self?.failure = error.localizedDescription },
      onChange: { [weak self] contents in self?.state = .shown(contents) }
    )
  }

  public var canAdd: Bool {
    SyncLimits.itemName.contains(Names.trimmed(draft).count)
  }

  // The remembered items whose names contain the draft, other than those already on the list, the
  // most often bought first, then by name.
  public var suggestions: [RememberedItem] {
    let typed = Names.normalized(draft)
    guard !typed.isEmpty, case .shown(let contents) = state else { return [] }
    let matches = contents.remembered.filter { item in
      item.placement != .onList && Names.normalized(item.name).contains(typed)
    }
    let ranked = matches.sorted { lhs, rhs in
      if lhs.timesBought != rhs.timesBought { return lhs.timesBought > rhs.timesBought }
      return byName(lhs, rhs)
    }
    return Array(ranked.prefix(Self.suggestionLimit))
  }

  // Adds the draft to the list.
  public func add() {
    guard canAdd else { return }
    do {
      finishAdding(try household.add(draft))
    } catch {
      failure = error.localizedDescription
    }
  }

  public func add(_ suggestion: RememberedItem) {
    do {
      finishAdding(try household.add(suggestion.name))
    } catch {
      failure = error.localizedDescription
    }
  }

  // Opens the details form for the draft, which adds the item with its details.
  public func openDetails() {
    details = AddItemModel(household: household, name: draft) { [weak self] outcome in
      self?.details = nil
      self?.finishAdding(outcome)
    }
  }

  public func setInCart(_ entry: Entry, _ inCart: Bool) {
    perform { try household.setInCart(entry.id, inCart) }
  }

  // Removes the entries the cart shows, recording their purchases.
  public func clearCart() {
    guard case .shown(let contents) = state else { return }
    perform { try household.clearCart(contents.inCart.map(\.id)) }
  }

  // The day an entry was added, as of now.
  public func day(of entry: Entry) -> RelativeDay {
    RelativeDay(entry.addedAt, now: household.time.now())
  }

  private func finishAdding(_ outcome: AddOutcome) {
    draft = ""
    switch outcome {
    case .added: notice = nil
    case .alreadyOnList(let name): notice = .alreadyOnList(name)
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

// The details form for adding an item: its name and note. A name the household remembers shows
// its note, which the add changes only when the person edits it. Until then the note follows the
// name, so the form always shows the note the add keeps.
@MainActor
@Observable
public final class AddItemModel: Identifiable {
  public var name: String {
    didSet { if name != oldValue { followName() } }
  }
  public var note: String
  public var failure: String?
  private let household: Household
  // The note of the item the name names, or "" when the household doesn't remember it.
  private var rememberedNote: String
  private let onAdd: @MainActor (AddOutcome) -> Void

  init(household: Household, name: String, onAdd: @escaping @MainActor (AddOutcome) -> Void) {
    self.household = household
    self.name = name
    self.onAdd = onAdd
    var rememberedNote = ""
    var failure: String?
    do {
      rememberedNote = try Self.rememberedNote(of: name, in: household)
    } catch {
      failure = error.localizedDescription
    }
    self.rememberedNote = rememberedNote
    note = rememberedNote
    self.failure = failure
  }

  public var canAdd: Bool {
    SyncLimits.itemName.contains(Names.trimmed(name).count)
      && Names.trimmed(note).count <= SyncLimits.note
  }

  public func add() {
    guard canAdd else { return }
    do {
      onAdd(try household.add(name, note: note == rememberedNote ? nil : note))
    } catch {
      failure = error.localizedDescription
    }
  }

  // Reads the new name's remembered note, and shows it while the person hasn't edited the note.
  private func followName() {
    do {
      let remembered = try Self.rememberedNote(of: name, in: household)
      if note == rememberedNote { note = remembered }
      rememberedNote = remembered
    } catch {
      failure = error.localizedDescription
    }
  }

  private static func rememberedNote(of name: String, in household: Household) throws -> String {
    guard !Names.trimmed(name).isEmpty else { return "" }
    let id = RecordID.item(name: name)
    return try household.read { db in
      guard let item = try RecordColumns.fetch(.item, id: id, in: db), !item.deleted else {
        return ""
      }
      return item.string(.note)
    }
  }
}
