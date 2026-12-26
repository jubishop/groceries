import AppSync
import AppSyncPhone
import Foundation
import GroceriesSync
import Sentry
import Testing

@testable import GroceriesKit

// What a Release build sends Sentry, read from the envelopes the real SDK makes. The app starts the
// global SDK, so these run one at a time.
@MainActor @Suite(.serialized)
struct SentryReporterTests {
  private let capture = SentryCapture()
  private let member = uuid("5A000000-0000-4000-8000-000000000000")

  private func start(
    _ variant: String = "release",
    inSimulator: Bool = false
  ) throws -> SentryReporter {
    let capture = capture
    let configuration = try AppConfiguration(infoDictionary: [
      "GroceriesVariant": variant,
      "CFBundleIdentifier": "com.artisanalsoftware.Groceries",
      "GroceriesServerURL": "https://groceries.test",
      "GroceriesAppKey": "secret-app-key",
      "GroceriesOwnerName": "Alex",
      "GroceriesSecondMemberName": "Sam",
      "CFBundleShortVersionString": "1.0.1",
      "CFBundleVersion": "7",
      "GitCommit": "1d852446366909f8bd7bcbfa219127ff7a27a9d4",
    ])
    return SentryReporter.start(
      configuration,
      dsn: capture.dsn,
      inSimulator: inSimulator,
      configure: { capture.configure($0) }
    )
  }

  private static func exception(_ item: SentryCapture.Item) throws -> [String] {
    let exceptions = try #require(try item.json()["exception"] as? [String: Any])
    let values = try #require(exceptions["values"] as? [[String: Any]])
    let first = try #require(values.first)
    return [try #require(first["type"] as? String), try #require(first["value"] as? String)]
  }

  @Test func reportsASyncProblemWithTheBuildAndOnlyTheMembersID() async throws {
    defer { capture.close() }
    let reporter = try start()
    reporter.setMember(member)

    reporter.report(.refused(status: 401, code: "APP_KEY_INVALID"))

    let sent = try await capture.items(ofType: "event")
    let event = try #require(sent.first)
    #expect(sent.count == 1)
    #expect(try Self.exception(event) == ["SyncRefused", "401 APP_KEY_INVALID"])
    let json = try event.json()
    #expect(json["user"] as? [String: String] == ["id": member.uuidString])
    #expect(json["release"] as? String == "com.artisanalsoftware.Groceries@1.0.1+7")
    #expect(json["environment"] as? String == "production")
    let tags = json["tags"] as? [String: String]
    #expect(tags?["git-commit-hash"] == "1d852446366909f8bd7bcbfa219127ff7a27a9d4")
    #expect(!event.text.contains("secret-app-key"))
  }

  // Each kind and detail makes its own Sentry issue.
  @Test func groupsProblemsByKindAndDetail() async throws {
    defer { capture.close() }
    let reporter = try start()

    reporter.report(.rejected(type: "item", reason: "OUTSIDE_LIMITS"))
    reporter.report(.unreadable(path: "/v1/changes"))
    reporter.report(.failure("GRDB.DatabaseError 13"))

    let events = try await capture.items(ofType: "event", count: 3)
    let expected = [
      ["SyncFailure", "GRDB.DatabaseError 13"], ["SyncRejected", "item OUTSIDE_LIMITS"],
      ["SyncUnreadable", "/v1/changes"],
    ]
    let exceptions = try events.map(Self.exception).sorted { $0[0] < $1[0] }
    #expect(exceptions == expected)
    let fingerprints = try events.map { try #require(try $0.json()["fingerprint"] as? [String]) }
    #expect(fingerprints.sorted { $0[0] < $1[0] } == expected)
  }

  // A database error's description can quote what the database holds.
  @Test func reportsALaunchFailureByItsDomainAndCode() async throws {
    defer { capture.close() }
    let reporter = try start()

    reporter.reportLaunchFailure(
      CocoaError(.fileWriteOutOfSpace, userInfo: [NSLocalizedDescriptionKey: "Whole Milk"])
    )

    let event = try #require(try await capture.items(ofType: "event").first)
    #expect(try Self.exception(event) == ["LaunchFailure", "NSCocoaErrorDomain 640"])
    #expect(!event.text.contains("Whole Milk"))
  }

  // A crash as Sentry reports it at the next launch. Its reason holds what the exception said, which
  // can name an item.
  @Test func reportsACrashWithoutItsText() async throws {
    defer { capture.close() }
    _ = try start()
    let exception = Exception(value: "Whole Milk > 2 gallons", type: "NSRangeException")
    exception.mechanism = Mechanism(type: "nsexception")
    exception.mechanism?.data = ["crash_info_messages": ["Whole Milk"]]
    let event = Event(level: .fatal)
    event.exceptions = [exception]
    event.context = ["user info": ["item": "Whole Milk"]]

    SentrySDK.capture(event: event)

    let sent = try #require(try await capture.items(ofType: "event").first)
    #expect(sent.text.contains("NSRangeException"))
    #expect(!sent.text.contains("Whole Milk"))
  }

  // Sentry's breadcrumbs of screens and taps carry titles, and the app's titles name items and
  // stores. Feedback takes breadcrumbs too, without Sentry's last look at an event.
  @Test func sendsFeedbackWithItsScreenshotsAndNothingOnTheList() async throws {
    defer { capture.close() }
    let reporter = try start()
    reporter.setMember(member)
    let screen = Breadcrumb(level: .info, category: "ui.lifecycle")
    screen.setData(value: "UIHostingController", key: "screen")
    screen.setData(value: "Whole Milk", key: "title")
    SentrySDK.addBreadcrumb(screen)
    let tap = Breadcrumb(level: .info, category: "touch")
    tap.setData(value: "<UIButton: Whole Milk>", key: "view")
    tap.setData(value: "Whole Milk", key: "accessibilityIdentifier")
    SentrySDK.addBreadcrumb(tap)
    let sender = try #require(reporter.feedback)

    sender.send(
      Feedback(message: "The cart is hard to find", screenshots: [Data([1, 2]), Data([3])])
    )

    let feedback = try #require(try await capture.items(ofType: "feedback").first)
    let json = try feedback.json()
    let contexts = try #require(json["contexts"] as? [String: Any])
    let context = try #require(contexts["feedback"] as? [String: Any])
    #expect(context["message"] as? String == "The cart is hard to find")
    #expect(Set(context.keys) == ["message", "source"])
    #expect(json["user"] as? [String: String] == ["id": member.uuidString])
    #expect(feedback.text.contains("UIHostingController"))
    #expect(!feedback.text.contains("Whole Milk"))
    let attachments = try await capture.items(ofType: "attachment", count: 2)
    #expect(attachments.map(\.filename) == ["screenshot-1.jpg", "screenshot-2.jpg"])
    #expect(attachments.map(\.payload) == [Data([1, 2]), Data([3])])
  }

  @Test(arguments: [("dev", false), ("dev", true), ("release", true)])
  func devAndSimulatorBuildsSendNothing(variant: String, inSimulator: Bool) throws {
    defer { capture.close() }
    let reporter = try start(variant, inSimulator: inSimulator)
    reporter.setMember(member)

    reporter.report(.refused(status: 401, code: nil))
    reporter.reportLaunchFailure(CocoaError(.fileWriteOutOfSpace))

    #expect(reporter.feedback == nil)
    #expect(!SentrySDK.isEnabled)
    #expect(try capture.sent().isEmpty)
  }
}
