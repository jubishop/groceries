import Testing
import UIKit

@testable import Groceries
@testable import GroceriesKit

@MainActor
struct CropGesturesTests {
  // Before a pan begins, it counts travel that it takes back as it does, so a photo that followed it
  // would jump.
  @Test func aPinchLeavesOutADragThatHasNotBegun() throws {
    let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in }
    let model = PhotoCropModel(image: try #require(picture.cgImage)) { _, _ in }
    let pan = FakePan()
    let pinch = FakePinch()
    let gestures = CropGestures.Coordinator(model: model, side: 100, pan: pan, pinch: pinch)

    pan.travel = 9
    pinch.stage = .began
    pinch.scale = 2
    gestures.follow(pinch)
    #expect(model.crop.zoom == 2)
    #expect(model.crop.placement.right == 0)

    pan.stage = .began
    pan.travel = 1
    gestures.follow(pan)
    #expect(model.crop.zoom == 2)
    #expect(abs(model.crop.placement.right - 0.01) < 0.000_1)
  }
}

// Recognizers that say what a test has them say, since real ones measure only real touches.
private final class FakePan: UIPanGestureRecognizer {
  var stage = State.possible
  var travel = 0.0
  override var state: State {
    get { stage }
    set { stage = newValue }
  }
  override func translation(in view: UIView?) -> CGPoint { CGPoint(x: travel, y: 0) }
}

private final class FakePinch: UIPinchGestureRecognizer {
  var stage = State.possible
  override var state: State {
    get { stage }
    set { stage = newValue }
  }
}
