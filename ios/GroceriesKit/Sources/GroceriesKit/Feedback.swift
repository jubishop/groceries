import CoreGraphics
import Foundation
import Observation

// What the Send Feedback form sends: the person's message, and their screenshots as JPEGs.
public struct Feedback: Equatable, Sendable {
  public let message: String
  public let screenshots: [Data]

  public init(message: String, screenshots: [Data]) {
    self.message = message
    self.screenshots = screenshots
  }
}

// Sends feedback: to Sentry from a build that reports, or nowhere when a UI test asks for that.
public protocol FeedbackSender: Sendable {
  func send(_ feedback: Feedback)
}

// Accepts feedback and drops it, for UI tests of Groceries Dev, which never starts Sentry.
struct FakeFeedbackSender: FeedbackSender {
  func send(_ feedback: Feedback) {}
}

// The Send Feedback form in Settings: the person writes a message and can attach a few
// screenshots. A build that doesn't report, such as Groceries Dev, has no sender, so its form says
// so and Send stays off.
@MainActor
@Observable
public final class FeedbackModel: Identifiable {
  public enum Phase: Equatable, Sendable {
    case composing
    // Reading and downscaling chosen screenshots.
    case attaching
    case sent
  }

  // How the message's length compares with Sentry's limit.
  public enum MessageLength: Equatable, Sendable {
    // Short of the limit by enough that the form shows no count.
    case short
    case nearLimit(count: Int)
    // Send stays off until the person shortens the message.
    case overLimit(count: Int)
  }

  public struct Screenshot: Identifiable, Sendable {
    public let id: UUID
    public let jpeg: Data
    // The form's preview, decoded once as the screenshot is attached, or nil if it couldn't be.
    public let thumbnail: CGImage?
  }

  public static let maximumScreenshots = 3
  public static let maximumMessageLength = 4096
  // The form shows the count from 90% of the limit.
  static let messageCountThreshold = 3687

  public var message = ""
  public private(set) var screenshots: [Screenshot] = []
  public private(set) var phase = Phase.composing
  // Why screenshots couldn't be attached, in words for the person.
  public var failure: String?
  @ObservationIgnored private let sender: (any FeedbackSender)?
  @ObservationIgnored private let screens: ScreenTrail?

  public init(sender: (any FeedbackSender)?, screens: ScreenTrail? = nil) {
    self.sender = sender
    self.screens = screens
  }

  public var isAvailable: Bool { sender != nil }

  public var remainingScreenshots: Int { Self.maximumScreenshots - screenshots.count }

  // Sentry drops feedback over its limit, which it counts in Unicode code points, as Unicode
  // scalars are. The form never shortens a message: the person chooses what to cut.
  public var messageLength: MessageLength {
    let count = trimmedMessage.unicodeScalars.count
    if count > Self.maximumMessageLength { return .overLimit(count: count) }
    if count >= Self.messageCountThreshold { return .nearLimit(count: count) }
    return .short
  }

  public var canSend: Bool {
    guard isAvailable, phase == .composing, !trimmedMessage.isEmpty else { return false }
    switch messageLength {
    case .short, .nearLimit: return true
    case .overLimit: return false
    }
  }

  // Whether closing the form would lose something.
  public var hasDraft: Bool {
    switch phase {
    case .attaching: true
    case .composing: !trimmedMessage.isEmpty || !screenshots.isEmpty
    case .sent: false
    }
  }

  // Attaches the screenshots the person chose, up to the limit, as each `load` reads one from the
  // library, which can take a moment for an image kept in iCloud.
  public func attach(_ loads: [@Sendable () async throws -> Data?]) async {
    guard phase == .composing, !loads.isEmpty else { return }
    phase = .attaching
    defer { phase = .composing }
    var failed = 0
    for load in loads.prefix(remainingScreenshots) {
      do {
        guard let image = try await load() else { throw PhotoPreparation.Failure.unreadable }
        let jpeg = try await ScreenshotPreparation.jpeg(from: image)
        let thumbnail = await ScreenshotPreparation.thumbnail(of: jpeg)
        screenshots.append(Screenshot(id: UUID(), jpeg: jpeg, thumbnail: thumbnail))
      } catch {
        screens?.record(error)
        failed += 1
      }
    }
    switch failed {
    case 0: break
    case 1: failure = "A screenshot couldn't be attached. Try another."
    default: failure = "\(failed) screenshots couldn't be attached. Try others."
    }
  }

  // How the person leaves the form.
  public var outcome: FormOutcome {
    FormOutcome(
      phase == .sent ? .saved : .closed,
      ["message": !trimmedMessage.isEmpty, "screenshots": !screenshots.isEmpty]
    )
  }

  public func remove(_ id: Screenshot.ID) {
    guard phase == .composing else { return }
    screenshots.removeAll { $0.id == id }
  }

  public func send() {
    guard canSend, let sender else { return }
    sender.send(Feedback(message: trimmedMessage, screenshots: screenshots.map(\.jpeg)))
    message = ""
    screenshots = []
    phase = .sent
  }

  private var trimmedMessage: String {
    message.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
