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

// Finds a store near the person. Apple Maps finds few places in a small area, but ranks the
// nearest first there, and without an area it finds more but can miss the nearest. So this
// searches both ways and merges what they find.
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
          found.add(places)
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

  var center: Center?
  private let query: String
  private var places: [Place] = []
  private var ids: Set<String> = []

  init(query: String) {
    self.query = query
  }

  mutating func add(_ found: [Place]) {
    for place in found where ids.insert(place.id).inserted {
      places.append(place)
    }
  }

  // The name most of these places share when the person typed only a part of it, such as a chain's
  // short name, since the full one finds more of its stores.
  func sharedName(of found: [Place]) -> String? {
    let byName = Dictionary(grouping: found) { Names.normalized($0.name) }
    guard let largest = byName.max(by: { $0.value.count < $1.value.count }),
      largest.value.count > 1, largest.value.count * 2 > found.count,
      largest.key != Names.normalized(query), isPartTyped(of: largest.key)
    else { return nil }
    return largest.value.first?.name
  }

  // Once the search has a center, the places with the most of what the person typed first, and the
  // nearest first among those, so what Maps offers besides, such as another chain's store, comes
  // last. Until then, as Apple Maps ranks them.
  var ordered: [FoundPlace] {
    guard let center else { return places.map { FoundPlace(place: $0) } }
    let typed = words(query)
    let ranked = places.map { place in
      (
        place: place,
        missing: missingWords(of: typed, in: place),
        distance: center.distance(to: place)
      )
    }
    return
      ranked.sorted {
        ($0.missing, $0.distance ?? .infinity) < ($1.missing, $1.distance ?? .infinity)
      }
      .map { found in
        switch center {
        case .person: FoundPlace(place: found.place, distance: found.distance)
        // How far a place is from the household's stores says nothing about where the person is.
        case .stores: FoundPlace(place: found.place)
        }
      }
  }

  // How many of the words the person typed neither start a word in a place's name nor are one in
  // its address, where "west" doesn't mean Westlake Avenue. Some, such as a neighborhood's, are in
  // none, so the count says more than whether a place has them all.
  private func missingWords(of typed: [String], in place: Place) -> Int {
    if isPartTyped(of: place.name) { return 0 }
    let nameWords = words(place.name)
    let addressWords = words(place.address.text)
    return typed.count { !starts($0, aWordOf: nameWords) && !addressWords.contains($0) }
  }

  // Whether what the person typed is all in the name, with or without its spaces. A city typed
  // after a chain's name isn't: it says which of the chain's stores to find.
  private func isPartTyped(of name: String) -> Bool {
    let typed = words(query)
    let nameWords = words(name)
    return nameWords.joined().hasPrefix(typed.joined())
      || typed.allSatisfy { starts($0, aWordOf: nameWords) }
  }

  private func starts(_ typed: String, aWordOf words: [String]) -> Bool {
    words.contains { $0.hasPrefix(typed) }
  }

  private func words(_ text: String) -> [String] {
    Names.normalized(text)
      .folding(options: .diacriticInsensitive, locale: nil)
      .filter { $0 != "'" && $0 != "\u{2019}" }
      .split { !$0.isLetter && !$0.isNumber }
      .map(String.init)
  }
}
