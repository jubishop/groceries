import AppSync
import AppSyncHarness
import AppSyncPhone
import AppSyncServer
import CoreGraphics
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

// Items' clip art and photos on two phones.
@Suite(.timeLimit(.minutes(5)))
struct ImageTests {
  // Which phones take the release with the newer set.
  enum Updated {
    // The one that guessed from the older set.
    case guesser
    case other
    case both
  }

  // The phone that adds an item guesses its art, and a drawing the other phone chooses replaces the
  // guess on both, even one the first phone makes later.
  @Test func aChosenDrawingReplacesTheGuessOnBothPhones() async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        try await ann.guess(from: .older)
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
        try await ben.guess(from: .newer)
        #expect(try ben.image(milk) == ItemImage(art: "milk"))
        try await converge(ann, ben, on: server)
        #expect(try ben.image(milk) == ItemImage(art: "oat-milk"))
        #expect(try ann.image(milk) == ItemImage(art: "oat-milk"))
      }
    }
  }

  // Both phones hold a guess from an older set, the build before sets had revisions included, when a
  // release brings one that draws the item better. They settle on its drawing, whichever phone's
  // guess it was, whichever takes the release, and whichever syncs first, and then leave it.
  @Test(
    arguments: [DrawingSet.unnumbered, .older],
    [Updated.guesser, .other, .both]
  )
  func theNewerSetsPickReplacesAnOlderGuess(set: DrawingSet, updated: Updated) async throws {
    for (higherGuesses, updatedSyncsFirst) in [
      (true, true), (true, false), (false, true), (false, false),
    ] {
      try await withPhones { server, ann, ben in
        try await server.session([ann, ben]) {
          let (lower, higher) =
            try ann.phoneID.uuidString < ben.phoneID.uuidString
            ? (ann, ben) : (ben, ann)
          let (guesser, other) = higherGuesses ? (higher, lower) : (lower, higher)
          let item = try guesser.add("Oat milk")
          try await guesser.guess(from: set)
          try await converge(guesser, other, on: server)
          #expect(try other.image(item) == ItemImage(art: "milk"))

          let newer = updated == .other ? other : guesser
          let last = updated == .other ? guesser : other
          try await newer.guess(from: .newer)
          try await last.guess(from: updated == .both ? .newer : set)
          let (first, second) = updatedSyncsFirst ? (newer, last) : (last, newer)
          try await converge(first, second, on: server)
          #expect(try ann.image(item) == ItemImage(art: "oat-milk"))

          let settled = try ann.record(.item, item)
          try await newer.guess(from: .newer)
          try await last.guess(from: updated == .both ? .newer : set)
          try await converge(first, second, on: server)
          #expect(try ann.record(.item, item) == settled)
        }
      }
    }
  }

  // Offline, both phones add an item and guess for it, one from the older set.
  @Test(arguments: [true, false], [true, false])
  func aGuessFromTheOlderSetNeverReplacesTheNewerOnes(
    higherIsOlder: Bool,
    olderSyncsFirst: Bool
  ) async throws {
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let (lower, higher) =
          try ann.phoneID.uuidString < ben.phoneID.uuidString
          ? (ann, ben) : (ben, ann)
        let (older, newer) = higherIsOlder ? (higher, lower) : (lower, higher)
        let item = try older.add("Oat milk")
        try await older.guess(from: .older)
        _ = try newer.add("Oat milk")
        try await newer.guess(from: .newer)
        let (first, second) = olderSyncsFirst ? (older, newer) : (newer, older)
        try await converge(first, second, on: server)
        #expect(try ann.image(item) == ItemImage(art: "oat-milk"))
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

  // The rest of an edit goes ahead of its photo, and each is timed from when the edit was made.
  @Test func aPhotoThatArrivesLaterIsTimedFromItsEdit() async throws {
    let photo = try await photo(red: 0.5)
    try await withPhones { server, ann, ben in
      try await server.session([ann, ben]) {
        let milk = try ann.add("Milk")
        try await converge(ann, ben, on: server)
        for phone in [ann, ben] { phone.time.set(86_400) }
        _ = try ann.household.editItem(milk, note: "2%", image: ImageEdit(photo: .set(photo)))
        #expect(await ann.engine.sync() == .synced)
        #expect(await ben.sync() == .synced)
        #expect(try ann.lastSync()["oldestEditWaited"] == .integer(0))
        #expect(try ben.lastSync()["arrivals"] == arrival(.item, milk, took: 0))

        for phone in [ann, ben] { phone.time.set(86_400 + 600) }
        for phone in [ann, ben] { #expect(await phone.sync() == .synced) }
        #expect(try ben.image(milk)?.photo == photo.address)
        #expect(try ann.lastSync()["oldestEditWaited"] == .integer(600_000))
        #expect(try ben.lastSync()["arrivals"] == arrival(.item, milk, took: 600))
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
    try store.read { db in try HeldPhotos.jpeg(address, in: db) }
  }
}
