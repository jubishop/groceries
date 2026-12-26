import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Observation

// The Remembered items screen, which shows every item the household remembers with when it was
// last bought, and forgets them.
@MainActor
@Observable
public final class RememberedItemsModel {
  public enum State: Equatable {
    case loading
    case shown([RememberedItem])
  }

  public private(set) var state = State.loading
  public var failure: String?
  private let household: Household
  @ObservationIgnored private var observation: AnyDatabaseCancellable?

  public init(household: Household) {
    self.household = household
  }

  // Starts showing the items, once.
  public func start() {
    guard observation == nil else { return }
    observation = household.store.observe(
      { [household] db in try household.contents(db).remembered },
      onError: { [weak self, household] error in
        self?.failure = household.screens.describe(error)
      },
      onChange: { [weak self] items in self?.state = .shown(items) }
    )
  }

  // When the item was last bought and by whom, such as "Last bought Dec 12 by Sam", or nil when it
  // never was.
  public func lastBought(_ item: RememberedItem) -> String? {
    guard let purchase = item.lastPurchase else { return nil }
    let day = RelativeDay(purchase.boughtAt, now: household.time.now())
    return "Last bought \(day.inSentence) by \(purchase.boughtBy ?? "someone")"
  }

  public func forget(_ item: RememberedItem) {
    do {
      try household.forgetItem(item.id)
    } catch {
      failure = household.screens.describe(error)
    }
  }
}

// A remembered item's details: its name, image, note, and stores, of which it saves only what the
// person changed, and its purchase history.
@MainActor
@Observable
public final class ItemDetailsModel {
  public enum State: Equatable {
    case editing
    // The edit is saved or the item forgotten, so the details close.
    case done
    // The item was forgotten, as by another phone.
    case missing
  }

  public var name: String
  // The item's name as the household has it, whatever the name field holds.
  public let savedName: String
  public var note: String
  public let image: ItemImageModel
  // The stores that carry the item.
  public var stores: Set<UUID>
  // The household's stores, by name.
  public let allStores: [Store]
  public private(set) var state: State
  // Every purchase, newest first, once read.
  public private(set) var history: PurchaseHistory?
  // The remembered item whose fields saving would replace, which waits for the person to confirm.
  public var pendingMerge: String?
  public var failure: String?
  private let household: Household
  public let itemID: UUID
  // The note and stores the item had when the details opened, so saving leaves each alone unless
  // the person changed it.
  private let originalNote: String
  private let originalStores: Set<UUID>
  private var isForgotten = false
  @ObservationIgnored private var observation: AnyDatabaseCancellable?
  @ObservationIgnored private var imageObservation: AnyDatabaseCancellable?

  public init(household: Household, itemID: UUID) {
    self.household = household
    self.itemID = itemID
    var item: RememberedItem?
    var allStores: [Store] = []
    var failure: String?
    do {
      (item, allStores) = try household.store.read { db in
        (try household.item(itemID, in: db), try Household.stores(db))
      }
    } catch {
      failure = household.screens.describe(error)
    }
    savedName = item?.name ?? ""
    name = savedName
    originalNote = item?.note ?? ""
    note = originalNote
    image = ItemImageModel(item?.image ?? ItemImage(), screens: household.screens)
    originalStores = item?.stores ?? []
    stores = originalStores
    self.allStores = allStores
    state = item == nil ? .missing : .editing
    self.failure = failure
  }

  // Starts showing the purchase history, and the image as its art is guessed or its photo arrives,
  // once.
  public func start() {
    guard observation == nil else { return }
    let itemID = itemID
    imageObservation = household.store.observe(
      { [household] db in try household.item(itemID, in: db)?.image },
      onError: { [weak self, household] error in
        self?.failure = household.screens.describe(error)
      },
      onChange: { [weak self] image in
        if let image { self?.image.follow(image) }
      }
    )
    observation = household.store.observe(
      { [household] db in try household.history(of: itemID, in: db) },
      onError: { [weak self, household] error in
        self?.failure = household.screens.describe(error)
      },
      onChange: { [weak self] history in self?.history = history }
    )
  }

  // How many times the item was bought, such as "Bought 3 times".
  public var timesBought: String? {
    guard let history else { return nil }
    switch history.purchases.count {
    case 0: return "Not bought yet"
    case 1: return "Bought once"
    case let count: return "Bought \(count) times"
    }
  }

  // What a purchase's row says, as of now.
  public func lines(of purchase: Purchase) -> [PurchaseLine] {
    purchase.lines(now: household.time.now())
  }

  public var canSave: Bool {
    state == .editing && SyncLimits.itemName.contains(SyncText.trimmed(name).count)
      && SyncText.trimmed(note).count <= SyncLimits.note
  }

  // How the person leaves the details.
  public var outcome: FormOutcome {
    var result = FormOutcome.Result.closed
    if state == .done { result = isForgotten ? .deleted : .saved }
    return FormOutcome(
      result,
      [
        "name": name != savedName, "note": note != originalNote,
        "stores": stores != originalStores, "art": image.edit.art != nil,
        "photo": image.edit.photo != nil,
      ]
    )
  }

  // Saves what the person changed. When the new name is another remembered item's, it waits for
  // `merging`.
  public func save(merging: Bool = false) {
    guard canSave else { return }
    do {
      switch try household.editItem(
        itemID,
        name: name == savedName ? nil : name,
        note: note == originalNote ? nil : note,
        stores: stores == originalStores ? nil : stores,
        image: image.edit,
        merging: merging
      ) {
      case .saved: state = .done
      case .needsMerge(let other): pendingMerge = other
      }
    } catch Household.Failure.missing {
      state = .missing
    } catch {
      failure = household.screens.describe(error)
    }
  }

  public func forget() {
    do {
      try household.forgetItem(itemID)
      isForgotten = true
      state = .done
    } catch Household.Failure.missing {
      state = .missing
    } catch {
      failure = household.screens.describe(error)
    }
  }
}
