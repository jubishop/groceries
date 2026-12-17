import XCTest

final class ListsTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testCreatesRenamesReordersAndDeletesLists() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.createList("Costco")
    app.createList("Hardware")
    XCTAssertEqual(app.listNames, ["Weekly", "Costco", "Hardware"])
    try app.performGroceriesAudit()

    app.buttons["Hardware"].swipeLeft()
    app.buttons["Rename"].tap()
    let rename = app.alerts["Rename List"]
    XCTAssertTrue(rename.waitForExistence(timeout: 10))
    rename.textFields.firstMatch.replaceText("Target")
    rename.buttons["Rename"].tap()
    XCTAssertTrue(app.buttons["Target"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.listNames, ["Weekly", "Costco", "Target"])

    app.navigationBars["Groceries"].buttons["Edit"].tap()
    let handle = app.buttons["Reorder Target"]
    XCTAssertTrue(handle.waitForExistence(timeout: 10))
    handle.press(forDuration: 0.5, thenDragTo: app.buttons["Reorder Weekly"])
    app.navigationBars["Groceries"].buttons["Done"].tap()
    XCTAssertEqual(app.listNames, ["Target", "Weekly", "Costco"])

    app.buttons["Costco"].swipeLeft()
    app.buttons["Delete"].tap()
    let delete = app.alerts["Delete \u{201C}Costco\u{201D}?"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    XCTAssertTrue(
      delete.staticTexts["This also deletes its sections, remembered items, and entries."].exists
    )
    delete.buttons["Cancel"].tap()
    XCTAssertEqual(app.listNames, ["Target", "Weekly", "Costco"])
    app.buttons["Costco"].swipeLeft()
    app.buttons["Delete"].tap()
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    delete.buttons["Delete"].tap()
    XCTAssertTrue(app.buttons["Costco"].waitForNonExistence(timeout: 10))
    XCTAssertEqual(app.listNames, ["Target", "Weekly"])

    // The order and names last.
    app.terminate()
    let again = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(again.buttons["Target"].waitForExistence(timeout: 10))
    XCTAssertEqual(again.listNames, ["Target", "Weekly"])
  }

  @MainActor
  func testDeletingAListDeletesItsEntriesAndMemory() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.goBack()
    app.buttons["Weekly"].swipeLeft()
    app.buttons["Delete"].tap()
    let delete = app.alerts["Delete \u{201C}Weekly\u{201D}?"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    delete.buttons["Delete"].tap()
    XCTAssertTrue(app.staticTexts["No Lists"].waitForExistence(timeout: 10))

    // A new list of the same name starts empty.
    app.createList("Weekly")
    app.openList("Weekly")
    XCTAssertFalse(app.entry("Milk").exists)
    app.buttons["Remembered Items"].tap()
    XCTAssertTrue(app.staticTexts["No Remembered Items"].waitForExistence(timeout: 10))
  }
}

extension XCUIApplication {
  // The lists' names, top to bottom.
  @MainActor
  var listNames: [String] {
    collectionViews.firstMatch.cells.allElementsBoundByIndex
      .sorted { $0.frame.minY < $1.frame.minY }
      .map { $0.buttons.firstMatch.label }
  }
}
