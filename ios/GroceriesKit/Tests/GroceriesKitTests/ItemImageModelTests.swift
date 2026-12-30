import AppSync
import AppSyncPhone
import ClipArt
import CoreGraphics
import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

@MainActor
struct ItemImageModelTests {
  @Test func choosingArtByHandSavesIt() async throws {
    try await withHouseholdAndImages { household, images throws in
      let id = try household.added("Milk")
      try household.guessArt("milk", for: id)
      let details = ItemDetailsModel(household: household, itemID: id)
      #expect(details.image.shown == .saved(ItemImage(art: "milk")))
      details.image.chooseArt(for: details.name, from: images)
      let chooser = try #require(details.image.chooser)
      #expect(chooser.chosen == "milk")
      chooser.query = "oat mi"
      let found = try #require(chooser.categories.first?.drawings.first)
      chooser.choose(found)
      #expect(details.image.chooser == nil)
      #expect(details.image.shown == .saved(ItemImage(art: "oat-milk")))
      // Nothing changes until the person saves.
      #expect(try household.record(.item, id)?.string(.art) == "milk")
      details.save()
      let art = try #require(try household.record(.item, id)?.fields[.art])
      #expect(art.value == .string("oat-milk"))
      #expect(!art.clock.isGuess)
    }
  }

  // Choosing the drawing the model guessed makes it the person's, so renaming the item keeps it.
  @Test func choosingTheGuessedArtMakesItTheirs() async throws {
    try await withHouseholdAndImages { household, images throws in
      let id = try household.added("Milk")
      try household.guessArt("milk", for: id)
      let details = ItemDetailsModel(household: household, itemID: id)
      details.image.chooseArt(for: details.name, from: images)
      details.image.chooser?.choose(images.catalog.drawing("milk"))
      details.name = "The usual"
      details.save()
      #expect(try household.contents().onList.map(\.image) == [ItemImage(art: "milk")])
    }
  }

  @Test func theChooserSuggestsTheModelsPicks() async throws {
    let model = FakeArtModel(products: ["Acme Fizz": "soda"])
    try await withHouseholdAndImages(model: model) { household, images throws in
      let image = ItemImageModel(ItemImage())
      image.chooseArt(for: " Acme Fizz ", from: images)
      let chooser = try #require(image.chooser)
      #expect(chooser.suggestions.isEmpty)
      await chooser.suggest()
      #expect(chooser.suggestions.first?.key == "soda")
      #expect(chooser.categories == images.catalog.categories)
    }
  }

  // The whole set still shows when the model can't suggest any.
  @Test(arguments: [(false, false), (true, true)])
  func theChooserWorksWithoutSuggestions(available: Bool, failing: Bool) async throws {
    let model = FakeArtModel()
    model.set(available: available, failing: failing)
    try await withHouseholdAndImages(model: model) { _, images throws in
      let image = ItemImageModel(ItemImage())
      image.chooseArt(for: "Acme Fizz", from: images)
      let chooser = try #require(image.chooser)
      await chooser.suggest()
      #expect(chooser.suggestions.isEmpty)
      #expect(chooser.categories == images.catalog.categories)
      #expect(image.failure == nil)
    }
  }

  // What the name ends in comes first, then the drawings that share the most words with it.
  @Test func theChooserSuggestsByNameAloneWhileTheModelIsLimited() async throws {
    let model = FakeArtModel()
    model.limit(.max)
    try await withHouseholdAndImages(model: model) { _, images throws in
      let image = ItemImageModel(ItemImage())
      image.chooseArt(for: "Vanilla oat milk", from: images)
      let chooser = try #require(image.chooser)
      await chooser.suggest()
      #expect(chooser.suggestions.first?.key == "oat-milk")
      #expect(chooser.suggestions.count > 1)
      #expect(model.asked == ["Vanilla oat milk"])
      #expect(image.failure == nil)
    }
  }

