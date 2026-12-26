import AppSync
import AppSyncHarness
import AppSyncPhone
import AppSyncServer
import ClipArt
import Foundation
import GRDB

@testable import GroceriesKit

// The clip art of three builds. Only the newest draws oat milk, which the others take for milk.
enum DrawingSet {
  // From before sets had revisions, when a guess had the zero clock.
  case unnumbered
  case older
  case newer

  func catalog() throws -> ClipArtCatalog {
    let (revision, milk, others) =
      switch self {
      case .unnumbered: (0, #""oat milk""#, "")
      case .older: (1, #""oat milk""#, "")
      case .newer: (2, "", #"{"key": "oat-milk", "name": "Oat milk", \#(Self.rest)},"#)
      }
    let json = #"""
      {
        "revision": \#(revision), "fallback": "grocery-bag",
        "categories": [{"key": "all", "name": "All"}],
        "items": [
          {"key": "milk", "name": "Milk", "category": "all", "expires": true, "synonyms": [\#(milk)]},
          \#(others)
          {"key": "grocery-bag", "name": "Grocery bag", \#(Self.rest)}
        ]
      }
      """#
    let file = URL.temporaryDirectory.appending(path: "HarnessClipArt-\(UUID().uuidString).json")
    try Data(json.utf8).write(to: file)
    let catalog = Result { try ClipArtCatalog(contentsOf: file) }
    try FileManager.default.removeItem(at: file)
    return try catalog.get()
  }

  private static let rest = #""category": "all", "expires": false, "synonyms": []"#
}

extension TestPhone {
  // Opens a build with this set, and leaves it once it has guessed for every item. The set must list
  // them all, since the build has no model.
  @MainActor
  func guess(from set: DrawingSet) async throws {
    let catalog = try set.catalog()
    let guesser = ArtGuesser(
      household: household,
      picker: ArtPicker(catalog: catalog, model: NoArtModel())
    )
    guesser.setActive(true)
    let items = ValueObservation.tracking { db in
      try Household.itemsToGuess(db, from: catalog.revision)
    }
    for try await left in items.values(in: store.writer) where left.isEmpty { break }
    guesser.setActive(false)
  }
}

private struct NoArtModel: ArtModel {
  let isAvailable = false

  func product(named name: String) -> String? { nil }

  func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) -> ClipArtCatalog.Drawing? { nil }
}
