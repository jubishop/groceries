import Foundation

// The language model that tells drawings apart for an item, which answers only from what it knows of
// products. Apps use Apple's on-device model, OnDeviceArtModel; tests use their own.
public protocol ArtModel: Sendable {
  // Whether the model can answer on this phone now.
  var isAvailable: Bool { get }

  // This model, asking about names as the app's sets call for, such as a shopping list's.
  func fitting(_ catalog: ClipArtCatalog) -> Self

  // What product an item is, in a few plain words, such as "diapers" for a brand of them, or nil when
  // the model won't say.
  func product(named name: String) async throws -> String?

  // Whether the item is a kind of `term`, which its name begins or ends with, or its product does,
  // and which is a name or synonym of `drawing`: honey nut cereal is a kind of cereal, but measuring
  // cups aren't plastic cups.
  func isKind(
    _ name: String,
    of term: String,
    shownBy drawing: ClipArtCatalog.Drawing
  ) async throws -> Bool

  // The drawing among `candidates` that shows the item or its kind of product, or nil when none does
  // or the model won't say.
  func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) async throws -> ClipArtCatalog.Drawing?
}

extension ArtModel {
  // An app's own model for tests can answer the same whatever the sets.
  public func fitting(_ catalog: ClipArtCatalog) -> Self { self }

  // Trusts the name's ending and nothing else, as an app's own model for tests can.
  public func isKind(
    _ name: String,
    of term: String,
    shownBy drawing: ClipArtCatalog.Drawing
  ) async throws -> Bool { ClipArtCatalog.ends(name, in: term) }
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
// words, which the catalog usually lists as they are. Otherwise the item's own last words mostly say
// what it is, after its flavor or variety, and the model only confirms it. A flavor can come last too,
// as in "popsicles cherry", so the model first says whether the item is what comes before it. Failing
// all that, the model chooses among the few drawings whose names and synonyms come closest.
public struct ArtPicker: Sendable {
  static let candidateLimit = 10
  static let closestLimit = 6

  public let catalog: ClipArtCatalog
  private let model: any ArtModel

  public init(catalog: ClipArtCatalog, model: any ArtModel) {
    self.catalog = catalog
    self.model = model.fitting(catalog)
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
    for (drawing, term) in kinds(name, product: product)
    where try await model.isKind(name, of: term, shownBy: drawing) {
      return picks(drawing, closestTo: texts)
    }
    let candidates = catalog.closest(to: texts, limit: Self.candidateLimit)
    guard !candidates.isEmpty else { return ArtPicks(match: nil, closest: []) }
    let choice = try await model.choice(for: name, product: product, among: candidates)
    return picks(choice, closestTo: texts)
  }

  // What the item may be a kind of, in the order to ask, when its name ends in something listed. The
  // ending goes last, since the model often takes a flavor there for the item. Flavors are mostly
  // produce, so produce that begins a name is one, as in coconut yogurt. After a brand, as in "Acme
  // lime", only the product, such as lime soda, tells what a name that ends in produce is.
  private func kinds(_ name: String, product: String?) -> [ClipArtCatalog.Listed] {
    guard let ending = catalog.ending(name) else { return [] }
    var kinds: [ClipArtCatalog.Listed] = []
    if let beginning = catalog.beginning(name), !catalog.isProduce(beginning.drawing) {
      kinds.append(beginning)
    }
    if catalog.isProduce(ending.drawing), let product = product.flatMap(catalog.ending) {
      kinds.append(product)
    }
    return kinds.filter { $0.drawing != ending.drawing } + [ending]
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
