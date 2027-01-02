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

  // VoiceOver reads a store's name as a heading, which shows whole at every text size. Nothing is on the
  // list, which would push the cart off the screen at the largest.
  @MainActor
  func testAStoresNameHeadsWhatWasCheckedOffThere() throws {
    let app = XCUIApplication.groceries()
    app.choose("Alex")
    app.addStore("Corner Market")
    app.pickView("Corner Market")
    app.addItem("Milk")
    app.checkOff("Milk")
    app.pickView("Main List")
    try auditCart(app)
    app.terminate()
    try auditCart(.groceries(fresh: false, textSize: .accessibilityExtraExtraExtraLarge))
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
