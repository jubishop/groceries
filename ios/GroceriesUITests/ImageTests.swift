import XCTest

final class ImageTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  // Each item gets the drawing the model picks as it is added, or the grocery bag without a match.
  @MainActor
  func testItemsGetClipArtAsTheyAreAdded() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    for (name, art) in [("Milk", "Milk"), ("Sample Cola", "Soda"), ("Hinges", "Grocery bag")] {
      app.addItem(name)
      XCTAssertTrue(app.entry(name).waitForExistence(timeout: 10))
      app.entry(name).tap()
      XCTAssertTrue(app.itemImage.waitForValue("Clip art, \(art)"), name)
      app.goBack()
      XCTAssertTrue(app.textFields["Add Item"].waitForExistence(timeout: 10))
    }
  }

  // The Clip Art screen suggests the model's picks and searches the whole set, and a drawing chosen
  // there stays with the item.
  @MainActor
  func testChoosesClipArtByHand() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.entry("Milk").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Milk"))
    try app.performGroceriesAudit()
    app.changeImage("Choose Clip Art")
    XCTAssertTrue(app.navigationBars["Clip Art"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Suggested"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Milk"].firstMatch.isSelected)

    let search = app.searchFields.firstMatch
    search.tap()
    search.typeText("oat milk\n")
    let oatMilk = app.buttons["Oat milk"]
    XCTAssertTrue(oatMilk.waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["Suggested"].exists)
    // With one drawing, so larger type pushes none off the screen, and one whose colors the audit
    // doesn't take for text that lacks contrast.
    try app.performGroceriesAudit()
    oatMilk.tap()
    XCTAssertTrue(app.navigationBars["Item Details"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Oat milk"))
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.entry("Milk").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Oat milk"))
  }

  // A photo from the library goes through the crop screen, whose Done takes it as it opens, shows in
  // place of the clip art, and gives way to it again once removed.
  @MainActor
  func testCropsAPhotoAndRemovesIt() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    app.addItem("Milk")
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.entry("Milk").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Milk"))
    app.changeImage("Choose Photo")
    let crop = app.navigationBars["Crop Photo"]
    XCTAssertTrue(crop.waitForExistence(timeout: 10))
    try app.performGroceriesAudit()
    crop.buttons["Cancel"].tap()
    XCTAssertTrue(crop.waitForNonExistence(timeout: 10))
    XCTAssertEqual(app.itemImage.text, "Clip art, Milk")

    app.changeImage("Choose Photo")
    XCTAssertTrue(crop.waitForExistence(timeout: 10))
    let photo = app.images["Photo"]
    XCTAssertEqual(photo.text, "Zoomed to 100 percent")
    photo.pinch(withScale: 2, velocity: 2)
    XCTAssertNotEqual(photo.text, "Zoomed to 100 percent")
    crop.buttons["Done"].tap()
    XCTAssertTrue(crop.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.itemImage.waitForValue("Photo"))
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    try app.performGroceriesAudit()

    app.entry("Milk").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Photo"))
    try app.performGroceriesAudit()
    app.changeImage("Remove Photo")
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Milk"))
    app.navigationBars.buttons["Save"].tap()
    XCTAssertTrue(app.entry("Milk").waitForExistence(timeout: 10))
    app.entry("Milk").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Milk"))
  }

  // The form for adding an item takes an image too.
  @MainActor
  func testAddsAnItemWithItsImage() throws {
    let app = XCUIApplication.groceries()
    app.enterName("Alex")
    let field = app.textFields["Add Item"]
    field.tap()
    field.typeText("Hinges")
    app.buttons["Add with Details"].tap()
    XCTAssertTrue(app.navigationBars["New Item"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.itemImage.text, "Clip art, Grocery bag")
    app.changeImage("Choose Clip Art")
    let apples = app.buttons["Apples"]
    XCTAssertTrue(apples.waitForExistence(timeout: 10))
    apples.tap()
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Apples"))
    app.navigationBars.buttons["Add"].tap()
    XCTAssertTrue(app.entry("Hinges").waitForExistence(timeout: 10))
    app.entry("Hinges").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Apples"))
  }
}

extension XCUIElement {
  // Waits for the element to exist with this value.
  @MainActor
  fileprivate func waitForValue(_ value: String) -> Bool {
    waitForExistence(timeout: 10) && wait(for: \.text, toEqual: value, timeout: 10)
  }
}
