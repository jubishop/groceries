import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync
import Observation

// The household's list: its entries on the Main List or in one store's view, its cart, adding items
// by name with suggestions from what the household remembers or through a details form, checking
// entries off, removing them, and Clear cart.
@MainActor
@Observable
public final class ListModel {
  public enum State: Equatable {
    case loading
    case shown(ListContents)
  }

  // What a notice says of an item, by its name.
  public enum Notice: Equatable {
    // Adding an item already on the list, unchecked, didn't add it again, and the view shows it.
    case alreadyOnList(String)
    // The item is on the list, but the store whose view the list shows leaves it out.
    case outsideView(String, store: String, Arrival)
    // The item is on the list, but the Main List leaves it out. Only these stores' views show it.
    case onStoreLists(String, stores: [String], Arrival)

    // How the item came to be on the list.
    public enum Arrival: Equatable, Sendable {
      case added
      // It was there before the person added it.
      case already
      // The person moved it back from the cart.
      case back
    }

    public var text: String {
      switch self {
      case .alreadyOnList(let name): "\(name) is already on the list."
      case .outsideView(let name, let store, _):
        "\(name) is on the list but isn't marked for \(store)."
      case .onStoreLists(let name, let stores, let arrival):
        "\(name) \(arrival.verb) the \(stores.listed) \(stores.count == 1 ? "list" : "lists")."
      }
    }

    // Whether it is of an entry moved back from the cart, which is at the bottom of the list, where the
    // add field is out of sight.
    public var isFromCart: Bool {
      switch self {
      case .alreadyOnList: false
      case .outsideView(_, _, let arrival), .onStoreLists(_, _, let arrival): arrival == .back
      }
    }
  }

  // A way to move an entry without dragging it, as VoiceOver offers.
  public enum Move: CaseIterable, Sendable {
    case up
    case down
    case toTop
    case toBottom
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
  private let checkedRows: CheckedRows
  @ObservationIgnored private var observation: AnyDatabaseCancellable?
  @ObservationIgnored private var isTouching = false
  @ObservationIgnored private var isDragging = false
  // The entry the person is dragging, until it moves.
  @ObservationIgnored private var dragged: UUID?
  // What changed while the person was dragging an entry, which waits until they let go.
  @ObservationIgnored private var waiting: ListContents?

  // `checkedWait` is how long checked rows wait before they leave, or nil for as long as they should.
  public init(
    household: Household,
    storeFinder: StoreFinder,
    checkedWait: Duration? = nil,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.household = household
    self.storeFinder = storeFinder
    checkedRows = CheckedRows(waiting: checkedWait ?? CheckedRows.wait, sleep: sleep)
  }

  // Starts showing the list, once.
  public func start() {
    guard observation == nil else { return }
    observation = household.store.observe(
      household.contents,
      onError: { [weak self, household] error in
        self?.failure = household.screens.describe(error)
      },
      onChange: { [weak self] contents in self?.update(contents) }
    )
  }

  // Shows new contents. A notice goes once it stops being true, as when the person marks an item the
  // view left out with the store, or removes one already on the list. One of an entry moved back from
  // the cart also goes as the view changes.
  private func update(_ contents: ListContents) {
    if isDragging {
      waiting = contents
      return
    }
    let isOtherView = contents.store?.id != store?.id
    show(contents, opening: state == .loading || isOtherView)
    if isOtherView { dropCartNotice() }
    switch notice {
    case .alreadyOnList(let name):
      let id = RecordID.item(name: name)
      if !contents.onList.contains(where: { $0.id == id }) { notice = nil }
    case .outsideView(let name, _, let arrival):
      // Once the Main List shows, a note about a store's view has nothing left to say.
      notice = contents.store == nil ? nil : outsideView(RecordID.item(name: name), arrival)
    case .onStoreLists(let name, _, let arrival):
      notice = outsideView(RecordID.item(name: name), arrival)
    case nil:
      break
    }
  }

  // Takes the app coming back to the screen as opening the view the list shows.
  public func reopen() {
    setDragging(false)
    guard case .shown(let contents) = state else { return }
    show(contents, opening: true)
  }

