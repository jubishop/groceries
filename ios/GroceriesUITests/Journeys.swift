import XCTest

// Steps the UI tests share, on Groceries Dev's own database in the Simulator.
extension XCUIApplication {
  // Launches Groceries Dev, on an empty database unless `fresh` is false, at a fixed time when
  // `now` is given, syncing with the in-process fake server named by `server`: `accepting`,
  // `offline`, or `update-required`.
  @MainActor
  static func groceries(
    fresh: Bool = true,
    now: Date? = nil,
    server: String = "accepting"
  ) -> XCUIApplication {
    let app = XCUIApplication()
    if fresh { app.launchEnvironment["GROCERIES_FRESH_DATA"] = "1" }
    if let now {
      app.launchEnvironment["GROCERIES_NOW"] = String(Int(now.timeIntervalSince1970 * 1000))
    }
    app.launchEnvironment["GROCERIES_FAKE_SERVER"] = server
    app.launch()
    return app
  }

  // Enters a name at first launch, which opens the list.
  @MainActor
  func enterName(_ name: String) {
    let field = textFields["Your Name"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(name)
    navigationBars.buttons["Continue"].tap()
    XCTAssertTrue(navigationBars["Groceries"].waitForExistence(timeout: 10))
  }

  // Adds an item through the list's add field, which keeps the keyboard for the next one.
  @MainActor
  func addItem(_ name: String) {
    let field = textFields["Add Item"]
    if !field.hasKeyboardFocus { field.tap() }
    field.typeText(name + "\n")
  }

  @MainActor
  func goBack() {
    navigationBars.buttons.element(boundBy: 0).tap()
  }

  // An entry's row, whose value reads its note, who added it, and when, and which opens its
  // details.
  @MainActor
  func entry(_ name: String) -> XCUIElement {
    buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS 'Added by'", name))
      .firstMatch
  }

  // The circle beside an entry on the list, which moves it to the cart.
  @MainActor
  func cartButton(_ name: String) -> XCUIElement {
    buttons["Move \(name) to Cart"]
  }

  // The circle beside an entry in the cart, which moves it back to the list.
  @MainActor
  func backToListButton(_ name: String) -> XCUIElement {
    buttons["Move \(name) Back to List"]
  }

  // Buys entries on the list: moves each to the cart, then clears it.
  @MainActor
  func buy(_ names: String...) {
    for name in names {
      let button = cartButton(name)
      XCTAssertTrue(button.waitForExistence(timeout: 10), name)
      button.tap()
      XCTAssertTrue(button.waitForNonExistence(timeout: 10), name)
    }
    buttons["Clear Cart"].tap()
    XCTAssertTrue(buttons["Clear Cart"].waitForNonExistence(timeout: 10))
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
