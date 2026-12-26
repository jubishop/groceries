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

@Suite(.timeLimit(.minutes(1)))
struct PhotoSyncTests {
  @Test func aPhotoUploadsBeforeTheWriteThatNamesIt() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, reporter throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, note: "2%", image: ImageEdit(photo: .set(photo)))
      #expect(try household.contents().onList.map(\.image.photo) == [photo.address])
      // The add and the edit.
      #expect(try household.outbox().pendingEdits == 2)
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(server.photos == [photo.address: photo.jpeg])
      #expect(
        transport.calls == [
          "POST /v1/records", "GET /v1/changes", "PUT /v1/photos/\(photo.address)",
          "POST /v1/records", "GET /v1/changes",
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
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(transport.calls.last == "GET /v1/changes")
    }
  }

  // Each try at a photo tells how long it took, how large it was, and what stopped it.
  @Test func eachPhotoTellsHowItsTransferWent() async throws {
    let photo = try await preparedPhoto()
    let theirs = try await preparedPhoto(9)
    try await withServer { household, engine, server, _, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      #expect(await engine.sync() == .synced)
      server.fail(.timedOut)
      #expect(await engine.movePhoto(.upload) == .failed)
      server.fail(nil)
      #expect(await engine.movePhoto(.upload) == .moved)
      try household.receive(itemNaming(theirs.address, name: "Eggs"))
      #expect(await engine.movePhoto(.download) == .idle)
      #expect(await engine.sync() == .synced)

      let photos = try household.recorded(.photo)
      #expect(photos.map { $0["direction"]?.text } == ["upload", "upload", "download"])
      #expect(
        photos.map { $0["bytes"] } == [.integer(photo.jpeg.count), .integer(photo.jpeg.count), nil]
      )
      #expect(photos.map { $0["failure"]?.text } == ["NSURLErrorDomain -1001", nil, "status 404"])
      #expect(photos.allSatisfy { $0["took"]?.milliseconds != nil })
    }
  }

  // A photo that can't get through on a weak signal holds up no other edit, and stays on the phone.
  @Test func editsReachTheServerWhileAPhotoCannot() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      server.fail(.timedOut)
      #expect(await engine.sync() == .synced)
      #expect(await engine.movePhoto(.upload) == .failed)
      try household.add("Eggs")
      #expect(await engine.sync() == .synced)
      #expect(try transport.pushed().contains { $0.string(.name) == "Eggs" })
      #expect(try household.outbox().pendingEdits == 1)
      #expect(try household.outbox().waitingPhotos == 1)
      #expect(try household.contents().remembered.last?.image.photo == photo.address)

      server.fail(nil)
      #expect(await engine.movePhoto(.upload) == .moved)
      #expect(server.photos.keys.contains(photo.address))
      #expect(await engine.sync() == .synced)
      #expect(try household.outbox().pendingEdits == 0)
    }
  }

  // On a weak signal, an edit goes out half a second after it is made and the other phone's change
  // comes in as soon as the server tells of it, all while a photo's upload hangs.
  @MainActor
  @Test func recordsKeepTheirPaceWhileAPhotoHangs() async throws {
    let photo = try await preparedPhoto()
    try await withServer { @MainActor household, engine, server, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      let gate = Gate()
      transport.hold("PUT /v1/photos/\(photo.address)", at: gate)
      let sleeper = ManualSleeper()
      let changes = FakeServerWait()
      let model = model(household, engine, sleeper: sleeper, changes: changes)
      model.start()
      defer { model.stop() }
      model.setActive(true)
      _ = await sleeper.requests(1)
      sleeper.wake()
      await gate.arrival()
      await changes.began(1)

      try raiseMainThread()
      try household.add("Eggs")
      #expect(await sleeper.requests(2) == [.zero, .milliseconds(500)])
      sleeper.wake()
      await changes.began(2)
      #expect(try transport.pushed().contains { $0.string(.name) == "Eggs" })

      let bread = record(
        .item,
        RecordID.item(name: "Bread"),
        SyncClock(time: 5, counter: 0, phone: otherMember),
        [.name: .string("Bread")]
      )
      transport.answer { request in
        guard request.url?.path() == SyncAPI.Path.changes else { return try server.handle(request) }
        let page = PullResponse(changes: [WireRecord(bread)], cursor: "feed:9", more: false)
        return (200, try SyncJSON.encode(page))
      }
      changes.answer(.changed)
      await changes.began(3)
      try raiseMainThread()
      #expect(try household.contents().remembered.contains { $0.name == "Bread" })
      #expect(model.status == .current)
      #expect(model.notice == nil)

      // Once the photo gets through, the write that names it goes at once.
      gate.open()
      #expect(await sleeper.requests(3).last == .zero)
      sleeper.wake()
      await changes.began(4)
      try raiseMainThread()
      #expect(try transport.pushed().last { $0.type != .event }?.string(.photo) == photo.address)
      #expect(try household.outbox().pendingEdits == 0)
    }
  }

  // Sending is harder than receiving on a weak signal, so the other phone's photos still arrive.
  @Test func photosArriveWhileAnUploadHangs() async throws {
    let (sent, shown) = (try await preparedPhoto(1), try await preparedPhoto(2))
    try await withServer { household, engine, server, transport, _ throws in
      server.photos = [shown.address: shown.jpeg]
      try household.receive(itemNaming(shown.address, name: "Bread"))
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(sent)))
      let gate = Gate()
      transport.hold("PUT /v1/photos/\(sent.address)", at: gate)
      async let upload = engine.movePhoto(.upload)
      await gate.arrival()
      #expect(await engine.movePhoto(.download) == .moved)
      #expect(try household.held() == [sent.address, shown.address])
      gate.open()
      #expect(await upload == .moved)
    }
  }

  // As when a weak signal carries a small photo but not a large one.
  @Test func aPhotoThatCannotGetThroughHoldsUpNoOther() async throws {
    let sent = [try await preparedPhoto(1), try await preparedPhoto(2)]
    let shown = [try await preparedPhoto(3), try await preparedPhoto(4)]
    try await withServer { household, engine, server, transport, _ throws in
      for (index, photo) in sent.enumerated() {
        let item = try household.added("Sent \(index)")
        _ = try household.editItem(item, image: ImageEdit(photo: .set(photo)))
      }
      for (index, photo) in shown.enumerated() {
        server.photos[photo.address] = photo.jpeg
        try household.receive(itemNaming(photo.address, name: "Shown \(index)"))
      }
      let stuck = Mutex(Set<String>())
      transport.answer { request in
        let path = request.url?.path() ?? ""
        guard path.hasPrefix(SyncAPI.Path.photos) else { return try server.handle(request) }
        // The first photo tried each way never gets through.
        let fails = stuck.withLock { stuck in
          let way = request.httpMethod ?? ""
          if !stuck.contains(where: { $0.hasPrefix(way) }) { stuck.insert(way + path) }
          return stuck.contains(way + path)
        }
        if fails { throw URLError(.timedOut) }
        return try server.handle(request)
      }
      for direction in PhotoDirection.allCases {
        #expect(await engine.movePhoto(direction) == .failed)
        #expect(await engine.movePhoto(direction) == .moved)
        #expect(await engine.movePhoto(direction) == .failed)
      }
      #expect(try household.held().count == 3)
      #expect(try household.outbox().waitingPhotos == 1)
    }
  }

  // The write that waited for the photo becomes ready while a push that left it out is on its way,
  // and that push carries later writes.
  @Test func anUploadThatFinishesDuringAPushLosesNoWrite() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, _, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      try household.add("Eggs")
      let gate = Gate()
      transport.hold("POST /v1/records", at: gate)
      async let cycle = engine.sync()
      await gate.arrival()
      #expect(await engine.movePhoto(.upload) == .moved)
      #expect(try transport.pushed().allSatisfy { $0.fields[.photo] == nil })
      gate.open()
      #expect(await cycle == .synced)
      #expect(try transport.pushed().last { $0.type != .event }?.string(.photo) == photo.address)
      #expect(try household.outbox().pendingEdits == 0)
    }
  }

  // As when the app leaves the foreground during an upload and pushes what waits.
  @Test func aPhotoOnItsWayIsSentOnce() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, _, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      let upload = "PUT /v1/photos/\(photo.address)"
      let gate = Gate()
      transport.hold(upload, at: gate)
      async let first = engine.movePhoto(.upload)
      await gate.arrival()
      async let second = engine.movePhoto(.upload)
      #expect(await engine.sync() == .synced)
      gate.open()
      #expect(await first == .moved)
      // It waited for the first, or came after it and found no photo left.
      #expect(await second != .failed)
      #expect(await engine.movePhoto(.upload) == .idle)
      #expect(transport.calls.filter { $0 == upload }.count == 1)
    }
  }

  // As when the person returns to the app during an upload that began as they left it, whose failure
  // says little of the connection the phone has now.
  @Test func aPhotoOnItsWayThatFailsIsTriedAgainByWhoeverJoinedIt() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      let upload = "PUT /v1/photos/\(photo.address)"
      let gate = Gate()
      transport.hold(upload, at: gate)
      server.answerUploads(500)
      async let first = engine.movePhoto(.upload)
      await gate.arrival()
      server.answerUploads(204)
      async let second = engine.movePhoto(.upload)
      #expect(await engine.sync() == .synced)
      gate.open()
      #expect(await first == .failed)
      #expect(await second == .moved)
      #expect(transport.calls.filter { $0 == upload }.count == 2)
    }
  }

  // The upload ends after the background cycle's push, so only another cycle can send the write that
  // waited for it before iOS suspends the app.
  @MainActor
  @Test func leavingPushesAWriteReadiedDuringTheCycle() async throws {
    let photo = try await preparedPhoto()
    try await withServer { @MainActor household, engine, _, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      let gate = Gate()
      transport.hold("GET /v1/changes", at: gate)
      let model = model(household, engine, sleeper: ManualSleeper())
      model.start()
      defer { model.stop() }
      try raiseMainThread()
      model.enterBackground()
      await gate.arrival()
      #expect(await engine.movePhoto(.upload) == .moved)
      gate.open()
      await model.backgroundPush()
      #expect(try transport.pushed().last { $0.type != .event }?.string(.photo) == photo.address)
      #expect(try household.outbox().pendingEdits == 0)
    }
  }

  // Removing the photo during its upload leaves nothing behind on the phone.
  @Test func aPhotoRemovedOnItsWayIsForgotten() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, _, transport, reporter throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      let gate = Gate()
      transport.hold("PUT /v1/photos/\(photo.address)", at: gate)
      async let upload = engine.movePhoto(.upload)
      await gate.arrival()
      _ = try household.editItem(milk, image: ImageEdit(photo: .remove))
      #expect(await engine.sync() == .synced)
      #expect(try household.held().isEmpty)
      #expect(try household.outbox().pendingEdits == 0)
      gate.open()
      _ = await upload
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(try household.held().isEmpty)
      #expect(try transport.pushed().allSatisfy { $0.string(.photo).isEmpty })
      #expect(reporter.reported.isEmpty)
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
      #expect(await engine.syncWithPhotos() == .synced)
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
      #expect(await engine.syncWithPhotos() == .synced)
      _ = try household.editItem(milk, image: ImageEdit(photo: .remove))
      #expect(try household.contents().onList.map(\.image) == [ItemImage(art: "milk")])
      #expect(await engine.syncWithPhotos() == .synced)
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
      #expect(await engine.syncWithPhotos() == .synced)
      server.photos = [:]
      let eggs = try household.added("Eggs")
      _ = try household.editItem(eggs, note: "A dozen", image: ImageEdit(photo: .set(photo)))
      #expect(await engine.syncWithPhotos() == .synced)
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
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(reporter.reported == [.refused(status: status, code: nil)])
      #expect(try household.outbox().pendingEdits == 1)
      #expect(try household.contents().onList.map(\.image.photo) == [photo.address])
      #expect(try transport.pushed().contains { $0.string(.note) == "2%" })
      #expect(await engine.syncWithPhotos() == .synced)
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
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(
        try household.contents().remembered.map(\.image) == [ItemImage(photo: shown.address)]
      )
      #expect(try household.held() == [shown.address])
      #expect(!transport.calls.contains("GET /v1/photos/\(forgotten.address)"))
    }
  }

  @Test func fetchesPhotosOneAtATime() async throws {
    let photos = [try await preparedPhoto(1), try await preparedPhoto(2)]
    try await withServer { household, engine, server, _, _ throws in
      for (index, photo) in photos.enumerated() {
        server.photos[photo.address] = photo.jpeg
        try household.receive(itemNaming(photo.address, name: "Item \(index)"))
      }
      #expect(await engine.sync() == .synced)
      #expect(try household.held().isEmpty)
      #expect(await engine.movePhoto(.download) == .moved)
      #expect(try household.held().count == 1)
      #expect(await engine.movePhoto(.download) == .moved)
      #expect(try household.held() == Set(photos.map(\.address)))
      #expect(await engine.movePhoto(.download) == .idle)
    }
  }

  // The item shows its clip art until the photo can be had, and the phone doesn't ask on every poll.
  @Test func aPhotoTheServerLacksWaitsForItsNextChange() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, reporter throws in
      try household.receive(itemNaming(photo.address, name: "Milk"))
      let fetch = "GET /v1/photos/\(photo.address)"
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(await engine.syncWithPhotos() == .synced)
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
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(transport.calls.filter { $0 == fetch }.count == 2)
      #expect(try household.held() == [photo.address])
    }
  }

  // The change that brings word of the photo arrives before the answer that the server lacks it.
  @Test func aChangeDuringAFetchHasThePhoneAskAgain() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, transport, _ throws in
      try household.receive(itemNaming(photo.address, name: "Milk"))
      let gate = Gate()
      transport.hold("GET /v1/photos/\(photo.address)", at: gate)
      async let fetch = engine.movePhoto(.download)
      await gate.arrival()
      server.photos = [photo.address: photo.jpeg]
      transport.answer { request in
        guard request.url?.path() == SyncAPI.Path.changes else { return try server.handle(request) }
        let change = WireRecord(itemNaming(photo.address, name: "Eggs"))
        let page = PullResponse(changes: [change], cursor: "feed:9", more: false)
        return (200, try SyncJSON.encode(page))
      }
      #expect(await engine.sync() == .synced)
      gate.open()
      #expect(await fetch == .idle)
      #expect(await engine.movePhoto(.download) == .moved)
      #expect(try household.held() == [photo.address])
    }
  }

  @Test func aDamagedPhotoIsReportedAndNotKept() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, server, _, reporter throws in
      server.photos = [photo.address: Data("damaged".utf8)]
      try household.receive(itemNaming(photo.address, name: "Milk"))
      #expect(await engine.syncWithPhotos() == .synced)
      #expect(reporter.reported == [.unreadable(path: "/v1/photos")])
      #expect(try household.held().isEmpty)
    }
  }

  @Test func photosGetLongerToTravel() async throws {
    let photo = try await preparedPhoto()
    try await withServer { household, engine, _, transport, _ throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(photo: .set(photo)))
      #expect(await engine.syncWithPhotos() == .synced)
      for request in transport.requests {
        let isPhoto = request.url?.path().hasPrefix(SyncAPI.Path.photos) == true
        #expect(request.timeoutInterval == (isPhoto ? 60 : 10))
      }
      // The largest photo gets through at 5 KB/s.
      #expect(Double(SyncLimits.photoBytes) / 5_000 < SyncServer.photoTimeLimit)
    }
  }

  // The app's model on the real engine, with the waits between cycles, and on the server, the test ends.
  @MainActor
  private func model(
    _ household: Household,
    _ engine: SyncEngine,
    sleeper: ManualSleeper,
    changes: FakeServerWait = FakeServerWait()
  ) -> SyncModel {
    SyncModel(
      household: household,
      sync: { await engine.sync(for: $0) },
      waitForChange: { await changes.wait() },
      movePhoto: { await engine.movePhoto($0) },
      pushEvents: { await engine.pushEvents() },
      sleeper: sleeper,
      photoSleeper: ManualSleeper(),
      network: FakeNetwork(),
      activity: RecordingActivity()
    )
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
    SyncClock(time: 5, counter: 0, phone: otherMember),
    [.name: .string(name), .photo: .string(photo), .deleted: .bool(deleted)]
  )
}

extension Household {
  // The addresses of the photos the phone holds.
  fileprivate func held() throws -> Set<String> {
    try read { db in try HeldPhotos.addresses(db) }
  }
}
