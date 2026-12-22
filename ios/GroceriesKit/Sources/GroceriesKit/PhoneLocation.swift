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

// The phone's location, which the app reads only while it is open. Never store, sync, log, or
// report it. Tests and UI tests use their own.
public protocol PhoneLocation: Sendable {
  func permission() async -> LocationPermission
  // Asks for permission if the person has never been asked, and returns their answer, now or
  // earlier.
  func requestPermission() async -> LocationPermission
  // Where the phone is now. It needs permission, and can take a while or never finish.
  func coordinate() async throws -> Coordinate
}

// The location Core Location gives, with When In Use permission.
public struct SystemLocation: PhoneLocation {
  struct Unavailable: Error {}

  // Core Location can first give where the phone was a while ago.
  private static let oldestAge: TimeInterval = 5 * 60

  public init() {}

  public func permission() async -> LocationPermission {
    await LocationAuthorization().permission
  }

  public func requestPermission() async -> LocationPermission {
    await LocationAuthorization().request()
  }

  public func coordinate() async throws -> Coordinate {
    for try await update in CLLocationUpdate.liveUpdates() {
      if let location = update.location, -location.timestamp.timeIntervalSinceNow < Self.oldestAge {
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
public struct SampleLocation: PhoneLocation {
  public init() {}

  public func permission() async -> LocationPermission { .allowed }

  public func requestPermission() async -> LocationPermission { .allowed }

  public func coordinate() async throws -> Coordinate {
    Coordinate(latitude: 40.008, longitude: -100)
  }
}
