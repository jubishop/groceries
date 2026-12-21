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
    let test = TestLaunch(
      environment: ProcessInfo.processInfo.environment,
      variant: configuration.variant
    )
    do {
      let directory = URL.applicationSupportDirectory.appending(path: "Database")
      let database = try test.openDatabase(in: directory)
      let household = Household(database: database, time: test.time)
      launch = .ready(AppModel(household: household, placeSearch: test.placeSearch))
    } catch {
      launch = .failed(error.localizedDescription)
    }
  }

  var body: some Scene {
    WindowGroup {
      RootView(launch: launch)
    }
  }
}

// What the app has to show once it starts: the household on its local database, or why that
// database didn't open.
enum Launch {
  case ready(AppModel)
  case failed(String)
}
