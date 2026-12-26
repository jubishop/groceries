import AppSync
import ClipArt
import CoreGraphics
import Foundation
import FoundationModels
import GroceriesSync
import Observation

// An item's image as its form edits it: the photo or drawing it shows, a drawing the person
// chooses, and a photo they take or pick, crop, and can remove. The form saves only what they
// changed.
@MainActor
@Observable
public final class ItemImageModel {
  public enum Shown: Equatable {
    case saved(ItemImage)
    // A photo cropped here and not saved yet.
    case new(CGImage)
  }

  // Where a new photo comes from.
  public enum Source: Equatable, Sendable {
    case camera
    case library
  }

  // The largest preview the form shows of a new photo, in pixels.
  static let previewSide = 600

  // The camera or library, while its screen is open.
  public var source: Source?
  // The crop screen, while it is open.
  public private(set) var crop: PhotoCropModel?
  // The Clip Art screen, while it is open.
  public var chooser: ArtChooserModel?
  // Whether a picture from the camera or library is still being read.
  public private(set) var opening = false
  public var failure: String?
  // What the item has, which the edit leaves alone unless the person changes it.
  private var kept: ItemImage
  private var art: String?
  private var photo: PhotoChange?
  public let screens: ScreenTrail?

  private enum PhotoChange {
    case set(PreparedPhoto, preview: CGImage)
    case removed
  }

  init(_ kept: ItemImage, screens: ScreenTrail? = nil) {
    self.kept = kept
    self.screens = screens
  }

  public var shown: Shown {
    let art = art ?? kept.art
    return switch photo {
    case .set(_, let preview): .new(preview)
    case .removed: .saved(ItemImage(art: art))
    case nil: .saved(ItemImage(art: art, photo: kept.photo))
    }
  }

  public var hasPhoto: Bool {
    switch shown {
    case .new: true
    case .saved(let image): image.photo != nil
    }
  }

  // What the person changed. A drawing they chose counts even when the item already shows it, which
  // makes a guess their own.
  var edit: ImageEdit {
    let photoEdit: ImageEdit.Photo? =
      switch photo {
      case .set(let photo, _): .set(photo)
      // An item with no photo on this phone has none to remove.
      case .removed: kept.photo == nil ? nil : .remove
      case nil: nil
      }
    return ImageEdit(art: art, photo: photoEdit)
  }

  // Follows what the item has, as it changes or the name in the form for adding an item does.
  func follow(_ kept: ItemImage) {
    self.kept = kept
  }

  // Opens the Clip Art screen, which suggests drawings for the item's name.
  public func chooseArt(for name: String, from images: ItemImages) {
    chooser = ArtChooserModel(
      name: name,
      chosen: art ?? kept.art,
      picker: images.picker
    ) { [weak self] drawing in
      self?.art = drawing.key
      self?.chooser = nil
    }
  }

  // Opens the crop screen on a picture from the camera or library, once `load` reads it, which can
  // take a moment for one kept in iCloud.
  public func open(_ load: @Sendable () async throws -> Data?) async {
    guard !opening else { return }
    opening = true
    defer { opening = false }
    do {
      guard let picture = try await load() else { throw PhotoPreparation.Failure.unreadable }
      let image = try await PhotoPreparation.open(picture)
      crop = PhotoCropModel(image: image, screens: screens) { [weak self] photo, preview in
        self?.photo = .set(photo, preview: preview)
        self?.cancelPhoto()
      }
    } catch {
      source = nil
      screens?.record(error)
      failure = "That photo couldn't be opened. Try another."
    }
  }

  // Closes the camera, library, or crop screen, which leaves the image as it was.
  public func cancelPhoto() {
    source = nil
    crop = nil
  }

  public func removePhoto() {
    photo = .removed
  }
}

// The crop screen: a picture that the person pans and zooms behind a square, opened centered, so Done
// accepts it as it is.
@MainActor
@Observable
public final class PhotoCropModel: Identifiable {
  public let image: CGImage
  // The crop before the gesture under way.
  private var settled: SquareCrop
  // The crop as the gesture under way has it.
  public private(set) var crop: SquareCrop
  public private(set) var isFinishing = false
  public var failure: String?
  private let screens: ScreenTrail?
  private let onDone: @MainActor (PreparedPhoto, CGImage) -> Void

