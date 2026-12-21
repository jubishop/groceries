import GroceriesKit
import SwiftUI

// A bar below every screen while the phone is offline or the server can't be reached, with how
// many edits wait to sync.
struct SyncNoticeBar: View {
  let notice: SyncNotice

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: notice.systemImage)
        .foregroundStyle(.muted)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(notice.title)
          .font(.subheadline.weight(.semibold))
        Text(notice.detail)
          .font(.footnote)
          .foregroundStyle(.muted)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity)
    .background(.bar)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("Sync Notice")
  }
}

// Shown once the server no longer serves this build. The phone keeps its list and its waiting
// edits for the updated build to sync.
struct RequiredUpdateView: View {
  // Groceries ships only through TestFlight.
  private static let testFlight: URL = {
    guard let url = URL(string: "https://testflight.apple.com") else {
      preconditionFailure("The TestFlight URL is invalid")
    }
    return url
  }()

  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      ContentUnavailableView {
        Label("Update Groceries", systemImage: "arrow.down.app")
      } description: {
        Text(
          "This version of Groceries can no longer sync. Install the latest version from "
            + "TestFlight. Your edits stay on this phone until then."
        )
      } actions: {
        Button("Open TestFlight") { openURL(Self.testFlight) }
          .buttonStyle(.bordered)
      }
      .navigationTitle("Groceries")
    }
  }
}
