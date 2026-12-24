import CoreGraphics
import XCTest

extension XCUIElement {
  // The WCAG contrast ratio between a text and its plain background, from a
  // screenshot of the text's middle: the background is the most common color
  // there, and the text the color whose luminance is farthest from it. Use it
  // while a search is active, when the accessibility audit passes the searched
  // screen's text at any contrast.
  @MainActor
  func labelContrast() throws -> Double {
    let image = try XCTUnwrap(screenshot().image.cgImage)
    let pixels = try XCTUnwrap(image.dataProvider?.data as Data?)
    guard image.bitsPerComponent == 8, image.bitsPerPixel == 32 else {
      throw ContrastError(description: "Unexpected pixel format \(image.bitmapInfo)")
    }
    let channels = try Self.channelOffsets(image)
    var counts: [Int: Int] = [:]
    var luminances: [Int: Double] = [:]
    for y in image.height / 4..<image.height * 3 / 4 {
      for x in image.width / 5..<image.width * 4 / 5 {
        let pixel = y * image.bytesPerRow + x * 4
        let rgb = channels.map { Int(pixels[pixel + $0]) }
        let key = rgb[0] << 16 | rgb[1] << 8 | rgb[2]
        counts[key, default: 0] += 1
        if luminances[key] == nil { luminances[key] = Self.luminance(rgb) }
      }
    }
    let common = try XCTUnwrap(counts.max { $0.value < $1.value }?.key)
    let background = try XCTUnwrap(luminances[common])
    let label = try XCTUnwrap(
      luminances.values.max { abs($0 - background) < abs($1 - background) }
    )
    return (max(background, label) + 0.05) / (min(background, label) + 0.05)
  }

  // Where red, green, and blue sit in each pixel's four bytes.
  private static func channelOffsets(_ image: CGImage) throws -> [Int] {
    let alphaFirst: Bool
    switch image.alphaInfo {
    case .first, .premultipliedFirst, .noneSkipFirst: alphaFirst = true
    case .last, .premultipliedLast, .noneSkipLast: alphaFirst = false
    default: throw ContrastError(description: "Unexpected alpha \(image.alphaInfo)")
    }
    switch (image.byteOrderInfo, alphaFirst) {
    case (.order32Little, true): return [2, 1, 0]
    case (.order32Little, false): return [3, 2, 1]
    case (.orderDefault, true), (.order32Big, true): return [1, 2, 3]
    case (.orderDefault, false), (.order32Big, false): return [0, 1, 2]
    default: throw ContrastError(description: "Unexpected byte order \(image.byteOrderInfo)")
    }
  }

  // WCAG relative luminance of an sRGB color.
  private static func luminance(_ rgb: [Int]) -> Double {
    let linear = rgb.map { channel in
      let value = Double(channel) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }
}

struct ContrastError: Error, CustomStringConvertible {
  let description: String
}
