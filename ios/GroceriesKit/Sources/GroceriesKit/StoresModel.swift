import Foundation
import GRDB
import GroceriesSync
import Observation

// The Stores screen, which shows the household's stores by name and adds them.
@MainActor
@Observable
public final class StoresModel {
  public enum State: Equatable {
    case loading
    case shown([Store])
  }

  public private(set) var state = State.loading
  // The form for a store being added, while it is open.
  public var newStore: StoreFormModel?
  public var failure: String?
  private let household: Household
  private let placeSearch: NearbySearch
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household, placeSearch: NearbySearch) {
    self.household = household
    self.placeSearch = placeSearch
  }

  // Starts showing the stores, once.
  public func start() {
    guard observation == nil else { return }
    observation = household.observe(
      Household.stores,
      onError: { [weak self] error in self?.failure = error.localizedDescription },
      onChange: { [weak self] stores in self?.state = .shown(stores) }
    )
  }

  public func addStore() {
    newStore = StoreFormModel(household: household, placeSearch: placeSearch, storeID: nil)
  }
}

// A store's form, for a new store or one the household has: its name, its address from an Apple
// Maps search, and whether its view includes items with no store. An existing store saves only
// what the person changed, shows the household's visits to it, and can be deleted.
@MainActor
@Observable
public final class StoreFormModel: Identifiable {
  public enum State: Equatable {
    case editing
    // The store is saved or deleted, so the form closes.
    case done
    // The store was deleted, as by another phone.
    case missing
  }

  public var name: String
  public var address: StoreAddress?
  public var includesItemsWithoutStores: Bool
  public private(set) var state: State
  // The address search, while its screen is open.
  public var addressSearch: PlaceSearchModel?
  public var failure: String?
  // The household's visits, once read. A new store has none.
  public private(set) var visits: VisitHistory?
  // The store's ID, or nil for a new store.
  public let storeID: UUID?
  private let household: Household
  private let placeSearch: NearbySearch
  private let original: StoreDraft
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household, placeSearch: NearbySearch, storeID: UUID?) {
    self.household = household
    self.placeSearch = placeSearch
    self.storeID = storeID
    var original = StoreDraft.new
    var state = State.editing
    var failure: String?
    if let storeID {
      do {
        let store = try household.read { db in
          try Household.stores(db).first { $0.id == storeID }
        }
        if let store { original = store.draft } else { state = .missing }
      } catch {
        state = .missing
        failure = error.localizedDescription
      }
    }
    self.original = original
    name = original.name
    address = original.address
    includesItemsWithoutStores = original.includesItemsWithoutStores
    self.state = state
    self.failure = failure
  }

  // Starts showing an existing store's visits, once.
  public func start() {
    guard observation == nil, let storeID else { return }
    observation = household.observe(
      { db in try Household.visits(to: storeID, in: db) },
      onError: { [weak self] error in self?.failure = error.localizedDescription },
      onChange: { [weak self] visits in self?.visits = visits }
    )
  }

  // A visit's day, as of now.
  public func day(of visit: Visit) -> RelativeDay {
    RelativeDay(visit.day, now: household.time.now())
  }

  public var isNew: Bool { storeID == nil }

  // The store's name as the household has it, whatever the form's name field holds.
  public var savedName: String { original.name }

  private var draft: StoreDraft {
    StoreDraft(
      name: name,
      address: address,
      includesItemsWithoutStores: includesItemsWithoutStores
    )
  }

  // Whether the form holds a valid store, and for an existing one, a change.
  public var canSave: Bool {
    guard state == .editing, draft.isValid else { return false }
    return isNew || Names.trimmed(name) != original.name || address != original.address
      || includesItemsWithoutStores != original.includesItemsWithoutStores
  }

  public func save() {
    guard canSave else { return }
    do {
      if let storeID {
        try household.editStore(storeID, from: original, to: draft)
      } else {
        try household.addStore(draft)
      }
      state = .done
    } catch Household.Failure.storeMissing {
      state = .missing
    } catch {
      failure = error.localizedDescription
    }
  }

  public func delete() {
    guard let storeID else { return }
    do {
      try household.deleteStore(storeID)
      state = .done
    } catch Household.Failure.storeMissing {
      state = .missing
    } catch {
      failure = error.localizedDescription
    }
  }

  // Opens the address search, which looks for the store's name at once when it has one.
  public func chooseAddress() {
    let stores: [Coordinate]
    do {
      stores = try household.read(Household.stores).compactMap(\.address?.coordinate)
    } catch {
      failure = error.localizedDescription
      return
    }
    let search = PlaceSearchModel(
      search: placeSearch,
      stores: stores,
      query: Names.trimmed(name)
    ) { [weak self] place in
      self?.choose(place)
    }
    addressSearch = search
    search.search()
  }

  public func removeAddress() {
    address = nil
  }

  // Takes a found place's address, and its name for a store that has none yet.
  private func choose(_ place: Place) {
    address = place.address
    if Names.trimmed(name).isEmpty {
      name = String(Names.trimmed(place.name).prefix(SyncLimits.storeName.upperBound))
    }
    addressSearch = nil
  }
}

// A search for a store's address, which lists the places Apple Maps finds for what the person
// types, the nearest first, to choose one. Each search is its own screen, so it is equal only to
// itself.
@MainActor
@Observable
public final class PlaceSearchModel: Identifiable, Hashable {
  public enum State: Equatable {
    case idle
    case searching
    // What the search has found, and whether it may still find more.
    case found([FoundPlace], searching: Bool)
  }

  public var query: String
  public private(set) var state = State.idle
  public var failure: String?
  private let placeSearch: NearbySearch
  // Where the household's stores are.
  private let stores: [Coordinate]
  private let onChoose: @MainActor (Place) -> Void
  // The search under way, which a new search replaces.
  @ObservationIgnored private(set) var task: Task<Void, Never>?

  init(
    search: NearbySearch,
    stores: [Coordinate],
    query: String,
    onChoose: @escaping @MainActor (Place) -> Void
  ) {
    placeSearch = search
    self.stores = stores
    self.query = query
    self.onChoose = onChoose
  }

  deinit {
    task?.cancel()
  }

  public var canSearch: Bool { !Names.trimmed(query).isEmpty }

  // Searches for the query, replacing any search under way.
  public func search() {
    guard canSearch else { return }
    task?.cancel()
    state = .searching
    task = Task { [weak self, placeSearch, stores, query = Names.trimmed(query)] in
      await placeSearch.search(for: query, stores: stores) { self?.show($0) }
    }
  }

  private func show(_ progress: NearbySearch.Progress) {
    if !progress.places.isEmpty {
      state = .found(progress.places, searching: !progress.isComplete)
    } else if !progress.isComplete {
      state = .searching
    } else if let error = progress.failure {
      state = .idle
      failure = "Apple Maps couldn't search: \(error.localizedDescription)"
    } else {
      state = .found([], searching: false)
    }
  }

  public func choose(_ place: Place) {
    task?.cancel()
    onChoose(place)
  }

  nonisolated public static func == (lhs: PlaceSearchModel, rhs: PlaceSearchModel) -> Bool {
    lhs === rhs
  }

  nonisolated public func hash(into hasher: inout Hasher) {
    hasher.combine(ObjectIdentifier(self))
  }
}
