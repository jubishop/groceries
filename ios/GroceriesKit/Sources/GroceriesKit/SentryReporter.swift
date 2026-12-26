import AppSyncPhone
import AppTelemetry
import Foundation
import Sentry

#if canImport(UIKit)
import UIKit
#endif

// What the app tells Sentry: crashes and hangs, which the SDK catches itself, a launch that can't
// open the database, sync's problems, and people's feedback. Only a Release build on a phone
// reports; Dev and the Simulator never start Sentry. Nothing it sends names a person or anything on
// the list, except what someone puts in their feedback: the user is the member's opaque ID.
public struct SentryReporter: SyncReporter {
  // The groceries-ios project's DSN. It is public: every Release build contains it.
  static let dsn =
    "https://7284b8eee32297cf41252591d515e352@o4508469263663104.ingest.us.sentry.io/4512614188187648"

  private let telemetry: Telemetry
  private let log = LoggingSyncReporter(subsystem: "com.artisanalsoftware.Groceries")

  // Starts Sentry for a build that reports. Call it once, as soon as UIApplication exists, so Sentry
  // can catch a crash in the rest of launch. Any sooner, as in App.init, Sentry takes an app that iOS
  // launched in the background for one on screen, and reports fatal hangs that never happened.
  @MainActor public static func start(_ configuration: AppConfiguration) -> SentryReporter {
    #if canImport(UIKit)
    assert(
      // UIApplication.shared claims never to be nil, so only its Objective-C value can tell.
      UIApplication.value(forKey: "sharedApplication") is UIApplication,
      "Start Sentry from the app delegate, once UIApplication exists."
    )
    #endif
    #if targetEnvironment(simulator)
    return start(configuration, dsn: dsn, inSimulator: true)
    #else
    return start(configuration, dsn: dsn, inSimulator: false)
    #endif
  }

  static func start(
    _ configuration: AppConfiguration,
    dsn: String,
    inSimulator: Bool,
    configure: @escaping @Sendable (Options) -> Void = { _ in }
  ) -> SentryReporter {
    let environment: TelemetryEnvironment =
      switch configuration.variant {
      case .release where !inSimulator: .release("production")
      case .release, .dev: .development
      }
    let telemetry = Telemetry.start(
      TelemetryConfiguration(
        dsn: dsn,
        bundleID: configuration.bundleID,
        version: configuration.version,
        build: String(configuration.build),
        gitCommit: configuration.gitCommit,
        environment: environment,
        crashText: .drop
      ),
      hooks: TelemetryHooks(
        processBreadcrumb: scrub,
        configureOptions: { options in
          // The app asks for changes all the while, which would crowd out every other breadcrumb.
          options.enableNetworkBreadcrumbs = false
          configure(options)
        }
      )
    )
    return SentryReporter(telemetry: telemetry)
  }

  // Names this phone's member in what Sentry gets, by its opaque ID, as the server's records do.
  public func setMember(_ id: UUID) {
    telemetry.setUser(id: id.uuidString)
  }

  // Sends the Send Feedback form's reports, or nil in a build that doesn't report.
  public var feedback: (any FeedbackSender)? {
    telemetry.isReporting ? SentryFeedbackSender(telemetry: telemetry) : nil
  }

  // Reports a launch that couldn't open the database, by the error's domain and code alone, since
  // its description can quote the database's contents.
  public func reportLaunchFailure(_ error: any Error) {
    let error = error as NSError
    capture("LaunchFailure", "\(error.domain) \(error.code)")
  }

  public func report(_ problem: SyncProblem) {
    log.report(problem)
    switch problem {
    case .rejected(let type, let reason): capture("SyncRejected", "\(type) \(reason)")
    case .refused(let status, let code): capture("SyncRefused", "\(status) \(code ?? "no code")")
    case .unreadable(let path): capture("SyncUnreadable", path)
    case .failure(let type): capture("SyncFailure", type)
    }
  }

  // Sends an error event, which Sentry groups into one issue per kind and detail.
  private func capture(_ kind: String, _ detail: String) {
    guard telemetry.isReporting else { return }
    let event = Event(level: .error)
    event.exceptions = [Exception(value: detail, type: kind)]
    event.fingerprint = [kind, detail]
    SentrySDK.capture(event: event)
  }

  // The breadcrumb data that can't name anything on the list. Sentry's breadcrumbs of screens and
  // taps also carry titles and labels, which name stores and items.
  private static let breadcrumbData: Set<String> = [
    "action", "beingPresented", "charging", "connectivity", "level", "orientation",
    "parentViewController", "position", "reason", "screen", "state",
  ]

  private static func scrub(_ breadcrumb: Breadcrumb) -> Breadcrumb? {
    for key in (breadcrumb.data ?? [:]).keys where !breadcrumbData.contains(key) {
      breadcrumb.setData(value: nil, key: key)
    }
    return breadcrumb
  }
}

// Sends feedback as Sentry user feedback, with its screenshots as attachments and no name or email:
// the reporter's user already names the member by ID. Sentry keeps a report made offline until the
// phone is back online.
private struct SentryFeedbackSender: FeedbackSender {
  let telemetry: Telemetry

  func send(_ feedback: Feedback) {
    telemetry.sendFeedback(
      feedback.message,
      attachments: feedback.screenshots.enumerated()
        .map { index, jpeg in
          Attachment(data: jpeg, filename: "screenshot-\(index + 1).jpg", contentType: "image/jpeg")
        }
    )
  }
}
