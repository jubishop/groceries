import Foundation
import GroceriesServer
import GroceriesSync
import HTTPTypes
import HummingbirdTesting
import NIOCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct PhotoTests {
  @Test func uploadedPhotosDownloadAndCanBeNamed() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      let photo = jpeg()
      let address = PhotoAddress.of(photo)

      let upload = try await phone.send(
        .put,
        SyncAPI.Path.photo(address),
        body: ByteBuffer(bytes: photo)
      )
      #expect(upload.status == .noContent)
      let again = try await phone.send(
        .put,
        SyncAPI.Path.photo(address),
        body: ByteBuffer(bytes: photo)
      )
      #expect(again.status == .noContent)

      let download = try await phone.send(.get, SyncAPI.Path.photo(address))
      #expect(download.status == .ok)
      #expect(Array(download.body.readableBytesView) == photo)
      #expect(download.headers[.contentType] == "image/jpeg")
      #expect(download.headers[.eTag] == "\"\(address)\"")
      #expect(download.headers[.cacheControl] == "private, max-age=31536000, immutable")

      let item = Records.item(name: "Bread", clock: phone.clock(2_000), photo: address)
      let push = try await phone.push([item])
      #expect(try push.decode(PushResponse.self).rejections.isEmpty)
    }
  }

  @Test func uploadsMustBeTheJPEGTheirAddressNames() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      let notJPEG = Array("not a jpeg".utf8)
      let truncated = Array(jpeg().prefix(12))
      let cases: [(address: String, body: [UInt8], status: HTTPResponse.Status)] = [
        (PhotoAddress.of(jpeg()), jpeg(width: 641), .badRequest),
        (PhotoAddress.of(notJPEG), notJPEG, .badRequest),
        (PhotoAddress.of(truncated), truncated, .badRequest),
        ("ABC", jpeg(), .badRequest),
        (PhotoAddress.of(jpeg(width: 1_601)), jpeg(width: 1_601), .contentTooLarge),
        (PhotoAddress.of(jpeg(height: 1_601)), jpeg(height: 1_601), .contentTooLarge),
      ]
      for (address, body, status) in cases {
        let response = try await phone.send(
          .put,
          SyncAPI.Path.photo(address),
          body: ByteBuffer(bytes: body)
        )
        #expect(response.status == status, "\(address)")
      }
      let large = jpeg(padding: SyncLimits.photoBytes)
      let tooLarge = try await phone.send(
        .put,
        SyncAPI.Path.photo(PhotoAddress.of(large)),
        body: ByteBuffer(bytes: large)
      )
      #expect(tooLarge.status == .contentTooLarge)
      #expect(tooLarge.errorCode == .tooLarge)

      let edge = jpeg(width: 1_600, height: 1_200)
      let fits = try await phone.send(
        .put,
        SyncAPI.Path.photo(PhotoAddress.of(edge)),
        body: ByteBuffer(bytes: edge)
      )
      #expect(fits.status == .noContent)
    }
  }

  // Backups copy the photos directory and fail while it is missing, so it exists before any
  // photo arrives.
  @Test func startingMakesThePhotosDirectory() async throws {
    let server = try TestServer()
    try await server.run { _ in
      do {
        let attributes = try FileManager.default.attributesOfItem(
          atPath: server.photosDirectory.path
        )
        #expect(attributes[.type] as? FileAttributeType == .typeDirectory)
      } catch {
        Issue.record("The server made no photos directory: \(error)")
      }
    }
  }

  @Test func missingPhotosAreNotFound() async throws {
    try await withServer { client in
      let phone = Phone(client: client)
      try await phone.register()
      let response = try await phone.send(.get, SyncAPI.Path.photo(PhotoAddress.of(jpeg())))
      #expect(response.status == .notFound)
      #expect(response.errorCode == .notFound)
    }
  }

  @Test func theDailySweepDeletesOldPhotosNoItemNames() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      // The sweep waits for its next day once its startup sweep is done.
      await server.clock.waitForSleepers(1)

      let named = jpeg(width: 100)
      let forgotten = jpeg(width: 200)
      let recent = jpeg(width: 300)
      for photo in [named, forgotten, recent] {
        let response = try await phone.send(
          .put,
          SyncAPI.Path.photo(PhotoAddress.of(photo)),
          body: ByteBuffer(bytes: photo)
        )
        #expect(response.status == .noContent)
      }
      // A deleted item still names its photo.
      let item = Records.item(
        name: "Bread",
        clock: phone.clock(2_000),
        photo: PhotoAddress.of(named),
        deleted: true
      )
      #expect(try await phone.push([item]).decode(PushResponse.self).rejections.isEmpty)
      let weekAgo = server.clock.now.addingTimeInterval(-8 * 86_400)
      for photo in [named, forgotten] {
        try FileManager.default.setAttributes(
          [.modificationDate: weekAgo],
          ofItemAtPath: server.photoFile(photo).path
        )
      }

      server.clock.advance(by: .seconds(86_400))
      // The sweep waits for its next day once it is done.
      await server.clock.waitForSleepers(1)

      #expect(FileManager.default.fileExists(atPath: server.photoFile(named).path))
      #expect(!FileManager.default.fileExists(atPath: server.photoFile(forgotten).path))
      #expect(FileManager.default.fileExists(atPath: server.photoFile(recent).path))
    }
  }

  @Test func reuploadingAPhotoGivesItAnotherWeek() async throws {
    let server = try TestServer()
    try await server.run { client in
      let phone = Phone(client: client)
      try await phone.register()
      await server.clock.waitForSleepers(1)
      let photo = jpeg()
      let upload = {
        try await phone.send(
          .put,
          SyncAPI.Path.photo(PhotoAddress.of(photo)),
          body: ByteBuffer(bytes: photo)
        )
      }
      #expect(try await upload().status == .noContent)
      try FileManager.default.setAttributes(
        [.modificationDate: server.clock.now.addingTimeInterval(-8 * 86_400)],
        ofItemAtPath: server.photoFile(photo).path
      )
      #expect(try await upload().status == .noContent)

      server.clock.advance(by: .seconds(86_400))
      await server.clock.waitForSleepers(1)
      #expect(FileManager.default.fileExists(atPath: server.photoFile(photo).path))
    }
  }
}

extension TestServer {
  func photoFile(_ jpeg: [UInt8]) -> URL {
    let address = PhotoAddress.of(jpeg)
    return photosDirectory.appending(path: String(address.prefix(2)))
      .appending(path: "\(address).jpg")
  }
}
