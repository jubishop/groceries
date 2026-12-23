import Foundation
import FoundationModels

// Apple's on-device Foundation Model, which needs Apple Intelligence. Item names never leave the
// phone for it. Each question starts a new session, so one item's answer never colors another's.
public struct OnDeviceArtModel: ArtModel {
  // Items can name products the default guardrails can refuse, such as medicine.
  private let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
  // The likeliest answer every time, cut short should the model ramble.
  private let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 60)

  public init() {}

  public var isAvailable: Bool { model.isAvailable }

  @Generable
  struct Product {
    @Guide(description: "The product's plain, specific name, one to three lowercase words")
    var product: String
  }

  public func product(named name: String) async throws -> String? {
    let session = LanguageModelSession(
      model: model,
      instructions: """
        You read shopping lists. For each item, say what product it is in the plain words of a \
        store's aisle sign, never a brand name. Items can be brand names, abbreviations, or in any \
        language.
        Examples:
        Pampers: diapers
        Lucky Charms: cereal
        Sprite: soda
        Powerade: sports drink
        Skittles: candy
        Cheetos: cheese puffs
        Tide: laundry detergent
        Palmolive: dish soap
        Vino tinto: red wine
        Zyrtec: allergy medicine
        Chicken drumsticks: chicken
        Thumbtacks: thumbtacks
        """
    )
    return try await Self.answer {
      try await session.respond(to: name, generating: Product.self, options: options).content
        .product
    }
  }

  @Generable
  struct Kind {
    @Guide(
      description: "Whether the item is that product, a flavor or variety of it, or a kind of it"
    )
    var isKind: Bool
  }

  public func isKind(
    _ name: String,
    of term: String,
    shownBy drawing: ClipArtCatalog.Drawing
  ) async throws -> Bool {
    let session = LanguageModelSession(
      model: model,
      instructions: """
        You check shopping lists. Say whether an item is a kind of the product named. Flavors and \
        varieties of a food are kinds of it: lemon yogurt is a kind of yogurt. A different product \
        whose name ends the same isn't: a cupcake pan isn't a pan of cupcakes, and a hot plate isn't \
        a dinner plate. Nor is a different food: jalapeno peppers aren't the black pepper in a \
        shaker, and lemon juice isn't orange juice.
        """
    )
    // The drawing's own name tells apart what a one-word synonym leaves open, such as cups.
    let shown = drawing.name.lowercased()
    let isClear = term == shown || term.contains(" ")
    let product = isClear ? "\"\(term)\"" : "\"\(term)\", as in \"\(shown)\""
    return try await Self.answer {
      try await session.respond(
        to: "Is \"\(name)\" a kind of \(product)?",
        generating: Kind.self,
        options: options
      )
      .content.isKind
    } ?? false
  }

  public func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) async throws -> ClipArtCatalog.Drawing? {
    let session = LanguageModelSession(
      model: model,
      instructions: """
        You choose the picture that shows a shopping list item. Answer None when no picture shows \
        that product or its kind.
        """
    )
    var item = name
    if let product { item += " (\(product))" }
    let pictures = candidates.map { drawing in
      let synonyms = drawing.synonyms.prefix(6).joined(separator: ", ")
      return synonyms.isEmpty ? "- \(drawing.name)" : "- \(drawing.name) (or \(synonyms))"
    }
    // The answer can only be a candidate's name or None.
    let schema = try GenerationSchema(
      root: DynamicGenerationSchema(name: "Picture", anyOf: candidates.map(\.name) + ["None"]),
      dependencies: []
    )
    let chosen = try await Self.answer {
      try await session.respond(
        to: "Item: \(item)\nPictures:\n\(pictures.joined(separator: "\n"))",
        schema: schema,
        includeSchemaInPrompt: false,
        options: options
      )
      .content.value(String.self)
    }
    return candidates.first { $0.name == chosen }
  }

  // Runs a request, returning nil when the model declines this item, as it would every time. Any
  // other failure, such as a busy or missing model, can pass, so it reaches the caller.
  private static func answer<Answer>(
    _ request: () async throws -> Answer
  ) async throws -> Answer? {
    do {
      return try await request()
    } catch let error as LanguageModelError {
      switch error {
      case .guardrailViolation, .refusal, .unsupportedLanguageOrLocale, .contextSizeExceeded:
        return nil
      default:
        throw error
      }
    }
  }
}
