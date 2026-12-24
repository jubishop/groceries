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
    .environment(app.images)
    .onChange(of: scenePhase, initial: true) { _, phase in
      app.setActive(phase == .active)
      sync.start()
      switch phase {
      case .active: sync.setActive(true)
      case .background:
        app.enterBackground()
        sync.enterBackground()
      default: sync.setActive(false)
      }
    }
  }
}

// First launch's name entry, then the household's list.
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
      HomeView(
        household: app.household,
        placeSearch: app.placeSearch,
        storeFinder: app.storeFinder,
        feedback: app.feedback,
        memberName: name
      )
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
        "Groceries Couldn't Open Its List",
        systemImage: "exclamationmark.triangle",
        description: Text(reason).foregroundStyle(.muted)
      )
      .navigationTitle("Groceries")
    }
  }
}

// The screens a navigation stack can show above the list.
enum Destination: Hashable {
  case rememberedItems
  case item(UUID)
  case stores
  case store(UUID)
  case settings
}

private struct HomeView: View {
  let household: Household
  let placeSearch: NearbySearch
  let storeFinder: StoreFinder
  let feedback: (any FeedbackSender)?
  let memberName: String
  @State private var path: [Destination] = []

  var body: some View {
    NavigationStack(path: $path) {
      ListView(household: household, storeFinder: storeFinder) { path.append($0) }
        .navigationDestination(for: Destination.self) { destination in
          switch destination {
          case .rememberedItems:
            RememberedItemsView(household: household)
          case .item(let id):
            ItemDetailsView(household: household, itemID: id)
          case .stores:
            StoresView(household: household, placeSearch: placeSearch)
          case .store(let id):
            StoreDetailsView(household: household, placeSearch: placeSearch, storeID: id)
          case .settings:
            SettingsView(
              household: household,
              memberName: memberName,
              storeFinder: storeFinder,
              feedback: feedback
            )
          }
        }
    }
    .keyboardSafeNavigation(path)
  }
}