  // Shows contents, with the entries on the list in the view's own order. They stay as they are during
  // a trip, whatever is tapped or synced, but for a drag, and take the order up again as the view opens
  // with none of its items in the cart, or after Clear cart.
  private func show(_ contents: ListContents, opening: Bool) {
    var contents = contents
    do {
      contents = try household.arranged(contents, opening: opening)
    } catch {
      failure = household.screens.describe(error)
    }
    if state == .loading {
      household.events.record(.listShown, ["sinceLaunch": household.events.sinceLaunch.elapsed])
    }
    if !opening, case .shown(let last) = state {
      checkedRows.follow(contents, after: last)
    } else {
      checkedRows.end()
    }
    state = .shown(contents)
  }

  // The entries whose rows the list shows, in the view's order: those on the list, and those just
  // checked off, which are in the cart already but keep their rows until those leave.
  public var rows: [Entry] {
    guard case .shown(let contents) = state else { return [] }
    let entries = contents.onList + contents.inCart.filter { checkedRows.contains($0.id) }
    let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return contents.order.compactMap { byID[$0] }
  }

  // Whether an entry's row shows it checked off.
  public func isChecked(_ entry: Entry) -> Bool { checkedRows.isChecked(entry.id) }

  // Whether an entry's row is fading, which takes `fade`.
  public func isFading(_ entry: Entry) -> Bool { checkedRows.isFading(entry.id) }

  public static var fade: Duration { CheckedRows.fade }

  // Changes as rows that have faded leave the list, which has the ones below close the gap.
  public var departures: Int { checkedRows.departures }

  // The entries on the list, leaving out any just checked off that the contents don't show in the cart
  // yet.
  private var unchecked: [Entry] {
    guard case .shown(let contents) = state else { return [] }
    return contents.onList.filter { !isChecked($0) }
  }

  // The store whose view the list shows, or nil for the Main List.
  public var store: Store? {
    guard case .shown(let contents) = state else { return nil }
    return contents.store
  }

  // Shows the list in the store's view the person picked, or the Main List for nil, which clears a
  // notice about the last view.
  public func show(_ store: Store?) {
    notice = nil
    perform { try storeFinder.show(store?.id) }
  }

  // Follows whether the person's finger is on the list, so its view doesn't change under it.
  public func setTouching(_ touching: Bool) {
    isTouching = touching
    storeFinder.setTouching(isTouching || isDragging)
    checkedRows.isInUse = isTouching || isDragging
  }

  // Follows whether the person is dragging an entry, during which nothing else changes the list. The
  // system can take the finger's touches over for that, so this keeps the view as it is too. A drag
  // that ends before its entry moves ended where it began.
  public func setDragging(_ dragging: Bool, _ entry: UUID? = nil) {
    guard dragging != isDragging else { return }
    isDragging = dragging
    if !dragging, let dragged, case .shown(let contents) = state,
      let index = contents.onList.firstIndex(where: { $0.id == dragged })
    {
      household.dragEndedWhereItBegan(
        dragged,
        in: contents.store?.id,
        at: index,
        of: contents.onList.count
      )
    }
    dragged = entry
    storeFinder.setTouching(isTouching || isDragging)
    if !dragging, let contents = waiting {
      waiting = nil
      update(contents)
    }
    checkedRows.isInUse = isTouching || isDragging
  }

  // Moves an entry on the list to just before another's row, or to the end for nil, and has the view
  // keep it there.
  public func move(_ id: UUID, before next: UUID?) { move(id, before: next, by: .drag) }

  private func move(_ id: UUID, before next: UUID?, by way: DragWay) {
    let last = unchecked.map(\.id)
    guard case .shown(var contents) = state, id != next, let index = last.firstIndex(of: id) else {
      return
    }
    // The other row can be one just checked off, which leaves, so the first below it that stays counts.
    let below = rows.map(\.id).drop { $0 != next }.first { $0 != id && last.contains($0) }
    var order = last
    order.remove(at: index)
    let place = order.firstIndex { $0 == below } ?? order.endIndex
    order.insert(id, at: place)
    guard order != last else { return }
    dragged = nil
    perform {
      try household.drag(id, in: contents.store?.id, showing: order, from: index, by: way)
      var view = contents.order
      if view.place(id, after: order[..<place].reversed(), orBefore: order[(place + 1)...]) {
        contents.arrange(view)
      }
      state = .shown(contents)
    }
  }

