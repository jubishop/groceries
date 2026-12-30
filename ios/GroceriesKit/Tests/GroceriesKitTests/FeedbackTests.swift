import AppSync
import AppSyncPhone
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import GroceriesKit

@MainActor
struct FeedbackTests {
  @Test func sendsTheTrimmedMessageWithItsScreenshots() async throws {
    let sender = RecordingFeedbackSender()
    let model = FeedbackModel(sender: sender)
    #expect(!model.hasDraft)
    model.message = "\n The cart is hard to find "
    await model.attach([{ try await screenshot(600, 1200) }, { try await screenshot(800, 400) }])
    #expect(model.hasDraft)
    let jpegs = model.screenshots.map(\.jpeg)
    #expect(jpegs.count == 2)

    model.send()

    #expect(
      sender.sent == [Feedback(message: "The cart is hard to find", screenshots: jpegs)]
    )
    #expect(model.phase == .sent)
    #expect(!model.hasDraft)
    #expect(!model.canSend)
  }

  @Test(arguments: ["", " \n "])
  func waitsForAMessage(_ message: String) {
    let sender = RecordingFeedbackSender()
    let model = FeedbackModel(sender: sender)
    model.message = message

    model.send()

    #expect(!model.canSend)
    #expect(sender.sent.isEmpty)
    #expect(model.phase == .composing)
  }

  @Test func aBuildWithNoSenderSendsNothing() {
    let model = FeedbackModel(sender: nil)
    model.message = "Hello"

    model.send()

    #expect(!model.isAvailable)
    #expect(!model.canSend)
    #expect(model.phase == .composing)
    #expect(model.message == "Hello")
  }

  // Sentry counts a message in Unicode code points: an emoji is one, and a decomposed é two.
  @Test func countsTheMessageAsSentryDoes() {
    let sender = RecordingFeedbackSender()
    let model = FeedbackModel(sender: sender)
    model.message = String(repeating: "a", count: 3686) + "  "
    #expect(model.messageLength == .short)
    model.message = String(repeating: "a", count: 3687)
    #expect(model.messageLength == .nearLimit(count: 3687))
    model.message = "🥛" + String(repeating: "a", count: 4093) + "e\u{301}\n"
    #expect(model.messageLength == .nearLimit(count: 4096))
    #expect(model.canSend)

    let long = String(repeating: "a", count: 4095) + "e\u{301}"
    model.message = long
    #expect(model.messageLength == .overLimit(count: 4097))
    #expect(!model.canSend)
    model.send()
    #expect(sender.sent.isEmpty)
    #expect(model.message == long)
  }

  @Test func downscalesScreenshotsAndAttachesAtMostThree() async throws {
    let model = FeedbackModel(sender: nil)
    let load: @Sendable () async throws -> Data? = { try await screenshot(1320, 2868) }

    await model.attach([load, load, load, load])

    #expect(model.screenshots.count == 3)
    #expect(model.remainingScreenshots == 0)
    #expect(model.failure == nil)
    let first = try #require(model.screenshots.first)
    let jpeg = try #require(CGImageSourceCreateWithData(first.jpeg as CFData, nil))
    #expect(CGImageSourceGetType(jpeg) as String? == UTType.jpeg.identifier)
    #expect(CGImageSourceCreateImageAtIndex(jpeg, 0, nil)?.height == 2048)
    #expect(first.thumbnail?.height == 512)

    model.remove(first.id)
    #expect(model.remainingScreenshots == 1)
  }

  // Noise compresses poorly, so the first attempts are over the limit.
  @Test func shrinksAScreenshotUntilItFits() async throws {
    let noisy = try await screenshot(1500, 3000, noise: true)
    #expect(noisy.count > ScreenshotPreparation.limit)
    let jpeg = try await ScreenshotPreparation.jpeg(from: noisy)
    #expect(jpeg.count <= ScreenshotPreparation.limit)
  }

  @Test func dropsAScreenshotsLocation() async throws {
    let located = try await file(picture(400, 800))
    #expect(try properties(of: located)[kCGImagePropertyGPSDictionary] != nil)
    let jpeg = try await ScreenshotPreparation.jpeg(from: located)
    #expect(try properties(of: jpeg)[kCGImagePropertyGPSDictionary] == nil)
  }

  @Test func saysWhenScreenshotsCannotBeAttached() async {
    let model = FeedbackModel(sender: nil)

    await model.attach([{ nil }, { throw CocoaError(.fileReadCorruptFile) }])
    #expect(model.failure == "2 screenshots couldn't be attached. Try others.")
    #expect(model.screenshots.isEmpty)

    model.failure = nil
    await model.attach([{ Data("not an image".utf8) }, { try await screenshot(300, 600) }])
    #expect(model.failure == "A screenshot couldn't be attached. Try another.")
    #expect(model.screenshots.count == 1)
    #expect(model.phase == .composing)
  }
}

private final class RecordingFeedbackSender: FeedbackSender {
  private let reports = Mutex<[Feedback]>([])

  var sent: [Feedback] { reports.withLock { $0 } }

  func send(_ feedback: Feedback) {
    reports.withLock { $0.append(feedback) }
  }
}

// A screenshot as the photo library gives one.
private func screenshot(_ width: Int, _ height: Int, noise: Bool = false) async throws -> Data {
  try await file(picture(width, height, noise: noise), as: .png)
}
