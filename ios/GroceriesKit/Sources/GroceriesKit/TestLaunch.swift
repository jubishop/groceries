import Foundation

// What a UI test asks of Groceries Dev at launch, through its environment. Release builds ignore
// it.
public struct TestLaunch: Equatable, Sendable {
  // `GROCERIES_FRESH_DATA=1`: start from an empty database, as on first launch.
  public let freshData: Bool
  // `GROCERIES_NOW=<milliseconds since the Unix epoch>`: the app's fixed time.
  public let now: Date?
  // `GROCERIES_SAMPLE_PLACES=1`: search made-up places rather than Apple Maps.
  public let samplePlaces: Bool

  public init(environment: [String: String], variant: AppConfiguration.Variant) {
    guard variant == .dev else {
      freshData = false
      now = nil
      samplePlaces = false
      return
    }
    freshData = environment["GROCERIES_FRESH_DATA"] == "1"
    samplePlaces = environment["GROCERIES_SAMPLE_PLACES"] == "1"
    if let text = environment["GROCERIES_NOW"], let milliseconds = Int(text) {
      now = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    } else {
      now = nil
    }
  }

  public var time: TimeSource {
    guard let now else { return .system }
    return .fixed(now)
  }

  public var placeSearch: any PlaceSearch {
    samplePlaces ? SamplePlaceSearch() : MapsPlaceSearch()
  }

  // Opens the app's database in `directory`, emptying it first for fresh data.
  public func openDatabase(in directory: URL) throws -> AppDatabase {
    if freshData, FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
      try FileManager.default.removeItem(at: directory)
    }
    return try AppDatabase(directory: directory)
  }
}
