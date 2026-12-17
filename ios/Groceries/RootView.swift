import GroceriesKit
import SwiftUI

struct RootView: View {
  let launch: Launch

  var body: some View {
    switch launch {
    case .ready(let app):
      PhaseView(app: app)
    case .failed(let reason):
      FailureView(reason: reason)
    }
  }
}

// First launch's name entry, then the household's lists.
private struct PhaseView: View {
  let app: AppModel

  var body: some View {
    switch app.phase {
    case .loading:
      Color.clear
    case .naming:
      WelcomeView(household: app.household)
    case .named(let name):
      HomeView(household: app.household, memberName: name)
    case .failed(let reason):
      FailureView(reason: reason)
    }
  }
}

private struct FailureView: View {
  let reason: String

  var body: some View {
    NavigationStack {
      ContentUnavailableView(
        "Groceries Couldn't Open Its Lists",
        systemImage: "exclamationmark.triangle",
        description: Text(reason)
      )
      .navigationTitle("Groceries")
    }
  }
}

// The screens a navigation stack can show above the lists.
enum Destination: Hashable {
  case list(UUID)
  case rememberedItems(UUID)
  case item(UUID)
  case settings
}

private struct HomeView: View {
  let household: Household
  let memberName: String
  @State private var path: [Destination] = []

  var body: some View {
    NavigationStack(path: $path) {
      ListsView(household: household)
        .navigationDestination(for: Destination.self) { destination in
          switch destination {
          case .list(let id):
            ListView(household: household, listID: id)
          case .rememberedItems(let listID):
            RememberedItemsView(household: household, listID: listID)
          case .item(let id):
            ItemEditorView(household: household, itemID: id)
          case .settings:
            SettingsView(household: household, memberName: memberName)
          }
        }
    }
    .keyboardSafeNavigation(path)
  }
}
