import AppIntents
import ClipArt
import GroceriesKit
import SwiftUI

@main
struct GroceriesApp: App {
  private let configuration: AppConfiguration
  private let launch: Launch

  init() {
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
    let shortcuts: ShortcutActions
    do {
      let directory = URL.applicationSupportDirectory.appending(path: "Database")
      let database = try test.openDatabase(in: directory)
      let household = Household(database: database, time: test.time)
      let engine = SyncEngine(
        database: database,
        server: server,
        transport: test.transport,
        reporter: reporter,
        events: household.events
      )
      let sync = SyncModel(household: household, engine: engine)
      launch = .ready(
        AppModel(
          household: household,
          placeSearch: test.placeSearch,
          images: ItemImages(
            household: household,
            picker: ArtPicker(catalog: clipArt, model: test.artModel),
            samplePicture: test.samplePicture
          ),
          feedback: test.feedback(reporter.feedback),
          onMember: { reporter.setMember($0) }
        ),
        sync
      )
      shortcuts = ShortcutActions(household: household, sync: sync)
    } catch {
      reporter.reportLaunchFailure(error)
      launch = .failed(error.localizedDescription)
      shortcuts = ShortcutActions()
    }
    // Siri can launch the app without a scene, so its intents' actions are ready here.
    unsafe AppDependencyManager.shared.add(dependency: shortcuts)
  }

  var body: some Scene {
    WindowGroup {
      RootView(launch: launch)
    }
  }
}

// What the app has to show once it starts: the household on its local database, with its sync, or
// why that database didn't open.
enum Launch {
  case ready(AppModel, SyncModel)
  case failed(String)
}
