import Foundation
import GroceriesSync
import Hummingbird
import Logging
import ServiceLifecycle

// Makes the server's application: it opens the database, bringing its schema up to date, makes
// the photos directory, which backups copy even before any photo arrives, and serves the sync API
// until a graceful shutdown, which closes the database.
public func buildApplication(
  _ configuration: ServerConfiguration
) async throws -> some ApplicationProtocol {
  try FileManager.default.createDirectory(
    atPath: configuration.photosDirectory,
    withIntermediateDirectories: true
  )
  let store = try await Store.open(path: configuration.databasePath)
  let photos = PhotoStore(
    directory: URL(filePath: configuration.photosDirectory, directoryHint: .isDirectory),
    clock: configuration.clock
  )
  let sync = SyncRoutes(
    store: store,
    photos: photos,
    clock: configuration.clock,
    reporter: configuration.reporter
  )
  let photoRoutes = PhotoRoutes(photos: photos)

  // Each route takes the middleware added before it.
  let router = Router(context: ServerContext.self)
  router.add(middleware: ResponseMiddleware(reporter: configuration.reporter))
  router.add(
    middleware: ClientCheck(appKey: configuration.appKey, minimumBuild: configuration.minimumBuild)
  )
  router.get(RouterPath(SyncAPI.Path.health)) { _, _ in "ok" }
  router.put(RouterPath("\(SyncAPI.Path.members)/:member"), use: sync.register)
  let members = router.group().add(middleware: MemberCheck(store: store))
  members.post(RouterPath(SyncAPI.Path.records), use: sync.push)
  members.get(RouterPath(SyncAPI.Path.changes), use: sync.pull)
  members.put(RouterPath("\(SyncAPI.Path.photos)/:address"), use: photoRoutes.upload)
  members.get(RouterPath("\(SyncAPI.Path.photos)/:address"), use: photoRoutes.download)

  var logger = Logger(label: "groceries-server")
  logger.logLevel = .info
  return Application(
    router: router,
    configuration: ApplicationConfiguration(
      address: .hostname(configuration.host, port: configuration.port),
      serverName: "groceries-server"
    ),
    services: [
      StoreService(store: store),
      PhotoSweep(
        store: store,
        photos: photos,
        clock: configuration.clock,
        reporter: configuration.reporter
      ),
    ],
    logger: logger
  )
}

// Gives the database at `path` a new feed ID, so every phone reconciles, as after restoring a
// backup. Run it while the server is stopped.
public func rotateFeed(databasePath: String) async throws -> UUID {
  let store = try await Store.open(path: databasePath)
  do {
    let feedID = try await store.rotateFeed()
    try await store.close()
    return feedID
  } catch {
    try await store.close()
    throw error
  }
}

// Closes the database once the application shuts down.
struct StoreService: Service {
  let store: Store

  func run() async throws {
    do {
      try await gracefulShutdown()
    } catch is CancellationError {
      // Cancelled rather than shut down gracefully, the database still closes.
    }
    try await store.close()
  }
}
