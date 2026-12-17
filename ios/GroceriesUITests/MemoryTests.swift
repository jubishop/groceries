import XCTest

final class MemoryTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // The list remembers an item's note, suggests the item as its name is typed, and brings the
  // note back when the item is added again.
  @MainActor
  func testRemembersAnItemsNoteAndSuggestsIt() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))

    app.buttons["Remembered Items"].tap()
    app.buttons["Milk"].tap()
    XCTAssertTrue(app.navigationBars["Edit Item"].waitForExistence(timeout: 10))
    let note = app.textFields["Note"]
    note.tap()
    note.typeText("2% organic")
    try app.performGroceriesAudit()
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.navigationBars["Remembered Items"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["2% organic"].exists)
    try app.performGroceriesAudit()
    app.goBack()
    XCTAssertTrue(app.entry("Milk").text.hasPrefix("2% organic."))

    app.entry("Milk").tap()
    XCTAssertTrue(app.buttons["Clear Cart"].waitForExistence(timeout: 10))
    app.buttons["Clear Cart"].tap()
    XCTAssertTrue(app.buttons["Clear Cart"].waitForNonExistence(timeout: 10))

    let field = app.textFields["Add an Item"]
    field.tap()
    field.typeText("mi")
    let suggestion = app.buttons["Add Milk"]
    XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
    suggestion.tap()
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.hasPrefix("2% organic."))
    XCTAssertEqual(field.text, "Add an Item")
    XCTAssertFalse(suggestion.exists)
  }

  @MainActor
  func testRenamesAnItemAndConfirmsAMerge() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    app.addItem("Milk")
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))

    app.buttons["Remembered Items"].tap()
    app.buttons["Milk"].tap()
    app.textFields["Name"].replaceText("Oat Milk")
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["Oat Milk"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Milk"].exists)
    app.goBack()
    XCTAssertTrue(app.entry("Oat Milk").waitForExistence(timeout: 10))
    XCTAssertFalse(app.entry("Milk").exists)

    app.buttons["Remembered Items"].tap()
    app.buttons["Oat Milk"].tap()
    app.textFields["Name"].replaceText("eggs")
    app.navigationBars.buttons["Save"].tap()
    let merge = app.alerts["Merge with \u{201C}Eggs\u{201D}?"]
    XCTAssertTrue(merge.waitForExistence(timeout: 10))
    merge.buttons["Cancel"].tap()
    XCTAssertTrue(app.navigationBars["Edit Item"].exists)
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(merge.waitForExistence(timeout: 10))
    merge.buttons["Merge"].tap()
    XCTAssertTrue(app.navigationBars["Remembered Items"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["eggs"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Oat Milk"].exists)
    XCTAssertFalse(app.buttons["Eggs"].exists)
  }

  @MainActor
  func testForgettingAnItemTakesItOffTheListAndOutOfSuggestions() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.createList("Weekly")
    app.openList("Weekly")
    app.addItem("Milk")
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))

    app.buttons["Remembered Items"].tap()
    let eggs = app.buttons["Eggs"]
    XCTAssertTrue(eggs.waitForExistence(timeout: 10))
    eggs.swipeLeft()
    app.buttons["Forget"].tap()
    XCTAssertTrue(eggs.waitForNonExistence(timeout: 10))

    app.buttons["Milk"].tap()
    app.buttons["Forget Item"].tap()
    let forget = app.alerts["Forget \u{201C}Milk\u{201D}?"]
    XCTAssertTrue(forget.waitForExistence(timeout: 10))
    forget.buttons["Forget"].tap()
    XCTAssertTrue(app.staticTexts["No Remembered Items"].waitForExistence(timeout: 10))
    try app.performGroceriesAudit()
    app.goBack()

    XCTAssertFalse(app.entry("Milk").exists)
    XCTAssertFalse(app.entry("Eggs").exists)
    let field = app.textFields["Add an Item"]
    field.tap()
    field.typeText("Egg")
    XCTAssertFalse(app.buttons["Add Eggs"].waitForExistence(timeout: 2))
  }
}
