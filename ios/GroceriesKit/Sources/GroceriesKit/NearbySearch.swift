import Foundation
import GroceriesSync

// A place a search found.
public struct FoundPlace: Hashable, Identifiable, Sendable {
  public let place: Place
  // Meters from the person, or nil when the app doesn't know where they are.
  public let distance: Double?

  public var id: String { place.id }

  init(place: Place, distance: Double? = nil) {
    self.place = place
    self.distance = distance
  }
}

// Finds a store near the person. Apple Maps finds the nearest places when it has to stay in an
// area, and without one it finds places farther away but can miss the nearest. So this searches
// both ways and merges what they find.
public struct NearbySearch: Sendable {
  // What a search has found so far.
  struct Progress {
    let places: [FoundPlace]
    let isComplete: Bool
    // Why one of its searches failed, if one did.
    let failure: (any Error)?
  }

  // A part of the search that finished.
  private enum Step: Sendable {
    case foundAnywhere([Place])
    case found([Place])
    case failed(any Error)
    case located(Coordinate)
    case notLocated
  }

  let maps: any PlaceSearch
  let location: any PhoneLocation
  // How long to wait for the phone's location before doing without it.
  private let locationTimeLimit: Duration

  public init(
    maps: any PlaceSearch,
    location: any PhoneLocation,
    locationTimeLimit: Duration = .seconds(5)
  ) {
    self.maps = maps
    self.location = location
    self.locationTimeLimit = locationTimeLimit
  }

  // Searches around the person, or around the middle of the household's stores until the app knows
  // where the person is. It asks for the location the first time, and calls `onProgress` as each
  // part of the search finishes, so none holds up the others.
  @MainActor
  func search(
    for query: String,
    stores: [Coordinate],
    onProgress: @MainActor (Progress) -> Void
  ) async {
    var found = FoundPlaces(query: query)
    var failure: (any Error)?
    let permission = await location.permission()
    await withTaskGroup(of: Step.self) { steps in
      steps.addTask {
        do {
          return .foundAnywhere(try await maps.places(matching: query, around: nil))
        } catch {
          return .failed(error)
        }
      }
      if permission != .declined {
        steps.addTask { await locate() }
      }
      if permission != .allowed, let middle = Coordinate.middle(of: stores) {
        found.center = .stores(middle)
        steps.addTask { await places(matching: query, around: middle) }
      }
      while let step = await steps.next() {
        switch step {
        case .foundAnywhere(let places):
          found.addAnywhere(places)
          if let name = found.sharedName(of: places) {
            steps.addTask { await self.places(matching: name, around: nil) }
          }
        case .found(let places):
          found.add(places)
        case .failed(let error):
          failure = failure ?? error
        case .located(let person):
          found.center = .person(person)
          steps.addTask { await places(matching: query, around: person) }
        case .notLocated:
          if found.center == nil, let middle = Coordinate.middle(of: stores) {
            found.center = .stores(middle)
            steps.addTask { await places(matching: query, around: middle) }
          }
        }
        guard !Task.isCancelled else { return }
        onProgress(
          Progress(places: found.ordered, isComplete: steps.isEmpty, failure: failure)
        )
      }
    }
  }

  private func places(matching query: String, around center: Coordinate?) async -> Step {
    do {
      return .found(try await maps.places(matching: query, around: center))
    } catch {
      return .failed(error)
    }
  }

  // Where the person is, once they allow it, if the phone can tell in time.
  private func locate() async -> Step {
    guard await location.requestPermission() == .allowed else { return .notLocated }
    return await withTaskGroup(of: Step.self) { steps in
      steps.addTask {
        do {
          return .located(try await location.coordinate())
        } catch {
          // The search does without the location.
          return .notLocated
        }
      }
      steps.addTask {
        do {
          try await Task.sleep(for: locationTimeLimit)
        } catch {
          // The location came first.
        }
        return .notLocated
      }
      let first = await steps.next()
      steps.cancelAll()
      return first ?? .notLocated
    }
  }
}

// The places a search's parts found, each once.
private struct FoundPlaces {
  // What the places are ordered around.
  enum Center {
    case person(Coordinate)
    case stores(Coordinate)

    // Meters to a place, or nil for one that came without coordinates.
    func distance(to place: Place) -> Double? {
      guard let coordinate = place.address.coordinate else { return nil }
      return switch self {
      case .person(let center), .stores(let center): center.distance(to: coordinate)
      }
    }
  }

  // Words typed with a name that say nothing about where, though no address has them, or has them
  // only shortened, as "Ave" is.
  private static let wordsForNoArea: Set<String> = [
    "around", "at", "avenue", "boulevard", "by", "close", "closest", "drive", "grocery", "here",
    "highway", "in", "lane", "location", "locations", "market", "me", "my", "near", "nearby",
    "nearest", "on", "place", "road", "shop", "store", "stores", "street", "supermarket", "the",
    "to",
  ]

  var center: Center?
  private let query: String
  private let typed: [String]
  // What the search with no area found, as Apple Maps ranks it.
  private var anywhere: [Place] = []
  private var others: [Place] = []

