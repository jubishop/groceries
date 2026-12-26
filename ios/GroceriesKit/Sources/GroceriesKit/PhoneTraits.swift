import AppSync
import Foundation
import GroceriesSync

#if canImport(UIKit)
import UIKit
#endif

// The build, and the phone and its settings now, for the events about sessions.
@MainActor
enum PhoneTraits {
  static func current() -> EventDetails {
    let info = Bundle.main.infoDictionary ?? [:]
    var details: EventDetails = [
      "version": (info["CFBundleShortVersionString"] as? String).map(JSONValue.string),
      "build": (info["CFBundleVersion"] as? String).map(JSONValue.string),
      "system": .string(systemVersion), "phone": model.map(JSONValue.string),
      "timeZone": .string(TimeZone.current.identifier),
      "lowPower": .bool(ProcessInfo.processInfo.isLowPowerModeEnabled),
    ]
    #if canImport(UIKit)
    let app = UIApplication.shared
    // Siri can launch the app without showing it.
    details["inBackground"] = .bool(app.applicationState == .background)
    details["textSize"] = .string(
      app.preferredContentSizeCategory.rawValue
        .replacing("UICTContentSizeCategory", with: "")
    )
    details["voiceOver"] = .bool(unsafe UIAccessibility.isVoiceOverRunning)
    #endif
    return details
  }

  private static var systemVersion: String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
  }

  // The hardware's name, such as "iPhone18,1".
  private static var model: String? {
    var size = 0
    guard unsafe sysctlbyname("hw.machine", nil, &size, nil, 0) == 0 else { return nil }
    var name = [UInt8](repeating: 0, count: size)
    guard unsafe sysctlbyname("hw.machine", &name, &size, nil, 0) == 0 else { return nil }
    return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
  }
}
