import XCTest

final class StoreTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // A new store's address comes from the search, which fills its empty name from the place.
  @MainActor
  func testAddsAStoreWithItsAddressFromTheSearch() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.openStores()
    XCTAssertTrue(app.staticTexts["No Stores"].waitForExistence(timeout: 10))
    try app.performGroceriesAudit()

    app.buttons["Add Store"].tap()
    XCTAssertTrue(app.navigationBars["New Store"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.switches["Show Items with No Store"].text, "1")
    XCTAssertFalse(app.navigationBars.buttons["Add"].isEnabled)
    try app.performGroceriesAudit()
    app.buttons["Choose Address"].tap()
    let search = app.textFields["Search"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    search.typeText("market\n")
    let place = app.buttons["Corner Market"]
    XCTAssertTrue(place.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Valley Grocers"].exists)
    try app.performGroceriesAudit()
    place.tap()
    XCTAssertTrue(app.navigationBars["New Store"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.textFields["Name"].text, "Corner Market")
    XCTAssertEqual(app.buttons["Change Address"].text, "1 Main Street, Springfield")
    try app.performGroceriesAudit(
      pushedOff: ["This also has the store and All learn the order of items from each other."]
    )
    app.navigationBars.buttons["Add"].tap()

    let store = app.storeRow("Corner Market")
    XCTAssertTrue(store.waitForExistence(timeout: 10))
    XCTAssertEqual(store.text, "1 Main Street, Springfield")
    try app.performGroceriesAudit()
    store.tap()
    XCTAssertTrue(app.navigationBars["Store"].waitForExistence(timeout: 10))
    // An existing store's search starts with its name, and choosing a place comes back to its form.
    app.buttons["Change Address"].tap()
    XCTAssertTrue(place.waitForExistence(timeout: 10))
    place.tap()
    XCTAssertTrue(app.navigationBars["Store"].waitForExistence(timeout: 10))
    app.buttons["Remove Address"].tap()
    XCTAssertTrue(app.buttons["Choose Address"].waitForExistence(timeout: 10))
    try app.performGroceriesAudit(pushedOff: ["Visits", "Not visited yet", "Delete Store"])
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.navigationBars["Stores"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.storeRow("Corner Market").text, "")
  }

  // The search lists the places nearest the person first, each with its distance.
  @MainActor
  func testTheAddressSearchListsTheNearestPlacesFirst() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.openStores()
    app.buttons["Add Store"].tap()
    XCTAssertTrue(app.navigationBars["New Store"].waitForExistence(timeout: 10))
    app.buttons["Choose Address"].tap()
    let search = app.textFields["Search"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    search.typeText("springfield\n")
    let nearest = app.buttons["Valley Grocers"]
    let farther = app.buttons["Corner Market"]
    XCTAssertTrue(nearest.waitForExistence(timeout: 10))
    XCTAssertTrue(farther.waitForExistence(timeout: 10))
    XCTAssertLessThan(nearest.frame.minY, farther.frame.minY)
    XCTAssertTrue(nearest.text.hasSuffix(", 200 Valley Road, Springfield"), nearest.text)
    XCTAssertTrue(farther.text.hasSuffix(", 1 Main Street, Springfield"), farther.text)
    try app.performGroceriesAudit()
  }

  // A store's view shows its items and, while its setting says so, those with no store. New items
  // added in it are marked with it, the phone remembers the view, and deleting the store returns
  // the list to All.
  @MainActor
  func testAStoresViewShowsItsItemsAndMarksNewOnes() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addItem("Salt")
    XCTAssertTrue(app.entry("Salt").waitForExistence(timeout: 10))
    app.addStore("Corner Market")

    app.pickView("Corner Market")
    XCTAssertTrue(app.entry("Salt").waitForExistence(timeout: 10))
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    try app.performGroceriesAudit()
    app.entry("Milk").tap()
    XCTAssertTrue(app.navigationBars["Item Details"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.switches["Corner Market"].text, "1")
    try app.performGroceriesAudit(pushedOff: ["Not bought yet"])
    app.goBack()
    app.buy("Salt")

    app.setShowsItemsWithNoStore("Corner Market", false)
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))

    // An item the household remembers keeps its own stores, so the view leaves it out and says so.
    app.addItem("salt")
    let notice = app.staticTexts["Salt is on the list but isn't marked for Corner Market."]
    XCTAssertTrue(notice.waitForExistence(timeout: 10))
    XCTAssertFalse(app.entry("Salt").exists)
    try app.performGroceriesAudit()

    app.terminate()
    let again = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(again.navigationBars["Corner Market"].waitForExistence(timeout: 10))
    XCTAssertTrue(again.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertFalse(again.entry("Salt").exists)

    again.openStores()
    again.storeRow("Corner Market").tap()
    again.buttons["Delete Store"].tap()
    let delete = again.alerts["Delete \u{201C}Corner Market\u{201D}?"]
    XCTAssertTrue(delete.waitForExistence(timeout: 10))
    delete.buttons["Delete"].tap()
    XCTAssertTrue(again.staticTexts["No Stores"].waitForExistence(timeout: 10))
    again.goBack()
    XCTAssertTrue(again.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertTrue(again.entry("Milk").exists)
    XCTAssertTrue(again.entry("Salt").exists)
  }

  // The store menu lists All apart from the stores, which come under a heading, and gives All's icon
  // to each store whose view also shows the items with no store, as the store's setting says.
  @MainActor
  func testTheStoreMenuMarksTheStoresThatShowItemsWithNoStore() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.openStoreMenu()
    let all = app.buttons["All"]
    let heading = app.staticTexts["Stores"]
    let details = app.buttons["Store Details"]
    XCTAssertTrue(all.images["list.bullet"].exists)
    XCTAssertFalse(heading.exists)
    XCTAssertLessThan(all.frame.maxY, details.frame.minY)
    try app.performGroceriesAudit()
    all.tap()
    app.addItem("Salt")
    XCTAssertTrue(app.entry("Salt").waitForExistence(timeout: 10))
    app.addStore("Corner Market")
    app.addStore("Valley Grocers")
    app.setShowsItemsWithNoStore("Valley Grocers", false)

    let market = app.storeChoice("Corner Market")
    let grocers = app.storeChoice("Valley Grocers")
    app.openStoreMenu()
    XCTAssertLessThan(all.frame.maxY, heading.frame.minY)
    XCTAssertLessThan(heading.frame.maxY, market.frame.minY)
    XCTAssertLessThan(market.frame.maxY, grocers.frame.minY)
    XCTAssertLessThan(grocers.frame.maxY, details.frame.minY)
    XCTAssertTrue(all.isSelected)
    XCTAssertEqual(market.label, app.markedStore("Corner Market"))
    XCTAssertTrue(market.images["list.bullet"].exists)
    XCTAssertEqual(grocers.label, "Valley Grocers")
    XCTAssertFalse(grocers.images["list.bullet"].exists)
    try app.performGroceriesAudit()
    market.tap()
    XCTAssertTrue(app.navigationBars["Corner Market"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Salt").exists)
    app.pickView("Valley Grocers")
    XCTAssertTrue(app.entry("Salt").waitForNonExistence(timeout: 10))
    app.openStoreMenu()
    XCTAssertFalse(all.isSelected)
    XCTAssertFalse(market.isSelected)
    XCTAssertTrue(grocers.isSelected)
    all.tap()
    XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Salt").waitForExistence(timeout: 10))

    app.setShowsItemsWithNoStore("Corner Market", false)
    app.setShowsItemsWithNoStore("Valley Grocers", true)
    app.openStoreMenu()
    XCTAssertEqual(market.label, "Corner Market")
    XCTAssertFalse(market.images["list.bullet"].exists)
    XCTAssertEqual(grocers.label, app.markedStore("Valley Grocers"))
    XCTAssertTrue(grocers.images["list.bullet"].exists)
  }

  // At the accessibility text sizes, where iOS shows no icons in a menu, words mark the store.
  @MainActor
  func testTheStoreMenuMarksStoresInWordsAtTheLargestTextSize() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addStore("Corner Market")
    app.addStore("Valley Grocers")
    app.setShowsItemsWithNoStore("Corner Market", false)
    app.terminate()

    let large = XCUIApplication.groceries(
      fresh: false,
      textSize: .accessibilityExtraExtraExtraLarge
    )
    XCTAssertTrue(large.navigationBars["Groceries"].waitForExistence(timeout: 10))
    large.buttons["Store"].tap()
    let grocers = large.buttons["Valley Grocers, Includes items with no store"]
    XCTAssertTrue(grocers.waitForExistence(timeout: 10))
    XCTAssertTrue(large.buttons["Corner Market"].exists)
    XCTAssertFalse(large.buttons["All"].images["list.bullet"].exists)
    try large.performGroceriesAudit()
    grocers.tap()
    XCTAssertTrue(large.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))
  }

  // The details form marks a new item with the stores picked, and in All a new item has none.
  @MainActor
  func testTheDetailsFormMarksAnItemsStores() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addStore("Corner Market")
    app.addStore("Valley Grocers")
    let field = app.textFields["Add Item"]
    field.tap()
    field.typeText("Bread")
    app.buttons["Add with Details"].tap()
    XCTAssertTrue(app.navigationBars["New Item"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.switches["Corner Market"].text, "0")
    XCTAssertEqual(app.switches["Valley Grocers"].text, "0")
    try app.performGroceriesAudit(
      pushedOff: ["The stores that carry it. Each store's view shows the items marked for it."]
    )
    app.switches["Valley Grocers"].switches.firstMatch.tap()
    XCTAssertEqual(app.switches["Valley Grocers"].text, "1")
    app.navigationBars.buttons["Add"].tap()
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    app.addItem("Eggs")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))

    app.pickView("Valley Grocers")
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Eggs").exists)
    app.pickView("Corner Market")
    XCTAssertTrue(app.entry("Eggs").waitForExistence(timeout: 10))
    XCTAssertFalse(app.entry("Bread").exists)
    try app.performGroceriesAudit()
    app.pickView("All")
    XCTAssertTrue(app.entry("Bread").waitForExistence(timeout: 10))
    XCTAssertTrue(app.entry("Eggs").exists)
  }
}
