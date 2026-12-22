import Foundation
import GRDB
import GroceriesSync
import Observation

// The household's list: its entries and cart in All or one store's view, adding items by name with
// suggestions from what the household remembers or through a details form, checking entries off,
// removing them, and Clear cart.
@MainActor
@Observable
public final class ListModel {
  public enum State: Equatable {
    case loading
    case shown(ListContents)
  }

  public enum Notice: Equatable {
    // Adding an item already on the list, unchecked, didn't add it again, and the view shows it.
    case alreadyOnList(String)
    // The item is on the list, but the store whose view the list shows leaves it out.
    case outsideView(String, store: String)
  }

  // The most suggestions the add field shows.
  static let suggestionLimit = 5

  public private(set) var state = State.loading
  // The add field's text. Editing it clears the notice.
  public var draft = "" {
    didSet {
      guard draft != oldValue else { return }
      notice = nil
      storeFinder.setTouching(false)
    }
  }
  public private(set) var notice: Notice?
  // The details form for an item being added, while it is open.
  public var details: AddItemModel?
  public var failure: String?
  private let household: Household
  private let storeFinder: StoreFinder
  @ObservationIgnored private var observation: AnyDatabaseCancellable?
  // The route each store's view follows, by the store. A view keeps the one it has during a trip,
  // whatever is tapped or synced, and learns it again as it opens with nothing in the cart, or after
  // Clear cart.
  @ObservationIgnored private var routes: [UUID: StoreRoute] = [:]

  public init(household: Household, storeFinder: StoreFinder) {
    self.household = household
    self.storeFinder = storeFinder
  }

  // Starts showing the list, once.
  public func start() {
    guard observation == nil else { return }
    observation = household.observe(
      Household.contents,
      onError: { [weak self] error in self?.failure = error.localizedDescription },
      onChange: { [weak self] contents in self?.update(contents) }
    )
  }

  // Shows new contents. A notice goes once it stops being true, as when the person marks an item the
  // view left out with the store, or removes one already on the list.
  private func update(_ contents: ListContents) {
    show(contents, opening: contents.store?.id != store?.id)
    switch notice {
    case .alreadyOnList(let name):
      let id = RecordID.item(name: name)
      if !contents.onList.contains(where: { $0.id == id }) { notice = nil }
    case .outsideView(let name, _):
      notice = outsideView(RecordID.item(name: name))
    case nil:
      break
    }
  }

  // Takes the app coming back to the screen as opening the view the list shows.
  public func reopen() {
    guard case .shown(let contents) = state else { return }
    show(contents, opening: true)
  }

  // Shows contents, with the entries on the list along the route when they are a store's view.
  private func show(_ contents: ListContents, opening: Bool) {
    var contents = contents
    if let store = contents.store?.id {
      do {
        let route: StoreRoute
        if let kept = routes[store], !(opening && contents.inCart.isEmpty) {
          route = kept
        } else {
          route = try household.read { db in try Household.route(through: store, db) }
          routes[store] = route
        }
        contents.onList = route.sorted(contents.onList)
      } catch {
        failure = error.localizedDescription
      }
    }
    state = .shown(contents)
  }

  // The store whose view the list shows, or nil for All.
  public var store: Store? {
    guard case .shown(let contents) = state else { return nil }
    return contents.store
  }

  // Shows the list in the store's view the person picked, or in All for nil, which clears a notice
  // about the last view.
  public func show(_ store: Store?) {
    notice = nil
    perform { try storeFinder.show(store?.id) }
  }

