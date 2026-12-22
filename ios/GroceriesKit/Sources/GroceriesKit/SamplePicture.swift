import CoreGraphics
import Foundation

// A made-up picture that UI tests of Groceries Dev take from the photo library, twice as wide as it is
// tall: a green square between two gray bands, so its centered crop is all green.
enum SamplePicture {
  static var jpeg: Data? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let context = unsafe CGContext(
      data: nil,
      width: 800,
      height: 400,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )
    guard let context else { return nil }
    context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 800, height: 400))
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.3, alpha: 1))
    context.fill(CGRect(x: 200, y: 0, width: 400, height: 400))
    guard let image = context.makeImage() else { return nil }
    return ImageCoding.jpeg(image, quality: 0.9)
  }
}
