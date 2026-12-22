import CoreLocation
import Foundation
import GroceriesSync
import MapKit

// A place a search found: its name, such as a store's, and its address.
public struct Place: Hashable, Identifiable, Sendable {
  public let name: String
  public let address: StoreAddress

  // The same for a place that several searches find, or that Apple Maps lists twice.
  public var id: String { "\(Names.normalized(name))\n\(Names.normalized(address.text))" }

  public init(name: String, address: StoreAddress) {
    self.name = name
    self.address = address
  }
}

// Finds places by what the person types, as Apple Maps does, in a small area around a center or,
// without one, wherever Apple Maps looks. Tests and UI tests use their own.
public protocol PlaceSearch: Sendable {
  func places(matching query: String, around center: Coordinate?) async throws -> [Place]
}

// Apple Maps' search, which needs no location permission.
public struct MapsPlaceSearch: PlaceSearch {
  // How far across the area around a center is, in meters. Apple Maps ranks the nearest places
  // first only in a small area: one 30 km across missed a store that one of 6 km put first.
  private static let areaSpan = 6_000.0

  public init() {}

  public func places(matching query: String, around center: Coordinate?) async throws -> [Place] {
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = query
    request.resultTypes = [.pointOfInterest, .address]
    if let center {
      request.region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
        latitudinalMeters: Self.areaSpan,
        longitudinalMeters: Self.areaSpan
      )
    }
    let response: MKLocalSearch.Response
    do {
      response = try await MKLocalSearch(request: request).start()
    } catch let error as MKError where error.code == .placemarkNotFound {
      // Maps reports a search that found nothing as this error.
      return []
    }
    var places: [Place] = []
    for item in response.mapItems {
      let text =
        item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true)
        ?? item.address?.fullAddress ?? ""
      let coordinate = item.location.coordinate
      let address = StoreAddress(
        text: String(Names.trimmed(text).prefix(SyncLimits.address)),
        latitude: coordinate.latitude,
        longitude: coordinate.longitude
      )
      guard !address.text.isEmpty else { continue }
      places.append(Place(name: item.name ?? address.text, address: address))
    }
    return places
  }
}

// Made-up places that UI tests search in Groceries Dev, in place of Apple Maps, so they need no
// network: those whose name or address contains the query.
public struct SamplePlaceSearch: PlaceSearch {
  public static let places = [
    Place(
      name: "Corner Market",
      address: StoreAddress(text: "1 Main Street, Springfield", latitude: 40, longitude: -100)
    ),
    Place(
      name: "Valley Grocers",
      address: StoreAddress(text: "200 Valley Road, Springfield", latitude: 40.01, longitude: -100)
    ),
  ]

  public init() {}

  public func places(matching query: String, around center: Coordinate?) async throws -> [Place] {
    let typed = Names.normalized(query)
    return Self.places.filter { place in
      Names.normalized(place.name).contains(typed)
        || Names.normalized(place.address.text).contains(typed)
    }
  }
}
