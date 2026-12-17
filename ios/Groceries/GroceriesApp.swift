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
    do {
      let directory = URL.applicationSupportDirectory.appending(path: "Database")
      launch = .ready(try AppDatabase(directory: directory))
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

// What the app has to show once it starts: its local database, or why that
// database didn't open.
enum Launch {
  case ready(AppDatabase)
  case failed(String)
}
