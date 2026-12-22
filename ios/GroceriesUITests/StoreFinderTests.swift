import XCTest

final class StoreFinderTests: XCTestCase {
  // Where the made-up Valley Grocers is.
  private static let valleyGrocers = "40.01,-100"

  override func setUp() {
    continueAfterFailure = false
  }

  // Turned on in a store, the list shows its view. A view picked there stays, through a launch too,
  // and once the phone has left, the list shows All.
  @MainActor
  func testTheListFollowsTheStoreThePhoneIsIn() throws {
    let app = XCUIApplication.groceries(location: Self.valleyGrocers)
    app.enterName("Alex")
    app.addItem("Salt")
    XCTAssertTrue(app.entry("Salt").waitForExistence(timeout: 10))
    app.openStores()
    app.buttons["Add Store"].tap()
    XCTAssertTrue(app.navigationBars["New Store"].waitForExistence(timeout: 10))
    app.buttons["Choose Address"].tap()
    let search = app.textFields["Search"]
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    search.typeText("valley\n")
    let place = app.buttons["Valley Grocers"]
    XCTAssertTrue(place.waitForExistence(timeout: 10))
    place.tap()
    XCTAssertTrue(app.navigationBars["New Store"].waitForExistence(timeout: 10))
    app.navigationBars.buttons["Add"].tap()
    XCTAssertTrue(app.storeRow("Valley Grocers").waitForExistence(timeout: 10))
    app.goBack()
    XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))

    app.buttons["Settings"].tap()
    let finding = app.switches["Show the Store I'm In"]
    XCTAssertTrue(finding.waitForExistence(timeout: 10))
    XCTAssertEqual(finding.text, "0")
    finding.switches.firstMatch.tap()
    XCTAssertEqual(finding.text, "1")
    XCTAssertFalse(app.buttons["Open iOS Settings"].exists)
    try app.auditSettings()
    app.goBack()
    XCTAssertTrue(app.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))
    app.pickView("All")

    app.terminate()
    let again = XCUIApplication.groceries(fresh: false, location: Self.valleyGrocers)
    XCTAssertTrue(again.navigationBars["Groceries"].waitForExistence(timeout: 10))
    XCTAssertFalse(again.navigationBars["Valley Grocers"].waitForExistence(timeout: 3))
    again.pickView("Valley Grocers")

    again.terminate()
    let away = XCUIApplication.groceries(fresh: false)
    XCTAssertTrue(away.navigationBars["Groceries"].waitForExistence(timeout: 10))
    away.buttons["Settings"].tap()
    XCTAssertTrue(finding.waitForExistence(timeout: 10))
    XCTAssertEqual(finding.text, "1")
  }

  // Without the location, the switch stays on, and says why it can't work and where to allow it.
  @MainActor
  func testADeclinedLocationSaysWhereToAllowIt() throws {
    let app = XCUIApplication.groceries(location: "declined")
    app.enterName("Alex")
    app.buttons["Settings"].tap()
    let finding = app.switches["Show the Store I'm In"]
    XCTAssertTrue(finding.waitForExistence(timeout: 10))
    finding.switches.firstMatch.tap()
    XCTAssertTrue(app.buttons["Open iOS Settings"].waitForExistence(timeout: 10))
    XCTAssertEqual(finding.text, "1")
    try app.auditSettings()
    finding.switches.firstMatch.tap()
    XCTAssertTrue(app.buttons["Open iOS Settings"].waitForNonExistence(timeout: 10))
    XCTAssertEqual(finding.text, "0")
  }
}
