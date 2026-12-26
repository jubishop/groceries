import AppSync
import CoreGraphics
import Foundation
import GroceriesSync
import ImageIO

// A photo ready to keep and upload: a square JPEG within the server's limits, and its address.
public struct PreparedPhoto: Equatable, Sendable {
  public let jpeg: Data
  public let address: String

  init(jpeg: Data) {
    self.jpeg = jpeg
    address = PhotoAddress.of(jpeg)
  }
}

// Turns a picture from the camera or library into an item's photo: read upright for the crop
// screen, then cropped to its square, at most 1,600 pixels a side, and encoded as a JPEG of at most
// 1 MiB, lowering the quality and size until it fits. The JPEG is drawn from the pixels alone, so
// the original's metadata, such as where it was taken, stays on the phone.
public enum PhotoPreparation {
  public enum Failure: Error, Equatable {
    case unreadable
    case unconvertible
    case tooLarge
  }

  // The picture's long side on the crop screen, in pixels, which leaves detail to zoom into.
  static let openedSide = 3_200
  static let attempts: [(side: Int, quality: Double)] = [
    (SyncLimits.photoEdge, 0.8), (SyncLimits.photoEdge, 0.6), (1_200, 0.6), (900, 0.5), (600, 0.5),
  ]

  // These run off the caller's actor, since decoding, encoding, and hashing take a moment.

  // A picture as the crop screen shows it.
  @concurrent
  static func open(_ picture: Data) async throws(Failure) -> CGImage {
    guard let source = CGImageSourceCreateWithData(picture as CFData, nil),
      CGImageSourceGetCount(source) > 0,
      let image = ImageCoding.image(from: source, longSide: openedSide)
    else { throw .unreadable }
    return image
  }

  @concurrent
  static func photo(from image: CGImage, cropped crop: SquareCrop) async throws(Failure)
    -> PreparedPhoto
  {
    guard let square = image.cropping(to: crop.rect) else { throw .unconvertible }
    for attempt in attempts {
      guard let drawn = draw(square, side: min(attempt.side, square.width)),
        let jpeg = ImageCoding.jpeg(drawn, quality: attempt.quality)
      else { throw .unconvertible }
      if jpeg.count <= SyncLimits.photoBytes { return PreparedPhoto(jpeg: jpeg) }
    }
    throw .tooLarge
  }

  // A photo at most `side` pixels wide, for a view of that size.
  @concurrent
  static func preview(of jpeg: Data, side: Int) async -> CGImage? {
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
    return ImageCoding.image(from: source, longSide: side)
  }

  // The square redrawn at `side` pixels in sRGB, on white where the picture is see-through, which a
  // JPEG can't be.
  private static func draw(_ square: CGImage, side: Int) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let context = unsafe CGContext(
      data: nil,
      width: side,
      height: side,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )
    guard let context else { return nil }
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(bounds)
    context.interpolationQuality = .high
    context.draw(square, in: bounds)
    return context.makeImage()
  }
}

// The square of a picture that becomes its photo, as the crop screen pans and zooms it. It opens
// centered and as large as the picture allows, and always stays inside the picture.
public struct SquareCrop: Equatable, Sendable {
  public static let zooms = 1.0...5.0

  // The picture's size, in pixels.
  let width: Double
  let height: Double
  // How much smaller the square is than the largest that fits.
  public private(set) var zoom = 1.0
  // The square's center, in pixels from the picture's top left.
  private(set) var centerX: Double
  private(set) var centerY: Double

  init(width: Int, height: Int) {
    self.width = Double(width)
    self.height = Double(height)
    centerX = self.width / 2
    centerY = self.height / 2
  }

  // The square's side, in pixels.
  public var side: Double { min(width, height) / zoom }

  // The square in whole pixels, from the picture's top left.
  var rect: CGRect {
    let side = max(self.side.rounded(.down), 1)
    return CGRect(
      x: min((centerX - side / 2).rounded(), width - side),
      y: min((centerY - side / 2).rounded(), height - side),
      width: side,
      height: side
    )
  }

  // The crop after zooming in by `factor`, or out when it is under 1, about the square's center.
  public func zoomed(by factor: Double) -> SquareCrop {
    var crop = self
    crop.zoom = min(max(zoom * factor, Self.zooms.lowerBound), Self.zooms.upperBound)
    crop.keepInside()
    return crop
  }

  // The crop after dragging the picture right and down by these shares of the square's side, which
  // moves the square left and up on the picture.
  public func dragged(right: Double, down: Double) -> SquareCrop {
    var crop = self
    crop.centerX -= right * side
    crop.centerY -= down * side
    crop.keepInside()
    return crop
  }

  // Where the picture sits around the square, as shares of the square's side: its size, and how far
  // its center is right of and below the square's.
  public var placement: (width: Double, height: Double, right: Double, down: Double) {
    (
      width / side, height / side, (width / 2 - centerX) / side, (height / 2 - centerY) / side
    )
  }

  private mutating func keepInside() {
    centerX = min(max(centerX, side / 2), width - side / 2)
    centerY = min(max(centerY, side / 2), height - side / 2)
  }
}