  // Follows whether the person's finger is on the list, so its view doesn't change under it.
  public func setTouching(_ touching: Bool) {
    storeFinder.setTouching(touching)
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
      finishAdding(try household.add(draft, viewing: store?.id))
    } catch {
      failure = error.localizedDescription
    }
  }

  public func add(_ suggestion: RememberedItem) {
    do {
      finishAdding(try household.add(suggestion.name, viewing: store?.id))
    } catch {
      failure = error.localizedDescription
    }
  }

  // Opens the details form for the draft, which adds the item with its details.
  public func openDetails() {
    details = AddItemModel(household: household, name: draft, viewing: store) {
      [weak self] outcome in
      self?.details = nil
      self?.finishAdding(outcome)
    }
  }

  public func setInCart(_ entry: Entry, _ inCart: Bool) {
    perform {
      if inCart {
        try storeFinder.moveToCart(entry.id)
      } else {
        try household.setInCart(entry.id, false)
      }
    }
  }

  // Takes an entry off the list or out of the cart without recording a purchase.
  public func remove(_ entry: Entry) {
    perform { try household.removeEntry(entry.id) }
  }

  // Removes the entries the cart shows, recording their purchases.
  public func clearCart() {
    guard case .shown(let contents) = state else { return }
    perform {
      try household.clearCart(contents.inCart.map(\.id))
      routes = [:]
    }
  }

  // The day an entry was added, as of now.
  public func day(of entry: Entry) -> RelativeDay {
    RelativeDay(entry.addedAt, now: household.time.now())
  }

  private func finishAdding(_ outcome: AddOutcome) {
    draft = ""
    switch outcome {
    case .added(let id): notice = outsideView(id)
    case .alreadyOnList(let name):
      notice = outsideView(RecordID.item(name: name)) ?? .alreadyOnList(name)
    }
  }

  // Says so when the store whose view the list shows leaves out an item on the list, such as one
  // just added.
  private func outsideView(_ id: UUID) -> Notice? {
    do {
      let contents = try household.read(Household.contents)
      guard let store = contents.store, !contents.onList.contains(where: { $0.id == id }),
        let item = contents.remembered.first(where: { $0.id == id }), item.placement == .onList
      else { return nil }
      return .outsideView(item.name, store: store.name)
    } catch {
      failure = error.localizedDescription
      return nil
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

// The details form for adding an item: its name, image, note, and stores. A name the household
// remembers shows its image, note, and stores, which the add changes only when the person edits
// them. Until then they follow the name, so the form always shows what the add keeps. An item the
// household doesn't remember starts with no note and the grocery bag, and in a store's view, with
// that store.
@MainActor
@Observable
public final class AddItemModel: Identifiable {
  public var name: String {
    didSet { if name != oldValue { followName() } }
  }
  public var note: String
  public let image: ItemImageModel
  // The stores that carry the item.
  public var stores: Set<UUID>
  // The household's stores, by name.
  public let allStores: [Store]
  public var failure: String?
  private let household: Household
  // The store whose view the list shows, or nil for All.
  private let viewed: Store?
  // What the add keeps unless the person edits it: the remembered item's note, stores, and image, or
  // for any other name, no note, the viewed store, and the art of an item forgotten by that name.
  private var kept: Details
  private let onAdd: @MainActor (AddOutcome) -> Void

  init(
    household: Household,
    name: String,
    viewing viewed: Store?,
    onAdd: @escaping @MainActor (AddOutcome) -> Void
  ) {
    self.household = household
    self.name = name
    self.viewed = viewed
    self.onAdd = onAdd
    var allStores: [Store] = []
    var kept = Details(note: "", stores: [])
    var failure: String?
    do {
      allStores = try household.read(Household.stores)
      kept = try Self.kept(name, viewing: viewed, in: household)
    } catch {
      failure = error.localizedDescription
    }
    self.allStores = allStores
    self.kept = kept
    note = kept.note
    image = ItemImageModel(kept.image)
    stores = kept.stores
    self.failure = failure
  }

  public var canAdd: Bool {
    SyncLimits.itemName.contains(Names.trimmed(name).count)
      && Names.trimmed(note).count <= SyncLimits.note
  }

  public func add() {
    guard canAdd else { return }
    do {
      onAdd(
        try household.add(
          name,
          note: note == kept.note ? nil : note,
          stores: stores == kept.stores ? nil : stores,
          image: image.edit,
          viewing: viewed?.id
        )
      )
    } catch {
      failure = error.localizedDescription
    }
  }

  // Reads what the add keeps for the new name, and shows it where the person hasn't edited it.
  private func followName() {
    do {
      let new = try Self.kept(name, viewing: viewed, in: household)
      if note == kept.note { note = new.note }
      if stores == kept.stores { stores = new.stores }
      image.follow(new.image)
      kept = new
    } catch {
      failure = error.localizedDescription
    }
  }

  private struct Details {
    let note: String
    let stores: Set<UUID>
    var image = ItemImage()
  }

  private static func kept(
    _ name: String,
    viewing viewed: Store?,
    in household: Household
  ) throws -> Details {
    var fresh = Details(note: "", stores: [])
    if let viewed { fresh = Details(note: "", stores: [viewed.id]) }
    guard !Names.trimmed(name).isEmpty else { return fresh }
    let id = RecordID.item(name: name)
    return try household.read { db in
      guard let item = try RecordColumns.fetch(.item, id: id, in: db) else { return fresh }
      if item.deleted {
        fresh.image = ItemImage(art: item.string(.art))
        return fresh
      }
      return Details(
        note: item.string(.note),
        stores: Household.effectiveStores(of: item, among: try Household.stores(db)),
        image: ItemImage(item, holding: try HeldPhotos.addresses(db))
      )
    }
  }
}
