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

// Whether the person lets the app use the phone's location while it is open.
public enum LocationPermission: Sendable {
  case notAsked
  case allowed
  // Declined, or turned off for the app or the whole phone.
  case declined
}

// The person lets the app use only the phone's approximate location, which can be kilometers off.
struct ApproximateLocation: Error {}

// The phone's location, which the app reads only while it is open. Never store, sync, log, or
// report it. Tests and UI tests use their own.
public protocol PhoneLocation: Sendable {
  func permission() async -> LocationPermission
  // Asks for permission if the person has never been asked, and returns their answer, now or
  // earlier.
  func requestPermission() async -> LocationPermission
  // Where the phone is now. It needs permission, and can take a while or never finish.
  func coordinate() async throws -> Coordinate
  // The same, but closely enough to tell which store the phone is in. It throws
  // `ApproximateLocation` when the person doesn't allow that.
  func preciseFix() async throws -> PhoneFix
}

// The location Core Location gives, with When In Use permission.
public struct SystemLocation: PhoneLocation {
  struct Unavailable: Error {}

  public init() {}

  public func permission() async -> LocationPermission {
    await LocationAuthorization().permission
  }

  public func requestPermission() async -> LocationPermission {
    await LocationAuthorization().request()
  }

  public func coordinate() async throws -> Coordinate {
    try await LocationSearch().first(within: LocationLimits(age: 5 * 60)).coordinate
  }

  public func preciseFix() async throws -> PhoneFix {
    guard await LocationAuthorization().isPrecise else { throw ApproximateLocation() }
    return try await LocationSearch().first(within: .inAStore)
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
  private var continuation: CheckedContinuation<LocationPermission, Never>?

  var permission: LocationPermission {
    switch manager.authorizationStatus {
    case .notDetermined: .notAsked
    case .denied, .restricted: .declined
    default: .allowed
    }
  }

  var isPrecise: Bool { manager.accuracyAuthorization == .fullAccuracy }

  func request() async -> LocationPermission {
    guard permission == .notAsked else { return permission }
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      manager.delegate = self
      manager.requestWhenInUseAuthorization()
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    // Core Location also calls this once it has a delegate, before the person answers.
    guard permission != .notAsked, let continuation else { return }
    self.continuation = nil
    continuation.resume(returning: permission)
  }
}

// A made-up location that UI tests use in Groceries Dev, among the made-up places, so no test
// meets the system's question.
public struct SampleLocation: PhoneLocation, Equatable {
  struct Unavailable: Error {}

  // Where the phone is, or nil when the person has declined to say.
  private let place: Coordinate?

  // Reads "declined", or a latitude and a longitude in degrees with a comma between them. Anything
  // else is a place nearer Valley Grocers than Corner Market, but in neither.
  init(_ text: String? = nil) {
    let degrees = (text ?? "").split(separator: ",").compactMap { Double($0) }
    if text == "declined" {
      place = nil
    } else if degrees.count == 2 {
      place = Coordinate(latitude: degrees[0], longitude: degrees[1])
    } else {
      place = Coordinate(latitude: 40.008, longitude: -100)
    }
  }

  public func permission() async -> LocationPermission { place == nil ? .declined : .allowed }

  public func requestPermission() async -> LocationPermission { await permission() }

  public func coordinate() async throws -> Coordinate {
    guard let place else { throw Unavailable() }
    return place
  }

  public func preciseFix() async throws -> PhoneFix {
    PhoneFix(coordinate: try await coordinate(), error: 5)
  }
}
