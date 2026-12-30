import XCTest

final class VisitTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // A store's page lists the visits there, each with its day and time, who went, and how many items
  // were bought. One opens to its items, each with when it was checked off, and an item to its details,
  // while the page keeps what the person has changed.
  @MainActor
  func testAStoresPageListsItsVisitsAndOpensOne() throws {
    // Noon in San Francisco on June 1, 2026.
    let first = Date(timeIntervalSince1970: 1_780_340_400)
    let away = XCUIApplication.groceries(now: first)
    away.choose("Alex")
    away.addValleyGrocers()
    away.openStores()
    away.storeRow("Valley Grocers").tap()
    XCTAssertTrue(away.staticTexts["Not visited yet"].waitForExistence(timeout: 10))
    away.terminate()

    let shopping = XCUIApplication.groceries(
      fresh: false,
      now: first,
      location: XCUIApplication.valleyGrocers
    )
    XCTAssertTrue(shopping.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))
    for name in ["Milk", "Eggs"] { shopping.addItem(name) }
    XCTAssertTrue(shopping.entry("Eggs").waitForExistence(timeout: 10))
    shopping.buy("Milk")
    shopping.terminate()

    let theNextDay = first.addingTimeInterval(86_400 + 3_600)
    let home = XCUIApplication.groceries(fresh: false, now: theNextDay)
    XCTAssertTrue(home.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertTrue(home.entry("Eggs").waitForExistence(timeout: 10))
    home.buy("Eggs")
    home.terminate()

    let second = first.addingTimeInterval(7 * 86_400)
    let app = XCUIApplication.groceries(
      fresh: false,
      now: second,
      location: XCUIApplication.valleyGrocers
    )
    XCTAssertTrue(app.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))
    app.openStores()
    app.storeRow("Valley Grocers").tap()
    XCTAssertTrue(app.staticTexts["Visited 2 times"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["About every 7 days"].exists)
    // VoiceOver reads each visit as one element, newest first. The texts within one match too, after it.
    let arrival = first.rowDayAndTime
    let visit = app.buttons[arrival]
    let latest = "Today, \(second.rowTime)"
    let today = app.staticTexts[latest].firstMatch
    XCTAssertEqual(visit.text, "Alex, 2 items")
    XCTAssertEqual(today.text, "Alex, No items")
    XCTAssertFalse(app.buttons[latest].exists)
    XCTAssertLessThan(today.frame.minY, visit.frame.minY)

    app.buttons["Remove Address"].tap()
    XCTAssertTrue(app.buttons["Choose Address"].waitForExistence(timeout: 10))
    try app.performGroceriesAudit(
      pushedOff: [
        "Visits", "Visited 2 times", "About every 7 days", latest, arrival, "Delete Store",
      ]
    )
    app.textFields["Name"].replaceText("Valley Market")
    visit.tap()
    XCTAssertTrue(app.navigationBars[arrival].waitForExistence(timeout: 10))
    let milk = app.buttons["Milk"]
    let eggs = app.buttons["Eggs"]
    XCTAssertEqual(milk.text, "Checked off by Alex, \(first.rowTime)")
    XCTAssertEqual(eggs.text, "Checked off by Alex, \(theNextDay.rowDayAndTime)")
    try app.performGroceriesAudit()
    milk.tap()
    XCTAssertTrue(app.navigationBars["Item Details"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.textFields["Name"].text, "Milk")
    app.goBack()
    XCTAssertTrue(app.navigationBars[arrival].waitForExistence(timeout: 10))
    app.goBack()
    XCTAssertTrue(app.navigationBars["Store"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.textFields["Name"].text, "Valley Market")
    XCTAssertTrue(app.buttons["Choose Address"].exists)
    XCTAssertTrue(app.navigationBars.buttons["Save"].isEnabled)
  }
}
