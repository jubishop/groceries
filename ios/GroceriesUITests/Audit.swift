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
  // - The Dynamic Type of the texts `pushedOff` names. The check enlarges the
  //   screen's text and fails any that it no longer finds, as when what is
  //   above pushes it off the screen. It calls such a text's sizes partially
  //   unsupported, and a fixed size unsupported, which fails even here.
  //
  // Each issue it reports goes to the test's log with its element, since the
  // failure names only the check.
  @MainActor
  func performGroceriesAudit(pushedOff: Set<String> = []) throws {
    let checks: [XCUIAccessibilityAuditType] = [.hitRegion, .contrast, .textClipped, .dynamicType]
    for check in checks {
      try performAccessibilityAudit(for: check) { issue in
        if let element = issue.element {
          switch issue.auditType {
          case .contrast where !element.isEnabled:
            return true
          case .dynamicType
          where pushedOff.contains(element.label)
            && issue.compactDescription.contains("partially unsupported"):
            return true
          default:
            break
          }
        }
        print(
          "Audit issue: \(issue.compactDescription). \(issue.detailedDescription) Element: "
            + (issue.element?.debugDescription ?? "none")
        )
        return false
      }
    }
  }
}
