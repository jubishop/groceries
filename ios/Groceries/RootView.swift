import GroceriesKit
import SwiftUI

struct RootView: View {
  let launch: Launch

  var body: some View {
    switch launch {
    case .ready(let app, let sync):
      SyncedView(app: app, sync: sync)
    case .failed(let reason):
      FailureView(reason: reason)
    }
  }
}

// The household, synced while the app is active, until the server requires an update.
private struct SyncedView: View {
  let app: AppModel
  let sync: SyncModel
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    Group {
      if sync.status == .updateRequired {
        RequiredUpdateView()
      } else {
        PhaseView(app: app, sync: sync)
      }
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      sync.start()
      switch phase {
      case .active: sync.setActive(true)
      case .background: sync.enterBackground()
      default: sync.setActive(false)
      }
    }
  }
}

// First launch's name entry, then the household's lists.
private struct PhaseView: View {
  let app: AppModel
  let sync: SyncModel

  var body: some View {
    switch app.phase {
    case .loading:
      Color.clear
    case .naming:
      WelcomeView(household: app.household)
    case .named(let name):
      HomeView(household: app.household, memberName: name)
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let notice = sync.notice {
            SyncNoticeBar(notice: notice)
          }
        }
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
