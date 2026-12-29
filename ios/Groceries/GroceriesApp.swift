import AppIntents
import AppSyncPhone
import ClipArt
import GroceriesKit
import SwiftUI

@main
struct GroceriesApp: App {
  @UIApplicationDelegateAdaptor private var delegate: AppDelegate

  var body: some Scene {
    WindowGroup {
      RootView(launch: delegate.launch)
    }
  }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
  // What the app shows, made as it launches, before any scene reads it.
  private(set) lazy var launch = Self.start()

  // The app starts here rather than in GroceriesApp.init, where UIApplication doesn't exist yet and
  // Sentry can't tell that iOS launched the app in the background.
  func application(
    _ application: UIApplication,
    willFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    _ = launch
    // Before the phone's first unlock after a restart, the launch waits for it.
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(unlocked),
      name: UIApplication.protectedDataDidBecomeAvailableNotification,
      object: nil
    )
    return true
  }

  @objc private func unlocked() {
    launch.open()
  }

  private static func start() -> AppLaunch {
    let configuration: AppConfiguration
    do {
      configuration = try AppConfiguration(infoDictionary: Bundle.main.infoDictionary ?? [:])
    } catch {
      fatalError("The build's Groceries settings are invalid: \(error)")
    }
    // Sentry starts first, so it can catch a crash in the rest of launch.
    let reporter = SentryReporter.start(configuration)
    guard let server = SyncServer(configuration: configuration) else {
      fatalError("The build's version can't name it to the server.")
    }
    let clipArt: ClipArtCatalog
    do {
      clipArt = try ClipArtCatalog(contentsOf: Bundle.clipArt.url("catalog.json"))
    } catch {
      fatalError("The build's clip art is missing or invalid: \(error)")
    }
    let test = TestLaunch(
      environment: ProcessInfo.processInfo.environment,
      variant: configuration.variant
    )
    if !test.animates { UIView.setAnimationsEnabled(false) }
    let directory = URL.applicationSupportDirectory.appending(path: "Database")
    var isLocked = test.isLocked
    let launch = AppLaunch(onFailure: reporter.reportLaunchFailure) {
      if isLocked {
        isLocked = false
        throw TestLaunch.lockedError
      }
      let database = try test.openDatabase(in: directory)
      let household = try Household(
        database: database,
        device: UIDevice.current.identifierForVendor,
        time: test.time,
        names: configuration.memberNames
      )
      let engine = household.syncEngine(
        server: server,
        transport: test.transport,
        reporter: reporter
      )
      let app = AppModel(
        household: household,
        placeSearch: test.placeSearch,
        images: ItemImages(
          household: household,
          picker: ArtPicker(catalog: clipArt, model: test.artModel),
          samplePicture: test.samplePicture
        ),
        feedback: test.feedback(reporter.feedback),
        checkedWait: test.checkedWait,
        onMember: { reporter.setMember($0) }
      )
      return (app, SyncModel(store: household.store, engine: engine))
    }
    // Siri can launch the app without a scene, so its intents' actions are ready here.
    let shortcuts = ShortcutActions(launch: launch)
    unsafe AppDependencyManager.shared.add(dependency: shortcuts)
    return launch
  }
}
