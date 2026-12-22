import Foundation
import GroceriesSync
import Synchronization
import Testing

@testable import GroceriesKit

// The photos of a server that otherwise accepts every request: it keeps the ones uploaded, sends
// them back, and refuses a record that names one it lacks.
private final class PhotoServer: Sendable {
  private struct State {
    var photos: [String: Data] = [:]
    var failure: URLError.Code?
    var uploadStatus = 204
  }

  private let state = Mutex(State())

  var photos: [String: Data] {
    get { state.withLock { $0.photos } }
    set { state.withLock { $0.photos = newValue } }
  }

  // Fails photo requests with a network error, or answers uploads with another status.
  func fail(_ code: URLError.Code?) { state.withLock { $0.failure = code } }
  func answerUploads(_ status: Int) { state.withLock { $0.uploadStatus = status } }

  func handle(_ request: URLRequest) throws -> (status: Int, body: Data) {
    let path = request.url?.path() ?? ""
    let address = String(path.dropFirst(SyncAPI.Path.photos.count + 1))
    let isPhoto = path.hasPrefix(SyncAPI.Path.photos)
    if isPhoto, let failure = state.withLock({ $0.failure }) { throw URLError(failure) }
    switch request.httpMethod {
    case "PUT" where isPhoto:
      let body = try #require(request.httpBody)
      #expect(PhotoAddress.of(body) == address)
      #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
      return state.withLock { state in
        if state.uploadStatus == 204 { state.photos[address] = body }
        return (state.uploadStatus, Data())
      }
    case "GET" where isPhoto:
      guard let photo = photos[address] else { return try ScriptedTransport.accepting(request) }
      return (200, photo)
    case "POST":
      let held = photos
      let rejections = try ScriptedTransport.pushed(request)
        .compactMap { record -> Rejection? in
          let photo = record.string(.photo)
          guard !photo.isEmpty, held[photo] == nil else { return nil }
          return Rejection(
            type: record.type.rawValue,
            id: record.id.uuidString,
            reason: .photoMissing,
            current: nil
          )
        }
      return (200, try SyncJSON.encode(PushResponse(rejections: rejections)))
    default:
      return try ScriptedTransport.accepting(request)
    }
  }
}

