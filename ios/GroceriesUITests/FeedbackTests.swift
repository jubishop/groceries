import XCTest

final class FeedbackTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testSendsFeedbackFromSettings() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.buttons["Settings"].tap()
    let open = app.buttons["Send Feedback"]
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    open.tap()
    let bar = app.navigationBars["Send Feedback"]
    XCTAssertTrue(bar.waitForExistence(timeout: 10))
    XCTAssertFalse(bar.buttons["Send"].isEnabled)
    XCTAssertTrue(app.buttons["Attach Screenshots"].exists)
    try app.performGroceriesAudit()

    let message = app.textFields["Your Feedback"]
    message.tap()
    message.typeText("The cart is hard to find")
    // Still found by its name, which VoiceOver reads.
    XCTAssertEqual(message.label, "Your Feedback")
    bar.buttons["Send"].tap()
    XCTAssertTrue(app.staticTexts["Thanks for Your Feedback"].waitForExistence(timeout: 10))
    try app.performGroceriesAudit()
    bar.buttons["Done"].tap()
    XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
  }
}
