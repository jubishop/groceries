// Draws the app icons into Groceries/Assets.xcassets: a white shopping cart on
// the app's accent green for Groceries, and on its lighter dark-mode accent for
// Groceries Dev. Each is one opaque 1024-pixel PNG, since App Store Connect
// rejects an icon with an alpha channel, and iOS rounds the corners itself.
//
// Run it from any directory after changing the drawing, and commit the images:
//
//   swift ios/Icons/generate-app-icons.swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private enum IconError: Error {
  case drawing(String)
  case writing(URL)
}

private enum Cart {
  // The cart in its own units, with the origin at the top left and y growing
  // downward. The icon scales and centers it.
  static let strokes: [[CGPoint]] = [
    // The handle's grip, then the cart's back down to the base.
    [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 192, y: 430)],
    // The basket's top, front, and bottom, from its corners on the back.
    [
      CGPoint(x: 117, y: 80), CGPoint(x: 680, y: 80), CGPoint(x: 625, y: 300),
      CGPoint(x: 164, y: 300),
    ],
    // The base.
    [CGPoint(x: 192, y: 430), CGPoint(x: 640, y: 430)],
  ]
  static let lineWidth: CGFloat = 60
  static let wheels = [CGPoint(x: 245, y: 525), CGPoint(x: 590, y: 525)]
  static let wheelRadius: CGFloat = 50

  // The cart's outline, to fill: its strokes with round ends and joins, and
  // its wheels.
  static var path: CGPath {
    let lines = CGMutablePath()
    for stroke in strokes {
      lines.addLines(between: stroke)
    }
    let path = CGMutablePath()
    path.addPath(
      lines.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
    )
    for center in wheels {
      path.addEllipse(
        in: CGRect(
          x: center.x - wheelRadius,
          y: center.y - wheelRadius,
          width: wheelRadius * 2,
          height: wheelRadius * 2
        )
      )
    }
    return path
  }
}

// The icon's side, and the cart's longer side in it, in pixels.
private let iconSide = 1024
private let cartSpan: CGFloat = 640

private func color(_ hex: Int) -> CGColor {
  CGColor(
    srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
    green: CGFloat((hex >> 8) & 0xFF) / 255,
    blue: CGFloat(hex & 0xFF) / 255,
    alpha: 1
  )
}

private func drawIcon(background: Int) throws -> CGImage {
  guard let space = CGColorSpace(name: CGColorSpace.sRGB),
    let context = CGContext(
      data: nil,
      width: iconSide,
      height: iconSide,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: space,
      // No alpha channel, so the PNG has none.
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )
  else {
    throw IconError.drawing("couldn't create an sRGB bitmap context")
  }
  let side = CGFloat(iconSide)
  context.setFillColor(color(background))
  context.fill(CGRect(x: 0, y: 0, width: side, height: side))

  // Flip to the cart's top-left origin, then scale and center it.
  let cart = Cart.path
  let bounds = cart.boundingBoxOfPath
  let scale = cartSpan / max(bounds.width, bounds.height)
  context.translateBy(x: 0, y: side)
  context.scaleBy(x: 1, y: -1)
  context.translateBy(
    x: (side - bounds.width * scale) / 2,
    y: (side - bounds.height * scale) / 2
  )
  context.scaleBy(x: scale, y: scale)
  context.translateBy(x: -bounds.minX, y: -bounds.minY)
  context.addPath(cart)
  context.setFillColor(color(0xFFFFFF))
  context.fillPath()

  guard let image = context.makeImage() else {
    throw IconError.drawing("couldn't make the image")
  }
  return image
}

private func writePNG(_ image: CGImage, to url: URL) throws {
  guard
    let destination = CGImageDestinationCreateWithURL(
      url as CFURL,
      UTType.png.identifier as CFString,
      1,
      nil
    )
  else {
    throw IconError.writing(url)
  }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination) else {
    throw IconError.writing(url)
  }
}

let assets = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appending(path: "Groceries/Assets.xcassets")
// Each icon set's name, which the variants' .xcconfig files pick, and its
// background: the accent green, and its lighter dark-mode value.
let icons = [("AppIcon", 0x1E7A34), ("DevAppIcon", 0x6FD883)]

do {
  for (name, background) in icons {
    let url = assets.appending(path: "\(name).appiconset/\(name).png")
    try writePNG(try drawIcon(background: background), to: url)
    print("Wrote \(url.path)")
  }
} catch {
  FileHandle.standardError.write(Data("generate-app-icons: \(error)\n".utf8))
  exit(1)
}
