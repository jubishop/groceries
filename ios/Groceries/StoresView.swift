import GroceriesKit
import SwiftUI

// The household's stores by name, each with its address, to open or add.
struct StoresView: View {
  @State private var model: StoresModel

  init(household: Household, placeSearch: NearbySearch) {
    _model = State(initialValue: StoresModel(household: household, placeSearch: placeSearch))
  }

  var body: some View {
    content
      .navigationTitle("Stores")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Add Store", systemImage: "plus") { model.addStore() }
        }
      }
      .keyboardSafeSheet(item: $model.newStore) { form in
        NavigationStack {
          StoreFormView(model: form)
            .recordsScreen(.newStore, in: form.screens, isOpen: { model.newStore != nil }) {
              form.outcome
            }
        }
      }
      .failureAlert($model.failure)
      .onAppear { model.start() }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .loading:
      Color.clear
    case .shown(let stores):
      List {
        ForEach(stores) { store in
          NavigationLink(value: Destination.store(store.id)) {
            VStack(alignment: .leading, spacing: 2) {
              Text(store.name)
              if let address = store.address {
                Text(address.text)
                  .font(.subheadline)
                  .foregroundStyle(.muted)
              }
            }
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel(store.name)
          .accessibilityValue(store.address?.text ?? "")
        }
      }
      .overlay {
        if stores.isEmpty {
          ContentUnavailableView(
            "No Stores",
            systemImage: "storefront",
            description: Text("Add the stores the household shops at to see what each carries.")
              .foregroundStyle(.muted)
          )
        }
      }
    }
  }
}

// A store the household has, opened from the Stores screen.
struct StoreDetailsView: View {
  @State private var model: StoreFormModel
  // Whether this is still open when another screen covers it.
  private let isOpen: () -> Bool

  init(
    household: Household,
    placeSearch: NearbySearch,
    storeID: UUID,
    isOpen: @escaping () -> Bool
  ) {
    _model = State(
      initialValue: StoreFormModel(household: household, placeSearch: placeSearch, storeID: storeID)
    )
    self.isOpen = isOpen
  }

  var body: some View {
    StoreFormView(model: model)
      .recordsScreen(.store, showing: model.storeID, in: model.screens, isOpen: isOpen) {
        model.outcome
      }
  }
}

// A store's form: its name, its address from Apple Maps, whether its view shows items with no
// store, and for an existing store, the household's visits to it and deleting it.
struct StoreFormView: View {
  @Bindable var model: StoreFormModel
  @State private var deleting: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    content
      .navigationTitle(model.isNew ? "New Store" : "Store")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(item: $model.addressSearch) { search in
        PlaceSearchView(model: search)
          .recordsScreen(.addressSearch, showing: model.storeID, in: search.screens)
      }
      .keyboardSafeAlert(item: $deleting) { name in
        "Delete \u{201C}\(name)\u{201D}?"
      } actions: { _ in
        Button("Delete", role: .destructive) { model.delete() }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(
          "Groceries removes it from every item. Items left with no store show on the Main List "
            + "and in the stores that show items with no store."
        )
      }
      .failureAlert($model.failure)
      .onChange(of: model.state) { _, state in
        if state == .done { dismiss() }
      }
      .onAppear { model.start() }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .editing, .done:
      form
        .toolbar {
          if model.isNew {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel", systemImage: "xmark", role: .cancel) {
                endEditing()
                dismiss()
              }
            }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(model.isNew ? "Add" : "Save", systemImage: "checkmark", role: .confirm) {
              endEditing()
              model.save()
            }
            .disabled(!model.canSave)
          }
        }
    case .missing:
      ContentUnavailableView("Store Deleted", systemImage: "trash")
    }
  }

  private var form: some View {
    Form {
      Section {
        TextField("Name", text: $model.name)
          .submitLabel(.done)
      }
      Section {
        Button {
          // Ends editing before the search screen is pushed.
          endEditing()
          model.chooseAddress()
        } label: {
          // A `Label` flows a long title around its icon at the largest text sizes, which the
          // accessibility audit takes for clipped.
          HStack(spacing: 16) {
            Image(systemName: "mappin.and.ellipse")
              .imageScale(.large)
              // Keeps the row as tall as its text.
              .padding(.vertical, -4)
            Text(model.address?.text ?? "Choose Address")
              .foregroundStyle(model.address == nil ? Color.accentColor : .primary)
          }
        }
        .accessibilityLabel(model.address == nil ? "Choose Address" : "Change Address")
        .accessibilityValue(model.address?.text ?? "")
        if model.address != nil {
          // Destructive buttons here are text alone, like Clear Cart, since an icon beside a title
          // this long can clip at the largest text sizes.
          Button(role: .destructive) {
            model.removeAddress()
          } label: {
            Text("Remove Address")
              .foregroundStyle(.danger)
          }
        }
      }
      Section {
        Toggle("Show Items with No Store", isOn: $model.includesItemsWithoutStores)
      } footer: {
        Text(
          "This also puts the store's items on the Main List, and has the two learn the order of "
            + "items from each other."
        )
        .foregroundStyle(.muted)
      }
      if let storeID = model.storeID, let visits = model.visits {
        VisitsSection(storeID: storeID, history: visits) { model.when($0) }
      }
      if !model.isNew {
        Section {
          Button(role: .destructive) {
            deleting = model.savedName
          } label: {
            Text("Delete Store")
              .foregroundStyle(.danger)
          }
        }
      }
    }
  }
}

