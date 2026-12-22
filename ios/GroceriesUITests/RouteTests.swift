import XCTest

final class RouteTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // A trip through a store teaches its view the order things were picked up in, which it shows the
  // next time, with new items last. All keeps the order they were added in.
  @MainActor
  func testAStoresViewFollowsTheLastTrip() throws {
    let app = XCUIApplication.groceries(location: XCUIApplication.valleyGrocers)
    app.enterName("Alex")
    app.addValleyGrocers()
    app.buttons["Settings"].tap()
    let finding = app.switches["Show the Store I'm In"]
    XCTAssertTrue(finding.waitForExistence(timeout: 10))
    finding.switches.firstMatch.tap()
    app.goBack()
    XCTAssertTrue(app.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))

    for name in ["Bread", "Milk", "Eggs"] { app.addItem(name) }
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    XCTAssertEqual(app.entryNames, ["Bread", "Milk", "Eggs"])
    for name in ["Eggs", "Milk", "Bread"] {
      let button = app.cartButton(name)
      button.tap()
      XCTAssertTrue(button.waitForNonExistence(timeout: 10), name)
      // Taps within two seconds of each other are one place in the store.
      Thread.sleep(forTimeInterval: 2)
    }
    app.buttons["Clear Cart"].tap()
    XCTAssertTrue(app.buttons["Clear Cart"].waitForNonExistence(timeout: 10))

    for name in ["Tea", "Bread", "Milk", "Eggs"] { app.addItem(name) }
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    XCTAssertEqual(app.entryNames, ["Eggs", "Milk", "Bread", "Tea"])
    app.pickView("All")
    XCTAssertEqual(app.entryNames, ["Tea", "Bread", "Milk", "Eggs"])
  }
}
