import SwiftUI
import UIKit

// Says whether a finger is on the view, without taking part in the view's own taps, swipes, and
// scrolling.
struct TouchFollower: UIGestureRecognizerRepresentable {
  let onChange: (Bool) -> Void

  func makeUIGestureRecognizer(context: Context) -> TouchRecognizer {
    let recognizer = TouchRecognizer()
    recognizer.onChange = onChange
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: TouchRecognizer, context: Context) {
    recognizer.onChange = onChange
  }
}

// It never recognizes a gesture, so it neither stops another one nor is stopped by it.
final class TouchRecognizer: UIGestureRecognizer {
  var onChange: ((Bool) -> Void)?
  private var fingers = 0

  init() {
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    delaysTouchesEnded = false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesBegan(touches, with: event)
    if fingers == 0 { onChange?(true) }
    fingers += touches.count
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    lift(touches.count)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesCancelled(touches, with: event)
    lift(touches.count)
  }

  // UIKit also calls this when the view goes away under a finger.
  override func reset() {
    super.reset()
    if fingers > 0 { onChange?(false) }
    fingers = 0
  }

  override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }

  override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

  // Failing once the last finger is up has UIKit reset it for the next touch.
  private func lift(_ count: Int) {
    if fingers <= count { state = .failed } else { fingers -= count }
  }
}