  // Done accepts the centered square as it is, which of a picture in thirds is its middle one.
  @Test func aPictureOpensCroppedToItsCenter() async throws {
    try await withHouseholdAndImages { household, images throws in
      let id = try household.added("Milk")
      let details = ItemDetailsModel(household: household, itemID: id)
      let library = try await file(picture(900, 300))
      await details.image.open { library }
      let crop = try #require(details.image.crop)
      #expect(!details.image.hasPhoto)
      await crop.finish()
      #expect(details.image.crop == nil)
      #expect(details.image.hasPhoto)
      guard case .new(let preview) = details.image.shown else {
        Issue.record("The form doesn't show the new photo")
        return
      }
      #expect(preview.width == preview.height)
      #expect(try color(preview, atX: 0.05) == "green")
      #expect(try color(preview, atX: 0.95) == "green")
      #expect(try household.contents().onList.first?.image.photo == nil)

      details.save()
      let address = try #require(try household.contents().onList.first?.image.photo)
      let shown = try #require(await images.loadPreview(of: address, side: 40))
      #expect(shown.width == 40)
      #expect(try color(shown, atX: 0.5) == "green")
      #expect(images.preview(of: address, side: 40) === shown)
    }
  }

  @Test func panningAndZoomingChangeTheSquare() async throws {
    let image = ItemImageModel(ItemImage())
    let library = try await file(picture(900, 300))
    await image.open { library }
    let crop = try #require(image.crop)
    // One gesture, whose updates each replace the last.
    crop.follow(zoom: 1.5, right: 0.2, down: 0)
    crop.follow(zoom: 2, right: 5, down: 0)
    crop.settle()
    #expect(crop.crop.rect == CGRect(x: 0, y: 75, width: 150, height: 150))
    // The next starts where it ended.
    crop.follow(zoom: 1, right: -1, down: 0)
    #expect(crop.crop.rect.minX == 150)
    crop.settle()
    crop.zoom(by: 0.5)
    #expect(crop.crop.side == 300)
    crop.follow(zoom: 1, right: -5, down: 0)
    crop.settle()
    await crop.finish()
    guard case .new(let preview) = image.shown else {
      Issue.record("The form doesn't show the new photo")
      return
    }
    #expect(try color(preview, atX: 0.5) == "blue")
  }

  @Test func removingAPhotoShowsTheClipArtAgain() async throws {
    let photo = try await preparedPhoto()
    try await withHouseholdAndImages { household, _ throws in
      let id = try household.added("Milk")
      _ = try household.editItem(id, image: ImageEdit(art: "milk", photo: .set(photo)))
      let details = ItemDetailsModel(household: household, itemID: id)
      #expect(details.image.shown == .saved(ItemImage(art: "milk", photo: photo.address)))
      details.image.removePhoto()
      #expect(details.image.shown == .saved(ItemImage(art: "milk")))
      #expect(!details.image.hasPhoto)
      details.save()
      #expect(try household.contents().onList.first?.image == ItemImage(art: "milk"))
    }
  }

  // Saving leaves alone what the person didn't change, so another phone's edit stays.
  @Test func savingKeepsAnImageAnotherPhoneChanged() async throws {
    let photo = try await preparedPhoto()
    try await withHouseholdAndImages { household, _ throws in
      let id = try household.added("Milk")
      let details = ItemDetailsModel(household: household, itemID: id)
      _ = try household.editItem(id, image: ImageEdit(art: "oat-milk", photo: .set(photo)))
      details.note = "2%"
      details.save()
      let image = ItemImage(art: "oat-milk", photo: photo.address)
      #expect(try household.contents().onList.first?.image == image)
      #expect(try household.contents().onList.first?.note == "2%")
    }
  }

  @Test(arguments: [Data("not a picture".utf8), nil])
  func saysWhenAPictureCannotBeOpened(file: Data?) async {
    let image = ItemImageModel(ItemImage())
    await image.open { file }
    #expect(image.failure == "That photo couldn't be opened. Try another.")
    #expect(image.crop == nil)
    #expect(!image.opening)
  }

