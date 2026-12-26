import GroceriesKit
import PhotosUI
import SwiftUI

// The Send Feedback form, as a sheet over Settings: a message and up to three screenshots. After
// sending, it thanks the person.
struct FeedbackView: View {
  @Bindable var model: FeedbackModel
  @State private var choosingScreenshots = false
  @State private var selection: [PhotosPickerItem] = []
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Group {
        switch model.phase {
        case .composing, .attaching: form
        case .sent: FeedbackSentView()
        }
      }
      .navigationTitle("Send Feedback")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { toolbar }
    }
    .interactiveDismissDisabled(model.hasDraft)
  }

  private var form: some View {
    Form {
      if !model.isAvailable {
        Section {
          Label(
            "This build sends no feedback. Send it from the TestFlight build.",
            systemImage: "info.circle"
          )
        }
      }
      Section {
        TextField("Your Feedback", text: $model.message, axis: .vertical)
          .accessibilityLabel("Your Feedback")
          .lineLimit(5...)
      } footer: {
        messageFooter
      }
      Section {
        ForEach(Array(model.screenshots.enumerated()), id: \.element.id) { index, screenshot in
          ScreenshotRow(number: index + 1, thumbnail: screenshot.thumbnail) {
            model.remove(screenshot.id)
          }
        }
        if model.phase == .attaching {
          ProgressView("Attaching…")
        } else if model.remainingScreenshots > 0 {
          Button("Attach Screenshots") {
            endEditing()
            choosingScreenshots = true
          }
        }
      } footer: {
        Text(
          "Attach up to \(FeedbackModel.maximumScreenshots) screenshots, which can show your list."
        )
        .foregroundStyle(.muted)
      }
    }
    .photosPicker(
      isPresented: $choosingScreenshots,
      selection: $selection,
      maxSelectionCount: max(model.remainingScreenshots, 1),
      selectionBehavior: .ordered,
      matching: .screenshots
    )
    .onChange(of: selection) { _, items in
      guard !items.isEmpty else { return }
      selection = []
      let loads = items.map { item -> @Sendable () async throws -> Data? in
        { try await item.loadTransferable(type: Data.self) }
      }
      Task { await model.attach(loads) }
    }
    .failureAlert($model.failure)
  }

  @ViewBuilder private var messageFooter: some View {
    let limit = FeedbackModel.maximumMessageLength
    switch model.messageLength {
    case .short:
      EmptyView()
    case .nearLimit(let count):
      Text("\(count) of \(limit) characters")
        .foregroundStyle(.muted)
    case .overLimit(let count):
      Text("\(count) of \(limit) characters. Shorten your message to send it.")
        .foregroundStyle(.danger)
    }
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    switch model.phase {
    case .composing, .attaching:
      ToolbarItem(placement: .cancellationAction) {
        Button("Cancel", systemImage: "xmark", role: .cancel) {
          endEditing()
          dismiss()
        }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Send", systemImage: "paperplane", role: .confirm) {
          endEditing()
          model.send()
        }
        .disabled(!model.canSend)
      }
    case .sent:
      ToolbarItem(placement: .confirmationAction) {
        Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() }
      }
    }
  }
}

// A scroll view rather than ContentUnavailableView, which clips its text at the largest Dynamic
// Type sizes, centered while it fits.
private struct FeedbackSentView: View {
  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 12) {
          Image(systemName: "checkmark.circle")
            .font(.largeTitle)
            .foregroundStyle(.tint)
            .accessibilityHidden(true)
          Text("Thanks for Your Feedback")
            .font(.title2.bold())
          Text("It's on its way, or goes once this phone is back online.")
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
      }
    }
  }
}

// An attached screenshot's preview, with its own Remove button.
private struct ScreenshotRow: View {
  let number: Int
  let thumbnail: CGImage?
  let remove: () -> Void
  @ScaledMetric(relativeTo: .body) private var height = 64.0

  var body: some View {
    HStack(spacing: 12) {
      if let thumbnail {
        Image(decorative: thumbnail, scale: 1)
          .resizable()
          .scaledToFit()
          .frame(height: height)
          .clipShape(.rect(cornerRadius: 6))
      }
      Text("Screenshot \(number)")
      Spacer()
      Button(role: .destructive, action: remove) {
        Image(systemName: "xmark.circle.fill")
          .font(.title2)
          .foregroundStyle(.danger)
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("Remove Screenshot \(number)")
    }
  }
}