// An Apple Maps search for a store's address: a search field, then the places found, to choose
// one, which returns to the store's form.
private struct PlaceSearchView: View {
  @Bindable var model: PlaceSearchModel
  @FocusState private var focused: Bool

  var body: some View {
    Form {
      Section {
        // A short placeholder, which fits on one line at every text size.
        TextField("Search", text: $model.query)
          .submitLabel(.search)
          .autocorrectionDisabled()
          .focused($focused)
          .onSubmit {
            // The places found show below, where a keyboard would cover them.
            focused = false
            model.search()
          }
      } footer: {
        Text("Find the store or its address in Apple Maps.")
          .foregroundStyle(.muted)
      }
      results
    }
    .navigationTitle("Address")
    .navigationBarTitleDisplayMode(.inline)
    .failureAlert($model.failure)
    // A search that starts with the store's name shows its places at once, without a keyboard
    // over them.
    .task { if model.state == .idle { focused = true } }
  }

  @ViewBuilder private var results: some View {
    switch model.state {
    case .idle:
      EmptyView()
    case .searching:
      Section { searchingRow }
    case .found(let places, let searching):
      Section {
        if places.isEmpty {
          Text("Apple Maps found no places.")
            .foregroundStyle(.muted)
        }
        ForEach(places) { found in
          Button {
            endEditing()
            model.choose(found.place)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(found.place.name)
                .foregroundStyle(.primary)
              Text(details(found, separator: " \u{00B7} ", width: .abbreviated))
                .font(.subheadline)
                .foregroundStyle(.muted)
            }
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel(found.place.name)
          .accessibilityValue(details(found, separator: ", ", width: .wide))
        }
        if searching { searchingRow }
      }
    }
  }

  private var searchingRow: some View {
    ProgressView()
      .frame(maxWidth: .infinity)
      .accessibilityLabel("Searching")
  }

  // How far a place is, when known, then its address.
  private func details(
    _ found: FoundPlace,
    separator: String,
    width: Measurement<UnitLength>.FormatStyle.UnitWidth
  ) -> String {
    guard let distance = found.distance else { return found.place.address.text }
    let length = Measurement(value: distance, unit: UnitLength.meters)
      .formatted(.measurement(width: width, usage: .road))
    return length + separator + found.place.address.text
  }
}

// Switches for the stores that carry an item, which show only once the household has stores.
struct StoreToggles: View {
  let stores: [Store]
  @Binding var selection: Set<UUID>

  var body: some View {
    if !stores.isEmpty {
      Section {
        ForEach(stores) { store in
          Toggle(
            store.name,
            isOn: Binding(
              get: { selection.contains(store.id) },
              set: { on in
                if on { selection.insert(store.id) } else { selection.remove(store.id) }
              }
            )
          )
        }
      } footer: {
        Text("The stores that carry it. Each store's view shows the items marked for it.")
          .foregroundStyle(.muted)
      }
    }
  }
}
