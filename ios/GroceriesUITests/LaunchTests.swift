import XCTest

final class LaunchTests: XCTestCase {
  @MainActor
  func testOpensToItsLists() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["No Lists"].exists)
    try app.performGroceriesAudit()
  }
}