  // The ways an entry on the list can move from where it is.
  public func moves(of entry: Entry) -> [Move] {
    let entries = unchecked
    guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return [] }
    return Move.allCases.filter { move in
      switch move {
      case .up, .toTop: index > 0
      case .down, .toBottom: index < entries.count - 1
      }
    }
  }

  public func move(_ entry: Entry, _ move: Move) {
    let ids = unchecked.map(\.id)
    guard let index = ids.firstIndex(of: entry.id) else { return }
    switch move {
    case .up: self.move(entry.id, before: ids[..<index].last, by: .up)
    case .down: self.move(entry.id, before: ids.dropFirst(index + 2).first, by: .down)
    case .toTop: self.move(entry.id, before: ids.first, by: .toTop)
    case .toBottom: self.move(entry.id, before: nil, by: .toBottom)
    }
  }

  public var canAdd: Bool {
    SyncLimits.itemName.contains(SyncText.trimmed(draft).count)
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
      let source = AddSource(method: .typed, typed: draft, suggestions: suggestions.map(\.id))
      finishAdding(try household.add(draft, viewing: store?.id, from: source))
    } catch {
      failure = household.screens.describe(error)
    }
  }

  public func add(_ suggestion: RememberedItem) {
    do {
      let shown = suggestions.map(\.id)
      let source = AddSource(
        method: .suggested,
        typed: draft,
        suggestions: shown,
        picked: shown.firstIndex(of: suggestion.id)
      )
      finishAdding(try household.add(suggestion.name, viewing: store?.id, from: source))
    } catch {
      failure = household.screens.describe(error)
    }
  }

  // Opens the details form for the draft, which adds the item with its details.
  public func openDetails() {
    details = AddItemModel(
      household: household,
      name: draft,
      suggestions: suggestions.map(\.id),
      viewing: store
    ) { [weak self] outcome in
      self?.details = nil
      self?.finishAdding(outcome)
    }
  }

  // Checks an entry off, which is in the cart and saved at once though its row stays for a while, or
  // moves it back to the list, and says so when the view leaves it out there. Either takes the place of
  // what was said of the last one moved back.
  public func setInCart(_ entry: Entry, _ inCart: Bool) {
    perform {
      let clock =
        inCart
        ? try storeFinder.moveToCart(entry.id, viewing: store?.id, from: shown(entry))
        : try household.setInCart(entry.id, false, from: shown(entry))
      checkedRows.tap(entry.id, checked: inCart, at: clock)
      dropCartNotice()
      if !inCart, let outside = outsideView(entry.id, .back) { notice = outside }
    }
  }

  private func dropCartNotice() {
    if notice?.isFromCart == true { notice = nil }
  }

  // Where the list shows an entry.
  private func shown(_ entry: Entry) -> ShownEntry? {
    guard case .shown(let contents) = state else { return nil }
    for section in [unchecked, contents.inCart] {
      guard let place = section.firstIndex(where: { $0.id == entry.id }) else { continue }
      return ShownEntry(view: contents.store?.id, place: place, count: section.count)
    }
    return nil
  }

  // Takes an entry off the list or out of the cart without recording a purchase.
  public func remove(_ entry: Entry) {
    perform { try household.removeEntry(entry.id, from: shown(entry)) }
  }

  // Removes the entries in the cart, those whose rows the list still shows included, recording their
  // purchases.
  public func clearCart() {
    guard case .shown(let contents) = state else { return }
    let inCart = contents.inCart + contents.onList.filter(isChecked)
    perform {
      try household.clearCart(
        inCart.map(\.id),
        viewing: contents.store?.id,
        leaving: unchecked.map(\.id)
      )
    }
  }

  // What an entry's row says, as of now. A row that is still on the list says who added the entry,
  // even once it is checked off, so its text doesn't change under the person's finger.
  public func credit(for entry: Entry, inCart: Bool) -> EntryCredit {
    EntryCredit(entry, inCart: inCart, times: household.rowTimes)
  }

  private func finishAdding(_ outcome: AddOutcome) {
    draft = ""
    switch outcome {
    case .added(let id): notice = outsideView(id, .added)
    case .alreadyOnList(let name):
      notice = outsideView(RecordID.item(name: name), .already) ?? .alreadyOnList(name)
    }
  }

  // Says so when the view leaves out an item on the list, such as one just added or moved back from
  // the cart, and on the Main List, which stores' views show it instead.
  private func outsideView(_ id: UUID, _ arrival: Notice.Arrival) -> Notice? {
    do {
      let contents = try household.store.read(household.contents)
      guard !contents.onList.contains(where: { $0.id == id }),
        let item = contents.remembered.first(where: { $0.id == id }), item.placement == .onList
      else { return nil }
      if let store = contents.store { return .outsideView(item.name, store: store.name, arrival) }
      let stores = contents.stores.filter { item.stores.contains($0.id) }.map(\.name)
      return .onStoreLists(item.name, stores: stores, arrival)
    } catch {
      failure = household.screens.describe(error)
      return nil
    }
  }

  private func perform(_ change: () throws -> Void) {
    do {
      try change()
    } catch {
      failure = household.screens.describe(error)
    }
  }
}

