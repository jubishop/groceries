import SwiftUI

struct RootView: View {
  let launch: Launch

  var body: some View {
    NavigationStack {
      Group {
        switch launch {
        case .ready:
          ContentUnavailableView("No Lists", systemImage: "cart")
        case .failed(let reason):
          ContentUnavailableView(
            "Groceries Couldn't Open Its Lists",
            systemImage: "exclamationmark.triangle",
            description: Text(reason)
          )
        }
      }
      .navigationTitle("Groceries")
    }
  }
}
