import GroceriesKit
import SwiftUI

// The household's stores by name, each with its address, to open or add.
struct StoresView: View {
  @State private var model: StoresModel

  init(household: Household, placeSearch: any PlaceSearch) {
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
          )
        }
      }
    }
  }
}

// A store the household has, opened from the Stores screen.
struct StoreDetailsView: View {
  @State private var model: StoreFormModel

  init(household: Household, placeSearch: any PlaceSearch, storeID: UUID) {
    _model = State(
      initialValue: StoreFormModel(household: household, placeSearch: placeSearch, storeID: storeID)
    )
  }

  var body: some View {
    StoreFormView(model: model)
  }
}

// A store's form: its name, its address from Apple Maps, whether its view shows items with no
// store, and for an existing store, deleting it.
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
      }
      .keyboardSafeAlert(item: $deleting) { name in
        "Delete \u{201C}\(name)\u{201D}?"
      } actions: { _ in
        Button("Delete", role: .destructive) { model.delete() }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(
          "Groceries removes it from every item. Items left with no store show in All and in the "
            + "stores that show items with no store."
        )
      }
      .failureAlert($model.failure)
      .onChange(of: model.state) { _, state in
        if state == .done { dismiss() }
      }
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
          Label {
            Text(model.address?.text ?? "Choose Address")
              .foregroundStyle(model.address == nil ? Color.accentColor : .primary)
          } icon: {
            Image(systemName: "mappin.and.ellipse")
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
    .onAppear {
      if model.state == .idle { focused = true }
    }
  }

  @ViewBuilder private var results: some View {
    switch model.state {
    case .idle:
      EmptyView()
    case .searching:
      Section {
        ProgressView()
          .frame(maxWidth: .infinity)
          .accessibilityLabel("Searching")
      }
    case .found(let places):
      Section {
        if places.isEmpty {
          Text("Apple Maps found no places.")
            .foregroundStyle(.muted)
        }
        ForEach(Array(places.enumerated()), id: \.offset) { _, place in
          Button {
            endEditing()
            model.choose(place)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(place.name)
                .foregroundStyle(.primary)
              Text(place.address.text)
                .font(.subheadline)
                .foregroundStyle(.muted)
            }
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel(place.name)
          .accessibilityValue(place.address.text)
        }
      }
    }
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
