import XCTest

final class DragTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // Dragging an entry on the Main List moves it, and it stays there after a relaunch. Tapping,
  // swiping, and scrolling a row still work.
  @MainActor
  func testAnEntryDraggedOnTheMainListStaysThere() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    for name in ["Milk", "Eggs", "Bread", "Tea"] { app.addItem(name) }
    XCTAssertTrue(app.entry("Tea").waitForExistence(timeout: 10))
    XCTAssertEqual(app.entryNames, ["Milk", "Eggs", "Bread", "Tea"])
    app.drag("Tea", onto: "Eggs")
    app.waitForEntries(["Milk", "Tea", "Eggs", "Bread"])
    app.drag("Milk", onto: "Eggs")
    app.waitForEntries(["Tea", "Eggs", "Milk", "Bread"])

    app.entry("Eggs").tap()
    XCTAssertTrue(app.navigationBars["Item Details"].waitForExistence(timeout: 10))
    app.goBack()
    XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))
    app.checkOff("Eggs")
    XCTAssertTrue(app.buttons["In Cart (1)"].exists)
    app.waitForEntries(["Tea", "Milk", "Bread"])
    app.entry("Milk").swipeLeft()
    app.buttons["Remove"].tap()
    app.waitForEntries(["Tea", "Bread"])

    app.terminate()
    // Large enough text that the list outgrows the screen.
    let relaunched = XCUIApplication.groceries(
      fresh: false,
      textSize: .accessibilityExtraExtraExtraLarge
    )
    XCTAssertTrue(relaunched.entry("Tea").waitForExistence(timeout: 10))
    XCTAssertEqual(Array(relaunched.entryNames.prefix(2)), ["Tea", "Bread"])
    let before = relaunched.entry("Tea").frame.minY
    relaunched.entry("Tea").swipeUp()
    XCTAssertTrue(
      !relaunched.entry("Tea").exists || relaunched.entry("Tea").frame.minY < before,
      "The list didn't scroll"
    )
  }

  // Dragging an entry in a store's view moves it there and not on the Main List, and it stays there
  // after a relaunch.
  @MainActor
  func testAnEntryDraggedInAStoresViewStaysThere() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addStore("Market")
    for name in ["Milk", "Eggs", "Bread"] { app.addItem(name) }
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    app.pickView("Market")
    app.drag("Bread", onto: "Milk")
    app.waitForEntries(["Bread", "Milk", "Eggs"])
    app.pickView("Main List")
    app.waitForEntries(["Milk", "Eggs", "Bread"])

    app.terminate()
    let relaunched = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(relaunched.entry("Bread").waitForExistence(timeout: 10))
    XCTAssertEqual(relaunched.entryNames, ["Milk", "Eggs", "Bread"])
    relaunched.pickView("Market")
    relaunched.waitForEntries(["Bread", "Milk", "Eggs"])
  }
}

extension XCUIApplication {
  // Picks an entry up with a long press, drags it to another's place, and lets go. On a busy Mac, iOS
  // can take most of a second to begin the drag, and drops an entry where it was if the finger has
  // stopped by then, so it moves far slower than `.slow`, which passes a row in a fifth of a second.
  @MainActor
  fileprivate func drag(_ name: String, onto other: String) {
    entry(name)
      .press(
        forDuration: 1,
        thenDragTo: entry(other),
        withVelocity: XCUIGestureVelocity(30),
        thenHoldForDuration: 0.5
      )
  }

  // Waits for the list to show these entries, in this order.
  @MainActor
  fileprivate func waitForEntries(_ names: [String], line: UInt = #line) {
    let shown = expectation(names)
    XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed, line: line)
    XCTAssertEqual(entryNames, names, line: line)
  }

  @MainActor
  private func expectation(_ names: [String]) -> XCTestExpectation {
    XCTNSPredicateExpectation(
      predicate: NSPredicate { app, _ in
        MainActor.assumeIsolated { (app as? XCUIApplication)?.entryNames == names }
      },
      object: self
    )
  }
}
