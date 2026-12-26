import AppSync
import AppSyncPhone
import GroceriesSync

extension SyncServer {
  // The server that the build's settings name, or nil when the build's version can't name it to the
  // server.
  public init?(configuration: AppConfiguration) {
    guard let client = ClientHeader(version: configuration.version, build: configuration.build)
    else { return nil }
    self.init(
      groceries,
      url: configuration.serverURL,
      appKey: configuration.appKey,
      client: client
    )
  }
}

extension Household {
  // The engine that syncs the household, whose events tell what it does.
  public func syncEngine(
    server: SyncServer,
    transport: any HTTPTransport,
    reporter: any SyncReporter,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) -> SyncEngine {
    SyncEngine(
      store: store,
      server: server,
      transport: transport,
      reporter: reporter,
      observer: events,
      apart: events,
      now: now
    )
  }
}