  init(
    image: CGImage,
    screens: ScreenTrail? = nil,
    onDone: @escaping @MainActor (PreparedPhoto, CGImage) -> Void
  ) {
    self.image = image
    self.screens = screens
    self.onDone = onDone
    let whole = SquareCrop(width: image.width, height: image.height)
    settled = whole
    crop = whole
  }

  // Follows a gesture: its zoom so far, and how far it has dragged the picture right and down, as
  // shares of the square's side.
  public func follow(zoom: Double, right: Double, down: Double) {
    crop = settled.zoomed(by: zoom).dragged(right: right, down: down)
  }

  // Keeps the crop where the gesture left it.
  public func settle() {
    settled = crop
  }

  // Zooms in by `factor`, or out when it is under 1, without a gesture, as VoiceOver does.
  public func zoom(by factor: Double) {
    crop = settled.zoomed(by: factor)
    settle()
  }

  // Makes the square the item's photo.
  public func finish() async {
    guard !isFinishing else { return }
    isFinishing = true
    defer { isFinishing = false }
    do {
      let photo = try await PhotoPreparation.photo(from: image, cropped: crop)
      guard
        let preview = await PhotoPreparation.preview(
          of: photo.jpeg,
          side: ItemImageModel.previewSide
        )
      else { throw PhotoPreparation.Failure.unreadable }
      onDone(photo, preview)
    } catch {
      screens?.record(error)
      failure = "That photo couldn't be cropped. Try another."
    }
  }
}

// The Clip Art screen: the top few picks for the item, then the whole set by category, which
// a search narrows by name, synonym, and category. Each opening is its own screen, so it is equal
// only to itself.
@MainActor
@Observable
public final class ArtChooserModel: Identifiable, Hashable {
  public var query = ""
  // The drawings suggested for the item, best first, once there are any.
  public private(set) var suggestions: [ClipArtCatalog.Drawing] = []
  // The key of the item's drawing now.
  public let chosen: String
  private let name: String
  private let picker: ArtPicker
  private let onChoose: @MainActor (ClipArtCatalog.Drawing) -> Void

  init(
    name: String,
    chosen: String,
    picker: ArtPicker,
    onChoose: @escaping @MainActor (ClipArtCatalog.Drawing) -> Void
  ) {
    self.name = SyncText.trimmed(name)
    self.chosen = chosen
    self.picker = picker
    self.onChoose = onChoose
  }

  // The drawings the search finds, by category.
  public var categories: [ClipArtCatalog.Category] { picker.catalog.search(query) }

  // Asks the model for its picks, or goes by the name alone once the model has had too many requests.
  // Without the model, as on a phone without Apple Intelligence, or when it fails, the whole set
  // still shows.
  public func suggest() async {
    guard suggestions.isEmpty, !name.isEmpty, picker.isAvailable else { return }
    do {
      suggestions = try await closest()
    } catch {
      suggestions = []
    }
  }

  private func closest() async throws -> [ClipArtCatalog.Drawing] {
    do {
      return try await picker.picks(for: name).closest
    } catch LanguageModelError.rateLimited {
      let words = ArtPicker(catalog: picker.catalog, model: SilentArtModel())
      return try await words.picks(for: name).closest
    }
  }

  public func choose(_ drawing: ClipArtCatalog.Drawing) {
    onChoose(drawing)
  }

  nonisolated public static func == (lhs: ArtChooserModel, rhs: ArtChooserModel) -> Bool {
    lhs === rhs
  }

  nonisolated public func hash(into hasher: inout Hasher) {
    hasher.combine(ObjectIdentifier(self))
  }
}

// Knows no product, agrees that an item is what its name ends in, and chooses no other drawing, which
// leaves the matching to the words alone.
private struct SilentArtModel: ArtModel {
  var isAvailable: Bool { true }

  func product(named name: String) async throws -> String? { nil }

  func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) async throws -> ClipArtCatalog.Drawing? { nil }
}
