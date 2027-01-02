import XCTest

final class StoreFinderTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // In a store, the list shows its view. A view picked there stays, through a launch too, and once
  // the phone has left, the list shows the Main List. A phone that can't tell where it is changes
  // nothing.
  @MainActor
  func testTheListFollowsTheStoreThePhoneIsIn() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addItem("Salt")
    XCTAssertTrue(app.entry("Salt").waitForExistence(timeout: 10))
    app.addValleyGrocers()

    app.terminate()
    let inside = XCUIApplication.groceries(fresh: false, location: XCUIApplication.valleyGrocers)
    XCTAssertTrue(inside.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))
    inside.pickView("Main List")

    inside.terminate()
    let again = XCUIApplication.groceries(fresh: false, location: XCUIApplication.valleyGrocers)
    XCTAssertTrue(again.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertFalse(again.navigationBars["Valley Grocers"].waitForExistence(timeout: 3))
    again.pickView("Valley Grocers")

    again.terminate()
    let lost = XCUIApplication.groceries(fresh: false, location: "lost")
    XCTAssertTrue(lost.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))
    XCTAssertFalse(lost.navigationBars["Groceries"].waitForExistence(timeout: 3))
    XCTAssertTrue(lost.entry("Salt").exists)

    lost.terminate()
    let away = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(away.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertTrue(away.entry("Salt").waitForExistence(timeout: 10))
  }

  // A phone never asked for its location asks from a screen in place of the list, which then opens.
  @MainActor
  func testTheListOpensOnceTheLocationIsAllowed() throws {
    let app = XCUIApplication.groceries(location: "not-asked")
    app.choose("Alex")
    try app.checkRequirement(
      "Allow Your Location",
      "Groceries needs your location to find the store you're in.",
      button: "Allow Location"
    )
    app.buttons["Allow Location"].tap()
    XCTAssertTrue(app.textFields["Add Item"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["Allow Your Location"].exists)
  }

  // Without the location, or with only the approximate one, the screen says which is missing and
  // leads to iOS Settings. The list is back once the person has allowed it there.
  @MainActor
  func testAMissingPermissionSaysWhereToAllowIt() throws {
    let app = XCUIApplication.groceries(location: "declined")
    app.choose("Alex")
    try app.checkRequirement(
      "Allow Your Location",
      "Groceries can't use your location. In iOS Settings, allow it while using the app.",
      button: "Open iOS Settings"
    )

    app.terminate()
    let rough = XCUIApplication.groceries(fresh: false, location: "approximate")
    try rough.checkRequirement(
      "Turn On Precise Location",
      "Groceries can't tell which store you're in. In iOS Settings, turn on Precise Location.",
      button: "Open iOS Settings"
    )

    rough.terminate()
    let allowed = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(allowed.textFields["Add Item"].waitForExistence(timeout: 10))
    XCTAssertFalse(allowed.buttons["Open iOS Settings"].exists)
  }
}

extension XCUIApplication {
  // Checks the screen that says which permission is missing, in place of the list.
  @MainActor
  fileprivate func checkRequirement(_ title: String, _ message: String, button: String) throws {
    XCTAssertTrue(staticTexts[title].waitForExistence(timeout: 10), title)
    XCTAssertTrue(staticTexts[message].exists, message)
    XCTAssertTrue(buttons[button].exists, button)
    XCTAssertFalse(textFields["Add Item"].exists)
    try performGroceriesAudit()
  }
}
