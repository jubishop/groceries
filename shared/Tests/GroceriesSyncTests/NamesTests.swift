import GroceriesSync
import Testing

// Swift compares strings by canonical equivalence, so these compare scalars: derived IDs hash the
// exact UTF-8.
struct NamesTests {
  @Test(
    arguments: [
      ("  Milk\n", "milk"),
      ("\t\u{00A0}Milk\u{3000}\u{2029}", "milk"),
      ("Whole  Milk", "whole  milk"),
      ("Cafe\u{301}", "caf\u{E9}"),
      ("CAF\u{C9}", "caf\u{E9}"),
      ("\u{212B}", "\u{E5}"),
      ("\u{1100}\u{1161}", "\u{AC00}"),
      ("I", "i"),
      ("\u{130}", "i\u{307}"),
      ("\u{1E9E}", "\u{DF}"),
      ("STRASSE", "strasse"),
      ("\u{3A3}\u{391}\u{3A3}", "\u{3C3}\u{3B1}\u{3C3}"),
      (" \n ", ""),
    ]
  )
  func normalizesAnItemName(_ name: String, _ normalized: String) {
    #expect(Array(Names.normalized(name).unicodeScalars) == Array(normalized.unicodeScalars))
  }

  @Test func trimsOnlyTheEnds() {
    #expect(Names.trimmed("\n Oat  Milk \u{2003}") == "Oat  Milk")
    #expect(Names.trimmed("\u{2028}\u{85}") == "")
  }
}
