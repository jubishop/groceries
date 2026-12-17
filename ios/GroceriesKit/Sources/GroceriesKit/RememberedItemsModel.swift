import Foundation
import GRDB
import GroceriesSync
import Observation

// A list's Remembered items screen, which edits or forgets the items the list remembers.
@MainActor
@Observable
public final class RememberedItemsModel {
  public enum State: Equatable {
    case loading
    case shown([RememberedItem])
    // The list was deleted, as by another phone.
    case deleted
  }

  public let listID: UUID
  public private(set) var state = State.loading
  public var failure: String?
  private let household: Household
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household, listID: UUID) {
    self.household = household
    self.listID = listID
  }

  // Starts showing the items, once.
  public func start() {
    guard observation == nil else { return }
    let listID = listID
    observation = household.observe(
      { db in try Household.contents(of: listID, in: db)?.remembered },
      onError: { [weak self] error in self?.failure = error.localizedDescription },
      onChange: { [weak self] items in
        guard let items else {
          self?.state = .deleted
          return
        }
        self?.state = .shown(items)
      }
    )
  }

  public func forget(_ item: RememberedItem) {
    do {
      try household.forgetItem(item.id)
    } catch {
      failure = error.localizedDescription
    }
  }
}

// A remembered item's editor: its name and note, which it saves together.
@MainActor
@Observable
public final class ItemEditorModel {
  public enum State: Equatable {
    case editing
    // The edit is saved or the item forgotten, so the editor closes.
    case done
    // The item was forgotten or its list deleted, as by another phone.
    case missing
  }

  public var name: String
  public var note: String
  public private(set) var state: State
  // The remembered item whose fields saving would replace, which waits for the person to confirm.
  public var pendingMerge: String?
  public var failure: String?
  private let household: Household
  private let itemID: UUID

  public init(household: Household, itemID: UUID) {
    self.household = household
    self.itemID = itemID
    var item: RememberedItem?
    var failure: String?
    do {
      item = try household.read { db in try Household.item(itemID, in: db) }
    } catch {
      failure = error.localizedDescription
    }
    name = item?.name ?? ""
    note = item?.note ?? ""
    state = item == nil ? .missing : .editing
    self.failure = failure
  }

  public var canSave: Bool {
    state == .editing && SyncLimits.itemName.contains(Names.trimmed(name).count)
      && Names.trimmed(note).count <= SyncLimits.note
  }

  // Saves the edit. When the new name is another remembered item's, it waits for `merging`.
  public func save(merging: Bool = false) {
    guard canSave else { return }
    do {
      switch try household.editItem(itemID, name: name, note: note, merging: merging) {
      case .saved: state = .done
      case .needsMerge(let other): pendingMerge = other
      }
    } catch Household.Failure.missing {
      state = .missing
    } catch {
      failure = error.localizedDescription
    }
  }

  public func forget() {
    do {
      try household.forgetItem(itemID)
      state = .done
    } catch Household.Failure.missing {
      state = .missing
    } catch {
      failure = error.localizedDescription
    }
  }
}
