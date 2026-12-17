import GroceriesKit
import SwiftUI

// The household's lists, which anyone can create, rename, reorder, and delete.
struct ListsView: View {
  // A list name the person is entering, for a new list or a rename.
  private enum NameEntry: Equatable {
    case new
    case rename(GroceryList)
  }

  @State private var model: ListsModel
  @State private var nameEntry: NameEntry?
  @State private var draft = ""
  @State private var deleting: GroceryList?

  init(household: Household) {
    _model = State(initialValue: ListsModel(household: household))
  }

  var body: some View {
    List {
      ForEach(model.lists) { list in
        NavigationLink(list.name, value: Destination.list(list.id))
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash") { deleting = list }
              .tint(.red)
            Button("Rename", systemImage: "pencil") { enterName(.rename(list)) }
          }
      }
      .onMove { source, destination in
        model.move(fromOffsets: source, toOffset: destination)
      }
    }
    .overlay {
      if model.lists.isEmpty {
        ContentUnavailableView(
          "No Lists",
          systemImage: "cart",
          description: Text("Lists anyone in the household makes appear here.")
        )
      }
    }
    .navigationTitle("Groceries")
    .toolbar {
      ToolbarItem(placement: .topBarLeading) {
        NavigationLink(value: Destination.settings) {
          Label("Settings", systemImage: "gearshape")
        }
      }
      if !model.lists.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          EditButton()
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button("New List", systemImage: "plus") { enterName(.new) }
      }
    }
    .keyboardSafeAlert(item: $nameEntry, title: title) { entry in
      TextField("Name", text: $draft)
      Button("Cancel", role: .cancel) {}
      Button(entry == .new ? "Create" : "Rename") { save(entry) }
        .disabled(!ListsModel.canName(draft))
    } message: { _ in
      EmptyView()
    }
    .keyboardSafeAlert(item: $deleting) { list in
      "Delete \u{201C}\(list.name)\u{201D}?"
    } actions: { list in
      Button("Delete", role: .destructive) { model.delete(list) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("This also deletes its sections, remembered items, and entries.")
    }
    .failureAlert($model.failure)
    .onAppear { model.start() }
  }

  private func title(_ entry: NameEntry) -> String {
    switch entry {
    case .new: "New List"
    case .rename: "Rename List"
    }
  }

  private func enterName(_ entry: NameEntry) {
    switch entry {
    case .new: draft = ""
    case .rename(let list): draft = list.name
    }
    nameEntry = entry
  }

  private func save(_ entry: NameEntry) {
    switch entry {
    case .new: model.create(named: draft)
    case .rename(let list): model.rename(list, to: draft)
    }
  }
}
