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

// Settings: the person's name, which every entry they added shows, and Send Feedback.
struct SettingsView: View {
  @State private var model: NameModel
  // The feedback form's model while its sheet shows.
  @State private var feedback: FeedbackModel?
  private let sender: (any FeedbackSender)?
  private let screens: ScreenTrail

  init(household: Household, memberName: String, feedback sender: (any FeedbackSender)?) {
    _model = State(initialValue: NameModel(household: household, current: memberName))
    self.sender = sender
    screens = household.screens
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
      Section {
        // Text alone, like Clear Cart, since an icon beside it can clip at the largest text sizes.
        Button("Send Feedback") {
          feedback = FeedbackModel(sender: sender, screens: screens)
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
    .keyboardSafeSheet(item: $feedback) { form in
      FeedbackView(model: form)
        .recordsScreen(.feedback, in: screens, outcome: { form.outcome })
    }
    .failureAlert($model.failure)
  }

  private func save() {
    endEditing()
    model.save()
  }
}
