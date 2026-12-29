import CoreGraphics
import CoreText
import Foundation

// The made-up photo of the coffee in the app's screenshots: a paper bag on a kitchen counter. It is
// drawn, so it shows nobody's kitchen and no brand.
enum ShowcasePhoto {
  private static let side = 1_000

  static var jpeg: Data? {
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
    let drawing = Drawing(context: context, space: space)
    drawing.kitchen()
    drawing.bag()
    drawing.label()
    drawing.beans()
    guard let image = context.makeImage() else { return nil }
    return ImageCoding.jpeg(image, quality: 0.85)
  }

  private struct Drawing {
    let context: CGContext
    let space: CGColorSpace

    // A wall lit from the left, and the counter in front of it.
    func kitchen() {
      shade(
        CGRect(x: 0, y: 260, width: 1_000, height: 740),
        [(0.93, 0.90, 0.84), (0.80, 0.77, 0.71)],
        from: CGPoint(x: 0, y: 1_000),
        to: CGPoint(x: 1_000, y: 300)
      )
      shade(
        CGRect(x: 0, y: 0, width: 1_000, height: 260),
        [(0.60, 0.42, 0.27), (0.74, 0.55, 0.37)],
        from: CGPoint(x: 0, y: 260),
        to: CGPoint(x: 0, y: 0)
      )
      context.setLineWidth(3)
      for (index, height) in [36.0, 92, 150, 204].enumerated() {
        context.setStrokeColor(color(0.45, 0.30, 0.18, 0.25))
        context.move(to: CGPoint(x: 0, y: height))
        context.addCurve(
          to: CGPoint(x: 1_000, y: height + 8),
          control1: CGPoint(x: 300, y: height + Double(index * 7 - 12)),
          control2: CGPoint(x: 680, y: height - Double(index * 9 - 14))
        )
        context.strokePath()
      }
    }

    // The bag, darker toward its sides, with its top folded over and its shadow on the counter.
    func bag() {
      let body = path([(262, 128), (738, 128), (752, 760), (248, 760)])
      context.saveGState()
      context.setShadow(
        offset: CGSize(width: 46, height: -18),
        blur: 70,
        color: color(0.16, 0.09, 0.04, 0.65)
      )
      context.addPath(body)
      context.setFillColor(color(0.62, 0.44, 0.28))
      context.fillPath()
      context.restoreGState()
      let paper = [(0.55, 0.38, 0.24), (0.79, 0.60, 0.41), (0.73, 0.54, 0.36), (0.50, 0.34, 0.21)]
      fill(body, paper)
      let fold = path([(244, 742), (756, 742), (748, 872), (252, 872)])
      context.saveGState()
      context.setShadow(
        offset: CGSize(width: 0, height: -12),
        blur: 22,
        color: color(0.16, 0.09, 0.04, 0.55)
      )
      context.addPath(fold)
      context.setFillColor(color(0.62, 0.44, 0.28))
      context.fillPath()
      context.restoreGState()
      fill(fold, paper.map { ($0.0 * 1.06, $0.1 * 1.06, $0.2 * 1.06) })
      // Creases, each a dark line beside a light one.
      let creases = [
        [(318.0, 742.0), (300, 560), (306, 128)], [(684, 742), (704, 520), (694, 128)],
        [(250, 806), (500, 800), (750, 808)],
      ]
      context.setLineWidth(4)
      for crease in creases {
        for (shift, tone) in [
          (0.0, color(0.36, 0.23, 0.13, 0.35)), (4, color(1, 0.90, 0.75, 0.28)),
        ] {
          context.setStrokeColor(tone)
          context.move(to: CGPoint(x: crease[0].0 + shift, y: crease[0].1 - shift))
          context.addQuadCurve(
            to: CGPoint(x: crease[2].0 + shift, y: crease[2].1 - shift),
            control: CGPoint(x: crease[1].0 + shift, y: crease[1].1 - shift)
          )
          context.strokePath()
        }
      }
    }

