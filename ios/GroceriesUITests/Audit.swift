import XCTest

extension XCUIApplication {
  // Audits the screen for contrast, clipped text, hit regions, and Dynamic
  // Type, one check at a time: in the iOS 27 Simulator, Screenr's audits of
  // several checks at once sometimes never finished while another Simulator
  // ran tests, and audits of one check each always did. Use it in place of
  // `performAccessibilityAudit(for:_:)`. It passes over what those checks get
  // wrong:
  //
  // - The contrast of disabled controls, such as a Save button with nothing
  //   to save, whose dimming is the system's and which WCAG exempts.
  // - The contrast of the Clip Art screen's drawings, whose colors the check
  //   takes for their names' text.
  // - The Dynamic Type of text low on the screen. The check enlarges the text
  //   and fails any that it no longer finds, as when what is above pushes it
  //   off the screen.
  //
  // Each issue it reports goes to the test's log with its element, since the
  // failure names only the check.
  @MainActor
  func performGroceriesAudit() throws {
    // By name, since the elements that the audit reports carry no identifier.
    let drawings = Set(
      buttons.matching(identifier: "Drawing").allElementsBoundByIndex.map(\.label)
    )
    let lowest = frame.height * 0.7
    let checks: [XCUIAccessibilityAuditType] = [.hitRegion, .contrast, .textClipped, .dynamicType]
    for check in checks {
      try performAccessibilityAudit(for: check) { issue in
        if let element = issue.element {
          switch issue.auditType {
          case .contrast where !element.isEnabled || drawings.contains(element.label):
            return true
          case .dynamicType where element.frame.maxY > lowest:
            return true
          default:
            break
          }
        }
        print(
          "Audit issue: \(issue.detailedDescription) Element: "
            + (issue.element?.debugDescription ?? "none")
        )
        return false
      }
    }
  }
}
