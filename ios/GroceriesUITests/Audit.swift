import XCTest

extension XCUIApplication {
  // Audits the screen for contrast, clipped text, hit regions, and Dynamic
  // Type, one check at a time: in the iOS 27 Simulator, Screenr's audits of
  // several checks at once sometimes never finished while another Simulator
  // ran tests, and audits of one check each always did. Use it in place of
  // `performAccessibilityAudit(for:_:)`. It passes over the contrast of
  // disabled controls, such as a Save button with nothing to save, whose
  // dimming is the system's and which WCAG exempts. Each issue it reports
  // goes to the test's log with its element, since the failure names only
  // the check.
  @MainActor
  func performGroceriesAudit() throws {
    let checks: [XCUIAccessibilityAuditType] = [.hitRegion, .contrast, .textClipped, .dynamicType]
    for check in checks {
      try performAccessibilityAudit(for: check) { issue in
        if issue.auditType == .contrast, let element = issue.element, !element.isEnabled {
          return true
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
