import XCTest

final class SyncTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // A phone that syncs shows nothing about sync.
  @MainActor
  func testASyncedPhoneShowsNoNotice() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertFalse(app.syncNotice().waitForExistence(timeout: 3))
  }

  // Offline, the list works as ever, and a bar says how many edits wait to sync.
  @MainActor
  func testAnOfflinePhoneShowsItsWaitingEdits() throws {
    let app = XCUIApplication.groceries(server: "offline")
    app.enterName("Alex")
    XCTAssertTrue(app.syncNotice("1 edit waiting to sync").waitForExistence(timeout: 10))
    XCTAssertTrue(app.syncNotice().label.contains("Offline"))
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertTrue(app.syncNotice("2 edits waiting to sync").waitForExistence(timeout: 10))
    try app.performGroceriesAudit()
  }

  // While a photo can't get through, edits sync, and the bar says only that the photo waits.
  @MainActor
  func testAPhotoThatCannotUploadShowsThatItWaits() throws {
    let app = XCUIApplication.groceries(server: "photos-timing-out")
    app.enterName("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.entry("Milk").tap()
    app.changeImage("Choose Photo")
    let crop = app.navigationBars["Crop Photo"]
    XCTAssertTrue(crop.waitForExistence(timeout: 10))
    crop.buttons["Done"].tap()
    XCTAssertTrue(crop.waitForNonExistence(timeout: 10))
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.syncNotice("1 Photo Waiting to Upload").waitForExistence(timeout: 10))
    try app.performGroceriesAudit()
  }

  // Once the server no longer serves the build, the app asks for the update in place of the list.
  @MainActor
  func testARequiredUpdateReplacesTheList() throws {
    let app = XCUIApplication.groceries(server: "update-required")
    app.enterName("Alex")
    XCTAssertTrue(app.buttons["Open TestFlight"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Update Groceries"].exists)
    XCTAssertFalse(app.textFields["Add Item"].exists)
    try app.performGroceriesAudit()
  }
}

extension XCUIApplication {
  // The bar shown while sync can't keep up, whose text includes `text` when it is given.
  @MainActor
  fileprivate func syncNotice(_ text: String? = nil) -> XCUIElement {
    let bars = descendants(matching: .any).matching(identifier: "Sync Notice")
    guard let text else { return bars.firstMatch }
    return bars.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }
}
