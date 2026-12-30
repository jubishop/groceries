import Foundation

// The app's clip art, as catalog.json describes it: every drawing of the sets the app takes, grouped by
// category in the order the catalog lists them, and the drawing that shows when nothing else fits.
public struct ClipArtCatalog: Equatable, Sendable {
  public struct Drawing: Identifiable, Hashable, Sendable {
    // What an app stores for an item, which never changes once a build ships it.
    public let key: String
    public let name: String
    // Whether it shows something with an expiration date, such as any food.
    public let expires: Bool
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
    // None of the app's sets names a fallback, so the app must.
    case noFallback
  }

  // Goes up with each release that changes a set, so of two picks for an item, the one from the
  // higher revision is from the newer drawings.
  public let revision: Int
  // Whether the app's items are a shopping list's, as they are for one that takes the groceries set.
  public let isShopping: Bool
  public let categories: [Category]
  // For an item without a drawing or with one this build lacks: the app's choice, or else that of the
  // first of its sets to name one, such as groceries' grocery bag.
  public let fallback: Drawing
  // Every drawing the app has by its key, whatever the categories leave out.
  private let drawings: [String: Drawing]
  // Each drawing in the categories but the fallback, with the words of its name and of each synonym.
  private let terms: [Terms]
  // Those drawings by each name and synonym, its words run together: as the catalog writes them, and
  // without their plurals. A name outranks a synonym, and otherwise the first in the catalog wins.
  private let written: [String: Drawing]
  private let singular: [String: Drawing]

  // `fallback` is the key of the drawing to show when nothing fits, for an app whose sets name none,
  // or one that doesn't suit it.
  public init(contentsOf url: URL, fallback: String? = nil) throws {
    try self.init(json: Data(contentsOf: url), fallback: fallback)
  }

  init(json: Data, fallback: String? = nil) throws {
    let file = try JSONDecoder().decode(File.self, from: json)
    var grouped: [String: [Drawing]] = [:]
    var drawings: [String: Drawing] = [:]
    for item in file.items {
      let drawing = Drawing(
        key: item.key,
        name: item.name,
        expires: item.expires,
        synonyms: item.synonyms
      )
      grouped[item.category, default: []].append(drawing)
      drawings[item.key] = drawing
    }
    let categories = file.categories.map { category in
      Category(
        key: category.key,
        name: category.name,
        // Several sets can share a category, such as Other.
        drawings: (grouped.removeValue(forKey: category.key) ?? []).sorted { $0.key < $1.key }
      )
    }
    if let unknown = grouped.keys.min() { throw Failure.unknownCategory(unknown) }
    guard let key = fallback ?? file.fallback else { throw Failure.noFallback }
    guard let fallback = drawings[key] else { throw Failure.missingFallback(key) }
    self.init(
      revision: file.revision,
      isShopping: file.shopping ?? false,
      categories: categories,
      fallback: fallback,
      drawings: drawings
    )
  }

  private init(
    revision: Int,
    isShopping: Bool,
    categories: [Category],
    fallback: Drawing,
    drawings: [String: Drawing]
  ) {
    self.revision = revision
    self.isShopping = isShopping
    self.categories = categories
    self.fallback = fallback
    self.drawings = drawings
    let shown = categories.flatMap(\.drawings).filter { $0 != fallback }
    terms = shown.map(Terms.init)
    let names = shown.map { (Self.words($0.name), $0) }
    let synonyms = shown.flatMap { drawing in drawing.synonyms.map { (Self.words($0), drawing) } }
    let listed = names + synonyms
    written = Dictionary(listed.map { ($0.joined(), $1) }) { first, _ in first }
    singular = Dictionary(listed.map { (Self.withoutPlurals($0), $1) }) { first, _ in first }
  }

  // The drawings limited to what expires, for an app that tracks expiration dates: its categories, its
  // searches, and the drawings an ArtPicker picks from it hold nothing else. It still finds every
  // drawing by key, so an item keeps the one it has, and has the same fallback.
  public var expiring: ClipArtCatalog {
    let kept = categories.compactMap { category -> Category? in
      let drawings = category.drawings.filter(\.expires)
      guard !drawings.isEmpty else { return nil }
      return Category(key: category.key, name: category.name, drawings: drawings)
    }
    return ClipArtCatalog(
      revision: revision,
      isShopping: isShopping,
      categories: kept,
      fallback: fallback,
      drawings: drawings
    )
  }

  // The drawing with the key an item stores.
  public func drawing(_ key: String) -> Drawing { drawings[key] ?? fallback }

  // Whether the drawing shows a fruit, vegetable, or herb.
  func isProduce(_ drawing: Drawing) -> Bool {
    categories.first { $0.key == "produce" }?.drawings.contains(drawing) ?? false
  }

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

  // The drawing whose name or synonym is this text, regardless of case, accents, and spacing, or else
  // of plurals too: "Roses" are flowers, though "rose" is a wine, and "Apple" is apples.
  public func named(_ text: String) -> Drawing? {
    let words = Self.words(text)
    return words.isEmpty ? nil : listed(words)
  }

  private func listed(_ words: some Collection<String>) -> Drawing? {
    written[words.joined()] ?? singular[Self.withoutPlurals(words)]
  }

  // A drawing, and the words of a text that are its name or a synonym, as the text has them.
  typealias Listed = (drawing: Drawing, term: String)

  // The drawing with the longest name or synonym that ends this longer text, regardless of case and
  // the like: that of "tortilla chip" for "Lime tortilla chip".
  func ending(_ text: String) -> Listed? {
    let words = Self.words(text)
    return words.indices.dropFirst().lazy.compactMap { match(words[$0...]) }.first
  }

  // The same for the longest that begins it: that of "popsicles" for "Popsicles cherry".
  func beginning(_ text: String) -> Listed? {
    let words = Self.words(text)
    return words.indices.dropFirst().reversed().lazy.compactMap { match(words[..<$0]) }.first
  }

  private func match(_ words: ArraySlice<String>) -> Listed? {
    listed(words).map { ($0, words.joined(separator: " ")) }
  }

  // Whether the text ends in this term, regardless of case, accents, and punctuation.
  static func ends(_ text: String, in term: String) -> Bool {
    let term = words(term)
    return words(text).suffix(term.count).elementsEqual(term)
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

  private static func withoutPlurals(_ words: some Collection<String>) -> String {
    words.map(singular).joined()
  }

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

  // catalog.json's form, which Project Starter checks and joins from the app's sets.
  private struct File: Decodable {
    struct Category: Decodable {
      let key: String
      let name: String
    }

    struct Item: Decodable {
      let key: String
      let name: String
      let category: String
      let expires: Bool
      let synonyms: [String]
    }

    let revision: Int
    let fallback: String?
    let shopping: Bool?
    let categories: [Category]
    let items: [Item]
  }
}
