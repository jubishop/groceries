import GroceriesKit
import Testing
import UIKit

@testable import Groceries

@MainActor
struct ClipArtTests {
  // iOS draws an SVG only from a compiled asset catalog, which the app's build makes.
  @Test func theBuiltAppHasEveryDrawing() throws {
    let catalog = try ClipArtCatalog(contentsOf: Bundle.clipArt.url("catalog.json"))
    let drawings = catalog.categories.flatMap(\.drawings)
    #expect(drawings.count > 300)
    for drawing in drawings {
      let image = UIImage(named: drawing.key, in: .clipArt, with: nil)
      #expect(image != nil, "\(drawing.key)")
    }
  }

  // The system closes an app that opens the camera without saying why.
  @Test func theBuiltAppSaysWhyItUsesTheCamera() {
    let reason = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String
    #expect(reason?.isEmpty == false)
  }
}
