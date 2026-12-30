import XCTest

final class EntryTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testTheCircleMovesAnEntryToTheCollapsedCartAndBack() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addItem("Milk")
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    try app.performGroceriesAudit()

    app.checkOff("Milk")
    let cart = app.buttons["In Cart (1)"]
    XCTAssertTrue(cart.exists)
    XCTAssertTrue(app.entry("Eggs").exists)
    // The cart is at the bottom of the list.
    XCTAssertGreaterThan(cart.frame.minY, app.entry("Eggs").frame.maxY)

    cart.tap()
    XCTAssertTrue(app.cartEntry("Milk").waitForExistence(timeout: 10))
    try app.performGroceriesAudit(pushedOff: ["Clear Cart"])
    app.backToListButton("Milk").tap()
    XCTAssertTrue(cart.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.cartButton("Milk").exists)
  }

  // A checked entry's circle fills where it is while the cart already counts it, and another tap
  // empties it again. Clear Cart takes it before its row has left.
  @MainActor
  func testACheckedEntryKeepsItsPlaceWhileItWaits() throws {
    let app = XCUIApplication.groceries(checkedWait: 600)
    app.choose("Alex")
    app.addItem("Milk")
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    app.cartButton("Milk").tap()
    XCTAssertTrue(app.backToListButton("Milk").waitForExistence(timeout: 10))
    let cart = app.buttons["In Cart (1)"]
    XCTAssertTrue(cart.waitForExistence(timeout: 10))
    XCTAssertEqual(app.entryNames, ["Milk", "Eggs"])
    try app.performGroceriesAudit(pushedOff: ["In Cart (1)", "Clear Cart"])

    app.backToListButton("Milk").tap()
    XCTAssertTrue(cart.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.cartButton("Milk").exists)
    XCTAssertEqual(app.entryNames, ["Milk", "Eggs"])

    app.cartButton("Milk").tap()
    XCTAssertTrue(cart.waitForExistence(timeout: 10))
    app.buttons["Clear Cart"].tap()
    XCTAssertTrue(cart.waitForNonExistence(timeout: 10))
    XCTAssertEqual(app.entryNames, ["Eggs"])
  }

  // Tapping an entry opens its item's details rather than moving it to the cart.
  @MainActor
  func testTappingAnEntryEditsItsDetails() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))

    app.entry("Milk").tap()
    XCTAssertTrue(app.navigationBars["Item Details"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.textFields["Name"].text, "Milk")
    XCTAssertTrue(app.staticTexts["Not bought yet"].exists)
    let note = app.textFields["Note"]
    note.tap()
    note.typeText("2%")
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.hasPrefix("2%."))
    XCTAssertFalse(app.buttons["In Cart (1)"].exists)
  }

  @MainActor
  func testClearCartRemovesTheCartsEntriesAndRecordsTheirPurchases() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    for name in ["Milk", "Eggs", "Bread"] { app.addItem(name) }
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    app.checkOff("Milk")
    XCTAssertTrue(app.buttons["In Cart (1)"].exists)
    app.checkOff("Eggs")
    XCTAssertTrue(app.buttons["In Cart (2)"].exists)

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
    XCTAssertEqual(app.buttons["Bread"].text, "")
    XCTAssertEqual(app.buttons["Milk"].text, "Last bought today by Alex")
    XCTAssertEqual(app.buttons["Eggs"].text, "Last bought today by Alex")
  }

  // Swiping an entry on the list or in the cart removes it with no purchase, and adding its name
  // again brings it back.
  @MainActor
  func testRemovingAnEntryTakesItOffTheListWithoutAPurchase() {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    for name in ["Milk", "Eggs", "Bread"] { app.addItem(name) }
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    app.entry("Milk").swipeLeft()
    app.buttons["Remove"].tap()
    XCTAssertTrue(app.entry("Milk").waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.entry("Eggs").exists)

    app.checkOff("Eggs")
    let cart = app.buttons["In Cart (1)"]
    XCTAssertTrue(cart.exists)
    cart.tap()
    XCTAssertTrue(app.cartEntry("Eggs").waitForExistence(timeout: 10))
    app.cartEntry("Eggs").swipeLeft()
    app.buttons["Remove"].tap()
    XCTAssertTrue(app.cartEntry("Eggs").waitForNonExistence(timeout: 10))
    XCTAssertTrue(cart.waitForNonExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Clear Cart"].exists)
    XCTAssertTrue(app.entry("Bread").exists)

    app.buttons["Remembered Items"].tap()
    for name in ["Bread", "Eggs", "Milk"] {
      XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 10), name)
      XCTAssertEqual(app.buttons[name].text, "", name)
    }
    app.goBack()
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    XCTAssertTrue(app.cartButton("Eggs").exists)
  }

  @MainActor
  func testAddingAnItemAlreadyOnTheListSaysSo() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.addItem(" milk")
    XCTAssertTrue(app.staticTexts["Milk is already on the list."].waitForExistence(timeout: 10))
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Milk'")).count, 1)
    try app.performGroceriesAudit()
  }

  // The add field's check key puts the keyboard away with nothing typed and after adding an item, and
  // so does tapping a suggestion.
  @MainActor
  func testFinishingWithTheAddFieldClosesTheKeyboard() {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    let field = app.textFields["Add Item"]
    let check = app.keyboards.buttons["Done"]
    field.tap()
    XCTAssertTrue(check.waitForExistence(timeout: 10))
    check.tap()
    app.waitForKeyboardToClose(forGood: true)

    field.tap()
    field.typeText("Milk")
    check.tap()
    app.waitForKeyboardToClose(forGood: true)
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))

    app.buy("Milk")
    field.tap()
    field.typeText("mi")
    let suggestion = app.buttons["Add Milk"]
    XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
    suggestion.tap()
    app.waitForKeyboardToClose(forGood: true)
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertEqual(field.text, "Add Item")
  }

  // Entries read Today, Yesterday, then a calendar date, each with the time they were added. In the
  // cart they read who checked them off and when instead, until they are moved back. Adding an entry in
  // the cart moves it back as a new addition.
  @MainActor
  func testEntriesShowWhenTheyWereAddedAndCheckedOff() throws {
    let added = try XCTUnwrap(
      Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 12))
    )
    let app = XCUIApplication.groceries(now: added)
    app.choose("Alex")
    app.addItem("Milk")
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertEqual(app.entry("Milk").text, "Added by Alex, Today, \(added.rowTime)")

    app.terminate()
    let nextDay = XCUIApplication.groceries(fresh: false, now: added.addingTimeInterval(86_400))
    XCTAssertTrue(nextDay.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertEqual(nextDay.entry("Milk").text, "Added by Alex, Yesterday, \(added.rowTime)")

    nextDay.terminate()
    let later = added.addingTimeInterval(30 * 86_400 + 3_600)
    let app2 = XCUIApplication.groceries(fresh: false, now: later)
    XCTAssertTrue(app2.entry("Milk").waitForExistence(timeout: 10))
    let add = "Added by Alex, \(added.rowDayAndTime)"
    XCTAssertEqual(app2.entry("Milk").text, add)

    app2.checkOff("Milk")
    app2.buttons["In Cart (1)"].tap()
    XCTAssertTrue(
      app2.cartEntry("Milk").waitForValue("Checked off by Alex, Today, \(later.rowTime)")
    )
    app2.backToListButton("Milk").tap()
    XCTAssertTrue(app2.entry("Milk").waitForValue(add))

    app2.cartButton("Milk").tap()
    XCTAssertTrue(app2.buttons["In Cart (1)"].waitForExistence(timeout: 10))
    app2.addItem("Milk")
    XCTAssertTrue(app2.buttons["In Cart (1)"].waitForNonExistence(timeout: 10))
    XCTAssertEqual(app2.entry("Milk").text, "Added by Alex, Today, \(later.rowTime)")
    XCTAssertEqual(app2.entry("Eggs").text, add)
    // A new addition goes after the entries added before it.
    XCTAssertGreaterThan(app2.entry("Milk").frame.minY, app2.entry("Eggs").frame.minY)
  }
}
