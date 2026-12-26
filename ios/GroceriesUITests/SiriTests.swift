import AppIntentsTesting
import XCTest

// Runs the app's intent from outside its process, as Siri does. In an app that is running already, it
// reaches the fakes the app launched with.
final class SiriTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testAddsItemsWhileTheAppIsInTheBackground() async throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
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

  // Before anyone says who uses the phone, the intent fails with an answer that says what to do.
  @MainActor
  func testAsksWhoUsesThePhoneFirst() async throws {
    let app = XCUIApplication.groceries()
    XCTAssertTrue(app.navigationBars["Welcome to Groceries"].waitForExistence(timeout: 10))
    await assertAsksWhoUsesThePhone()
  }

  // iOS launches the app for the intent, without the fake server. With nobody chosen, the intent answers
  // before anything could sync.
  @MainActor
  func testAnswersFromAnAppThatIOSLaunchesInTheBackground() async throws {
    let app = XCUIApplication.groceries()
    XCTAssertTrue(app.navigationBars["Welcome to Groceries"].waitForExistence(timeout: 10))
    app.terminate()
    await assertAsksWhoUsesThePhone()
    XCTAssertEqual(app.state, .runningBackground)
  }

  private func assertAsksWhoUsesThePhone() async {
    do {
      try await addItems(["Milk"])
      XCTFail("The intent added an item before anyone was chosen.")
    } catch {
      XCTAssertTrue(
        String(describing: error).contains("Open Groceries and choose who you are first."),
        String(describing: error)
      )
    }
  }

  private func addItems(_ names: [String]) async throws {
    let intents = IntentDefinitions(bundleIdentifier: "com.artisanalsoftware.Groceries.dev").intents
    try await intents["AddItemsIntent"].makeIntent(items: names).run()
  }
}
