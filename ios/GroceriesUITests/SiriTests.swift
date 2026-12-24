import AppIntentsTesting
import XCTest

// Runs the app's intent from outside its process, as Siri does. The app is running already, so the
// intent reaches the fakes it launched with.
final class SiriTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testAddsItemsWhileTheAppIsInTheBackground() async throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addItem("Bread")
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))

    try await addItems(["milk", "eggs", "bread"])
    XCTAssertEqual(app.state, .runningBackground)
    app.activate()
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertEqual(app.entryNames, ["Bread", "Milk", "Eggs"])
  }

  // Before a name has been entered, the intent fails with an answer that says what to do.
  @MainActor
  func testAsksForANameFirst() async throws {
    let app = XCUIApplication.groceries()
    XCTAssertTrue(app.navigationBars["Welcome to Groceries"].waitForExistence(timeout: 10))
    do {
      try await addItems(["Milk"])
      XCTFail("The intent added an item before a name was entered.")
    } catch {
      XCTAssertTrue(
        String(describing: error).contains("Open Groceries and enter your name first."),
        String(describing: error)
      )
    }
  }

  private func addItems(_ names: [String]) async throws {
    let intents = IntentDefinitions(bundleIdentifier: "com.artisanalsoftware.Groceries.dev").intents
    try await intents["AddItemsIntent"].makeIntent(items: names).run()
  }
}
