import AppIntents
import Testing

@testable import Groceries

struct AddItemsIntentTests {
  // Adding works while the iPhone is locked, and never brings the app to the screen.
  @Test func runsOnALockedPhoneInTheBackground() {
    #expect(AddItemsIntent.authenticationPolicy == .alwaysAllowed)
    #expect(AddItemsIntent.supportedModes == .background)
  }
}
