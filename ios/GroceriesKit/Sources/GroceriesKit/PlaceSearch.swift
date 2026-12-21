import Foundation
import GroceriesSync
import MapKit

// A place a search found: its name, such as a store's, and its address.
public struct Place: Hashable, Sendable {
  public let name: String
  public let address: StoreAddress

  public init(name: String, address: StoreAddress) {
    self.name = name
    self.address = address
  }
}

// Finds places by what the person types, as Apple Maps does. Tests and UI tests use their own.
public protocol PlaceSearch: Sendable {
  func places(matching query: String) async throws -> [Place]
}

// Apple Maps' search, which needs no location permission.
public struct MapsPlaceSearch: PlaceSearch {
  public init() {}

  public func places(matching query: String) async throws -> [Place] {
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = query
    request.resultTypes = [.pointOfInterest, .address]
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

  public func places(matching query: String) async throws -> [Place] {
    let typed = Names.normalized(query)
    return Self.places.filter { place in
      Names.normalized(place.name).contains(typed)
        || Names.normalized(place.address.text).contains(typed)
    }
  }
}
