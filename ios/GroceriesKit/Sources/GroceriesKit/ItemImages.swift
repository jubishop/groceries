import AppSyncPhone
import ClipArt
import CoreGraphics
import Foundation
import GRDB
import Observation
import os

// What every item image on screen draws from: the clip art catalog, the picker that suggests
// drawings, and the photos this phone holds, decoded at the size they show and kept while memory
// allows.
@MainActor
@Observable
public final class ItemImages {
  public let catalog: ClipArtCatalog
  public let picker: ArtPicker
  // The picture a UI test has the library give, in place of the system's photo picker.
  public let samplePicture: Data?
  private let household: Household
  @ObservationIgnored private let previews = NSCache<NSString, CGImage>()
  private let logger = Logger(subsystem: "com.artisanalsoftware.Groceries", category: "photos")

  public init(household: Household, picker: ArtPicker, samplePicture: Data? = nil) {
    self.household = household
    self.picker = picker
    self.samplePicture = samplePicture
    catalog = picker.catalog
  }

  // The photo decoded for a view `side` pixels wide, if it already was.
  public func preview(of address: String, side: Int) -> CGImage? {
    previews.object(forKey: Self.key(address, side))
  }

  // Decodes the photo for a view `side` pixels wide, or returns nil when the phone doesn't hold it
  // or can't read it.
  public func loadPreview(of address: String, side: Int) async -> CGImage? {
    if let preview = preview(of: address, side: side) { return preview }
    do {
      let jpeg = try await household.store.writer.read { db in
        try HeldPhotos.jpeg(address, in: db)
      }
      guard let jpeg, let preview = await PhotoPreparation.preview(of: jpeg, side: side) else {
        return nil
      }
      previews.setObject(preview, forKey: Self.key(address, side))
      return preview
    } catch {
      let error = error as NSError
      logger.error("Couldn't read a photo: \(error.domain, privacy: .public) \(error.code)")
      return nil
    }
  }

  private static func key(_ address: String, _ side: Int) -> NSString {
    "\(address) \(side)" as NSString
  }
}
