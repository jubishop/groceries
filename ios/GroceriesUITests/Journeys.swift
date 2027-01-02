import XCTest

// Steps the UI tests share, on Groceries Dev's own database in the Simulator.
extension XCUIApplication {
  // Launches Groceries Dev, on an empty database unless `fresh` is false, at a fixed time when
  // `now` is given, syncing with the in-process fake server named by `server`: `accepting`,
  // `another-member`, `showcase`, which holds the household that ScreenshotTests shows, `offline`,
  // `photos-timing-out`, or `update-required`. Its address searches find made-up places rather than
  // Apple Maps', around a made-up location: `location`'s latitude and longitude, with a comma between,
  // or else one in neither place. `location` can also be `lost`, for a phone that can't tell where it
  // is, or say that the app lacks the permission: `not-asked`, `declined`, or `approximate`. A made-up
  // model picks its clip art, the photo library gives a made-up picture, and its feedback goes
  // nowhere. Its text is the default size, unless `textSize` gives another. `locked` launches it as
  // before the phone's first unlock after a restart. `checkedWait` has checked rows wait that many
  // seconds before they leave the list.
  @MainActor
  static func groceries(
    fresh: Bool = true,
    now: Date? = nil,
    server: String = "accepting",
    location: String? = nil,
    textSize: UIContentSizeCategory? = nil,
    locked: Bool = false,
    checkedWait: Int? = nil
  ) -> XCUIApplication {
    let app = XCUIApplication()
    if let textSize {
      app.launchArguments = ["-UIPreferredContentSizeCategoryName", textSize.rawValue]
    }
    app.launchEnvironment["GROCERIES_SAMPLE_PLACES"] = "1"
    if let location { app.launchEnvironment["GROCERIES_SAMPLE_LOCATION"] = location }
    app.launchEnvironment["GROCERIES_SAMPLE_IMAGES"] = "1"
    app.launchEnvironment["GROCERIES_FAKE_FEEDBACK"] = "1"
    if fresh { app.launchEnvironment["GROCERIES_FRESH_DATA"] = "1" }
    if locked { app.launchEnvironment["GROCERIES_LOCKED"] = "1" }
    if let checkedWait { app.launchEnvironment["GROCERIES_CHECKED_WAIT"] = String(checkedWait) }
    if let now {
      app.launchEnvironment["GROCERIES_NOW"] = String(Int(now.timeIntervalSince1970 * 1000))
    }
    app.launchEnvironment["GROCERIES_FAKE_SERVER"] = server
    app.launchEnvironment["GROCERIES_ANIMATIONS"] = "0"
    app.launch()
    return app
  }

  // Says at first launch which member uses the phone, which opens the list, or what the app needs
  // first.
  @MainActor
  func choose(_ member: String) {
    XCTAssertTrue(buttons[member].waitForExistence(timeout: 10))
    buttons[member].tap()
    XCTAssertTrue(navigationBars["Groceries"].waitForExistence(timeout: 10))
  }

  // Adds an item through the list's add field, and waits until its keyboard has gone, so the next one
  // taps the field again.
  @MainActor
  func addItem(_ name: String) {
    let field = textFields["Add Item"]
    if !field.hasKeyboardFocus { field.tap() }
    field.typeText(name + "\n")
    waitForKeyboardToClose()
  }

