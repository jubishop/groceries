import AppSync
import AppSyncPhone
import ClipArt
import CoreGraphics
import Foundation
import FoundationModels
import GroceriesSync
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import GroceriesKit

// The catalog the app ships.
func clipArt() throws -> ClipArtCatalog {
  let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..")
  let catalog = root.standardized.appending(path: "Packages/ClipArt/catalog.json")
  return try ClipArtCatalog(contentsOf: catalog)
}

extension Household {
  // Guesses an item's art as the app does when its own set gives the drawing with this key.
  func guessArt(_ key: String, for id: UUID) throws {
    let catalog = try clipArt()
    try guessArt(catalog.drawing(key), from: catalog, for: id)
  }
}

// The set of a build at this revision: the grocery bag, and drawings by key, each with its names.
func clipArt(revision: Int, _ drawings: [String: [String]]) throws -> ClipArtCatalog {
  let items = drawings.merging(["grocery-bag": ["Grocery bag"]]) { drawing, _ in drawing }
    .map { key, names in
      [
        "key": .string(key), "name": .string(names[0]), "category": .string("all"),
        "expires": .bool(false), "synonyms": .array(names.dropFirst().map(JSONValue.string)),
      ] as [String: JSONValue]
    }
  let set: [String: JSONValue] = [
    "revision": .integer(revision), "fallback": .string("grocery-bag"),
    "categories": .array([.object(["key": .string("all"), "name": .string("All")])]),
    "items": .array(items.map(JSONValue.object)),
  ]
  let file = URL.temporaryDirectory.appending(path: "GroceriesClipArt-\(UUID().uuidString).json")
  try JSONEncoder().encode(set).write(to: file)
  let catalog = Result { try ClipArtCatalog(contentsOf: file) }
  try FileManager.default.removeItem(at: file)
  return try catalog.get()
}

// A model that knows only the products and choices the test gives it, and records what it is asked.
final class FakeArtModel: ArtModel {
  struct Failure: Error {}

  private struct State {
    var available: Bool
    var failing = false
    // How many more questions it refuses as too many, and when it says to ask again.
    var limits = 0
    var reset: Date?
    var asked: [String] = []
  }

  private let products: [String: String]
  // The key of the drawing it chooses for each name.
  private let choices: [String: String]
  private let state: Mutex<State>

  init(products: [String: String] = [:], choices: [String: String] = [:], available: Bool = true) {
    self.products = products
    self.choices = choices
    state = Mutex(State(available: available))
  }

  // The names it was asked about, a question each.
  var asked: [String] { state.withLock { $0.asked } }

  var isAvailable: Bool { state.withLock { $0.available } }

  func set(available: Bool = true, failing: Bool = false) {
    state.withLock { state in
      state.available = available
      state.failing = failing
    }
  }

  // Refuses the next `count` questions as too many, saying when to ask again if `reset` does.
  func limit(_ count: Int, until reset: Date? = nil) {
    state.withLock { state in
      state.limits = count
      state.reset = reset
    }
  }

  func product(named name: String) async throws -> String? {
    try ask(name)
    return products[name]
  }

  func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) async throws -> ClipArtCatalog.Drawing? {
    try ask(name)
    return candidates.first { $0.key == choices[name] }
  }

  private func ask(_ name: String) throws {
    try state.withLock { state in
      state.asked.append(name)
      if state.failing { throw Failure() }
      guard state.limits > 0 else { return }
      state.limits -= 1
      throw LanguageModelError.rateLimited(
        .init(resetDate: state.reset, debugDescription: "Sample")
      )
    }
  }
}

@MainActor
func itemImages(_ household: Household, model: FakeArtModel = FakeArtModel()) throws -> ItemImages {
  ItemImages(household: household, picker: ArtPicker(catalog: try clipArt(), model: model))
}

// A picture `width` by `height` whose left, middle, and right thirds are red, green, and blue, or
// noise, which compresses badly. Made off the main actor, as `file` is, since every other test there
// waits meanwhile, with its time limit running.
@concurrent
func picture(_ width: Int, _ height: Int, noise: Bool = false) async throws -> CGImage {
  var pixels = Data(capacity: width * height * 4)
  if noise {
    var random = SplitMix64(seed: 7)
    let pairs = (0..<(width * height + 1) / 2).map { _ in random.next() }
    pairs.withUnsafeBytes { unsafe pixels.append(contentsOf: $0.prefix(width * height * 4)) }
  } else {
    let row = (0..<width)
      .flatMap { column -> [UInt8] in
        let third = min(column * 3 / width, 2)
        return [0, 1, 2].map { $0 == third ? 230 : 20 } + [255]
      }
    for _ in 0..<height { pixels.append(contentsOf: row) }
  }
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let provider = try #require(CGDataProvider(data: pixels as CFData))
  let image = unsafe CGImage(
    width: width,
    height: height,
    bitsPerComponent: 8,
    bitsPerPixel: 32,
    bytesPerRow: width * 4,
    space: space,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
    provider: provider,
    decode: nil,
    shouldInterpolate: false,
    intent: .defaultIntent
  )
  return try #require(image)
}

// The picture as a file from the photo library, a JPEG photo unless it is a PNG screenshot, with
// where it was taken and how the camera was held, as an EXIF orientation.
@concurrent
func file(
  _ image: CGImage,
  as type: UTType = .jpeg,
  orientation: CGImagePropertyOrientation = .up
) async throws -> Data {
  let data = NSMutableData()
  let destination = try #require(
    CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
  )
  let properties: [CFString: Any] = [
    kCGImagePropertyOrientation: orientation.rawValue,
    kCGImagePropertyGPSDictionary: [
      kCGImagePropertyGPSLatitude: 37.77, kCGImagePropertyGPSLatitudeRef: "N",
    ],
  ]
  CGImageDestinationAddImage(destination, image, properties as CFDictionary)
  try #require(CGImageDestinationFinalize(destination))
  return data as Data
}

func properties(of jpeg: Data) throws -> [CFString: Any] {
  let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
  return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
}

// The color of the image at a share of its width and height from its top left: "red", "green", or
// "blue", whichever is strongest.
func color(_ image: CGImage, atX x: Double, y: Double = 0.5) throws -> String {
  let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
  let context = try #require(
    unsafe CGContext(
      data: nil,
      width: image.width,
      height: image.height,
      bitsPerComponent: 8,
      bytesPerRow: image.width * 4,
      space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )
  )
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  let drawn = try #require(context.makeImage()?.dataProvider?.data) as Data
  let column = min(Int(x * Double(image.width)), image.width - 1)
  let row = min(Int(y * Double(image.height)), image.height - 1)
  let start = (row * image.width + column) * 4
  let channels = Array(drawn[start..<start + 3])
  let strongest = try #require(channels.indices.max { channels[$0] < channels[$1] })
  return ["red", "green", "blue"][strongest]
}

// A small photo ready to upload, different for each seed.
func preparedPhoto(_ seed: Int = 0) async throws -> PreparedPhoto {
  let image = try await picture(60 + seed * 3, 60 + seed * 3)
  return try await PhotoPreparation.photo(
    from: image,
    cropped: SquareCrop(width: image.width, height: image.height)
  )
}
