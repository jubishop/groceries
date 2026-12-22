import CoreGraphics
import Foundation
import ImageIO

// Turns a screenshot from the library into the JPEG that feedback attaches: upright, at most 2048
// pixels on its long side, and at most 1 MB, lowering the size and quality until it fits. The JPEG
// is drawn from the pixels alone, so the library's metadata, such as a location, stays on the
// phone.
enum ScreenshotPreparation {
  enum Failure: Error {
    case unreadable
    case unconvertible
    case tooLarge
  }

  static let limit = 1024 * 1024
  static let attempts: [(side: Int, quality: Double)] = [
    (2048, 0.8), (2048, 0.65), (1600, 0.65), (1280, 0.6), (1024, 0.5),
  ]
  // The long side of the form's preview, in pixels: its 64-point rows on a 3× screen, with room for
  // larger text.
  static let thumbnailSide = 512

  // Runs off the caller's actor, since decoding and encoding take a moment.
  @concurrent
  static func jpeg(from data: Data) async throws(Failure) -> Data {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetCount(source) > 0
    else { throw .unreadable }
    for attempt in attempts {
      guard let image = ImageCoding.image(from: source, longSide: attempt.side) else {
        throw .unreadable
      }
      guard let jpeg = ImageCoding.jpeg(image, quality: attempt.quality) else {
        throw .unconvertible
      }
      if jpeg.count <= limit { return jpeg }
    }
    throw .tooLarge
  }

  // The prepared JPEG's preview, decoded off the caller's actor.
  @concurrent
  static func thumbnail(of jpeg: Data) async -> CGImage? {
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
    return ImageCoding.image(from: source, longSide: thumbnailSide)
  }
}
