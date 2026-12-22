import GroceriesKit
import SwiftUI

// First launch: the person enters the name the household sees beside the items they add.
struct WelcomeView: View {
  @State private var model: NameModel
  @FocusState private var focused: Bool

  init(household: Household) {
    _model = State(initialValue: NameModel(household: household))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Your Name", text: $model.draft)
            .textContentType(.name)
            .submitLabel(.continue)
            .focused($focused)
            .onSubmit(save)
        } footer: {
          Text("Everyone in the household sees your name beside the items you add.")
            .foregroundStyle(.muted)
        }
      }
      .navigationTitle("Welcome to Groceries")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Continue", systemImage: "checkmark", role: .confirm, action: save)
            .disabled(!model.canSave)
        }
      }
      .failureAlert($model.failure)
    }
    // The screen shows only until a name is saved, so its field takes focus as it opens.
    .onAppear { focused = true }
  }

  private func save() {
    endEditing()
    model.save()
  }
}

// Settings: the person's name, which every entry they added shows, whether the list follows the store
// the phone is in, and Send Feedback.
struct SettingsView: View {
  @State private var model: NameModel
  private let storeFinder: StoreFinder
  // The feedback form's model while its sheet shows.
  @State private var feedback: FeedbackModel?
  private let sender: (any FeedbackSender)?

  init(
    household: Household,
    memberName: String,
    storeFinder: StoreFinder,
    feedback sender: (any FeedbackSender)?
  ) {
    _model = State(initialValue: NameModel(household: household, current: memberName))
    self.storeFinder = storeFinder
    self.sender = sender
  }

  var body: some View {
    Form {
      Section {
        TextField("Your Name", text: $model.draft)
          .textContentType(.name)
          .submitLabel(.done)
          .onSubmit(save)
      } footer: {
        Text("Everyone in the household sees your name beside the items you add.")
          .foregroundStyle(.muted)
      }
      StoreFinderSection(finder: storeFinder)
      Section {
        // Text alone, like Clear Cart, since an icon beside it can clip at the largest text sizes.
        Button("Send Feedback") {
          feedback = FeedbackModel(sender: sender)
        }
      } footer: {
        Text("Tell us what works, what doesn't, and what you'd like Groceries to do.")
          .foregroundStyle(.muted)
      }
    }
    .navigationTitle("Settings")
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Save", systemImage: "checkmark", role: .confirm, action: save)
          .disabled(!model.canSave)
      }
    }
    .keyboardSafeSheet(item: $feedback) { FeedbackView(model: $0) }
    .failureAlert($model.failure)
  }

  private func save() {
    endEditing()
    model.save()
  }
}

// The switch for showing the view of the store the phone is in, and when it can't work, why, with a
// button toward what would let it.
private struct StoreFinderSection: View {
  @Bindable var finder: StoreFinder
  @Environment(\.openURL) private var openURL

  var body: some View {
    Section {
      Toggle(
        "Show the Store I'm In",
        isOn: Binding(
          get: { finder.status != .off },
          set: { on in
            // Before the location question can show over a keyboard.
            endEditing()
            finder.setOn(on)
          }
        )
      )
      .failureAlert($finder.failure)
      switch finder.status {
      case .off, .on:
        EmptyView()
      case .notAsked:
        Button("Allow Location") {
          endEditing()
          finder.askForLocation()
        }
      case .declined, .approximate:
        Button("Open iOS Settings") {
          guard let settings = URL(string: UIApplication.openSettingsURLString) else { return }
          openURL(settings)
        }
      }
    } footer: {
      Text(explanation)
        .foregroundStyle(.muted)
    }
  }

  private var explanation: String {
    switch finder.status {
    case .off, .on:
      "In a store that has an address, the list shows that store's view, then All once you leave."
    case .notAsked:
      "Groceries needs your location to find the store you're in."
    case .declined:
      "Groceries can't use your location. In iOS Settings, allow it while using the app."
    case .approximate:
      "Groceries can't tell which store you're in. In iOS Settings, turn on Precise Location."
    }
  }
}
