import XCTest

// An audit whose check threw, as when it ran out of time. XCTest's own error doesn't say which check
// that was, and bin/check-ios reads the name here to tell whether a slow Mac explains the failure.
struct AuditFailure: Error, CustomStringConvertible {
  let check: String
  let reason: String

  var description: String { "The audit failed in its \(check) check: \(reason)" }
}

extension XCUIAccessibilityAuditType {
  fileprivate var checkName: String {
    switch self {
    case .contrast: "contrast"
    case .dynamicType: "Dynamic Type"
    case .textClipped: "clipped-text"
    case .hitRegion: "hit-region"
    default: "other"
    }
  }
}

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
  // It fails clipped text and Dynamic Type only when three runs of the check
  // in a row each find an issue, though not always the same one, and reports
  // the last run's. Both checks lay the screen out at every text size, giving
  // each a fixed moment, and can read a row that hasn't caught up: on a busy
  // Mac any row, and in the first run after a launch one of the last rows on
  // screen, whose old text in its new, narrower frame looks clipped.
  //
  // Each issue it reports goes to the test's log and result with its element,
  // since the failure names only the check, and the log of tests that run in
  // parallel leaves out what they print.
  @MainActor
  func performGroceriesAudit(pushedOff: Set<String> = []) throws {
    let checks: [XCUIAccessibilityAuditType] = [.hitRegion, .contrast, .textClipped, .dynamicType]
    for check in checks {
      if check == .textClipped || check == .dynamicType,
        try !keepsFailing(check, pushedOff: pushedOff)
      {
        continue
      }
      try run(check) { issue in
        if self.passesOver(issue, pushedOff: pushedOff) { return true }
        self.report(issue)
        return false
      }
    }
  }

  // Runs one check, and names it in the error of one that throws.
  @MainActor
  private func run(
    _ check: XCUIAccessibilityAuditType,
    _ handler: @escaping (XCUIAccessibilityAuditIssue) throws -> Bool
  ) throws {
    do {
      try performAccessibilityAudit(for: check, handler)
    } catch {
      throw AuditFailure(check: check.checkName, reason: error.localizedDescription)
    }
  }

  // Whether two runs of a check in a row each find an issue, which leaves the third to report its own.
  @MainActor
  private func keepsFailing(
    _ check: XCUIAccessibilityAuditType,
    pushedOff: Set<String>
  ) throws -> Bool {
    for _ in 0..<2 {
      var fails = false
      try run(check) { issue in
        if !self.passesOver(issue, pushedOff: pushedOff) { fails = true }
        return true
      }
      if !fails { return false }
    }
    return true
  }

  @MainActor
  private func passesOver(_ issue: XCUIAccessibilityAuditIssue, pushedOff: Set<String>) -> Bool {
    guard let element = issue.element else { return false }
    switch issue.auditType {
    case .contrast: return !element.isEnabled
    case .dynamicType:
      return pushedOff.contains(element.label)
        && issue.compactDescription.contains("partially unsupported")
    default: return false
    }
  }

  @MainActor
  private func report(_ issue: XCUIAccessibilityAuditIssue) {
    let text =
      "Audit issue: \(issue.compactDescription). \(issue.detailedDescription) Element: "
      + (issue.element?.debugDescription ?? "none")
    print(text)
    XCTContext.runActivity(named: "Audit issue") { activity in
      let attachment = XCTAttachment(string: text)
      attachment.name = "Audit issue"
      attachment.lifetime = .keepAlways
      activity.add(attachment)
    }
  }
}