  init(query: String) {
    self.query = query
    typed = Self.words(query)
  }

  mutating func addAnywhere(_ found: [Place]) {
    anywhere = Self.unique(anywhere + found)
  }

  mutating func add(_ found: [Place]) {
    others += found
  }

  // The name most of these places share when the person typed only a part of it, such as a chain's
  // short name, since the full one finds more of its stores.
  func sharedName(of found: [Place]) -> String? {
    let byName = Dictionary(grouping: found) { Names.normalized($0.name) }
    guard let largest = byName.max(by: { $0.value.count < $1.value.count }),
      largest.value.count > 1, largest.value.count * 2 > found.count,
      largest.key != Names.normalized(query), typedWords(in: largest.key) == typed
    else { return nil }
    return largest.value.first?.name
  }

  // Until the search has a center, the places as Apple Maps ranks them. After that, those with the
  // name typed first, so what Maps offers besides, such as another chain's store, comes last. Among
  // those, the ones with the most of the area typed, and then the nearest first. No address has
  // some areas, such as a neighborhood, so then the ones Apple Maps ranks first come before nearer
  // ones.
  var ordered: [FoundPlace] {
    let places = Self.unique(anywhere + others)
    guard let center else { return places.map { FoundPlace(place: $0) } }
    let name = typedName
    let area = typedArea(besides: name)
    let named = places.filter { missing(name, inNameOf: $0) == 0 }
    let onlyMapsKnowsArea =
      !name.isEmpty
      && area.contains { word in
        !Self.wordsForNoArea.contains(word) && named.allSatisfy { missing([word], in: $0) == 1 }
      }
    let ranked = places.enumerated()
      .map { index, place in
        let distance = center.distance(to: place)
        let mapsRank = index < anywhere.count ? index : Int.max
        return (
          place: place,
          distance: distance,
          rank: (
            missing(name, inNameOf: place), missing(area, in: place),
            onlyMapsKnowsArea ? mapsRank : 0, distance ?? .infinity
          )
        )
      }
    return ranked.sorted { $0.rank < $1.rank }
      .map { found in
        switch center {
        case .person: FoundPlace(place: found.place, distance: found.distance)
        // How far a place is from the household's stores says nothing about where the person is.
        case .stores: FoundPlace(place: found.place)
        }
      }
  }

  // The places that tell what the typed words mean: those found anywhere, since a search that has to
  // stay in an area also finds places there that aren't what was typed.
  private var evidence: [Place] { anywhere.isEmpty ? others : anywhere }

  // The typed words that are a name, such as a chain's, or none for a kind of store. Most places
  // that a name finds share theirs, or nearly all add something to it, as "Hilltop Red Apple" does.
  // A kind of store finds many names, and only some of them have its words.
  private var typedName: [String] {
    let found = evidence.map { place in
      (name: Names.normalized(place.name), typed: typedWords(in: place.name))
    }
    let counts = Dictionary(grouping: found, by: \.name).mapValues(\.count)
    let shared = found.filter { !$0.typed.isEmpty }
      .max { counts[$0.name, default: 0] < counts[$1.name, default: 0] }
    if let shared, counts[shared.name, default: 0] * 2 >= found.count { return shared.typed }
    return typed.filter { word in
      found.count { $0.typed.contains(word) } * 5 >= found.count * 4
    }
  }

  // The typed words that say where. With a name, they are the rest. With a kind of store, only
  // those that more addresses than names have, since the others can be words for the kind, such as
  // "market", which is also a street.
  private func typedArea(besides name: [String]) -> [String] {
    guard name.isEmpty else { return typed.filter { !name.contains($0) } }
    let inNames = evidence.flatMap { typedWords(in: $0.name) }
    let inAddresses = evidence.flatMap { Set(Self.words($0.address.text)) }
    return typed.filter { word in
      inAddresses.count { $0 == word } > inNames.count { $0 == word }
    }
  }

  private func missing(_ words: [String], inNameOf place: Place) -> Int {
    let found = typedWords(in: place.name)
    return words.count { !found.contains($0) }
  }

  // An address has to have the whole word: "west" doesn't mean Westlake Avenue.
  private func missing(_ words: [String], in place: Place) -> Int {
    let found = typedWords(in: place.name) + Self.words(place.address.text)
    return words.count { !found.contains($0) }
  }

  // The typed words that start a word in a name, or all of them when they start the name but for
  // its spaces.
  private func typedWords(in name: String) -> [String] {
    let nameWords = Self.words(name)
    let joined = nameWords.joined()
    if joined.hasPrefix(typed.joined()) { return typed }
    return typed.filter { word in
      joined.hasPrefix(word) || nameWords.contains { $0.hasPrefix(word) }
    }
  }

  private static func unique(_ places: [Place]) -> [Place] {
    var ids: Set<String> = []
    return places.filter { ids.insert($0.id).inserted }
  }

  private static func words(_ text: String) -> [String] {
    Names.normalized(text)
      .folding(options: .diacriticInsensitive, locale: nil)
      .filter { $0 != "'" && $0 != "\u{2019}" }
      .split { !$0.isLetter && !$0.isNumber }
      .map(String.init)
  }
}
