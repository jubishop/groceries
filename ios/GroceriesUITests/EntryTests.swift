import XCTest

final class EntryTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testCheckingMovesAnEntryToTheCollapsedCartAndBack() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    app.addItem("Milk")
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    try app.performGroceriesAudit()

    app.entry("Milk").tap()
    let cart = app.buttons["In Cart (1)"]
    XCTAssertTrue(cart.waitForExistence(timeout: 10))
    XCTAssertFalse(app.entry("Milk").exists)
    XCTAssertTrue(app.entry("Eggs").exists)
    // The cart is at the bottom of the list.
    XCTAssertGreaterThan(cart.frame.minY, app.entry("Eggs").frame.maxY)

    cart.tap()
    let milk = app.entry("Milk")
    XCTAssertTrue(milk.waitForExistence(timeout: 10))
    XCTAssertTrue(milk.isSelected)
    try app.performGroceriesAudit()
    milk.tap()
    XCTAssertTrue(cart.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").exists)
    XCTAssertFalse(app.entry("Milk").isSelected)
  }

  @MainActor
  func testClearCartRemovesTheCartsEntriesAndTheListRemembersThem() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    for name in ["Milk", "Eggs", "Bread"] { app.addItem(name) }
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    app.entry("Milk").tap()
    XCTAssertTrue(app.buttons["In Cart (1)"].waitForExistence(timeout: 10))
    app.entry("Eggs").tap()
    XCTAssertTrue(app.buttons["In Cart (2)"].waitForExistence(timeout: 10))

    app.buttons["Clear Cart"].tap()
    XCTAssertTrue(app.buttons["In Cart (2)"].waitForNonExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Clear Cart"].exists)
    XCTAssertTrue(app.entry("Bread").exists)
    XCTAssertFalse(app.entry("Milk").exists)
    XCTAssertFalse(app.entry("Eggs").exists)

    app.buttons["Remembered Items"].tap()
    for name in ["Bread", "Eggs", "Milk"] {
      XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 10), name)
    }
  }

  @MainActor
  func testAddingAnItemAlreadyOnTheListSaysSo() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.addItem(" milk")
    XCTAssertTrue(app.staticTexts["Milk is already on the list."].waitForExistence(timeout: 10))
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Milk'")).count, 1)
    try app.performGroceriesAudit()
  }

  // Entries read Today, Yesterday, then a calendar date, and adding an entry in the cart moves it
  // back to the list as a new addition.
  @MainActor
  func testEntriesShowWhenTheyWereAdded() throws {
    let added = try XCTUnwrap(
      Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 12))
    )
    let app = XCUIApplication.groceries(now: added)
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    app.addItem("Milk")
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.hasSuffix("Added by Alex, Today"))

    app.terminate()
    let nextDay = XCUIApplication.groceries(fresh: false, now: added.addingTimeInterval(86_400))
    nextDay.openList("Weekly")
    XCTAssertTrue(nextDay.entry("Milk").text.hasSuffix("Added by Alex, Yesterday"))

    nextDay.terminate()
    let later = added.addingTimeInterval(30 * 86_400)
    let app2 = XCUIApplication.groceries(fresh: false, now: later)
    app2.openList("Weekly")
    let date = added.formatted(.dateTime.month(.abbreviated).day())
    XCTAssertTrue(app2.entry("Milk").text.hasSuffix("Added by Alex, \(date)"))

    app2.entry("Milk").tap()
    XCTAssertTrue(app2.buttons["In Cart (1)"].waitForExistence(timeout: 10))
    app2.addItem("Milk")
    XCTAssertTrue(app2.buttons["In Cart (1)"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(app2.entry("Milk").text.hasSuffix("Added by Alex, Today"))
    XCTAssertTrue(app2.entry("Eggs").text.hasSuffix("Added by Alex, \(date)"))
    // A new addition goes after the entries added before it.
    XCTAssertGreaterThan(app2.entry("Milk").frame.minY, app2.entry("Eggs").frame.minY)
  }
}
