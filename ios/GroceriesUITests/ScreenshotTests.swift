import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest

// The screenshots of the app that the README and the website show, of the made-up household on the
// "showcase" server, on Alex's phone on a Saturday morning. ios/Screenshots/retake runs these under a
// test plan of their own and keeps each one under its name.
final class ScreenshotTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
    // The app that each test opens draws its cursor without blinking, so any moment looks the same.
    CFPreferencesSetAppValue(
      "PrefersNonBlinkingCursorIndicator" as CFString,
      kCFBooleanTrue,
      "com.apple.Accessibility" as CFString
    )
    XCTAssertTrue(CFPreferencesAppSynchronize("com.apple.Accessibility" as CFString))
  }

  // The list in All and in two stores' views, the menu that switches between them, and suggestions.
  @MainActor
  func testList() throws {
    let app = openShowcase()
    try capture("all")

    app.pickView("Valley Grocers")
    try capture("store")

    app.openStoreMenu()
    try capture("store-menu")
    app.storeChoice("Corner Market").tap()
    XCTAssertTrue(app.navigationBars["Corner Market"].waitForExistence(timeout: 10))
    try capture("other-store")

    app.pickView("All")
    app.textFields["Add Item"].tap()
    app.textFields["Add Item"].typeText("ch")
    XCTAssertTrue(app.buttons["Add Cherry tomatoes"].waitForExistence(timeout: 10))
    try capture("suggestions")
  }

  @MainActor
  func testCart() throws {
    let app = openShowcase()
    app.pickView("Valley Grocers")
    for name in ["Bananas", "Avocados", "Spinach"] { app.checkOff(name) }
    let cart = app.staticTexts["In Cart (3)"]
    app.reveal(cart)
    cart.tap()
    XCTAssertTrue(app.backToListButton("Spinach").waitForExistence(timeout: 10))
    app.reveal(app.buttons["Clear Cart"])
    app.swipeUp()
    try capture("cart")
  }

  // In a store with no signal, which the script has the status bar show too, with two entries just
  // checked off.
  @MainActor
  func testOffline() throws {
    openShowcase().terminate()
    let app = XCUIApplication.groceries(
      fresh: false,
      now: Self.now,
      server: "offline",
      location: XCUIApplication.valleyGrocers,
      checkedWait: 600
    )
    XCTAssertTrue(app.navigationBars["Valley Grocers"].waitForExistence(timeout: 10))
    for name in ["Bananas", "Avocados"] {
      app.cartButton(name).tap()
      XCTAssertTrue(app.backToListButton(name).waitForExistence(timeout: 10))
    }
    XCTAssertTrue(app.descendants(matching: .any)["Sync Notice"].waitForExistence(timeout: 10))
    try capture("offline")
  }

  // An item's photo, note, and stores, and another's purchases.
  @MainActor
  func testItems() throws {
    let app = openShowcase()
    app.entry("Coffee").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Photo"))
    try capture("item")
    app.goBack()

    app.entry("Milk").tap()
    let timesBought = app.staticTexts["Bought 13 times"]
    app.reveal(timesBought)
    app.scroll(timesBought, to: 200)
    try capture("history")
  }

  @MainActor
  func testClipArt() throws {
    let app = openShowcase()
    app.entry("Bananas").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Clip art, Bananas"))
    app.changeImage("Choose Clip Art")
    XCTAssertTrue(app.staticTexts["Suggested"].waitForExistence(timeout: 10))
    try capture("clip-art")
  }

  @MainActor
  func testVisits() throws {
    let app = openShowcase()
    app.openStores()
    app.storeRow("Valley Grocers").tap()
    let timesVisited = app.staticTexts["Visited 13 times"]
    app.reveal(timesVisited)
    app.scroll(timesVisited, to: 200)
    try capture("visits")

    let visit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Oct 3,'")).firstMatch
    let arrival = visit.label
    visit.tap()
    XCTAssertTrue(app.navigationBars[arrival].waitForExistence(timeout: 10))
    try capture("visit")
  }

  @MainActor
  func testRememberedItems() throws {
    let app = openShowcase()
    app.buttons["Remembered Items"].tap()
    XCTAssertTrue(app.navigationBars["Remembered Items"].waitForExistence(timeout: 10))
    try capture("remembered")
  }

  // Saturday, October 10, 2026, at the time that the status bar shows.
  private static let now = DateComponents(
    calendar: .current,
    year: 2026,
    month: 10,
    day: 10,
    hour: 9,
    minute: 41
  )
  .date

  // Opens Alex's list, once its photo has arrived.
  @MainActor
  private func openShowcase() -> XCUIApplication {
    let app = XCUIApplication.groceries(now: Self.now, server: "showcase")
    app.choose("Alex")
    XCTAssertTrue(app.entry("Coffee").waitForExistence(timeout: 10))
    app.entry("Coffee").tap()
    XCTAssertTrue(app.itemImage.waitForValue("Photo"))
    app.goBack()
    XCTAssertTrue(app.navigationBars["Groceries"].waitForExistence(timeout: 10))
    return app
  }

  // Keeps what is on screen, status bar included, under this name in the result bundle, once two
  // pictures half a second apart are the same, so nothing is still moving or fading, and don't show
  // the home indicator, which holds still for about a second. It is redrawn opaque in sRGB, so
  // ImageIO leaves the alpha channel out of the PNG.
  @MainActor
  private func capture(_ name: String) throws {
    var screenshot = XCUIScreen.main.screenshot()
    var isStill = false
    for _ in 0..<20 where !isStill {
      Thread.sleep(forTimeInterval: 0.5)
      let next = XCUIScreen.main.screenshot()
      isStill =
        try next.pngRepresentation == screenshot.pngRepresentation && !showsHomeIndicator(next)
      screenshot = next
    }
    XCTAssertTrue(isStill, "The screen kept changing, or kept showing the home indicator")

    let image = screenshot.image
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    format.opaque = true
    format.preferredRange = .standard
    let redrawn = UIGraphicsImageRenderer(size: image.size, format: format)
      .image { _ in image.draw(at: .zero) }
    let png = NSMutableData()
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
    )
    CGImageDestinationAddImage(destination, try XCTUnwrap(redrawn.cgImage), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let attachment = XCTAttachment(data: png as Data, uniformTypeIdentifier: UTType.png.identifier)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  // Whether the home indicator shows, as it does for a moment after the app opens: a bar in the
  // middle of the bottom of the screen, with a sharp edge above and below along most of it. What is
  // behind it, such as a row's text, shows through and can hide the rest.
  @MainActor
  private func showsHomeIndicator(_ screenshot: XCUIScreenshot) throws -> Bool {
    let image = screenshot.image
    let pixels = try XCTUnwrap(image.cgImage)
    let bytes = try XCTUnwrap(pixels.dataProvider?.data as Data?)
    // How green the screen is this far, in points, right of its middle and up from its bottom.
    func green(_ right: Double, _ up: Double) -> Int {
      let column = Int((image.size.width / 2 + right) * image.scale)
      let row = Int((image.size.height - up) * image.scale)
      return Int(bytes[row * pixels.bytesPerRow + column * pixels.bitsPerPixel / 8 + 1])
    }
    let places = Array(stride(from: -50.0, through: 50, by: 5))
    let edged = places.filter { right in
      [(14.0, 12.0), (9.0, 7.0)].allSatisfy { abs(green(right, $0) - green(right, $1)) > 30 }
    }
    return edged.count * 2 > places.count
  }
}

extension XCUIApplication {
  // Scrolls down until an element shows, which a list makes only as it nears the screen.
  @MainActor
  fileprivate func reveal(_ element: XCUIElement) {
    for _ in 0..<10 where !(element.exists && element.isHittable) { swipeUp() }
    XCTAssertTrue(element.isHittable)
  }

  // Scrolls so that an element's top is this far down the screen, in points, to the pixel. The list
  // stays put for a drag's first 10 points. A faster drag can lose more, and a short one flings it.
  @MainActor
  fileprivate func scroll(_ element: XCUIElement, to top: Double) {
    let tolerance = 0.2
    for _ in 0..<5 {
      let distance = top - element.frame.minY
      if abs(distance) < tolerance { break }
      // Within the part of the screen that scrolls.
      let step = distance < 0 ? max(distance - 10, -400) : min(distance + 10, 400)
      let start = coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: step < 0 ? 0.75 : 0.3))
      start.press(
        forDuration: 0.05,
        thenDragTo: start.withOffset(CGVector(dx: 0, dy: step)),
        withVelocity: 100,
        thenHoldForDuration: 0.3
      )
    }
    XCTAssertEqual(element.frame.minY, top, accuracy: tolerance, "\(element) is out of place")
  }
}