    func label() {
      let label = unsafe CGPath(
        roundedRect: CGRect(x: 336, y: 250, width: 328, height: 360),
        cornerWidth: 14,
        cornerHeight: 14,
        transform: nil
      )
      fill(label, [(0.93, 0.90, 0.83), (0.98, 0.96, 0.91), (0.90, 0.87, 0.80)])
      context.setFillColor(color(0.24, 0.15, 0.10))
      context.fill(CGRect(x: 336, y: 520, width: 328, height: 46))
      write("COFFEE", size: 62, at: 432, color(0.24, 0.15, 0.10))
      write("Dark roast", size: 40, at: 366, color(0.55, 0.27, 0.12))
      write("Whole beans", size: 32, at: 306, color(0.36, 0.27, 0.20))
    }

    // A few spilled in front of the bag.
    func beans() {
      let places = [
        (158.0, 118.0, 0.5), (226, 74, -0.4), (306, 60, 1.1), (764, 66, 0.2), (838, 104, -0.7),
        (700, 48, 0.9),
      ]
      for (x, y, turn) in places {
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.rotate(by: turn)
        context.setShadow(
          offset: CGSize(width: 8, height: -6),
          blur: 10,
          color: color(0.16, 0.09, 0.04, 0.6)
        )
        context.setFillColor(color(0.27, 0.15, 0.08))
        context.fillEllipse(in: CGRect(x: -32, y: -21, width: 64, height: 42))
        context.restoreGState()
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.rotate(by: turn)
        context.setFillColor(color(0.52, 0.33, 0.20, 0.5))
        context.fillEllipse(in: CGRect(x: -22, y: 3, width: 36, height: 12))
        context.setStrokeColor(color(0.12, 0.06, 0.03))
        context.setLineWidth(4)
        context.move(to: CGPoint(x: -29, y: 0))
        context.addCurve(
          to: CGPoint(x: 29, y: 0),
          control1: CGPoint(x: -8, y: 9),
          control2: CGPoint(x: 8, y: -9)
        )
        context.strokePath()
        context.restoreGState()
      }
    }

    // Writes a line centered on the label, with its baseline at this height.
    private func write(_ text: String, size: Double, at height: Double, _ color: CGColor) {
      let font = CTFontCreateWithName("Georgia-Bold" as CFString, size, nil)
      let attributes =
        [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
      guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return }
      let line = CTLineCreateWithAttributedString(string)
      let width = CTLineGetBoundsWithOptions(line, []).width
      context.textPosition = CGPoint(x: 500 - width / 2, y: height)
      CTLineDraw(line, context)
    }

    private func path(_ corners: [(Double, Double)]) -> CGPath {
      let path = CGMutablePath()
      path.addLines(between: corners.map { CGPoint(x: $0.0, y: $0.1) })
      path.closeSubpath()
      return path
    }

    // Fills a shape with colors that change from its left to its right.
    private func fill(_ shape: CGPath, _ colors: [(Double, Double, Double)]) {
      context.saveGState()
      context.addPath(shape)
      context.clip()
      let bounds = shape.boundingBox
      shade(
        bounds,
        colors,
        from: CGPoint(x: bounds.minX, y: 0),
        to: CGPoint(x: bounds.maxX, y: 0)
      )
      context.restoreGState()
    }

    private func shade(
      _ area: CGRect,
      _ colors: [(Double, Double, Double)],
      from start: CGPoint,
      to end: CGPoint
    ) {
      let stops = colors.map { color($0.0, $0.1, $0.2) } as CFArray
      guard let gradient = unsafe CGGradient(colorsSpace: space, colors: stops, locations: nil)
      else { return }
      context.saveGState()
      context.clip(to: area)
      context.drawLinearGradient(
        gradient,
        start: start,
        end: end,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
      )
      context.restoreGState()
    }

    private func color(
      _ red: Double,
      _ green: Double,
      _ blue: Double,
      _ alpha: Double = 1
    ) -> CGColor {
      CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
  }
}