  // Waits until the keyboard has gone, and fails if it comes back when `forGood`.
  @MainActor
  func waitForKeyboardToClose(forGood: Bool = false) {
    let keyboard = keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10), "The keyboard stayed")
    if forGood {
      XCTAssertFalse(keyboard.waitForExistence(timeout: 2), "The keyboard came back")
    }
  }

  // Opens the Stores screen from the list's store menu.
  @MainActor
  func openStores() {
    openStoreMenu()
    buttons["Store Details"].tap()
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

  // Opens the list's store menu.
  @MainActor
  func openStoreMenu() {
    buttons["Store"].tap()
    XCTAssertTrue(buttons["Store Details"].waitForExistence(timeout: 10))
  }

  // A view in the open store menu, the Main List or a store's, whose label also says when a store
  // is marked as showing the items with no store.
  @MainActor
  func storeChoice(_ name: String) -> XCUIElement {
    buttons.matching(NSPredicate(format: "label IN %@", [name, markedStore(name)])).firstMatch
  }

  // What VoiceOver reads for a store marked in the store menu as showing the items with no store.
  func markedStore(_ name: String) -> String { "\(name), includes items with no store" }

  // Sets whether a store's view shows the items with no store, from the list, and comes back to it.
  @MainActor
  func setShowsItemsWithNoStore(_ store: String, _ shows: Bool) {
    openStores()
    storeRow(store).tap()
    let setting = switches["Show Items with No Store"]
    XCTAssertTrue(setting.waitForExistence(timeout: 10))
    if setting.text != (shows ? "1" : "0") { setting.switches.firstMatch.tap() }
    XCTAssertEqual(setting.text, shows ? "1" : "0")
    navigationBars.buttons["Save"].tap()
    XCTAssertTrue(navigationBars["Stores"].waitForExistence(timeout: 10))
    goBack()
  }

  // Where the made-up Valley Grocers is.
  static let valleyGrocers = "40.01,-100"

  // Adds the made-up Valley Grocers, with its address, from the list, and comes back to it, on a
  // phone that isn't there.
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

  // Shows a store's view, or the Main List, from the store menu.
  @MainActor
  func pickView(_ name: String) {
    openStoreMenu()
    let choice = storeChoice(name)
    XCTAssertTrue(choice.waitForExistence(timeout: 10), name)
    choice.tap()
    XCTAssertTrue(
      navigationBars[name == "Main List" ? "Groceries" : name].waitForExistence(timeout: 10),
      name
    )
  }

  // Scrolls down until an element shows, which a list makes only as it nears the screen.
  @MainActor
  func reveal(_ element: XCUIElement) {
    for _ in 0..<10 where !(element.exists && element.isHittable) { swipeUp() }
    XCTAssertTrue(element.isHittable)
  }

  @MainActor
  func goBack() {
    navigationBars.buttons.element(boundBy: 0).tap()
  }

  // An entry's row on the list, whose value reads its note, who added it, and when, and which opens
  // its details.
  @MainActor
  func entry(_ name: String) -> XCUIElement {
    buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS 'Added by'", name))
      .firstMatch
  }

  // An entry's row in the cart, whose value reads who checked it off, and when, instead.
  @MainActor
  func cartEntry(_ name: String) -> XCUIElement {
    buttons.matching(NSPredicate(format: "label == %@ AND value CONTAINS 'Checked off by'", name))
      .firstMatch
  }

  // The names of the entries on the list on screen, from the top.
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

  // The circle beside an entry on the list, which checks it off.
  @MainActor
  func cartButton(_ name: String) -> XCUIElement {
    buttons["Move \(name) to Cart"]
  }

  // Checks an entry off, and waits until its row has left the list, so no row moves under the next tap.
  @MainActor
  func checkOff(_ name: String) {
    let button = cartButton(name)
    XCTAssertTrue(button.waitForExistence(timeout: 10), name)
    button.tap()
    XCTAssertTrue(entry(name).waitForNonExistence(timeout: 10), name)
  }

  // The circle beside an entry in the cart, or just checked off, which moves it back to the list.
  @MainActor
  func backToListButton(_ name: String) -> XCUIElement {
    buttons["Move \(name) Back to List"]
  }

  // Buys entries on the list: checks each off, then clears the cart.
  @MainActor
  func buy(_ names: String...) {
    for name in names { checkOff(name) }
    buttons["Clear Cart"].tap()
    XCTAssertTrue(buttons["Clear Cart"].waitForNonExistence(timeout: 10))
  }
}

extension Date {
  // The time as rows show it, such as "5:48 PM".
  var rowTime: String { formatted(.dateTime.hour().minute()) }

  // The day and time as rows show them later in the year, such as "Dec 19, 5:48 PM".
  var rowDayAndTime: String {
    "\(formatted(.dateTime.month(.abbreviated).day())), \(rowTime)"
  }
}

extension XCUIElement {
  var hasKeyboardFocus: Bool {
    (value(forKey: "hasKeyboardFocus") as? Bool) ?? false
  }

  var text: String { (value as? String) ?? "" }

  // Waits for the element to exist with this value.
  @MainActor
  func waitForValue(_ value: String) -> Bool {
    waitForExistence(timeout: 10) && wait(for: \.text, toEqual: value, timeout: 10)
  }

  // Replaces a text field's text, from a cursor at its end.
  @MainActor
  func replaceText(_ replacement: String) {
    coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
    let deletions = String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count)
    typeText(deletions + replacement)
  }
}
