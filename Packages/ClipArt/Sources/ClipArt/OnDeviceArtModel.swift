import Foundation
import FoundationModels

// Apple's on-device Foundation Model, which needs Apple Intelligence. Item names never leave the
// phone for it. Each question starts a new session, so one item's answer never colors another's. An
// ArtPicker fits its questions to the catalog: about a shopping list's products, or, without the
// groceries set, about names that can also be places and things to do.
public struct OnDeviceArtModel: ArtModel {
  // Items can name products the default guardrails can refuse, such as medicine.
  private let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
  // The likeliest answer every time, cut short should the model ramble.
  private let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 60)
  private(set) var isShopping = true

  public init() {}

  public var isAvailable: Bool { model.isAvailable }

  public func fitting(_ catalog: ClipArtCatalog) -> Self {
    var fitted = self
    fitted.isShopping = catalog.isShopping
    return fitted
  }

  @Generable
  struct Product {
    @Guide(description: "The product's plain, specific name, one to three lowercase words")
    var product: String
  }

  @Generable
  struct Subject {
    @Guide(description: "The one thing that best pictures the name, one to three lowercase words")
    var thing: String
  }

  public func product(named name: String) async throws -> String? {
    guard isShopping else { return try await subject(of: name) }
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

  private func subject(of name: String) async throws -> String? {
    let session = LanguageModelSession(
      model: model,
      instructions: """
        You read the names in a person's list. A name can be a thing, a place, or something to do, \
        and can be in any language. For each, say what one thing a simple picture of it would show, \
        in plain words, never a brand name. For something to do, that is the thing or place it is \
        about, or else the tool it is known by.
        Examples:
        Clean the oven: oven
        Tidy the garage: garage
        Mop the kitchen: mop
        Fly to Denver: airplane
        Morning workout: dumbbell
        Back to school: school
        Feed Rex: dog food
        Nana's birthday: gift
        Fix the leaky faucet: faucet
        Take vitamins: vitamins
        """
    )
    return try await Self.answer {
      try await session.respond(to: name, generating: Subject.self, options: options).content
        .thing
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
    // The drawing's own name tells apart what a one-word synonym leaves open, such as cups.
    let shown = drawing.name.lowercased()
    let isClear = term == shown || term.contains(" ")
    let product = isClear ? "\"\(term)\"" : "\"\(term)\", as in \"\(shown)\""
    guard isShopping else { return try await isAbout(name, product) }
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
    return try await Self.answer {
      try await session.respond(
        to: "Is \"\(name)\" a kind of \(product)?",
        generating: Kind.self,
        options: options
      )
      .content.isKind
    } ?? false
  }

  @Generable
  struct Fit {
    @Guide(description: "Whether a picture of that thing would suit the name")
    var suits: Bool
  }

  private func isAbout(_ name: String, _ thing: String) async throws -> Bool {
    let session = LanguageModelSession(
      model: model,
      instructions: """
        You check pictures for the names in a person's list. A name can be a thing, a place, or \
        something to do. Say whether a picture of the thing given would suit the name: a car suits \
        washing the car, and a tent suits a camping trip. A different thing with the same word \
        doesn't: a house plant isn't a house, and a book club doesn't need a golf club.
        """
    )
    return try await Self.answer {
      try await session.respond(
        to: "Would a picture of \(thing) suit \"\(name)\"?",
        generating: Fit.self,
        options: options
      )
      .content.suits
    } ?? false
  }

  public func choice(
    for name: String,
    product: String?,
    among candidates: [ClipArtCatalog.Drawing]
  ) async throws -> ClipArtCatalog.Drawing? {
    let session = LanguageModelSession(
      model: model,
      instructions: isShopping
        ? """
        You choose the picture that shows a shopping list item. Answer None when no picture shows \
        that product or its kind.
        """
        : """
        You choose the picture that suits a name in a person's list, which can be a thing, a place, \
        or something to do. Answer None when no picture shows what the name is about.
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