extension ListModel.Notice.Arrival {
  fileprivate var verb: String {
    switch self {
    case .added: "was added to"
    case .already: "is already on"
    case .back: "is back on"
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
  public var screens: ScreenTrail { household.screens }
  private let household: Household
  // The store whose view the list shows, or nil for the Main List.
  private let viewed: Store?
  // What the add keeps unless the person edits it: the remembered item's note, stores, and image, or
  // for any other name, no note, the viewed store, and the art of an item forgotten by that name.
  private var kept: Details
  // The name the form opened with.
  private let givenName: String
  // The items the add field suggested as the form opened.
  private let suggestions: [UUID]
  private var isAdded = false
  private let onAdd: @MainActor (AddOutcome) -> Void

  init(
    household: Household,
    name: String,
    suggestions: [UUID] = [],
    viewing viewed: Store?,
    onAdd: @escaping @MainActor (AddOutcome) -> Void
  ) {
    self.household = household
    self.name = name
    givenName = name
    self.suggestions = suggestions
    self.viewed = viewed
    self.onAdd = onAdd
    var allStores: [Store] = []
    var kept = Details(note: "", stores: [])
    var failure: String?
    do {
      allStores = try household.store.read(Household.stores)
      kept = try Self.kept(name, viewing: viewed, in: household)
    } catch {
      failure = household.screens.describe(error)
    }
    self.allStores = allStores
    self.kept = kept
    note = kept.note
    image = ItemImageModel(kept.image, screens: household.screens)
    stores = kept.stores
    self.failure = failure
  }

  public var canAdd: Bool {
    SyncLimits.itemName.contains(SyncText.trimmed(name).count)
      && SyncText.trimmed(note).count <= SyncLimits.note
  }

  // How the person leaves the form.
  public var outcome: FormOutcome {
    FormOutcome(
      isAdded ? .saved : .closed,
      [
        "name": name != givenName, "note": note != kept.note, "stores": stores != kept.stores,
        "art": image.edit.art != nil, "photo": image.edit.photo != nil,
      ]
    )
  }

  public func add() {
    guard canAdd else { return }
    do {
      let outcome = try household.add(
        name,
        note: note == kept.note ? nil : note,
        stores: stores == kept.stores ? nil : stores,
        image: image.edit,
        viewing: viewed?.id,
        from: AddSource(method: .details, typed: givenName, suggestions: suggestions)
      )
      isAdded = true
      onAdd(outcome)
    } catch {
      failure = household.screens.describe(error)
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
      failure = household.screens.describe(error)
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
    guard !SyncText.trimmed(name).isEmpty else { return fresh }
    let id = RecordID.item(name: name)
    return try household.store.read { db in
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
