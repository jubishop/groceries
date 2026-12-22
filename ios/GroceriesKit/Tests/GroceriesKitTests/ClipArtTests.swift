import Foundation
import GroceriesSync
import Testing

@testable import GroceriesKit

struct ClipArtTests {
  @Test func readsTheCatalogTheAppShips() throws {
    let catalog = try clipArt()
    #expect(catalog.fallback.key == "grocery-bag")
    #expect(catalog.categories.first?.name == "Produce")
    #expect(catalog.categories.allSatisfy { !$0.drawings.isEmpty })
    for drawing in catalog.categories.flatMap(\.drawings) {
      #expect(catalog.drawing(drawing.key) == drawing)
      #expect(drawing.key.count <= SyncLimits.art)
    }
  }

  // An item has no art until one is picked, and a newer build may name a drawing this one lacks.
  @Test(arguments: ["", "a-drawing-only-a-newer-build-has"])
  func unknownArtShowsTheGroceryBag(key: String) throws {
    let catalog = try clipArt()
    #expect(catalog.drawing(key) == catalog.fallback)
  }

  @Test(arguments: [
    ("apple", "apples"), ("Honeycrisp", "apples"), ("jalapeno", "jalapenos"),
    ("tomat cher", "cherry-tomatoes"), ("scallion", "green-onions"),
  ])
  func searchFindsDrawingsByNameAndSynonym(query: String, key: String) throws {
    let found = try clipArt().search(query).flatMap(\.drawings).map(\.key)
    #expect(found.contains(key))
    #expect(found.count < 40)
  }

  @Test func searchFindsAWholeCategory() throws {
    let catalog = try clipArt()
    let dairy = try #require(catalog.categories.first { $0.name == "Dairy and eggs" })
    #expect(catalog.search("dairy").first { $0.key == dairy.key } == dairy)
  }

  @Test func anEmptySearchShowsEverythingAndAnUnknownOneNothing() throws {
    let catalog = try clipArt()
    #expect(catalog.search("  ") == catalog.categories)
    #expect(catalog.search("screwdriver").isEmpty)
  }

  @Test(arguments: [
    ("milk", "milk"), (" MILK ", "milk"), ("Apple", "apples"), ("jalapeno", "jalapenos"),
    ("Lightbulb", "light-bulbs"), ("cherry tomato", "cherry-tomatoes"), ("gala", "apples"),
  ])
  func namesMatchWhateverTheirCaseAccentsSpacingAndPlurals(text: String, key: String) throws {
    #expect(try clipArt().named(text)?.key == key)
  }

  @Test(arguments: ["", "...", "screwdriver", "milk crate", "grocery bag"])
  func namesNoDrawingShowsMatchNothing(text: String) throws {
    #expect(try clipArt().named(text) == nil)
  }

  @Test func closestRanksByTheWordsShared() throws {
    let closest = try clipArt().closest(to: ["organic oat milk"], limit: 3).map(\.key)
    #expect(closest.count == 3)
    #expect(closest.first == "oat-milk")
    #expect(try clipArt().closest(to: ["screwdriver"], limit: 3).isEmpty)
  }

  @Test func refusesACatalogWithoutItsFallback() {
    let json = #"{"fallback": "bag", "categories": [], "items": []}"#
    #expect(throws: ClipArtCatalog.Failure.missingFallback("bag")) {
      try ClipArtCatalog(json: Data(json.utf8))
    }
  }
}
