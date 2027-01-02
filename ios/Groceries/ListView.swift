import GroceriesKit
import SwiftUI

// The household's list, the Main List or one store's view, which a menu picks and the title names:
// an add field with suggestions from what the household remembers and a details button, the entries
// on the list, which a long press picks up to drag, and a collapsed In Cart group at the bottom
// with Clear Cart, the same in every view. An entry just checked off keeps its row a moment, then
// fades. A bar at the bottom of the screen says so when the view leaves out one moved back.
struct ListView: View {
  @State private var model: ListModel
  @State private var cartExpanded = false
  @FocusState private var adding: Bool
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dynamicTypeSize) private var textSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private static let mainList = "Main List"
  // Shows a screen above the list.
  private let open: (Destination) -> Void

  init(
    household: Household,
    storeFinder: StoreFinder,
    checkedWait: Duration?,
    open: @escaping (Destination) -> Void
  ) {
    _model = State(
      initialValue: ListModel(
        household: household,
        storeFinder: storeFinder,
        checkedWait: checkedWait
      )
    )
    self.open = open
  }

  var body: some View {
    content
      .navigationTitle(model.store?.name ?? "Groceries")
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          NavigationLink(value: Destination.settings) {
            Label("Settings", systemImage: "gearshape")
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          storeMenu
        }
        ToolbarItem(placement: .topBarTrailing) {
          NavigationLink(value: Destination.rememberedItems) {
            Label("Remembered Items", systemImage: "clock.arrow.circlepath")
          }
        }
      }
      .keyboardSafeSheet(item: $model.details) { details in
        NavigationStack {
          AddItemView(model: details)
            .recordsScreen(.addItem, in: details.screens, isOpen: { model.details != nil }) {
              details.outcome
            }
        }
      }
      .failureAlert($model.failure)
      .onAppear { model.start() }
      .onChange(of: scenePhase) { last, _ in
        if last == .background { model.reopen() }
      }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .loading:
      Color.clear
    case .shown(let contents):
      List {
        addSection
        Section {
          ForEach(model.rows) { entry in
            row(entry, inCart: false)
              .opacity(model.isFading(entry) ? 0 : 1)
              .animation(
                .easeOut(duration: ListModel.fade / .seconds(1)),
                value: model.isFading(entry)
              )
          }
          .reorderable()
        }
        if !contents.inCart.isEmpty {
          Section {
            DisclosureGroup(isExpanded: $cartExpanded) {
              ForEach(contents.cart) { group in
                if let heading = group.heading { cartHeading(heading) }
                ForEach(group.entries) { entry in
                  row(entry, inCart: true)
                }
              }
            } label: {
              Text("In Cart (\(contents.inCart.count))")
            }
            Button(role: .destructive) {
              model.clearCart()
            } label: {
              Text("Clear Cart")
                .foregroundStyle(.danger)
            }
          }
        }
      }
      // The rows below close the gap that faded ones leave.
      .animation(reduceMotion ? nil : .default, value: model.departures)
      .reorderContainer(for: Entry.self) { difference in
        guard let entry = difference.sources.first else { return }
        switch difference.destination.position {
        case .before(let next): model.move(entry, before: next)
        case .end: model.move(entry, before: nil)
        }
      }
      .onDragSessionUpdated { session in
        switch session.phase {
        case .initial, .active, .ending:
          model.setDragging(true, session.draggedItemIDs(for: Entry.ID.self).first)
        case .ended, .dataTransferCompleted: model.setDragging(false)
        @unknown default: break
        }
      }
      .gesture(TouchFollower { model.setTouching($0) })
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if let cartNotice {
          // The accessibility audit takes a material's uneven shades for the text's color, so this is
          // solid.
          Text(cartNotice)
            .font(.subheadline)
            .bottomBar()
            .background(Color(uiColor: .secondarySystemBackground))
            .overlay(alignment: .top) { Divider() }
        }
      }
      .onChange(of: cartNotice) {
        if let cartNotice { announce(cartNotice) }
      }
    }
  }

  // What the bar says of an entry moved back from the cart.
  private var cartNotice: String? {
    guard let notice = model.notice, notice.isFromCart else { return nil }
    return notice.text
  }

  // Has VoiceOver say it in full. At the default priority, what VoiceOver reads as the entry's row
  // leaves the cart would cut it off.
  private func announce(_ text: String) {
    var announcement = AttributedString(text)
    announcement.accessibilitySpeechAnnouncementPriority = .high
    AccessibilityNotification.Announcement(announcement).post()
  }

  // A store's name over what was checked off for it, or "No Store".
  private func cartHeading(_ name: String) -> some View {
    Text(name)
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(.muted)
      .accessibilityAddTraits(.isHeader)
      .listRowSeparator(.hidden, edges: .bottom)
  }

  // An entry on the list or in the cart, which a swipe removes. One just checked off is still on the
  // list, and only its circle changes there.
  private func row(_ entry: Entry, inCart: Bool) -> some View {
    let isChecked = inCart || model.isChecked(entry)
    return EntryRow(
      entry: entry,
      credit: { model.credit(for: entry, inCart: inCart) },
      isChecked: isChecked,
      moves: isChecked ? [] : model.moves(of: entry),
      move: { model.move(entry, $0) }
    ) {
      model.setInCart(entry, !isChecked)
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      Button("Remove", systemImage: "minus.circle", role: .destructive) { model.remove(entry) }
    }
  }

  // Picks the Main List or a store's view, and opens the Stores screen. The Main List's icon also
  // marks each store whose view shows the items with no store. Each choice is a toggle, since a
  // menu's inline picker drops its sections' headings.
  private var storeMenu: some View {
    Menu {
      if case .shown(let contents) = model.state {
        Section {
          viewChoice(nil) { Label(Self.mainList, systemImage: "list.bullet") }
        }
        if !contents.stores.isEmpty {
          Section("Stores") {
            ForEach(contents.stores) { store in
              viewChoice(store) { storeLabel(store) }
            }
          }
        }
      }
      Button("Store Details", systemImage: "info.circle") { open(.stores) }
    } label: {
      Label("Store", systemImage: "storefront")
    }
    .accessibilityValue(model.store?.name ?? Self.mainList)
  }

  // Picks a store's view, or the Main List for nil, with a checkmark while the list shows it.
  private func viewChoice(_ store: Store?, label: () -> some View) -> some View {
    Toggle(
      isOn: Binding(get: { model.store == store }, set: { _ in model.show(store) }),
      label: label
    )
  }

  // A store's name, marked while its view shows the items with no store.
  @ViewBuilder private func storeLabel(_ store: Store) -> some View {
    if !store.includesItemsWithoutStores {
      Label {
        Text(store.name)
      } icon: {
        // A blank icon keeps the name in line with the others.
        Image(size: CGSize(width: 1, height: 1)) { _ in }
      }
    } else if textSize.isAccessibilitySize {
      // iOS shows no icons in a menu at these sizes, so words mark the store.
      Text(store.name)
      Text("Includes items with no store")
    } else {
      Label {
        // VoiceOver doesn't read the icon, and a menu keeps only its title's accessibility label.
        Text(store.name)
          .accessibilityLabel("\(store.name), includes items with no store")
      } icon: {
        Image(systemName: "list.bullet")
      }
    }
  }

  private var addSection: some View {
    Section {
      HStack {
        // A short placeholder, which the details button's width leaves room for at every text size.
        TextField("Add Item", text: $model.draft)
          .submitLabel(.done)
          .focused($adding)
          .onSubmit { model.add() }
        Button("Add with Details", systemImage: "info.circle") {
          model.openDetails()
        }
        .labelStyle(.iconOnly)
        .imageScale(.large)
        .frame(minWidth: 44, minHeight: 44)
        .buttonStyle(.borderless)
      }
      ForEach(model.suggestions) { item in
        Button {
          model.add(item)
          adding = false
        } label: {
          Label(item.name, systemImage: "plus.circle")
        }
        .accessibilityLabel("Add \(item.name)")
      }
    } footer: {
      if let notice = model.notice, !notice.isFromCart {
        Text(notice.text)
          .foregroundStyle(.muted)
      }
    }
  }
}

