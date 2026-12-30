import XCTest

final class MemoryTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // The details button beside the add field opens a form for the typed name, which adds the item
  // with its note.
  @MainActor
  func testAddsAnItemWithItsDetails() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    let field = app.textFields["Add Item"]
    field.tap()
    field.typeText("Milk")
    app.buttons["Add with Details"].tap()
    XCTAssertTrue(app.navigationBars["New Item"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.textFields["Name"].text, "Milk")
    try app.performGroceriesAudit()
    app.navigationBars.buttons["Cancel"].tap()
    XCTAssertTrue(app.navigationBars["New Item"].waitForNonExistence(timeout: 10))
    XCTAssertEqual(field.text, "Milk")
    XCTAssertFalse(app.entry("Milk").exists)

    app.buttons["Add with Details"].tap()
    XCTAssertTrue(app.navigationBars["New Item"].waitForExistence(timeout: 10))
    let note = app.textFields["Note"]
    note.tap()
    note.typeText("2% organic")
    // Still found by its name, which VoiceOver reads.
    XCTAssertEqual(note.label, "Note")
    app.navigationBars.buttons["Add"].tap()
    XCTAssertTrue(app.navigationBars["New Item"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.hasPrefix("2% organic."))
    XCTAssertEqual(field.text, "Add Item")
  }

  // The household remembers an item's note, suggests the item as its name is typed, and brings
  // the note back when the item is added again.
  @MainActor
  func testRemembersAnItemsNoteAndSuggestsIt() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))

    app.buttons["Remembered Items"].tap()
    app.buttons["Milk"].tap()
    XCTAssertTrue(app.navigationBars["Item Details"].waitForExistence(timeout: 10))
    // Before the keyboard covers the lower rows, whose contrast the audit would read through it.
    try app.performGroceriesAudit()
    let note = app.textFields["Note"]
    note.tap()
    note.typeText("2% organic")
    // Still found by its name, which VoiceOver reads.
    XCTAssertEqual(note.label, "Note")
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.navigationBars["Remembered Items"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.buttons["Milk"].text, "2% organic")
    try app.performGroceriesAudit()
    app.goBack()
    XCTAssertTrue(app.entry("Milk").text.hasPrefix("2% organic."))

    app.buy("Milk")
    let field = app.textFields["Add Item"]
    field.tap()
    field.typeText("mi")
    let suggestion = app.buttons["Add Milk"]
    XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
    suggestion.tap()
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Milk").text.hasPrefix("2% organic."))
    XCTAssertEqual(field.text, "Add Item")
    XCTAssertFalse(suggestion.exists)
  }

  // Each remembered item says when it was last bought and by whom, and its details show how many
  // times, how often, and every purchase, newest first, with who added the item, who checked it off,
  // and when, naming a day once when both were on it.
  @MainActor
  func testShowsAnItemsPurchaseHistory() throws {
    // When the fake server's Sam added Milk.
    let first = Date(timeIntervalSince1970: 1_780_340_400)
    let app = XCUIApplication.groceries(now: first, server: "another-member")
    app.choose("Alex")
    app.buy("Milk")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.terminate()

    let second = first.addingTimeInterval(9 * 86_400)
    let next = XCUIApplication.groceries(fresh: false, now: second, server: "another-member")
    next.buy("Milk")
    next.terminate()

    let third = second.addingTimeInterval(9 * 86_400)
    let later = XCUIApplication.groceries(fresh: false, now: third, server: "another-member")
    later.addItem("Milk")
    later.addItem("Eggs")
    later.buy("Milk")
    later.buttons["Remembered Items"].tap()
    let milk = later.buttons["Milk"]
    XCTAssertTrue(milk.waitForExistence(timeout: 10))
    XCTAssertEqual(milk.text, "Last bought today by Alex")
    XCTAssertEqual(later.buttons["Eggs"].text, "")
    try later.performGroceriesAudit()

    milk.tap()
    XCTAssertTrue(later.navigationBars["Item Details"].waitForExistence(timeout: 10))
    XCTAssertTrue(later.staticTexts["Bought 3 times"].exists)
    XCTAssertTrue(later.staticTexts["About every 9 days"].exists)
    // VoiceOver reads each purchase as one element, newest first.
    let rows = [
      "Added by Alex, Today, \(third.rowTime), Checked off by Alex, \(third.rowTime)",
      "Added by Alex, \(first.rowDayAndTime), Checked off by Alex, \(second.rowDayAndTime)",
      "Added by Sam, \(first.rowDayAndTime), Checked off by Alex, \(first.rowTime)",
    ]
    .map { later.staticTexts[$0] }
    XCTAssertTrue(rows.allSatisfy(\.exists))
    XCTAssertLessThan(rows[0].frame.minY, rows[1].frame.minY)
    XCTAssertLessThan(rows[1].frame.minY, rows[2].frame.minY)
    try later.performGroceriesAudit()
  }

  @MainActor
  func testRenamesAnItemAndConfirmsAMerge() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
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
    XCTAssertTrue(app.navigationBars["Item Details"].exists)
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
    app.choose("Alex")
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
    let field = app.textFields["Add Item"]
    field.tap()
    field.typeText("Egg")
    XCTAssertFalse(app.buttons["Add Eggs"].waitForExistence(timeout: 2))
  }
}
