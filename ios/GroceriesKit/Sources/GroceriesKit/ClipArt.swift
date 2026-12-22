import Foundation

// The app's own clip art, as catalog.json describes it: every drawing, grouped by category in the
// order the catalog lists them, and the drawing that shows when nothing else fits.
public struct ClipArtCatalog: Equatable, Sendable {
  public struct Drawing: Identifiable, Hashable, Sendable {
    // What an item's `art` holds.
    public let key: String
    public let name: String
    // Search terms beyond the name.
    public let synonyms: [String]

    public var id: String { key }
  }

  public struct Category: Identifiable, Hashable, Sendable {
    public let key: String
    public let name: String
    public let drawings: [Drawing]

    public var id: String { key }
  }

  public enum Failure: Error, Equatable {
    case unknownCategory(String)
    case missingFallback(String)
  }

  public let categories: [Category]
  // The grocery bag, for an item whose art is unset or is a drawing this build lacks.
  public let fallback: Drawing
  private let drawings: [String: Drawing]
  // Each drawing but the fallback, with the words of its name and of each synonym.
  private let terms: [Terms]
  // Those drawings by each name and synonym, its words run together. A name outranks a synonym, and
  // otherwise the first in the catalog wins.
  private let listed: [String: Drawing]

  public init(contentsOf url: URL) throws {
    try self.init(json: Data(contentsOf: url))
  }

  init(json: Data) throws {
    let file = try JSONDecoder().decode(File.self, from: json)
    var grouped: [String: [Drawing]] = [:]
    var drawings: [String: Drawing] = [:]
    for item in file.items {
      let drawing = Drawing(key: item.key, name: item.name, synonyms: item.synonyms)
      grouped[item.category, default: []].append(drawing)
      drawings[item.key] = drawing
    }
    categories = file.categories.map { category in
      Category(
        key: category.key,
        name: category.name,
        drawings: grouped.removeValue(forKey: category.key) ?? []
      )
    }
    if let unknown = grouped.keys.min() { throw Failure.unknownCategory(unknown) }
    guard let fallback = drawings[file.fallback] else {
      throw Failure.missingFallback(file.fallback)
    }
    self.fallback = fallback
    self.drawings = drawings
    terms = categories.flatMap(\.drawings).filter { $0 != fallback }.map(Terms.init)
    let names = terms.map { ($0.name.joined(), $0.drawing) }
    let synonyms = terms.flatMap { term in term.synonyms.map { ($0.joined(), term.drawing) } }
    listed = Dictionary(names + synonyms) { first, _ in first }
  }

  // The drawing an item's `art` names.
  public func drawing(_ key: String) -> Drawing { drawings[key] ?? fallback }

  // The categories with the drawings a search finds: those with each typed word at the start of a
  // word in their name, a synonym, or their category's name. An empty search finds them all.
  public func search(_ query: String) -> [Category] {
    let typed = Self.words(query)
    guard !typed.isEmpty else { return categories }
    return categories.compactMap { category in
      let categoryWords = Self.words(category.name)
      let found = category.drawings.filter { drawing in
        let words = ([drawing.name] + drawing.synonyms).flatMap(Self.words) + categoryWords
        return typed.allSatisfy { word in words.contains { $0.hasPrefix(word) } }
      }
      guard !found.isEmpty else { return nil }
      return Category(key: category.key, name: category.name, drawings: found)
    }
  }

  // The drawing whose name or synonym is this text, regardless of case, accents, spacing, and plurals.
  func named(_ text: String) -> Drawing? {
    let words = Self.singularWords(text)
    guard !words.isEmpty else { return nil }
    return listed[words.joined()]
  }

  // The drawings whose names or synonyms share the most words with any of these texts, best first.
  func closest(to texts: [String], limit: Int) -> [Drawing] {
    let queries = texts.map { Set(Self.singularWords($0)) }
    var scored: [(drawing: Drawing, score: Double)] = []
    for term in terms {
      let score = queries.map(term.score).max() ?? 0
      if score > 0 { scored.append((term.drawing, score)) }
    }
    let ranked = scored.sorted { lhs, rhs in
      lhs.score != rhs.score ? lhs.score > rhs.score : lhs.drawing.key < rhs.drawing.key
    }
    return ranked.prefix(limit).map(\.drawing)
  }

  private static func words(_ text: String) -> [String] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
      .split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  private static func singularWords(_ text: String) -> [String] { words(text).map(singular) }

  // A word without its English plural ending, near enough to match names that differ by it.
  private static func singular(_ word: String) -> String {
    guard word.count > 3 else { return word }
    if word.hasSuffix("ies"), word.count > 4 { return word.dropLast(3) + "y" }
    if ["ches", "shes", "xes", "oes", "sses"].contains(where: word.hasSuffix) {
      return String(word.dropLast(2))
    }
    if word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
    return word
  }

  private struct Terms: Equatable, Sendable {
    let drawing: Drawing
    let name: [String]
    let synonyms: [[String]]

    init(_ drawing: Drawing) {
      self.drawing = drawing
      name = ClipArtCatalog.singularWords(drawing.name)
      synonyms = drawing.synonyms.map(ClipArtCatalog.singularWords)
    }

    // The share of words that the query and the closest of the terms have in common, from 0 to 1.
    func score(_ query: Set<String>) -> Double {
      ([name] + synonyms)
        .map { term in
          let words = Set(term)
          let shared = words.intersection(query).count
          return shared == 0 ? 0 : 2 * Double(shared) / Double(words.count + query.count)
        }
        .max() ?? 0
    }
  }

  // catalog.json's form, which bin/check-clip-art checks.
  private struct File: Decodable {
    struct Category: Decodable {
      let key: String
      let name: String
    }

    struct Item: Decodable {
      let key: String
      let name: String
      let category: String
      let synonyms: [String]
    }

    let fallback: String
    let categories: [Category]
    let items: [Item]
  }
}
