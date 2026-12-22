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
  func preciseCoordinate() async throws -> Coordinate
}

// The location Core Location gives, with When In Use permission.
public struct SystemLocation: PhoneLocation {
  struct Unavailable: Error {}

  // How long ago the phone can have been there, in seconds, and how far off that can be, in meters.
  // Core Location can first give where the phone was a while ago, or only roughly where it is.
  private struct Limits {
    let age: TimeInterval
    var error = CLLocationDistance.infinity

    func allow(_ location: CLLocation) -> Bool {
      -location.timestamp.timeIntervalSinceNow < age
        && (0...error).contains(location.horizontalAccuracy)
    }
  }

  public init() {}

  public func permission() async -> LocationPermission {
    await LocationAuthorization().permission
  }

  public func requestPermission() async -> LocationPermission {
    await LocationAuthorization().request()
  }

  public func coordinate() async throws -> Coordinate {
    try await coordinate(Limits(age: 5 * 60))
  }

  public func preciseCoordinate() async throws -> Coordinate {
    guard await LocationAuthorization().isPrecise else { throw ApproximateLocation() }
    return try await coordinate(Limits(age: 60, error: StoreFinder.regionRadius / 2))
  }

  private func coordinate(_ limits: Limits) async throws -> Coordinate {
    for try await update in CLLocationUpdate.liveUpdates() {
      if let location = update.location, limits.allow(location) {
        return Coordinate(
          latitude: location.coordinate.latitude,
          longitude: location.coordinate.longitude
        )
      }
      if update.authorizationDenied || update.authorizationDeniedGlobally
        || update.authorizationRestricted
      {
        throw Unavailable()
      }
    }
    throw Unavailable()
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

  public func preciseCoordinate() async throws -> Coordinate { try await coordinate() }
}