struct PhotoSyncTests {
  @Test func aPhotoUploadsBeforeTheWriteThatNamesIt() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, reporter throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, note: "2%", image: ImageEdit(photo: .set(photo)))
      #expect(try household.contents().onList.map(\.image.photo) == [photo.address])
      // The person's name, the add, and the edit.
      #expect(try household.outbox().pendingEdits == 3)
      #expect(await engine.sync() == .synced)
      #expect(server.photos == [photo.address: photo.jpeg])
      #expect(
        transport.calls.dropFirst() == [
          "POST /v1/records", "GET /v1/changes", "PUT /v1/photos/\(photo.address)",
          "POST /v1/records",
        ]
      )
      // The rest of the edit didn't wait for the photo.
      let pushes = try transport.requests.filter { $0.httpMethod == "POST" }
        .map(ScriptedTransport.pushed)
      #expect(pushes[0].first { $0.type == .item }?.string(.note) == "2%")
      #expect(pushes[0].allSatisfy { $0.fields[.photo] == nil })
      #expect(pushes[1].map(\.id) == [milk])
      #expect(pushes[1].first?.fields.count == 1)
      #expect(pushes[1].first?.string(.photo) == photo.address)
      #expect(try household.outbox().pendingEdits == 0)
      #expect(reporter.reported.isEmpty)

      // It uploads only once.
      #expect(await engine.sync() == .synced)
      #expect(transport.calls.last == "GET /v1/changes")
    }
  }

  // A photo that can't get through on a weak signal holds up no other edit, and stays on the phone.
  @Test func editsReachTheServerWhileAPhotoCannot() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      server.fail(.timedOut)
      #expect(await engine.sync() == .failed)
      try household.add("Eggs")
      #expect(await engine.sync() == .failed)
      let pushed = try transport.requests.filter { $0.httpMethod == "POST" }
        .flatMap(ScriptedTransport.pushed)
      #expect(pushed.contains { $0.string(.name) == "Eggs" })
      #expect(try household.outbox().pendingEdits == 1)
      #expect(try household.contents().remembered.last?.image.photo == photo.address)

      server.fail(nil)
      #expect(await engine.sync() == .synced)
      #expect(server.photos.keys.contains(photo.address))
      #expect(try household.outbox().pendingEdits == 0)
    }
  }

  // Changing the photo again before the first uploads sends only the second.
  @Test func aReplacedPhotoNeverUploads() async throws {
    let first = try await preparedPhoto(1)
    let second = try await preparedPhoto(2)
    try await withServer { household, engine, server, _, reporter throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(first)))
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(second)))
      #expect(await engine.sync() == .synced)
      #expect(Array(server.photos.keys) == [second.address])
      #expect(try household.held() == [second.address])
      #expect(try household.outbox().pendingEdits == 0)
      #expect(reporter.reported.isEmpty)
    }
  }

  @Test func removingAPhotoDeletesItFromThePhone() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, _, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(art: "milk", photo: .set(photo)))
      #expect(await engine.sync() == .synced)
      _ = try household.editItem(milk, image: ImageEdit(photo: .remove))
      #expect(try household.contents().onList.map(\.image) == [ItemImage(art: "milk")])
      #expect(await engine.sync() == .synced)
      let push = try #require(transport.requests.last { $0.httpMethod == "POST" })
      #expect(try ScriptedTransport.pushed(push).first?.fields[.photo]?.value == .null)
      #expect(try household.held().isEmpty)
    }
  }

  // As after a restore that lost the photo, the phone uploads the one it holds and sends the record
  // again.
  @Test func aPhotoTheServerLostUploadsAgain() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, _, reporter throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      #expect(await engine.sync() == .synced)
      server.photos = [:]
      let eggs = try household.added("Eggs")
      _ = try household.editItem(eggs, note: "A dozen", image: ImageEdit(photo: .set(photo)))
      #expect(await engine.sync() == .synced)
      #expect(server.photos == [photo.address: photo.jpeg])
      #expect(try household.outbox().pendingEdits == 0)
      #expect(try household.record(.item, eggs)?.string(.photo) == photo.address)
      #expect(reporter.reported.isEmpty)
    }
  }

  // Trying a photo the server refuses again soon wouldn't help, so sync goes on without it, and the
  // phone keeps showing it.
  @Test(arguments: [400, 413])
  func aRefusedPhotoIsReportedAndKeptOnThePhone(status: Int) async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, reporter throws in
      server.answerUploads(status)
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, note: "2%", image: ImageEdit(photo: .set(photo)))
      #expect(await engine.sync() == .synced)
      #expect(reporter.reported == [.refused(status: status, code: nil)])
      #expect(try household.outbox().pendingEdits == 1)
      #expect(try household.contents().onList.map(\.image.photo) == [photo.address])
      let pushed = try transport.requests.filter { $0.httpMethod == "POST" }
        .flatMap(ScriptedTransport.pushed)
      #expect(pushed.contains { $0.string(.note) == "2%" })
      #expect(await engine.sync() == .synced)
      #expect(transport.calls.filter { $0 == "PUT /v1/photos/\(photo.address)" }.count == 1)
    }
  }

  @Test func fetchesThePhotosLiveItemsName() async throws {
    let shown = try await preparedPhoto(1)
    let forgotten = try await preparedPhoto(2)
    try await withServer { household, engine, server, transport, _ throws in
      server.photos = [shown.address: shown.jpeg, forgotten.address: forgotten.jpeg]
      try household.receive(
        itemNaming(shown.address, name: "Milk"),
        itemNaming(forgotten.address, name: "Eggs", deleted: true)
      )
      #expect(try household.contents().remembered.map(\.image) == [ItemImage()])
      #expect(await engine.sync() == .synced)
      #expect(
        try household.contents().remembered.map(\.image) == [ItemImage(photo: shown.address)]
      )
      #expect(try household.held() == [shown.address])
      #expect(!transport.calls.contains("GET /v1/photos/\(forgotten.address)"))
    }
  }

  // A cycle fetches only a few photos, so the phone keeps up with the list meanwhile.
  @Test func fetchesAFewPhotosACycle() async throws {
    var photos: [PreparedPhoto] = []
    for seed in 0..<SyncEngine.fetchedPhotos + 2 { photos.append(try await preparedPhoto(seed)) }
    try await withServer { [photos] household, engine, server, _, _ throws in
      for (index, photo) in photos.enumerated() {
        server.photos[photo.address] = photo.jpeg
        try household.receive(itemNaming(photo.address, name: "Item \(index)"))
      }
      #expect(await engine.sync() == .synced)
      #expect(try household.held().count == SyncEngine.fetchedPhotos)
      #expect(await engine.sync() == .synced)
      #expect(try household.held() == Set(photos.map(\.address)))
    }
  }

  // The item shows its clip art until the photo can be had, and the phone doesn't ask on every poll.
  @Test func aPhotoTheServerLacksWaitsForItsNextChange() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, reporter throws in
      try household.receive(itemNaming(photo.address, name: "Milk"))
      let fetch = "GET /v1/photos/\(photo.address)"
      #expect(await engine.sync() == .synced)
      #expect(await engine.sync() == .synced)
      #expect(transport.calls.filter { $0 == fetch }.count == 1)
      #expect(try household.contents().remembered.map(\.image) == [ItemImage()])
      #expect(reporter.reported.isEmpty)

      server.photos = [photo.address: photo.jpeg]
      let change = itemNaming(photo.address, name: "Eggs")
      transport.answer { request in
        guard request.url?.path() == SyncAPI.Path.changes else {
          return try server.handle(request)
        }
        let page = PullResponse(changes: [WireRecord(change)], cursor: "feed:9", more: false)
        return (200, try SyncJSON.encode(page))
      }
      #expect(await engine.sync() == .synced)
      #expect(transport.calls.filter { $0 == fetch }.count == 2)
      #expect(try household.held() == [photo.address])
    }
  }

  @Test func aDamagedPhotoIsReportedAndNotKept() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, _, reporter throws in
      server.photos = [photo.address: Data("damaged".utf8)]
      try household.receive(itemNaming(photo.address, name: "Milk"))
      #expect(await engine.sync() == .synced)
      #expect(reporter.reported == [.unreadable(path: "/v1/photos")])
      #expect(try household.held().isEmpty)
    }
  }

  @Test func photosGetLongerToTravel() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, _, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      #expect(await engine.sync() == .synced)
      for request in transport.requests {
        let isPhoto = request.url?.path().hasPrefix(SyncAPI.Path.photos) == true
        #expect(request.timeoutInterval == (isPhoto ? 60 : 10))
      }
    }
  }

  private func withServer(
    _ body:
      @escaping @Sendable (
        Household, SyncEngine, PhotoServer, ScriptedTransport, RecordingReporter
      ) async throws -> Void
  ) async throws {
    let server = PhotoServer()
    let transport = ScriptedTransport { try server.handle($0) }
    try await withEngine(transport: transport) { household, engine, reporter in
      try await body(household, engine, server, transport, reporter)
    }
  }
}

// An item as another phone wrote it, with a photo.
private func itemNaming(_ photo: String, name: String, deleted: Bool = false) -> SyncRecord {
  record(
    .item,
    RecordID.item(name: name),
    SyncClock(time: 5, counter: 0, member: otherMember),
    [.name: .string(name), .photo: .string(photo), .deleted: .bool(deleted)]
  )
}

extension Household {
  // The addresses of the photos the phone holds.
  fileprivate func held() throws -> Set<String> {
    try read { db in try HeldPhotos.addresses(db) }
  }
}
