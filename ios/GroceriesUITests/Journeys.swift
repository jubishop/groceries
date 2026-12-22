import XCTest

// Steps the UI tests share, on Groceries Dev's own database in the Simulator.
extension XCUIApplication {
  // Launches Groceries Dev, on an empty database unless `fresh` is false, at a fixed time when
  // `now` is given, syncing with the in-process fake server named by `server`: `accepting`,
  // `offline`, `photos-timing-out`, or `update-required`. Its address searches find made-up places
  // rather than Apple Maps', around a made-up location: `location`'s latitude and longitude, with a
  // comma between, or `declined`, or else one in neither place. A made-up model picks its clip art,
  // the photo library gives a made-up picture, and its feedback goes nowhere.
  @MainActor
  static func groceries(
    fresh: Bool = true,
    now: Date? = nil,
    server: String = "accepting",
    location: String? = nil
  ) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["GROCERIES_SAMPLE_PLACES"] = "1"
    if let location { app.launchEnvironment["GROCERIES_SAMPLE_LOCATION"] = location }
    app.launchEnvironment["GROCERIES_SAMPLE_IMAGES"] = "1"
    app.launchEnvironment["GROCERIES_FAKE_FEEDBACK"] = "1"
    if fresh { app.launchEnvironment["GROCERIES_FRESH_DATA"] = "1" }
    if let now {
      app.launchEnvironment["GROCERIES_NOW"] = String(Int(now.timeIntervalSince1970 * 1000))
    }
    app.launchEnvironment["GROCERIES_FAKE_SERVER"] = server
    app.launchEnvironment["GROCERIES_ANIMATIONS"] = "0"
    app.launch()
    return app
  }

  // Audits Settings, whose last footer large text pushes off the screen.
  @MainActor
  func auditSettings() throws {
    try performGroceriesAudit(pushedOff: [
      "Tell us what works, what doesn't, and what you'd like Groceries to do."
    ])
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

  // Opens the Stores screen from the list's store menu.
  @MainActor
  func openStores() {
    buttons["Store"].tap()
    buttons["Edit Stores"].tap()
    XCTAssertTrue(navigationBars["Stores"].waitForExistence(timeout: 10))
  }

  // A store's row on the Stores screen, which opens it. Its back button can share the name.
  @MainActor
  func storeRow(_ name: String) -> XCUIElement {
    collectionViews.buttons[name]
  }

  // Adds a store with no address from the list, and comes back to it.
  @MainActor
  func addStore(_ name: String) {
    openStores()
    buttons["Add Store"].tap()
    let field = textFields["Name"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(name)
    navigationBars.buttons["Add"].tap()
    XCTAssertTrue(storeRow(name).waitForExistence(timeout: 10))
    goBack()
  }

  // Where the made-up Valley Grocers is.
  static let valleyGrocers = "40.01,-100"

  // Adds the made-up Valley Grocers, with its address, from the list, and comes back to it.
  @MainActor
  func addValleyGrocers() {
    openStores()
    buttons["Add Store"].tap()
    XCTAssertTrue(navigationBars["New Store"].waitForExistence(timeout: 10))
    buttons["Choose Address"].tap()
    let search = textFields["Search"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertTrue(keyboards.firstMatch.waitForExistence(timeout: 10))
    search.typeText("valley\n")
    let place = buttons["Valley Grocers"]
    XCTAssertTrue(place.waitForExistence(timeout: 10))
    place.tap()
    XCTAssertTrue(navigationBars["New Store"].waitForExistence(timeout: 10))
    navigationBars.buttons["Add"].tap()
    XCTAssertTrue(storeRow("Valley Grocers").waitForExistence(timeout: 10))
    goBack()
    XCTAssertTrue(navigationBars["Groceries"].waitForExistence(timeout: 10))
  }

  // Shows the list in a store's view, or in All, from the store menu.
  @MainActor
  func pickView(_ name: String) {
    buttons["Store"].tap()
    let choice = buttons[name]
    XCTAssertTrue(choice.waitForExistence(timeout: 10), name)
    choice.tap()
    XCTAssertTrue(
      navigationBars[name == "All" ? "Groceries" : name].waitForExistence(timeout: 10),
      name
    )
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

  // The names of the entries on screen, from the top.
  @MainActor
  var entryNames: [String] {
    buttons.matching(NSPredicate(format: "value CONTAINS 'Added by'")).allElementsBoundByIndex
      .sorted { $0.frame.minY < $1.frame.minY }
      .map(\.label)
  }

  // The image in an item's form, whose value says what it shows, such as "Clip art, Milk" or
  // "Photo".
  @MainActor
  var itemImage: XCUIElement { images["Image"] }

  // Changes the image in an item's form with one of its menu's choices.
  @MainActor
  func changeImage(_ choice: String) {
    buttons["Change Image"].tap()
    let button = buttons[choice]
    XCTAssertTrue(button.waitForExistence(timeout: 10), choice)
    button.tap()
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
