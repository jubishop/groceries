import XCTest

final class LaunchTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // A new phone offers the household's two members and nothing to type, once. After the choice, the
  // app opens straight to the household's one list.
  @MainActor
  func testAsksWhoUsesThePhoneAtFirstLaunchOnlyThenOpensTheList() throws {
    let app = XCUIApplication.groceries()
    XCTAssertTrue(app.navigationBars["Welcome to Groceries"].waitForExistence(timeout: 10))
    XCTAssertEqual(
      app.collectionViews.buttons.allElementsBoundByIndex.map(\.label),
      ["Alex", "Sam"]
    )
    XCTAssertEqual(app.textFields.count, 0)
    try app.performGroceriesAudit()
    app.choose("Sam")
    XCTAssertTrue(app.textFields["Add Item"].exists)
    try app.performGroceriesAudit()
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.contains("Added by Sam"))

    app.terminate()
    let again = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(again.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertFalse(again.buttons["Sam"].exists)
    XCTAssertTrue(again.entry("Milk").waitForExistence(timeout: 10))
  }

  // What was added before the change was the other member's, and stays so.
  @MainActor
  func testSettingsChangesWhoUsesThePhone() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.contains("Added by Alex"))

    app.buttons["Settings"].tap()
    XCTAssertTrue(app.buttons["Alex"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Alex"].isSelected)
    XCTAssertFalse(app.buttons["Sam"].isSelected)
    try app.performGroceriesAudit()
    app.buttons["Sam"].tap()
    XCTAssertTrue(app.buttons["Sam"].wait(for: \.isSelected, toEqual: true, timeout: 10))
    XCTAssertFalse(app.buttons["Alex"].isSelected)
    app.goBack()

    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Eggs").text.contains("Added by Sam"))
    XCTAssertTrue(app.entry("Milk").text.contains("Added by Alex"))
  }

  // iOS can launch the app in the background before the phone's first unlock after a restart, when it
  // can't open its database. It does once someone opens the app.
  @MainActor
  func testALaunchBeforeTheFirstUnlockStillOpensTheList() throws {
    let app = XCUIApplication.groceries(locked: true)
    app.choose("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
  }
}
