import GroceriesKit
import SwiftUI

// The items a list remembers, to edit or forget.
struct RememberedItemsView: View {
  @State private var model: RememberedItemsModel

  init(household: Household, listID: UUID) {
    _model = State(initialValue: RememberedItemsModel(household: household, listID: listID))
  }

  var body: some View {
    content
      .navigationTitle("Remembered Items")
      .failureAlert($model.failure)
      .onAppear { model.start() }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .loading:
      Color.clear
    case .deleted:
      ContentUnavailableView("List Deleted", systemImage: "trash")
    case .shown(let items):
      List {
        ForEach(items) { item in
          NavigationLink(value: Destination.item(item.id)) {
            VStack(alignment: .leading, spacing: 2) {
              Text(item.name)
              if !item.note.isEmpty {
                Text(item.note)
                  .font(.subheadline)
                  .foregroundStyle(.muted)
              }
            }
          }
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Forget", systemImage: "trash", role: .destructive) { model.forget(item) }
          }
        }
      }
      .overlay {
        if items.isEmpty {
          ContentUnavailableView(
            "No Remembered Items",
            systemImage: "clock.arrow.circlepath",
            description: Text("Items added to this list appear here.")
          )
        }
      }
    }
  }
}

// A remembered item's name and note, and forgetting it.
struct ItemEditorView: View {
  @State private var model: ItemEditorModel
  @State private var forgetting: String?
  @Environment(\.dismiss) private var dismiss

  init(household: Household, itemID: UUID) {
    _model = State(initialValue: ItemEditorModel(household: household, itemID: itemID))
  }

  var body: some View {
    content
      .navigationTitle("Edit Item")
      .keyboardSafeAlert(item: $model.pendingMerge) { other in
        "Merge with \u{201C}\(other)\u{201D}?"
      } actions: { _ in
        Button("Merge") { model.save(merging: true) }
        Button("Cancel", role: .cancel) {}
      } message: { other in
        Text("The list already remembers \(other). Merging replaces its note and details.")
      }
      .keyboardSafeAlert(item: $forgetting) { name in
        "Forget \u{201C}\(name)\u{201D}?"
      } actions: { _ in
        Button("Forget", role: .destructive) { model.forget() }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("The list forgets its note and details, and takes it off the list.")
      }
      .failureAlert($model.failure)
      .onChange(of: model.state) { _, state in
        if state == .done { dismiss() }
      }
  }

  @ViewBuilder private var content: some View {
    switch model.state {
    case .editing, .done:
      Form {
        Section {
          TextField("Name", text: $model.name)
            .submitLabel(.done)
          TextField("Note", text: $model.note, axis: .vertical)
        }
        Section {
          Button(role: .destructive) {
            forgetting = model.name
          } label: {
            DestructiveLabel(title: "Forget Item", systemImage: "trash")
          }
        }
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Save", systemImage: "checkmark", role: .confirm) {
            endEditing()
            model.save()
          }
          .disabled(!model.canSave)
        }
      }
    case .missing:
      ContentUnavailableView("Item Forgotten", systemImage: "trash")
    }
  }
}
