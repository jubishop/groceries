import GroceriesKit
import SwiftUI

// First launch: the person says which of the household's two members they are, which opens the
// list.
struct WelcomeView: View {
  @State private var model: MemberChooser

  init(household: Household) {
    _model = State(initialValue: MemberChooser(household: household))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          ForEach(model.choices) { choice in
            Button(choice.name) { model.choose(choice) }
          }
        } header: {
          Text("Who Are You?")
            .foregroundStyle(.muted)
        } footer: {
          Text(
            "Your purchases and visits are the same on every phone you use. You can change this in "
              + "Settings."
          )
          .foregroundStyle(.muted)
        }
      }
      .navigationTitle("Welcome to Groceries")
      .failureAlert($model.failure)
    }
  }
}

// Settings: who uses this phone, and Send Feedback.
struct SettingsView: View {
  @State private var model: MemberChooser
  // The feedback form's model while its sheet shows.
  @State private var feedback: FeedbackModel?
  private let sender: (any FeedbackSender)?
  private let screens: ScreenTrail

  init(household: Household, feedback sender: (any FeedbackSender)?) {
    _model = State(initialValue: MemberChooser(household: household))
    self.sender = sender
    screens = household.screens
  }

  var body: some View {
    Form {
      Section {
        Picker("Who Are You?", selection: selection) {
          ForEach(model.choices) { choice in
            Text(choice.name).tag(Optional(choice))
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      } header: {
        Text("Who Are You?")
          .foregroundStyle(.muted)
      } footer: {
        Text("Your household sees your name beside the items you add from now on.")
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
    .keyboardSafeSheet(item: $feedback) { form in
      FeedbackView(model: form)
        .recordsScreen(.feedback, in: screens, outcome: { form.outcome })
    }
    .failureAlert($model.failure)
  }

  private var selection: Binding<MemberChooser.Choice?> {
    Binding(
      get: { model.current },
      set: { choice in
        if let choice { model.choose(choice) }
      }
    )
  }
}
