import XCTest

final class CartTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // What was checked off in two stores' views is in the cart in a third's, under the name of each, and
  // Clear Cart there clears it all.
  @MainActor
  func testAThirdViewShowsAndClearsWhatTwoOthersCheckedOff() throws {
    let app = XCUIApplication.groceries(server: "showcase")
    app.choose("Alex")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.pickView("Valley Grocers")
    for name in ["Bananas", "Milk"] { app.checkOff(name) }
    app.pickView("Corner Market")
    app.checkOff("Cat food")

    app.pickView("Hilltop Bakery")
    app.buttons["In Cart (3)"].tap()
    XCTAssertTrue(app.cartEntry("Bananas").waitForExistence(timeout: 10))
    let shown = [
      app.staticTexts["Corner Market"], app.cartEntry("Cat food"),
      app.staticTexts["Valley Grocers"], app.cartEntry("Milk"), app.cartEntry("Bananas"),
      app.buttons["Clear Cart"],
    ]
    for (upper, lower) in zip(shown, shown.dropFirst()) {
      XCTAssertLessThan(upper.frame.maxY, lower.frame.midY, "\(upper) isn't above \(lower)")
    }

    // One moved back isn't on this view's list, which says so.
    app.backToListButton("Milk").tap()
    XCTAssertTrue(app.buttons["In Cart (2)"].waitForExistence(timeout: 10))
    let notice = app.staticTexts["Milk is on the list but isn't marked for Hilltop Bakery."]
    XCTAssertTrue(notice.waitForExistence(timeout: 10))

    app.buttons["Clear Cart"].tap()
    XCTAssertTrue(app.buttons["Clear Cart"].waitForNonExistence(timeout: 10))
    app.pickView("Valley Grocers")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    XCTAssertFalse(app.entry("Bananas").exists)
    XCTAssertFalse(app.buttons["Clear Cart"].exists)
  }

  // Moving back an entry that the view leaves out says so at the bottom of the screen, where In Cart is,
  // on a list longer than the screen, and above the bar that says the phone is offline. The end of the
  // list still scrolls into view above both. VoiceOver says it too.
  @MainActor
  func testMovingBackAnEntryTheViewLeavesOutSaysSoWhereItWas() throws {
    let announcements = try Announcements()
    let online = XCUIApplication.groceries(server: "showcase")
    online.choose("Alex")
    online.pickView("Corner Market")
    for name in ["Cat food", "Toothpaste"] { online.checkOff(name) }
    online.pickView("Valley Grocers")
    online.terminate()
    let app = XCUIApplication.groceries(fresh: false, server: "offline")
    let syncNotice = app.descendants(matching: .any)["Sync Notice"]
    XCTAssertTrue(syncNotice.waitForExistence(timeout: 10))
    let cart = app.buttons["In Cart (2)"]
    app.reveal(cart)
    cart.tap()
    app.reveal(app.backToListButton("Cat food"))
    app.backToListButton("Cat food").tap()
    let notice = app.staticTexts["Cat food is on the list but isn't marked for Valley Grocers."]
    XCTAssertTrue(notice.waitForExistence(timeout: 10))
    XCTAssertTrue(notice.isHittable)
    XCTAssertTrue(app.windows.firstMatch.frame.contains(notice.frame))
    XCTAssertLessThanOrEqual(notice.frame.maxY, syncNotice.frame.minY)
    XCTAssertFalse(app.textFields["Add Item"].exists)
    XCTAssertTrue(announcements.waitFor(notice.label))
    for _ in 0..<2 { app.swipeUp() }
    XCTAssertLessThanOrEqual(app.buttons["Clear Cart"].frame.maxY, notice.frame.minY)
  }

  // VoiceOver reads a store's name as a heading, which shows whole at every text size, as does the notice
  // of an entry moved back to a list that the view leaves it out of. Nothing is on the list, which would
  // push the cart off the screen at the largest.
  @MainActor
  func testAStoresNameHeadsWhatWasCheckedOffThere() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addStore("Corner Market")
    app.pickView("Corner Market")
    app.addItem("Milk")
    app.checkOff("Milk")
    app.addStore("Hilltop Bakery")
    app.pickView("Hilltop Bakery")
    try auditCart(app)
    try auditNoticeOfMilk(app)
    app.pickView("Corner Market")
    app.checkOff("Milk")
    app.pickView("Hilltop Bakery")
    app.terminate()
    let large = XCUIApplication.groceries(
      fresh: false,
      textSize: .accessibilityExtraExtraExtraLarge
    )
    try auditCart(large)
    try auditNoticeOfMilk(large)
  }

  @MainActor
  private func auditCart(_ app: XCUIApplication) throws {
    let cart = app.buttons["In Cart (1)"]
    XCTAssertTrue(cart.waitForExistence(timeout: 10))
    cart.tap()
    let heading = app.staticTexts["Corner Market"]
    XCTAssertTrue(heading.waitForExistence(timeout: 10))
    XCTAssertTrue(try heading.isHeading)
    XCTAssertFalse(try app.cartEntry("Milk").isHeading)
    try app.performGroceriesAudit(pushedOff: ["Clear Cart"])
  }

  // Moves Milk back from the cart, which leaves nothing on screen behind the notice.
  @MainActor
  private func auditNoticeOfMilk(_ app: XCUIApplication) throws {
    app.backToListButton("Milk").tap()
    let notice = app.staticTexts["Milk is on the list but isn't marked for Hilltop Bakery."]
    XCTAssertTrue(notice.waitForExistence(timeout: 10))
    try app.performGroceriesAudit()
  }
}

extension XCUIElement {
  // Whether VoiceOver reads the element as a heading. XCTest doesn't say, but its snapshot has every
  // trait, of which UIKit's header is one.
  @MainActor
  fileprivate var isHeading: Bool {
    get throws {
      let snapshot = try XCTUnwrap(try snapshot() as? NSObject)
      let traits = try XCTUnwrap(snapshot.value(forKey: "traits") as? UInt64)
      return traits & UIAccessibilityTraits.header.rawValue != 0
    }
  }
}
