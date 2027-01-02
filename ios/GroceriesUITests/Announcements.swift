import XCTest

// What the app under test has VoiceOver announce, which XCUITest doesn't say. XCTest's private
// accessibility client hears each kind of notification that it registers for, as the app posts it,
// and this listens in on the client from when it is made.
@MainActor
final class Announcements {
  // UIKit's `UIAccessibility.Notification.announcement`.
  private nonisolated static let kind: Int32 = 1008

  private var texts: [String] = []

  init() throws {
    let client = try XCTUnwrap(
      XCUIDevice.shared.value(forKey: "accessibilityInterface") as? NSObject
    )
    let clientClass: AnyClass = type(of: client)
    class_addProtocol(clientClass, (any NotificationClient).self)
    let registrar = try XCTUnwrap(client as? any NotificationClient)
    let selector = #selector((any NotificationClient).handle(_:from:payload:))
    let method = try unsafe XCTUnwrap(class_getInstanceMethod(clientClass, selector))
    typealias Handler = @convention(c) (NSObject, Selector, Int32, AnyObject?, AnyObject?) -> Void
    let original = unsafe unsafeBitCast(method_getImplementation(method), to: Handler.self)
    let listener: @convention(block) @Sendable (NSObject, Int32, AnyObject?, AnyObject?) -> Void = {
      [weak self] client, kind, element, payload in
      if kind == Self.kind {
        do {
          let text = try Self.text(payload)
          Task { @MainActor in self?.texts.append(text) }
        } catch {
          XCTFail("An announcement can't be read: \(error)")
        }
      }
      original(client, selector, kind, element, payload)
    }
    unsafe method_setImplementation(method, imp_implementationWithBlock(listener))
    try registrar.register(for: Self.kind)
  }

  // Waits for the app to announce this, and returns whether it did.
  func waitFor(_ text: String) -> Bool {
    let isHeard = NSPredicate { [self] _, _ in MainActor.assumeIsolated { texts.contains(text) } }
    let heard = XCTNSPredicateExpectation(predicate: isHeard, object: nil)
    return XCTWaiter.wait(for: [heard], timeout: 10) == .completed
  }

  // An announcement's payload is an archive of its text and the app's process.
  private nonisolated static func text(_ payload: AnyObject?) throws -> String {
    let archive = try XCTUnwrap(payload as? Data)
    let contents = try NSKeyedUnarchiver.unarchivedObject(
      ofClasses: [NSDictionary.self, NSString.self, NSNumber.self],
      from: archive
    )
    return try XCTUnwrap((contents as? [String: Any])?["data"] as? String)
  }
}

@objc private protocol NotificationClient {
  @objc(_registerForAXNotification:error:) func register(for notification: Int32) throws
  @objc(handleAccessibilityNotification:fromElement:payload:)
  func handle(_ notification: Int32, from element: AnyObject?, payload: AnyObject?)
}
