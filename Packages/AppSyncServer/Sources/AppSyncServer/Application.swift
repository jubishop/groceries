import AppSync
import Foundation
import Hummingbird
import Logging
import ServiceLifecycle

// Makes an app's server: it opens the database, bringing its schema up to date, makes the photos
// directory, which backups copy even before any photo arrives, and serves sync's requests and the
// app's own, with the app's services beside them, until a graceful shutdown, which closes the
// database.
public func buildApplication(
  _ app: some ServerApp,
  _ configuration: ServerConfiguration
) async throws -> some ApplicationProtocol {
  try FileManager.default.createDirectory(
    atPath: configuration.photosDirectory,
    withIntermediateDirectories: true
  )
  let definition = app.definition
  let store = try await Store.open(path: configuration.databasePath, for: app)
  let photos = PhotoStore(
    directory: URL(filePath: configuration.photosDirectory, directoryHint: .isDirectory),
    clock: configuration.clock
  )
  let server = Server(store: store, clock: configuration.clock, reporter: configuration.reporter)
  let sync = SyncRoutes(
    app: app,
    store: store,
    photos: photos,
    clock: configuration.clock,
    reporter: configuration.reporter
  )
  let photoRoutes = PhotoRoutes(store: store, photos: photos)
  let headers = HeaderNames(definition.headers)

  // Each route takes the middleware added before it.
  let router = Router(context: ServerContext.self)
  router.add(middleware: ResponseMiddleware(headers: headers, reporter: configuration.reporter))
  router.add(
    middleware: ClientCheck(
      app: definition.name,
      headers: headers,
      appKey: configuration.appKey,
      minimumBuild: configuration.minimumBuild
    )
  )
  router.get(RouterPath(SyncAPI.Path.health)) { _, _ in "ok" }
  let anyone = router.group()
  let members = router.group()
    .add(middleware: MemberCheck(headers: headers, members: Set(definition.members)))
  members.post(RouterPath(SyncAPI.Path.records), use: sync.push)
  members.get(RouterPath(SyncAPI.Path.changes), use: sync.pull)
  members.put(RouterPath("\(SyncAPI.Path.photos)/:address"), use: photoRoutes.upload)
  members.get(RouterPath("\(SyncAPI.Path.photos)/:address"), use: photoRoutes.download)
  for route in app.routes(on: server) {
    (route.needsMember ? members : anyone)
      .on(RouterPath(route.path), method: route.method.request, use: route.respond)
  }

  let name = "\(definition.identifier)-server"
  var logger = Logger(label: name)
  logger.logLevel = .info
  return Application(
    router: router,
    configuration: ApplicationConfiguration(
      address: .hostname(configuration.host, port: configuration.port),
      serverName: name
    ),
    services: [StoreService(store: store), photoSweep(of: photos, in: store, on: server)]
      + app.services(on: server),
    logger: logger
  )
}

// Gives every feed of the app's database a new ID, so every phone reconciles, as after restoring a
// backup, and returns the IDs by the feeds' names. Run it while the server is stopped.
public func rotateFeeds(
  of app: some ServerApp,
  databasePath: String,
  clock: any ServerClock = SystemClock()
) async throws -> [(name: String, id: UUID)] {
  let store = try await Store.open(path: databasePath, for: app)
  do {
    let rotated = try await store.write { transaction in
      let rotated = try await transaction.rotateFeeds()
      try await app.feedsRotated(at: clock.milliseconds, in: transaction)
      return rotated
    }
    try await store.close()
    return rotated
  } catch {
    try await store.close()
    throw error
  }
}

// Deletes the photos that no record, live or deleted, names and that were last uploaded more than 7
// days ago, so a phone that uploaded a photo and then lost its connection has a week to push the
// record that names it.
private func photoSweep(of photos: PhotoStore, in store: Store, on server: Server) -> ServerService
{
  .daily("photo sweep", on: server) {
    // The write transaction keeps pushes from finding a photo the sweep then deletes.
    try await store.write { transaction in
      try photos.delete(
        keeping: try await transaction.photoAddresses(),
        uploadedBefore: server.clock.now.addingTimeInterval(-7 * 86_400)
      )
    }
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