  // The form for adding an item shows a remembered item's image as its name is typed, and adds a
  // new one with what the person chose.
  @Test func addingAnItemTakesItsImage() async throws {
    let photo = try await preparedPhoto()
    try await withHouseholdAndImages { household, images throws in
      let milk = try household.added("Milk")
      _ = try household.editItem(milk, image: ImageEdit(art: "oat-milk", photo: .set(photo)))
      let list = ListModel(household: household)
      list.start()
      list.draft = "Mil"
      list.openDetails()
      let form = try #require(list.details)
      #expect(form.image.shown == .saved(ItemImage()))
      form.name = "Milk"
      let kept = ItemImage(art: "oat-milk", photo: photo.address)
      #expect(form.image.shown == .saved(kept))
      form.name = "Acme Fizz"
      form.image.chooseArt(for: form.name, from: images)
      form.image.chooser?.choose(images.catalog.drawing("soda"))
      let library = try await file(picture(300, 300))
      await form.image.open { library }
      await form.image.crop?.finish()
      form.add()
      let added = try #require(try household.contents().onList.first { $0.name == "Acme Fizz" })
      #expect(added.image.art == "soda")
      #expect(added.image.photo != nil)
      #expect(try household.contents().onList.first { $0.name == "Milk" }?.image == kept)
    }
  }

  private func withHouseholdAndImages(
    model: FakeArtModel = FakeArtModel(),
    _ body: @MainActor (Household, ItemImages) async throws -> Void
  ) async throws {
    try await withAsyncTemporaryDirectory { directory in
      let household = try Household(
        database: AppDatabase(directory: directory),
        time: FakeTime().source
      )
      try household.choose(.owner)
      try await body(household, try itemImages(household, model: model))
    }
  }
}

struct ItemImageEditTests {
  // Adding a forgotten item starts it fresh, but for its art, which still suits its name.
  @Test func addingAForgottenItemKeepsItsArtAndDropsItsPhoto() async throws {
    let photo = try await preparedPhoto()
    try withHousehold { household, _ in
      let id = try household.added("Milk")
      _ = try household.editItem(id, image: ImageEdit(art: "oat-milk", photo: .set(photo)))
      try household.forgetItem(id)
      try household.add("Milk")
      #expect(try household.contents().onList.map(\.image) == [ItemImage(art: "oat-milk")])
    }
  }

  @Test func aRenameCarriesThePhotoAndArtAPersonChose() async throws {
    let photo = try await preparedPhoto()
    try withHousehold { household, _ in
      let id = try household.added("Milk")
      _ = try household.editItem(id, image: ImageEdit(art: "milk", photo: .set(photo)))
      _ = try household.editItem(id, name: "The usual")
      let image = ItemImage(art: "milk", photo: photo.address)
      #expect(try household.contents().onList.map(\.image) == [image])
    }
  }

  // A guess suited the old name, so the new one gets its own, or keeps the one it had.
  @Test func aRenameLeavesAGuessBehind() throws {
    try withHousehold { household, _ in
      let typo = try household.added("Aples")
      try household.guessArt("grocery-bag", for: typo)
      _ = try household.editItem(typo, name: "Apples")
      #expect(try household.contents().onList.map(\.image) == [ItemImage()])
      let revision = try clipArt().revision
      let waiting = try household.store.read { db in try Household.itemsToGuess(db, from: revision)
      }
      #expect(waiting.map(\.name) == ["Apples"])

      let apples = RecordID.item(name: "Apples")
      try household.guessArt("apples", for: apples)
      let milk = try household.added("Milk")
      try household.guessArt("milk", for: milk)
      _ = try household.editItem(milk, name: "apples", merging: true)
      #expect(try household.contents().onList.map(\.image) == [ItemImage(art: "apples")])
    }
  }

  // Choosing a drawing while renaming the item gives it to the new name.
  @Test func aRenameTakesTheImageChosenWithIt() async throws {
    let photo = try await preparedPhoto()
    try withHousehold { household, _ in
      let id = try household.added("Milk")
      _ = try household.editItem(
        id,
        name: "Oat milk",
        image: ImageEdit(art: "oat-milk", photo: .set(photo))
      )
      let image = ItemImage(art: "oat-milk", photo: photo.address)
      #expect(try household.contents().onList.map(\.image) == [image])
    }
  }

  @Test func addingAnItemAlreadyOnTheListChangesItsImage() throws {
    try withHousehold { household, _ in
      try household.add("Milk")
      let outcome = try household.add("milk", image: ImageEdit(art: "oat-milk"))
      #expect(outcome == .alreadyOnList(name: "Milk"))
      #expect(try household.contents().onList.map(\.image) == [ItemImage(art: "oat-milk")])
    }
  }
}
