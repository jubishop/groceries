import XCTest

// Steps the UI tests share, on Groceries Dev's own database in the Simulator.
extension XCUIApplication {
  // Launches Groceries Dev, on an empty database unless `fresh` is false, at a fixed time when
  // `now` is given.
  @MainActor
  static func groceries(fresh: Bool = true, now: Date? = nil) -> XCUIApplication {
    let app = XCUIApplication()
    if fresh { app.launchEnvironment["GROCERIES_FRESH_DATA"] = "1" }
    if let now {
      app.launchEnvironment["GROCERIES_NOW"] = String(Int(now.timeIntervalSince1970 * 1000))
    }
    app.launch()
    return app
  }

  // Enters a name at first launch, which opens the lists.
  @MainActor
  func enterName(_ name: String) {
    let field = textFields["Your Name"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(name)
    navigationBars.buttons["Continue"].tap()
    XCTAssertTrue(navigationBars["Groceries"].waitForExistence(timeout: 10))
  }

  @MainActor
  func createList(_ name: String) {
    navigationBars["Groceries"].buttons["New List"].tap()
    let alert = alerts["New List"]
    XCTAssertTrue(alert.waitForExistence(timeout: 10))
    alert.textFields.firstMatch.typeText(name)
    alert.buttons["Create"].tap()
    XCTAssertTrue(buttons[name].waitForExistence(timeout: 10))
  }

  @MainActor
  func openList(_ name: String) {
    let row = buttons[name]
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.tap()
    XCTAssertTrue(navigationBars[name].waitForExistence(timeout: 10))
  }

  // Adds an item through the list's add field, which keeps the keyboard for the next one.
  @MainActor
  func addItem(_ name: String) {
    let field = textFields["Add an Item"]
    if !field.hasKeyboardFocus { field.tap() }
    field.typeText(name + "\n")
  }

  @MainActor
  func goBack() {
    navigationBars.buttons.element(boundBy: 0).tap()
  }

  // An entry's row, whose value reads its note, who added it, and when.
  @MainActor
  func entry(_ name: String) -> XCUIElement {
    buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS 'Added by'", name))
      .firstMatch
  }
}

extension XCUIElement {
  var hasKeyboardFocus: Bool {
    (value(forKey: "hasKeyboardFocus") as? Bool) ?? false
  }

  var text: String { (value as? String) ?? "" }

  // Replaces a text field's text, from a cursor at its end.
  @MainActor
  func replaceText(_ replacement: String) {
    coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
    let deletions = String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count)
    typeText(deletions + replacement)
  }
}
