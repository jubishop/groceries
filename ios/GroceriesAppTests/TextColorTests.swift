import SwiftUI
import Testing
import UIKit

@testable import Groceries

// SwiftUI can resolve colors on its rendering thread while something animates.
@MainActor
struct TextColorTests {
  @Test func resolvesForEachThemeOffTheMainActor() async {
    for color in [Color.muted, .danger] {
      let light = await resolve(UIColor(color), in: .light)
      let dark = await resolve(UIColor(color), in: .dark)
      #expect(light != dark)
    }
  }

  @concurrent
  private func resolve(_ color: UIColor, in style: UIUserInterfaceStyle) async -> UIColor {
    color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
  }
}
