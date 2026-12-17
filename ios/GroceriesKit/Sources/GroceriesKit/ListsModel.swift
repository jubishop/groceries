import Foundation
import GRDB
import GroceriesSync
import Observation

// The household's lists, in order, and the person's edits to them.
@MainActor
@Observable
public final class ListsModel {
  public private(set) var lists: [GroceryList] = []
  public var failure: String?
  private let household: Household
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household) {
    self.household = household
  }

  // Starts showing the lists, once.
  public func start() {
    guard observation == nil else { return }
    observation = household.observe(
      Household.lists,
      onError: { [weak self] error in self?.failure = error.localizedDescription },
      onChange: { [weak self] lists in self?.lists = lists }
    )
  }

  // Whether a list could have this name.
  public static func canName(_ draft: String) -> Bool {
    SyncLimits.name.contains(Names.trimmed(draft).count)
  }

  // Creates a list and returns its ID, or nil when it couldn't.
  @discardableResult
  public func create(named name: String) -> UUID? {
    do {
      return try household.createList(named: name)
    } catch {
      failure = error.localizedDescription
      return nil
    }
  }

  public func rename(_ list: GroceryList, to name: String) {
    perform { try household.renameList(list.id, to: name) }
  }

  // Moves lists as a drag in an editing list does.
  public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
    let ids = lists.map(\.id).moving(fromOffsets: source, toOffset: destination)
    perform { try household.orderLists(ids) }
  }

  public func delete(_ list: GroceryList) {
    perform { try household.deleteList(list.id) }
  }

  private func perform(_ change: () throws -> Void) {
    do {
      try change()
    } catch {
      failure = error.localizedDescription
    }
  }
}

extension Array {
  // The array with the elements at `source` moved to before the element that was at
  // `destination`, as a list's drag moves its rows.
  func moving(fromOffsets source: IndexSet, toOffset destination: Int) -> [Element] {
    let moved = source.filter { indices.contains($0) }.map { self[$0] }
    var kept = enumerated().filter { !source.contains($0.offset) }.map(\.element)
    let before = source.count { $0 < destination }
    kept.insert(contentsOf: moved, at: Swift.min(Swift.max(destination - before, 0), kept.count))
    return kept
  }
}
