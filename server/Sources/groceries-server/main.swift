import Foundation
import GroceriesServer
import Hummingbird

let usage = """
  Usage: groceries-server [rotate-feed]

  Serves the Groceries sync API, or with rotate-feed, gives the database a new feed ID so every
  phone reconciles, which a restore runs before starting the server on a restored database.

  Environment:
    GROCERIES_DATA_DIRECTORY     Required. Holds groceries.sqlite and photos/.
    GROCERIES_APP_KEY            Required to serve. The key every request must send.
    GROCERIES_IOS_MINIMUM_BUILD  The oldest iPhone build served; unset or empty serves every build.
    GROCERIES_HOST               The address to listen on; 127.0.0.1 by default.
    GROCERIES_PORT               The port to listen on; 8080 by default.
    SENTRY_DSN                   Where failures are reported; unset reports none.
    SENTRY_ENVIRONMENT           The reports' environment; production by default.

  A REVISION file beside the executable names the Git revision its reports give as their release.
  """

struct StartupError: Error, CustomStringConvertible {
  let description: String
}

let environment = ProcessInfo.processInfo.environment

func setting(_ name: String) -> String? {
  guard let value = environment[name], !value.isEmpty else { return nil }
  return value
}

func required(_ name: String) throws -> String {
  guard let value = setting(name) else { throw StartupError(description: "\(name) is required.") }
  return value
}

func wholeNumber(_ name: String) throws -> Int? {
  guard let text = setting(name) else { return nil }
  guard text.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
    let number = Int(text)
  else { throw StartupError(description: "\(name) must be a whole number.") }
  return number
}

func release() -> String? {
  guard let executable = Bundle.main.executableURL else { return nil }
  let file = executable.resolvingSymlinksInPath().deletingLastPathComponent()
    .appending(path: "REVISION")
  do {
    let revision = try String(contentsOf: file, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return revision.isEmpty ? nil : revision
  } catch {
    // A build without packaging, as in development, has no REVISION and reports no release.
    return nil
  }
}

func reporter() throws -> FailureReporter {
  guard let dsn = setting("SENTRY_DSN") else { return FailureReporter() }
  guard let target = SentryTarget(dsn: dsn) else {
    throw StartupError(description: "SENTRY_DSN is not a valid DSN.")
  }
  return FailureReporter(
    sentry: target,
    release: release(),
    environment: setting("SENTRY_ENVIRONMENT") ?? "production"
  )
}

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("groceries-server: \(message)\n".utf8))
  exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["-h"] || arguments == ["--help"] {
  print(usage)
  exit(0)
}
guard arguments.isEmpty || arguments == ["rotate-feed"] else {
  FileHandle.standardError.write(Data("\(usage)\n".utf8))
  exit(2)
}

let failures: FailureReporter
let configuration: ServerConfiguration
do {
  failures = try reporter()
  let data = URL(filePath: try required("GROCERIES_DATA_DIRECTORY"), directoryHint: .isDirectory)
  configuration = ServerConfiguration(
    databasePath: data.appending(path: "groceries.sqlite").path,
    photosDirectory: data.appending(path: "photos").path,
    appKey: arguments.isEmpty ? try required("GROCERIES_APP_KEY") : "",
    minimumBuild: try wholeNumber("GROCERIES_IOS_MINIMUM_BUILD"),
    host: setting("GROCERIES_HOST") ?? "127.0.0.1",
    port: try wholeNumber("GROCERIES_PORT") ?? 8080,
    reporter: failures
  )
} catch {
  fail(String(describing: error))
}

if arguments == ["rotate-feed"] {
  // A restore rotates the database it restored, never a new one at a mistaken path.
  guard FileManager.default.fileExists(atPath: configuration.databasePath) else {
    fail("there is no database at \(configuration.databasePath).")
  }
  do {
    let feedID = try await rotateFeed(databasePath: configuration.databasePath)
    print("The feed's new ID is \(feedID.uuidString).")
  } catch {
    failures.report("feed rotation failed", error: error)
    await failures.flush()
    fail("rotating the feed failed: \(error)")
  }
} else {
  do {
    try FileManager.default.createDirectory(
      atPath: URL(filePath: configuration.databasePath).deletingLastPathComponent().path,
      withIntermediateDirectories: true
    )
    try await buildApplication(configuration).runService()
  } catch {
    failures.report("server failed", error: error)
    await failures.flush()
    fail("the server failed: \(error)")
  }
}
