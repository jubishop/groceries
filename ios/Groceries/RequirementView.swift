import SwiftUI

// A screen in place of the list that says what the app needs before it can show it, with a button
// toward it.
struct RequirementView: View {
  let systemImage: String
  let title: String
  let message: String
  let button: String
  let action: () -> Void

  // A scroll view rather than ContentUnavailableView, which clips its text at the largest
  // Dynamic Type sizes, centered while it fits.
  var body: some View {
    NavigationStack {
      GeometryReader { proxy in
        ScrollView {
          content
            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
        }
      }
      .navigationTitle("Groceries")
    }
  }

  private var content: some View {
    VStack(spacing: 12) {
      Image(systemName: systemImage)
        .font(.largeTitle)
        .foregroundStyle(.tint)
        .accessibilityHidden(true)
      Text(title)
        .font(.title2.bold())
      Text(message)
      // A bordered button's tinted fill falls short of the contrast audit, so the text alone
      // takes a full-height tap target.
      Button(action: action) {
        Text(button)
          .frame(minHeight: 44)
      }
      .padding(.top, 8)
    }
    .multilineTextAlignment(.center)
    .padding(24)
  }
}
