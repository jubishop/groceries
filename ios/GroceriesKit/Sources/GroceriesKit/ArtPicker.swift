import Foundation

// The language model that tells drawings apart for an item, which answers only from what it knows of
// products. The app uses Apple's on-device model; tests and UI tests use their own.
public protocol ArtModel: Sendable {
  // Whether the model can answer on this phone now.
  var isAvailable: Bool { get }

  // What product an item is, in a few plain words, such as "diapers" for a brand of them, or nil when
  // the model won't say.
  func product(named name: String) async throws -> String?

  // The drawing among `candidates` that shows the item or its kind of product, or nil when none does
  // or the model won't say.
  func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) async throws -> ClipArtCatalog.Drawing?
}

// What the model picked for an item.
public struct ArtPicks: Equatable, Sendable {
  // The drawing that shows the item, or nil when no drawing is a confident match.
  public let match: ClipArtCatalog.Drawing?
  // The few closest drawings, best first, for a person to choose from.
  public let closest: [ClipArtCatalog.Drawing]
}

// Picks the drawing that best shows an item from its name. The whole catalog with its synonyms is
// more than the on-device model can weigh at once, so the model first names the product in plain
// words, which the catalog usually lists as they are. Otherwise the model chooses among the few
// drawings whose names and synonyms come closest.
public struct ArtPicker: Sendable {
  static let candidateLimit = 10
  static let closestLimit = 6

  let catalog: ClipArtCatalog
  private let model: any ArtModel

  public init(catalog: ClipArtCatalog, model: any ArtModel) {
    self.catalog = catalog
    self.model = model
  }

  // Whether the model can pick on this phone now. Without Apple Intelligence it never can.
  public var isAvailable: Bool { model.isAvailable }

  public func picks(for name: String) async throws -> ArtPicks {
    // A name the catalog lists leaves the model nothing to tell apart.
    if let listed = catalog.named(name) { return picks(listed, closestTo: [name]) }
    let product = try await model.product(named: name)
    if let product, let listed = catalog.named(product) {
      return picks(listed, closestTo: [name, product])
    }
    var texts = [name]
    if let product { texts.append(product) }
    let candidates = catalog.closest(to: texts, limit: Self.candidateLimit)
    guard !candidates.isEmpty else { return ArtPicks(match: nil, closest: []) }
    let choice = try await model.choice(for: name, product: product, among: candidates)
    return picks(choice, closestTo: texts)
  }

  private func picks(
    _ match: ClipArtCatalog.Drawing?,
    closestTo texts: [String]
  ) -> ArtPicks {
    var closest = catalog.closest(to: texts, limit: Self.closestLimit)
    if let match {
      closest.removeAll { $0 == match }
      closest.insert(match, at: 0)
    }
    return ArtPicks(match: match, closest: Array(closest.prefix(Self.closestLimit)))
  }
}

// A made-up model for UI tests of Groceries Dev, which need no Apple Intelligence: it knows one
// brand, and finds no drawing for anything the catalog doesn't list.
struct SampleArtModel: ArtModel {
  static let brand = "Sample Cola"

  var isAvailable: Bool { true }

  func product(named name: String) async throws -> String? { name == Self.brand ? "soda" : nil }

  func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) async throws -> ClipArtCatalog.Drawing? { nil }
}
