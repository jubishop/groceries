import ClipArt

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
