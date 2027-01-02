import AppSyncPhone
import GroceriesKit
import SwiftUI

struct RootView: View {
  let launch: AppLaunch
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    Group {
      switch launch.state {
      case .locked: Color.clear
      case .ready(let app, let sync): SyncedView(app: app, sync: sync)
      case .failed(let reason): FailureView(reason: reason)
      }
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      if phase == .active { launch.open(inFront: true) }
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
          .recordsScreen(.update, in: app.household.screens)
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

// First launch's choice of who uses the phone, then the household's list, once the person allows
// the precise location.
private struct PhaseView: View {
  let app: AppModel
  let sync: SyncModel
  @Environment(\.openURL) private var openURL

  var body: some View {
    switch app.phase {
    case .loading:
      Color.clear
    case .choosing:
      WelcomeView(household: app.household)
        .recordsScreen(.welcome, in: app.household.screens)
    case .chosen:
      if app.storeFinder.permission == .allowed {
        home
      } else {
        locationRequirement
          .recordsScreen(.location, in: app.household.screens)
      }
    case .failed(let reason):
      FailureView(reason: reason)
    }
  }

  @ViewBuilder private var locationRequirement: some View {
    switch app.storeFinder.permission {
    case .notAsked:
      RequirementView(
        systemImage: "location",
        title: "Allow Your Location",
        message: "Groceries needs your location to find the store you're in.",
        button: "Allow Location"
      ) {
        app.storeFinder.askForLocation()
      }
    case .declined:
      RequirementView(
        systemImage: "location.slash",
        title: "Allow Your Location",
        message:
          "Groceries can't use your location. In iOS Settings, allow it while using the app.",
        button: "Open iOS Settings",
        action: openSettings
      )
    case .approximate:
      RequirementView(
        systemImage: "location.slash",
        title: "Turn On Precise Location",
        message: "Groceries can't tell which store you're in. In iOS Settings, turn on Precise "
          + "Location.",
        button: "Open iOS Settings",
        action: openSettings
      )
    case .allowed:
      EmptyView()
    }
  }

  // The sync notice is below the navigation stack rather than an inset of it, which would leave no
  // room on the stack's screens and cover the end of each.
  private var home: some View {
    VStack(spacing: 0) {
      HomeView(
        household: app.household,
        placeSearch: app.placeSearch,
        storeFinder: app.storeFinder,
        feedback: app.feedback,
        checkedWait: app.checkedWait
      )
      if let notice = sync.notice {
        // Gets the height its text needs, which can be over half the screen at the largest size.
        SyncNoticeBar(notice: notice)
          .layoutPriority(1)
      }
    }
  }

  private func openSettings() {
    guard let settings = URL(string: UIApplication.openSettingsURLString) else { return }
    openURL(settings)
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
  // A visit to a store, by when its day started.
  case visit(store: UUID, day: Date)
  case settings
}

private struct HomeView: View {
  let household: Household
  let placeSearch: NearbySearch
  let storeFinder: StoreFinder
  let feedback: (any FeedbackSender)?
  let checkedWait: Duration?
  @State private var path: [Destination] = []

  var body: some View {
    NavigationStack(path: $path) {
      ListView(household: household, storeFinder: storeFinder, checkedWait: checkedWait) {
        path.append($0)
      }
      .navigationDestination(for: Destination.self) { destination in
        screen(destination) { path.contains(destination) }
      }
    }
    .keyboardSafeNavigation(path)
    .recordsScreen(.list, in: household.screens)
  }

  @ViewBuilder private func screen(
    _ destination: Destination,
    isOpen: @escaping () -> Bool
  ) -> some View {
    switch destination {
    case .rememberedItems:
      RememberedItemsView(household: household)
        .recordsScreen(.rememberedItems, in: household.screens, isOpen: isOpen)
    case .item(let id):
      ItemDetailsView(household: household, itemID: id, isOpen: isOpen)
    case .stores:
      StoresView(household: household, placeSearch: placeSearch)
        .recordsScreen(.stores, in: household.screens, isOpen: isOpen)
    case .store(let id):
      StoreDetailsView(
        household: household,
        placeSearch: placeSearch,
        storeID: id,
        isOpen: isOpen
      )
    case .visit(let store, let day):
      VisitView(household: household, storeID: store, day: day)
        .recordsScreen(.visit, showing: store, in: household.screens, isOpen: isOpen)
    case .settings:
      SettingsView(household: household, feedback: feedback)
        .recordsScreen(.settings, in: household.screens, isOpen: isOpen)
    }
  }
}
