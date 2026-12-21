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
  private let placeSearch: any PlaceSearch
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household, placeSearch: any PlaceSearch) {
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
// what the person changed, and can be deleted.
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
  private let household: Household
  private let placeSearch: any PlaceSearch
  // The store's ID, or nil for a new store.
  private let storeID: UUID?
  private let original: StoreDraft

  public init(household: Household, placeSearch: any PlaceSearch, storeID: UUID?) {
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
    let search = PlaceSearchModel(search: placeSearch, query: Names.trimmed(name)) {
      [weak self] place in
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
// types, to choose one. Each search is its own screen, so it is equal only to itself.
@MainActor
@Observable
public final class PlaceSearchModel: Identifiable, Hashable {
  public enum State: Equatable {
    case idle
    case searching
    case found([Place])
  }

  public var query: String
  public private(set) var state = State.idle
  public var failure: String?
  private let placeSearch: any PlaceSearch
  private let onChoose: @MainActor (Place) -> Void
  // The search under way, which a new search replaces.
  @ObservationIgnored private(set) var task: Task<Void, Never>?

  init(search: any PlaceSearch, query: String, onChoose: @escaping @MainActor (Place) -> Void) {
    placeSearch = search
    self.query = query
    self.onChoose = onChoose
  }

  public var canSearch: Bool { !Names.trimmed(query).isEmpty }

  // Searches for the query, replacing any search under way.
  public func search() {
    guard canSearch else { return }
    task?.cancel()
    let query = Names.trimmed(query)
    let placeSearch = placeSearch
    state = .searching
    task = Task { [weak self] in
      let result: Result<[Place], any Error>
      do {
        result = .success(try await placeSearch.places(matching: query))
      } catch {
        result = .failure(error)
      }
      guard !Task.isCancelled, let self else { return }
      switch result {
      case .success(let places):
        state = .found(places)
      case .failure(let error):
        state = .idle
        failure = "Apple Maps couldn't search: \(error.localizedDescription)"
      }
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
