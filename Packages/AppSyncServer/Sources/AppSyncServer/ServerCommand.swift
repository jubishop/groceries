import AppSync
import Foundation
import Hummingbird
import ServiceLifecycle

// An app's server as a program, whose main file is one call to `run`.
public enum ServerCommand {
  // Serves the app until the process is told to stop, or with the argument rotate-feed, gives each
  // feed of its database a new ID. `help` describes the app's own settings, one line each, for the
  // usage text. `app` makes the app from its settings for either, since a rotation runs the app's
  // migrations and its `feedsRotated`.
  public static func run<App: ServerApp>(
    _ definition: SyncDefinition,
    help: [String] = [],
    _ app: (ServerSettings) throws -> App
  ) async -> Never {
    await run(
      definition,
      help: help,
      arguments: Array(CommandLine.arguments.dropFirst()),
      environment: ProcessInfo.processInfo.environment,
      app
    )
  }

  // Tests give the arguments and environment.
  static func run<App: ServerApp>(
    _ definition: SyncDefinition,
    help: [String],
    arguments: [String],
    environment: [String: String],
    _ app: (ServerSettings) throws -> App
  ) async -> Never {
    let program = "\(definition.identifier)-server"
    let settings = ServerSettings(prefix: definition.name.uppercased(), environment: environment)
    func fail(_ message: String) -> Never {
      FileHandle.standardError.write(Data("\(program): \(message)\n".utf8))
      exit(1)
    }

    if arguments == ["-h"] || arguments == ["--help"] {
      print(usage(definition, program: program, prefix: settings.prefix, help: help))
      exit(0)
    }
    guard arguments.isEmpty || arguments == ["rotate-feed"] else {
      let usage = usage(definition, program: program, prefix: settings.prefix, help: help)
      FileHandle.standardError.write(Data("\(usage)\n".utf8))
      exit(2)
    }

    let made: App
    let configuration: ServerConfiguration
    do {
      configuration = try settings.configuration(
        for: definition,
        serving: arguments.isEmpty,
        release: release()
      )
      made = try app(settings)
    } catch {
      fail(String(describing: error))
    }

    if arguments == ["rotate-feed"] {
      // A restore rotates the database it restored, never a new one at a mistaken path.
      guard FileManager.default.fileExists(atPath: configuration.databasePath) else {
        fail("there is no database at \(configuration.databasePath).")
      }
      do {
        let feeds = try await rotateFeeds(of: made, databasePath: configuration.databasePath)
        for (name, id) in feeds {
          print("The feed's new ID is \(id.uuidString)\(feeds.count == 1 ? "" : " for \(name)").")
        }
      } catch {
        configuration.reporter.report("feed rotation failed", error: error)
        await configuration.reporter.flush()
        fail("rotating the feed failed: \(error)")
      }
    } else {
      do {
        try FileManager.default.createDirectory(
          atPath: URL(filePath: configuration.databasePath).deletingLastPathComponent().path,
          withIntermediateDirectories: true
        )
        try await buildApplication(made, configuration).runService()
      } catch {
        configuration.reporter.report("server failed", error: error)
        await configuration.reporter.flush()
        fail("the server failed: \(error)")
      }
    }
    exit(0)
  }

  static func usage(
    _ definition: SyncDefinition,
    program: String,
    prefix: String,
    help: [String]
  ) -> String {
    let own = help.map { "  \($0)\n" }.joined()
    return """
      Usage: \(program) [rotate-feed]

      Serves the \(definition.name) sync API, or with rotate-feed, gives the database new feed IDs so
      every phone reconciles, which a restore runs before starting the server on a restored database.
      Both read the app's own settings, so run either with the service's whole environment.

      Environment:
        \(prefix)_DATA_DIRECTORY
            Required. Holds \(definition.identifier).sqlite and photos/.
        \(prefix)_APP_KEY
            Required to serve. The key every request must send.
        \(prefix)_IOS_MINIMUM_BUILD
            The oldest iPhone build served; unset or empty serves every build.
        HOST
            The address to listen on; 127.0.0.1 by default.
        PORT
            The port to listen on; 8080 by default.
        SENTRY_DSN
            Where failures are reported; unset reports none.
        SENTRY_ENVIRONMENT
            The reports' environment; production by default.
      \(own)
      A REVISION file beside the executable names the Git revision that reports give as their
      release.
      """
  }

  private static func release() -> String? {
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
}

// What the server's environment sets. An app's own settings are named "<PREFIX>_<name>", where the
// prefix is the app's name in capitals. An empty one is unset.
public struct ServerSettings: Sendable {
  public let prefix: String
  private let environment: [String: String]

  public init(prefix: String, environment: [String: String]) {
    self.prefix = prefix
    self.environment = environment
  }

  // One of the app's own settings, without its prefix, such as "OWNER_NAME".
  public func own(_ name: String) -> String? { value("\(prefix)_\(name)") }

  public func required(_ name: String) throws -> String {
    guard let value = own(name) else { throw StartupError("\(prefix)_\(name) is required.") }
    return value
  }

  // A setting by its whole name, such as "PORT".
  public func value(_ name: String) -> String? {
    guard let value = environment[name], !value.isEmpty else { return nil }
    return value
  }

  public func wholeNumber(_ name: String) throws -> Int? {
    guard let text = value(name) else { return nil }
    guard text.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
      let number = Int(text)
    else { throw StartupError("\(name) must be a whole number.") }
    return number
  }

  // What the server runs on, whose app key only serving needs.
  func configuration(
    for definition: SyncDefinition,
    serving: Bool,
    release: String?
  ) throws -> ServerConfiguration {
    let data = URL(filePath: try required("DATA_DIRECTORY"), directoryHint: .isDirectory)
    return ServerConfiguration(
      databasePath: data.appending(path: "\(definition.identifier).sqlite").path,
      photosDirectory: data.appending(path: "photos").path,
      appKey: serving ? try required("APP_KEY") : "",
      minimumBuild: try wholeNumber("\(prefix)_IOS_MINIMUM_BUILD"),
      host: value("HOST") ?? "127.0.0.1",
      port: try wholeNumber("PORT") ?? 8080,
      reporter: try reporter(for: definition, release: release)
    )
  }

  private func reporter(for definition: SyncDefinition, release: String?) throws -> FailureReporter
  {
    guard let dsn = value("SENTRY_DSN") else { return FailureReporter() }
    guard let target = SentryTarget(dsn: dsn) else {
      throw StartupError("SENTRY_DSN is not a valid DSN.")
    }
    return FailureReporter(
      sentry: target,
      release: release,
      environment: value("SENTRY_ENVIRONMENT") ?? "production",
      transport: URLSessionSentryTransport(client: "\(definition.identifier)-server/1")
    )
  }
}

// Why the server can't start, as the line it prints says it.
public struct StartupError: Error, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}
