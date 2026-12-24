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
    search.typeText("hinges\n")
    XCTAssertTrue(app.staticTexts["No Results for “hinges”"].waitForExistence(timeout: 10))
    let advice = app.staticTexts["Check the spelling or try a new search."]
    XCTAssertGreaterThanOrEqual(try advice.labelContrast(), 4.5)
    try app.performGroceriesAudit()
    search.buttons["Clear text"].tap()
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

  // The photo follows one finger or two, and the crop takes what the square showed.
  @MainActor
  func testFingersMoveThePhoto() async throws {
    let app = XCUIApplication.groceries()
    app.openNewItem()
    let photo = app.openCropScreen()
    photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
      .press(
        forDuration: 0,
        thenDragTo: photo.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
      )
    XCTAssertEqual(photo.text, "Zoomed to 100 percent")
    XCTAssertEqual(try app.cropEdges(), .init(left: .side, right: .middle))
    app.navigationBars["Crop Photo"].buttons["Cancel"].tap()

    app.openCropScreen()
    // Both move right as they spread.
    let fingers = TwoFingers(
      firstToLift: .init(lands: -140, spreadsTo: -45),
      lastToLift: .init(lands: 20, spreadsTo: 165),
      dragsTo: 165
    )
    try await fingers.play(around: photo.center)
    XCTAssertNotEqual(photo.text, "Zoomed to 100 percent")
    XCTAssertEqual(try app.cropEdges(), .init(left: .side, right: .middle))
    app.navigationBars["Crop Photo"].buttons["Done"].tap()
    XCTAssertTrue(app.itemImage.waitForValue("Photo"))
    XCTAssertEqual(try app.itemImage.edges(), .init(left: .side, right: .middle))
  }

  // Once either finger of a pinch lifts, the one still down moves the photo and never zooms it.
  @MainActor
  func testAFingerLeftFromAPinchMovesThePhoto() async throws {
    let app = XCUIApplication.groceries()
    app.openNewItem()
    let left = TwoFingers.Finger(lands: -80, spreadsTo: -105)
    let right = TwoFingers.Finger(lands: 80, spreadsTo: 105)
    for (fingers, edges) in [
      (
        TwoFingers(firstToLift: left, lastToLift: right, dragsTo: -25),
        PhotoEdges(left: .middle, right: .side)
      ),
      (
        TwoFingers(firstToLift: right, lastToLift: left, dragsTo: 25),
        PhotoEdges(left: .side, right: .middle)
      ),
    ] {
      let photo = app.openCropScreen()
      let center = photo.center
      var playing = true
      let touches = Task {
        defer { playing = false }
        try await fingers.play(around: center)
      }
      var zooms: [Int] = []
      while playing {
        zooms.append(try photo.zoom())
        await Task.yield()
      }
      try await touches.value
      zooms.append(try photo.zoom())
      XCTAssertGreaterThan(zooms.last ?? 0, 100)
      XCTAssertEqual(zooms, zooms.sorted())
      XCTAssertEqual(try app.cropEdges(), edges)
      app.navigationBars["Crop Photo"].buttons["Done"].tap()
      XCTAssertTrue(app.itemImage.waitForValue("Photo"))
      XCTAssertEqual(try app.itemImage.edges(), edges)
    }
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

// Which part of the sample picture shows at each edge of a photo: its green middle, or the gray at
// either side of it.
private struct PhotoEdges: Equatable {
  enum Part {
    case middle, side
  }

  let left: Part
  let right: Part
}

extension XCUIApplication {
  // Adds an item at first launch and opens its details.
  @MainActor
  fileprivate func openNewItem() {
    enterName("Alex")
    addItem("Milk")
    XCTAssertTrue(entry("Milk").waitForExistence(timeout: 10))
    entry("Milk").tap()
  }

  // Opens the crop screen on the sample picture, from an item's form, and returns its photo.
  @MainActor
  @discardableResult
  fileprivate func openCropScreen() -> XCUIElement {
    changeImage("Choose Photo")
    let photo = images["Photo"]
    XCTAssertTrue(photo.waitForExistence(timeout: 10))
    return photo
  }

  // The edges of the crop's square, which is 16 points in from the screen's.
  @MainActor
  fileprivate func cropEdges() throws -> PhotoEdges { try images["Photo"].edges(inset: 16) }
}

extension XCUIElement {
  @MainActor
  fileprivate var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

  // The zoom the crop screen says, in percent.
  @MainActor
  fileprivate func zoom() throws -> Int { try XCTUnwrap(Int(text.filter(\.isNumber))) }

  // What shows a few points inside the photo's edges, which are `inset` points inside the element's.
  @MainActor
  fileprivate func edges(inset: Double = 0) throws -> PhotoEdges {
    let image = try XCTUnwrap(screenshot().image.cgImage)
    let scale = Double(image.width) / frame.width
    func part(atX x: Double) throws -> PhotoEdges.Part {
      let point = CGRect(x: x * scale, y: Double(image.height) / 2, width: 1, height: 1)
      let pixel = try XCTUnwrap(image.cropping(to: point))
      let context = try XCTUnwrap(
        unsafe CGContext(
          data: nil,
          width: 1,
          height: 1,
          bitsPerComponent: 8,
          bytesPerRow: 4,
          space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
      )
      context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      let color = [UInt8](try XCTUnwrap(context.makeImage()?.dataProvider?.data) as Data)
      return Int(color[1]) - Int(color[0]) > 50 ? .middle : .side
    }
    let edge = inset + 10
    return PhotoEdges(left: try part(atX: edge), right: try part(atX: frame.width - edge))
  }

  // Waits for the element to exist with this value.
  @MainActor
  fileprivate func waitForValue(_ value: String) -> Bool {
    waitForExistence(timeout: 10) && wait(for: \.text, toEqual: value, timeout: 10)
  }
}
