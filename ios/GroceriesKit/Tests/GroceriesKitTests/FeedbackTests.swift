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
    await model.attach([{ try image(600, 1200) }, { try image(800, 400) }])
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
    let load: @Sendable () async throws -> Data? = { try image(1320, 2868) }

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
    let noisy = try image(1500, 3000, noise: true)
    #expect(noisy.count > ScreenshotPreparation.limit)
    let jpeg = try await ScreenshotPreparation.jpeg(from: noisy)
    #expect(jpeg.count <= ScreenshotPreparation.limit)
  }

  @Test func dropsAScreenshotsLocation() async throws {
    let located = try image(400, 800, latitude: 37.77)
    #expect(try properties(located)[kCGImagePropertyGPSDictionary] != nil)
    let jpeg = try await ScreenshotPreparation.jpeg(from: located)
    #expect(try properties(jpeg)[kCGImagePropertyGPSDictionary] == nil)
  }

  @Test func saysWhenScreenshotsCannotBeAttached() async {
    let model = FeedbackModel(sender: nil)

    await model.attach([{ nil }, { throw CocoaError(.fileReadCorruptFile) }])
    #expect(model.failure == "2 screenshots couldn't be attached. Try others.")
    #expect(model.screenshots.isEmpty)

    model.failure = nil
    await model.attach([{ Data("not an image".utf8) }, { try image(300, 600) }])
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

// An image as the photo library gives one: a PNG screenshot, or with a latitude, a JPEG photo.
private func image(
  _ width: Int,
  _ height: Int,
  noise: Bool = false,
  latitude: Double? = nil
) throws -> Data {
  var random = SystemRandomNumberGenerator()
  let pixels = Data(
    (0..<(width * height * 4)).map { _ in noise ? UInt8.random(in: 0...255, using: &random) : 200 }
  )
  let provider = try #require(CGDataProvider(data: pixels as CFData))
  let drawn = unsafe CGImage(
    width: width,
    height: height,
    bitsPerComponent: 8,
    bitsPerPixel: 32,
    bytesPerRow: width * 4,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
    provider: provider,
    decode: nil,
    shouldInterpolate: false,
    intent: .defaultIntent
  )
  let image = try #require(drawn)
  let data = NSMutableData()
  let type = latitude == nil ? UTType.png : .jpeg
  let destination = try #require(
    CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
  )
  var properties: [CFString: Any] = [:]
  if let latitude {
    properties[kCGImagePropertyGPSDictionary] = [
      kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
    ]
  }
  CGImageDestinationAddImage(destination, image, properties as CFDictionary)
  try #require(CGImageDestinationFinalize(destination))
  return data as Data
}

private func properties(_ data: Data) throws -> [CFString: Any] {
  let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
  return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
}
