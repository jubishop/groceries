import AppSync
import AppSyncPhone
import AppSyncServer
import Foundation
import HTTPTypes
import HummingbirdTesting
import NIOCore

public enum HarnessFailure: Error {
  // The phone has no server to ask outside a session.
  case noSession
  case noMember
  case refused(status: Int)
}

// The app's server on its own temporary directory, which tests run in process, restart, back up,
// and restore.
public struct HarnessServer<App: ServerApp>: Sendable {
  public let app: App
  public let directory: URL

  public init(_ app: App) {
    self.app = app
    directory = URL.temporaryDirectory.appending(path: "AppSyncHarness-\(UUID().uuidString)")
  }

  public var databasePath: String {
    directory.appending(path: databaseFiles[0]).path(percentEncoded: false)
  }

  private var databaseFiles: [String] {
    ["", "-wal", "-shm"].map { "\(app.definition.identifier).sqlite\($0)" }
  }

  // Runs `body` while the server runs, with each phone linked to it, as one run of the server
  // between starting and stopping.
  public func session<Value: Sendable>(
    _ phones: [any HarnessPhone],
    minimumBuild: Int? = nil,
    clock: any ServerClock = SystemClock(),
    _ body: @Sendable () async throws -> Value
  ) async throws -> Value {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let configuration = ServerConfiguration(
      databasePath: databasePath,
      photosDirectory: directory.appending(path: "photos").path(percentEncoded: false),
      appKey: SyncServer.harnessAppKey,
      minimumBuild: minimumBuild,
      clock: clock
    )
    return try await buildApplication(app, configuration)
      .test(.router) { client in
        for phone in phones { phone.link.connect(client) }
        defer { for phone in phones { phone.link.connect(nil) } }
        return try await body()
      }
  }

  // Copies the stopped server's database aside.
  public func backUp() throws {
    let backup = directory.appending(path: "backup")
    try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    for name in databaseFiles {
      let file = directory.appending(path: name)
      guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
        continue
      }
      try FileManager.default.copyItem(at: file, to: backup.appending(path: name))
    }
  }

  // Restores the stopped server's database from the backup and gives its feeds new IDs, as a
  // restore does, at the time `clock` tells the app's `feedsRotated`.
  public func restore(clock: any ServerClock = SystemClock()) async throws {
    let backup = directory.appending(path: "backup")
    for name in databaseFiles {
      let file = directory.appending(path: name)
      if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
        try FileManager.default.removeItem(at: file)
      }
      let saved = backup.appending(path: name)
      guard FileManager.default.fileExists(atPath: saved.path(percentEncoded: false)) else {
        continue
      }
      try FileManager.default.copyItem(at: saved, to: file)
    }
    _ = try await rotateFeeds(of: app, databasePath: databasePath, clock: clock)
  }

  // Deletes the server's files, at the end of a test.
  public func remove() {
    do {
      try FileManager.default.removeItem(at: directory)
    } catch {
      print("Could not remove \(directory): \(error)")
    }
  }

  // Syncs the phones in turn, then all but the last again for what the later ones pushed, and says
  // each way in which one isn't in step: a sync that failed, writes that still wait, or a record
  // that differs from what its own member's feed carries. An empty answer means they converged.
  public func settle(_ phones: any HarnessPhone...) async throws -> [String] {
    var differences: [String] = []
    for (index, phone) in Array(phones.enumerated()) + phones.enumerated().dropLast() {
      let outcome = await phone.sync()
      if outcome != .synced { differences.append("phone \(index + 1) came to \(outcome)") }
    }
    for (index, phone) in phones.enumerated() {
      let name = "phone \(index + 1)"
      if try !phone.outbox().isEmpty { differences.append("\(name) still has writes waiting") }
      let carried = try await feed(of: phone).records
      let held = try phone.records()
      let carriedByKey = Dictionary(uniqueKeysWithValues: carried.map { ($0.key, $0) })
      let heldByKey = Dictionary(uniqueKeysWithValues: held.map { ($0.key, $0) })
      for record in carried where heldByKey[record.key] != record {
        let how = heldByKey[record.key] == nil ? "lacks" : "holds another copy of"
        differences.append("\(name) \(how) \(record.type.rawValue) \(record.id)")
      }
      for record in held where carriedByKey[record.key] == nil {
        differences.append(
          "\(name) holds \(record.type.rawValue) \(record.id), which its feed doesn't carry"
        )
      }
    }
    return differences
  }

  // What the feed of a phone's member holds, as a pull from the beginning reads it during a
  // session, around the phone's link and its faults: every record it carries, by type and ID, and
  // what it no longer does.
  public func feed(
    of phone: any HarnessPhone
  ) async throws -> (records: [SyncRecord], removed: [WireKey]) {
    var records: [SyncRecord] = []
    var removed: [WireKey] = []
    var cursor: String?
    repeat {
      let page = try JSONDecoder()
        .decode(
          PullResponse.self,
          from: Data(try await pull(after: cursor, as: phone).body.readableBytesView)
        )
      records += try page.changes.compactMap { try SyncRecord(pulled: $0, in: app.definition) }
      removed += page.removed
      cursor = page.more ? page.cursor : nil
    } while cursor != nil
    return (records.sorted(by: byKey), removed)
  }

  // The ETag of a pull from the beginning, which names the head of the feed of the phone's member.
  public func feedTag(of phone: any HarnessPhone) async throws -> String? {
    try await pull(after: nil, as: phone).headers[.eTag]
  }

  private func pull(after cursor: String?, as phone: any HarnessPhone) async throws -> TestResponse
  {
    guard let client = phone.link.client else { throw HarnessFailure.noSession }
    guard let member = try phone.store.member() else { throw HarnessFailure.noMember }
    let names = app.definition.headers
    var headers = HTTPFields()
    for (name, value) in [
      names.appKey: SyncServer.harnessAppKey, names.client: phone.client.description,
      names.member: member.uuidString,
    ] {
      guard let field = HTTPField.Name(name) else { continue }
      headers[field] = value
    }
    var uri = SyncAPI.Path.changes
    if let cursor { uri += "?\(SyncAPI.Path.after)=\(cursor)" }
    let response = try await client.executeRequest(
      uri: uri,
      method: .get,
      headers: headers,
      body: nil
    )
    guard response.status == .ok else {
      throw HarnessFailure.refused(status: Int(response.status.code))
    }
    return response
  }
}
