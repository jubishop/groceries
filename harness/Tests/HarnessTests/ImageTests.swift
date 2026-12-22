import CoreGraphics
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Items' clip art and photos on two phones.
struct ImageTests {
  // The phone that adds an item guesses its art, and a drawing the other phone chooses replaces the
  // guess on both, even one the first phone makes later.
  @Test func aChosenDrawingReplacesTheGuessOnBothPhones() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        try ann.household.guessArt("milk", for: milk)
        try await converge(ann, ben, on: server)
        #expect(try ben.image(milk) == ItemImage(art: "milk"))

        ben.time.set(10)
        _ = try ben.household.editItem(milk, image: ImageEdit(art: "oat-milk"))
        try await converge(ben, ann, on: server)
        #expect(try ann.image(milk) == ItemImage(art: "oat-milk"))
      }
    }
  }

  // Offline, one phone guesses for an item whose art the other has already chosen.
  @Test func aLaterGuessLosesToAnEarlierChoice() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        _ = try ann.household.editItem(milk, image: ImageEdit(art: "oat-milk"))
        ben.time.set(100)
        _ = try ben.add("Milk")
        try ben.household.guessArt("milk", for: milk)
        try await converge(ann, ben, on: server)
        #expect(try ben.image(milk) == ItemImage(art: "oat-milk"))
        #expect(try ann.image(milk) == ItemImage(art: "oat-milk"))
      }
    }
  }

  @Test func aPhotoSetOnOnePhoneShowsOnTheOtherAndSoDoesItsRemoval() async throws {
    let photo = try await photo(red: 0.8)
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        _ = try ann.household.editItem(
          milk,
          image: ImageEdit(art: "milk", photo: .set(photo))
        )
        try await converge(ann, ben, on: server)
        #expect(try ben.image(milk) == ItemImage(art: "milk", photo: photo.address))
        #expect(try ben.jpeg(photo.address) == photo.jpeg)
        #expect(ann.reporter.reported.isEmpty)

        ben.time.set(10)
        _ = try ben.household.editItem(milk, image: ImageEdit(photo: .remove))
        try await converge(ben, ann, on: server)
        #expect(try ann.image(milk) == ItemImage(art: "milk"))
        #expect(await ann.sync() == .synced)
        #expect(try ann.jpeg(photo.address) == nil)
      }
    }
  }

  // Both phones change the photo offline, so the later one shows on both.
  @Test func theLaterOfTwoPhotosWins() async throws {
    let first = try await photo(red: 0.2)
    let second = try await photo(red: 0.9)
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        try await converge(ann, ben, on: server)
        ben.time.set(10)
        _ = try ben.household.editItem(milk, image: ImageEdit(photo: .set(first)))
        ann.time.set(20)
        _ = try ann.household.editItem(milk, image: ImageEdit(photo: .set(second)))
        try await converge(ann, ben, on: server)
        #expect(try ann.image(milk)?.photo == second.address)
        #expect(try ben.image(milk)?.photo == second.address)
      }
    }
  }

  // The server is restored to a backup from before the photo and lost its file, so the phone that
  // holds it uploads it again.
  @Test func aRestoredServerGetsItsPhotosBack() async throws {
    let photo = try await photo(red: 0.5)
    try await withPhones { server, ann, ben in
      let milk = try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        #expect(await ann.sync() == .synced)
        return milk
      }
      try server.backUp()
      try await server.session([ann, ben]) {
        ann.time.set(10)
        _ = try ann.household.editItem(milk, note: "2%", image: ImageEdit(photo: .set(photo)))
        #expect(await ann.sync() == .synced)
      }
      try await server.restore()
      try FileManager.default.removeItem(at: server.directory.appending(path: "photos"))

      try await server.session([ann, ben]) {
        try await converge(ann, ben, on: server)
        #expect(try ben.image(milk)?.photo == photo.address)
        #expect(try ben.visible().onList.map(\.note) == ["2%"])
        #expect(ann.reporter.reported.isEmpty)
      }
    }
  }

  // A square photo in one color, as the phone prepares one from a picture.
  private func photo(red: Double) async throws -> PreparedPhoto {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      unsafe CGContext(
        data: nil,
        width: 80,
        height: 60,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    )
    context.setFillColor(CGColor(srgbRed: red, green: 0.4, blue: 0.4, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
    let picture = try #require(context.makeImage())
    return try await PhotoPreparation.photo(
      from: picture,
      cropped: SquareCrop(width: picture.width, height: picture.height)
    )
  }
}

extension TestPhone {
  // The image the phone shows for an item, or nil when it is forgotten or unknown.
  fileprivate func image(_ id: UUID) throws -> ItemImage? { try remembered(id)?.image }

  fileprivate func jpeg(_ address: String) throws -> Data? {
    try household.read { db in try HeldPhotos.jpeg(address, in: db) }
  }
}
