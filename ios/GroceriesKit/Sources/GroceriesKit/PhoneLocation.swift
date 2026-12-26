import AppSyncPhone
import CoreLocation
import Foundation

// A point on the map, in degrees.
public struct Coordinate: Hashable, Sendable {
  public let latitude: Double
  public let longitude: Double

  public init(latitude: Double, longitude: Double) {
    self.latitude = latitude
    self.longitude = longitude
  }

  // Meters between the two points.
  public func distance(to other: Coordinate) -> Double {
    CLLocation(latitude: latitude, longitude: longitude)
      .distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude))
  }

  // The coordinate closest to all of the others, which one far from the rest barely moves.
  static func middle(of coordinates: [Coordinate]) -> Coordinate? {
    coordinates.min { first, second in
      first.totalDistance(to: coordinates) < second.totalDistance(to: coordinates)
    }
  }

  private func totalDistance(to coordinates: [Coordinate]) -> Double {
    coordinates.reduce(0) { $0 + distance(to: $1) }
  }
}

// Where the phone is, and how far from there it can really be, in meters.
public struct PhoneFix: Hashable, Sendable {
  let coordinate: Coordinate
  let error: Double
}

// Whether the person lets the app use the phone's precise location while it is open.
public enum LocationPermission: String, Sendable {
  // Never asked, or allowed only once, a while ago.
  case notAsked
  // Declined, or turned off for the app or the whole phone.
  case declined
  // Only the approximate location is allowed, which can be kilometers off.
  case approximate
  case allowed
}

// The phone's location, which the app reads only while it is open. Events hold it, for the household's
// own server, so never log it, report it to Sentry, or send it anywhere else, and never ask for it only
// to record it. Tests and UI tests use their own.
public protocol PhoneLocation: Sendable {
  @MainActor var permission: LocationPermission { get }
  // Asks for permission if the person has never been asked, and returns once they have answered.
  @MainActor func requestPermission() async
  // Where the phone is now. It needs permission, and can take a while or never finish.
  func coordinate() async throws -> Coordinate
  // The same, but closely enough to tell which store the phone is in.
  func preciseFix() async throws -> PhoneFix
}

// The location Core Location gives, with When In Use permission.
public struct SystemLocation: PhoneLocation {
  struct Unavailable: Error {}

  public init() {}

  @MainActor public var permission: LocationPermission { LocationAuthorization().permission }

  @MainActor public func requestPermission() async { await LocationAuthorization().request() }

  public func coordinate() async throws -> Coordinate {
    try await LocationSearch().first(within: LocationLimits(age: 5 * 60)).coordinate
  }

  public func preciseFix() async throws -> PhoneFix {
    try await LocationSearch().first(within: .inAStore)
  }
}

// How long ago the phone can have been there, in seconds, and how far off that can be, in meters.
// Core Location can first give where the phone was a while ago, or only roughly where it is.
struct LocationLimits {
  // For telling which store the phone is in. It is too short for a look to take the location the
  // last one got, which Core Location can give first.
  static let inAStore = LocationLimits(age: 15, error: LocationSearch.accuracy)

  let age: TimeInterval
  var error = CLLocationDistance.infinity

  func allow(_ location: CLLocation) -> Bool {
    -location.timestamp.timeIntervalSinceNow < age
      && (0...error).contains(location.horizontalAccuracy)
  }
}

// One search for where the phone is. Core Location works only until it ends or is cancelled.
@MainActor
private final class LocationSearch: NSObject, CLLocationManagerDelegate {
  // How closely Core Location looks, in meters. Its default is as closely as it can, which takes
  // more power than finding a store needs.
  nonisolated static let accuracy = kCLLocationAccuracyHundredMeters

  private let manager = CLLocationManager()
  private let locations: AsyncThrowingStream<CLLocation, any Error>
  private let found: AsyncThrowingStream<CLLocation, any Error>.Continuation

  override init() {
    (locations, found) = AsyncThrowingStream.makeStream(of: CLLocation.self)
    super.init()
  }

  // The first location within the limits.
  func first(within limits: LocationLimits) async throws -> PhoneFix {
    manager.delegate = self
    manager.desiredAccuracy = Self.accuracy
    manager.startUpdatingLocation()
    // Core Location doesn't keep its delegate, so this lives until the search ends.
    defer { withExtendedLifetime(self) { manager.stopUpdatingLocation() } }
    for try await location in locations where limits.allow(location) {
      return PhoneFix(
        coordinate: Coordinate(
          latitude: location.coordinate.latitude,
          longitude: location.coordinate.longitude
        ),
        error: location.horizontalAccuracy
      )
    }
    throw SystemLocation.Unavailable()
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    for location in locations { found.yield(location) }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
    // Core Location keeps trying after it can't tell yet.
    if let error = error as? CLError, error.code == .locationUnknown { return }
    found.finish(throwing: error)
  }
}

// One request for When In Use permission.
@MainActor
private final class LocationAuthorization: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var continuation: CheckedContinuation<Void, Never>?

  var permission: LocationPermission {
    switch manager.authorizationStatus {
    case .notDetermined: .notAsked
    case .denied, .restricted: .declined
    default: manager.accuracyAuthorization == .fullAccuracy ? .allowed : .approximate
    }
  }

  func request() async {
    guard permission == .notAsked else { return }
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      manager.delegate = self
      manager.requestWhenInUseAuthorization()
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    // Core Location also calls this once it has a delegate, before the person answers.
    guard permission != .notAsked, let continuation else { return }
    self.continuation = nil
    continuation.resume()
  }
}

// A made-up location that UI tests use in Groceries Dev, among the made-up places, so no test
// meets the system's question.
public final class SampleLocation: PhoneLocation {
  struct Unavailable: Error {}

  @MainActor public private(set) var permission: LocationPermission
  // Where the phone is, or nil when it can't tell.
  private let place: Coordinate?

  // Reads "not-asked", for a person who allows it once asked, "declined", "approximate", "lost", for
  // a phone that can't tell where it is, or a latitude and a longitude in degrees with a comma
  // between them. Anything else is a place nearer Valley Grocers than Corner Market, but in neither.
  init(_ text: String?) {
    permission =
      switch text {
      case "not-asked": .notAsked
      case "declined": .declined
      case "approximate": .approximate
      default: .allowed
      }
    let degrees = (text ?? "").split(separator: ",").compactMap { Double($0) }
    if text == "lost" {
      place = nil
    } else if degrees.count == 2 {
      place = Coordinate(latitude: degrees[0], longitude: degrees[1])
    } else {
      place = Coordinate(latitude: 40.008, longitude: -100)
    }
  }

  @MainActor public func requestPermission() async {
    if permission == .notAsked { permission = .allowed }
  }

  public func coordinate() async throws -> Coordinate {
    guard let place else { throw Unavailable() }
    return place
  }

  public func preciseFix() async throws -> PhoneFix {
    PhoneFix(coordinate: try await coordinate(), error: 5)
  }
}
