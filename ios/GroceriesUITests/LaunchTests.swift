import XCTest

final class LaunchTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // After the name, the app opens straight to the household's one list.
  @MainActor
  func testAsksForANameAtFirstLaunchOnlyThenOpensTheList() throws {
    let app = XCUIApplication.groceries()
    XCTAssertTrue(app.navigationBars["Welcome to Groceries"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.navigationBars.buttons["Continue"].isEnabled)
    try app.performGroceriesAudit()
    app.enterName("Alex")
    XCTAssertTrue(app.textFields["Add Item"].exists)
    try app.performGroceriesAudit()
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))

    app.terminate()
    let again = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(again.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertFalse(again.textFields["Your Name"].exists)
    XCTAssertTrue(again.entry("Milk").waitForExistence(timeout: 10))
  }

  @MainActor
  func testEntriesShowTheirMembersCurrentName() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.contains("Added by Alex"))

    app.buttons["Settings"].tap()
    let field = app.textFields["Your Name"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    XCTAssertEqual(field.text, "Alex")
    XCTAssertFalse(app.navigationBars.buttons["Save"].isEnabled)
    try app.performGroceriesAudit()
    field.replaceText("Sam")
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.textFields["Your Name"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.textFields["Your Name"].text, "Sam")
    app.goBack()

    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.contains("Added by Sam"))
  }
}
