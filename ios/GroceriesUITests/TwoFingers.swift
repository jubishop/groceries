import XCTest

// Two fingers that land together, spread apart, and lift one at a time, which XCUITest's own
// gestures can't do: they lift every finger at once. It plays them through XCTest's private event
// classes, which take on the protocols below.
struct TwoFingers {
  // Points right of the element's center.
  struct Finger {
    let lands: Double
    let spreadsTo: Double
  }

  let firstToLift: Finger
  let lastToLift: Finger
  // Where the last finger drags once the first has lifted.
  let dragsTo: Double

  // Returns once both fingers have lifted.
  @concurrent
  func play(around center: CGPoint) async throws {
    let pathClass: AnyClass = try XCTUnwrap(NSClassFromString("XCPointerEventPath"))
    let recordClass: AnyClass = try XCTUnwrap(NSClassFromString("XCSynthesizedEventRecord"))
    class_addProtocol(pathClass, (any TouchPath).self)
    class_addProtocol(recordClass, (any TouchRecord).self)
    let pathType = try XCTUnwrap(pathClass as? any TouchPath.Type)
    let recordType = try XCTUnwrap(recordClass as? any TouchRecord.Type)

    func path(_ finger: Finger) -> any TouchPath {
      let landing = CGPoint(x: center.x + finger.lands, y: center.y)
      let spread = CGPoint(x: center.x + finger.spreadsTo, y: center.y)
      let path = pathType.init(at: landing, offset: 0)
      path.move(to: landing, at: 0.1)
      path.move(to: spread, at: 0.6)
      path.move(to: spread, at: 1.2)
      return path
    }
    let first = path(firstToLift)
    first.liftUp(at: 1.2)
    let last = path(lastToLift)
    last.move(to: CGPoint(x: center.x + dragsTo, y: center.y), at: 1.8)
    last.liftUp(at: 2)

    let record = recordType.init(name: "Two fingers")
    // In this order, since XCTest mixes the fingers up when one it was given first lifts first.
    record.add(last)
    record.add(first)
    try record.synthesize()
  }
}

@objc private protocol TouchPath {
  @objc(initForTouchAtPoint:offset:) init(at point: CGPoint, offset: TimeInterval)
  @objc(moveToPoint:atOffset:) func move(to point: CGPoint, at offset: TimeInterval)
  @objc(liftUpAtOffset:) func liftUp(at offset: TimeInterval)
}

@objc private protocol TouchRecord {
  @objc(initWithName:) init(name: String)
  @objc(addPointerEventPath:) func add(_ path: any TouchPath)
  @objc(synthesizeWithError:) func synthesize() throws
}