// An entry: a circle that moves it to the cart or back, filled while it is there, and its item's
// image, name, and note, and who added it or checked it off, and when, which opens the item's details.
private struct EntryRow: View {
  let entry: Entry
  // Who added it or checked it off, and when, as of now.
  let credit: () -> EntryCredit
  let isChecked: Bool
  // How VoiceOver can move it, which has no dragging.
  let moves: [ListModel.Move]
  let move: (ListModel.Move) -> Void
  let toggle: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    // An unchanged list doesn't render again, so the row reads the day each minute, as when the app
    // returns after midnight.
    TimelineView(.everyMinute) { _ in
      row(credit())
    }
  }

  private func row(_ credit: EntryCredit) -> some View {
    HStack(spacing: 4) {
      Button(action: toggle) {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(isChecked ? Color.accentColor : .muted)
          .imageScale(.large)
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(
        isChecked ? "Move \(entry.name) Back to List" : "Move \(entry.name) to Cart"
      )
      NavigationLink(value: Destination.item(entry.id)) {
        HStack(spacing: 12) {
          ItemImageView(image: entry.image, side: ItemImageView.rowSide)
          VStack(alignment: .leading, spacing: 2) {
            Text(entry.name)
              .foregroundStyle(.primary)
            if !entry.note.isEmpty {
              Text(entry.note)
                .font(.subheadline)
                .foregroundStyle(.muted)
            }
            Text(shown(credit))
              .font(.footnote)
              .foregroundStyle(.muted)
          }
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(entry.name)
      .accessibilityValue(entry.note.isEmpty ? credit.spoken : "\(entry.note). \(credit.spoken)")
      .accessibilityHint("Shows its details.")
      .accessibilityActions {
        ForEach(moves, id: \.self) { step in
          Button(title(step)) { move(step) }
        }
      }
    }
  }

  // A time's space doesn't break, which keeps "8:15 AM" whole. At the largest text sizes the row has no
  // room for that and would break it inside "AM".
  private func shown(_ credit: EntryCredit) -> String {
    typeSize.isAccessibilitySize ? credit.text.replacing("\u{202F}", with: " ") : credit.text
  }

  private func title(_ move: ListModel.Move) -> String {
    switch move {
    case .up: "Move Up"
    case .down: "Move Down"
    case .toTop: "Move to Top"
    case .toBottom: "Move to Bottom"
    }
  }
}

// The details form for adding an item: its image, name, note, and stores.
private struct AddItemView: View {
  @Bindable var model: AddItemModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Form {
      ItemImageSection(model: model.image, name: model.name)
      Section {
        TextField("Name", text: $model.name)
          .submitLabel(.done)
        TextField("Note", text: $model.note, axis: .vertical)
          .accessibilityLabel("Note")
      }
      StoreToggles(stores: model.allStores, selection: $model.stores)
    }
    .navigationTitle("New Item")
    .navigationBarTitleDisplayMode(.inline)
    .itemImageScreens(model.image)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Cancel", systemImage: "xmark", role: .cancel) {
          endEditing()
          dismiss()
        }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Add", systemImage: "checkmark", role: .confirm) {
          endEditing()
          model.add()
        }
        .disabled(!model.canAdd)
      }
    }
    .failureAlert($model.failure)
  }
}
