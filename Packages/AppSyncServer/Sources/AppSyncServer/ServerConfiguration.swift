import Foundation

// What the server's application runs on: its storage, the app key and minimum build it checks,
// where it listens, its time source, and where it reports failures.
public struct ServerConfiguration: Sendable {
  public var databasePath: String
  public var photosDirectory: String
  public var appKey: String
  // The oldest iPhone build served, or nil to serve every build.
  public var minimumBuild: Int?
  public var host: String
  public var port: Int
  public var clock: any ServerClock
  public var reporter: FailureReporter

  public init(
    databasePath: String,
    photosDirectory: String,
    appKey: String,
    minimumBuild: Int? = nil,
    host: String = "127.0.0.1",
    port: Int = 8080,
    clock: any ServerClock = SystemClock(),
    reporter: FailureReporter = FailureReporter()
  ) {
    self.databasePath = databasePath
    self.photosDirectory = photosDirectory
    self.appKey = appKey
    self.minimumBuild = minimumBuild
    self.host = host
    self.port = port
    self.clock = clock
    self.reporter = reporter
  }
}

// The server's time source: the wall-clock time, and waits such as a daily sweep's and a failure
// kind's hour.
public protocol ServerClock: Sendable {
  var now: Date { get }
  func sleep(for duration: Duration) async throws
}

public struct SystemClock: ServerClock {
  public init() {}

  public var now: Date { Date() }

  public func sleep(for duration: Duration) async throws {
    try await Task.sleep(for: duration)
  }
}

extension ServerClock {
  // Milliseconds since the Unix epoch, as clocks count them.
  public var milliseconds: Int { Int((now.timeIntervalSince1970 * 1000).rounded(.down)) }
}
