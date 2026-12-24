import ClipArt
import Foundation

// What a UI test asks of Groceries Dev at launch, through its environment. Release builds ignore
// it.
public struct TestLaunch: Equatable, Sendable {
  // `GROCERIES_FRESH_DATA=1`: start from an empty database, as on first launch.
  public let freshData: Bool
  // `GROCERIES_ANIMATIONS=0`: change UIKit's views without animating them.
  public let animates: Bool
  // `GROCERIES_NOW=<milliseconds since the Unix epoch>`: the app's fixed time.
  public let now: Date?
  // `GROCERIES_SAMPLE_PLACES=1`: search made-up places rather than Apple Maps, around a
  // made-up location.
  public let samplePlaces: Bool
  // `GROCERIES_SAMPLE_LOCATION=<latitude>,<longitude>`: where that made-up location is, or `lost`
  // for a phone that can't tell. Without the permission it is `not-asked`, for a person who allows it
  // once asked, `declined`, or `approximate`.
  let sampleLocation: String?
  // `GROCERIES_SAMPLE_IMAGES=1`: pick art with a made-up model rather than Apple Intelligence, and
  // give a made-up picture in place of the photo library's picker.
  public let sampleImages: Bool
  // `GROCERIES_FAKE_SERVER=<accepting, another-member, offline, photos-timing-out, or
  // update-required>`: sync with an in-process fake server instead of the network.
  public let fakeServer: FakeServer?
  // `GROCERIES_FAKE_FEEDBACK=1`: accept feedback and send it nowhere.
  public let fakeFeedback: Bool

  public init(environment: [String: String], variant: AppConfiguration.Variant) {
    guard variant == .dev else {
      freshData = false
      animates = true
      now = nil
      samplePlaces = false
      sampleLocation = nil
      sampleImages = false
      fakeServer = nil
      fakeFeedback = false
      return
    }
    freshData = environment["GROCERIES_FRESH_DATA"] == "1"
    animates = environment["GROCERIES_ANIMATIONS"] != "0"
    samplePlaces = environment["GROCERIES_SAMPLE_PLACES"] == "1"
    sampleLocation = environment["GROCERIES_SAMPLE_LOCATION"]
    sampleImages = environment["GROCERIES_SAMPLE_IMAGES"] == "1"
    fakeFeedback = environment["GROCERIES_FAKE_FEEDBACK"] == "1"
    if let text = environment["GROCERIES_NOW"], let milliseconds = Int(text) {
      now = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    } else {
      now = nil
    }
    if let name = environment["GROCERIES_FAKE_SERVER"] {
      fakeServer = FakeServer(rawValue: name)
    } else {
      fakeServer = nil
    }
  }

  public var time: TimeSource {
    guard let now else { return .system }
    return .fixed(now)
  }

  public var location: any PhoneLocation {
    samplePlaces ? SampleLocation(sampleLocation) : SystemLocation()
  }

  public var placeSearch: NearbySearch {
    NearbySearch(maps: samplePlaces ? SamplePlaceSearch() : MapsPlaceSearch(), location: location)
  }

  public var artModel: any ArtModel {
    sampleImages ? SampleArtModel() : OnDeviceArtModel()
  }

  // The picture the photo library gives, or nil to ask with the system's picker.
  public var samplePicture: Data? {
    sampleImages ? SamplePicture.jpeg : nil
  }

  // The fake server's transport, or the network's.
  public var transport: any HTTPTransport {
    guard let fakeServer else { return URLSessionTransport() }
    return fakeServer.transport
  }

  // The fake feedback sender, or the build's own, which only a build that reports has.
  public func feedback(_ sender: (any FeedbackSender)?) -> (any FeedbackSender)? {
    fakeFeedback ? FakeFeedbackSender() : sender
  }

  // Opens the app's database in `directory`, emptying it first for fresh data.
  public func openDatabase(in directory: URL) throws -> AppDatabase {
    if freshData, FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
      try FileManager.default.removeItem(at: directory)
    }
    return try AppDatabase(directory: directory)
  }
}
