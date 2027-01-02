import AppSyncPhone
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
    .bottomBar()
    .background(.bar)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("Sync Notice")
  }
}

extension View {
  // Shows the sync notice below a screen of a navigation stack, whose content then ends above it. Under
  // a bar below the stack itself, the end of each screen would be out of reach.
  func syncNotice(_ sync: SyncModel) -> some View {
    safeAreaInset(edge: .bottom, spacing: 0) {
      if let notice = sync.notice {
        SyncNoticeBar(notice: notice)
      }
    }
  }

  // The size of a bar fixed to the bottom of the screen, across its width.
  func bottomBar() -> some View {
    padding(.horizontal)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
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
    RequirementView(
      systemImage: "arrow.down.app",
      title: "Update Groceries",
      message: "This version of Groceries can no longer sync. Install the latest version from "
        + "TestFlight. Your edits stay on this phone until then.",
      button: "Open TestFlight"
    ) {
      openURL(Self.testFlight)
    }
  }
}
