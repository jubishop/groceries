import GroceriesKit
import SwiftUI

extension View {
  // Records this screen as it opens and as the person leaves it. `subject` is what it is about, such as
  // an item. One that another screen can cover stays open while `isOpen` says so, and a form says how
  // the person left it.
  func recordsScreen(
    _ screen: ScreenTrail.Screen,
    showing subject: UUID? = nil,
    in trail: ScreenTrail?,
    isOpen: @escaping () -> Bool = { false },
    outcome: @escaping () -> FormOutcome? = { nil }
  ) -> some View {
    modifier(
      ScreenRecorder(
        trail: trail,
        screen: screen,
        subject: subject,
        isOpen: isOpen,
        outcome: outcome
      )
    )
  }
}

private struct ScreenRecorder: ViewModifier {
  let trail: ScreenTrail?
  let screen: ScreenTrail.Screen
  let subject: UUID?
  let isOpen: () -> Bool
  let outcome: () -> FormOutcome?
  @State private var id = UUID()

  func body(content: Content) -> some View {
    content
      .onAppear {
        trail?.appeared(id, screen, showing: subject, isOpen: isOpen, outcome: outcome)
      }
      .onDisappear { trail?.disappeared(id) }
  }
}
