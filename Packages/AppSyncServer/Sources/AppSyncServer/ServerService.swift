import ServiceLifecycle

// Work of an app's own that runs as long as the server does. Its task is cancelled when the server
// shuts down. Ending or throwing before then stops the server, which its process manager restarts.
public struct ServerService: Service {
  private let work: @Sendable () async throws -> Void

  public init(_ work: @escaping @Sendable () async throws -> Void) {
    self.work = work
  }

  // Work that runs at startup and then once a day. Running at startup keeps a server that restarts
  // more often than daily, as deploys restart it, doing it too. A failure is reported as "<name>
  // failed" and waits for the next day.
  public static func daily(
    _ name: String,
    on server: Server,
    _ work: @escaping @Sendable () async throws -> Void
  ) -> ServerService {
    ServerService {
      while true {
        do {
          try await work()
        } catch {
          if Task.isCancelled { return }
          server.reporter.report("\(name) failed", error: error)
        }
        try await server.clock.sleep(for: .seconds(86_400))
      }
    }
  }

  public func run() async throws {
    do {
      try await cancelWhenGracefulShutdown { try await work() }
    } catch {
      // What cancelling the work made it throw isn't a failure.
      guard Task.isShuttingDownGracefully || Task.isCancelled else { throw error }
    }
  }
}
