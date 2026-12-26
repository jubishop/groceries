import AppSync
import AppSyncPhone
import Foundation
import GRDB
import GroceriesSync

// What an item shows: its photo when it has one, and its clip art otherwise.
public struct ItemImage: Hashable, Sendable {
  // The key of the item's drawing, or "" until it has one.
  public let art: String
  // The address of the item's photo, or nil when it has none or it hasn't reached this phone yet.
  public let photo: String?

  public init(art: String = "", photo: String? = nil) {
    self.art = art
    self.photo = photo
  }

  // The image of an item, given the addresses of the photos this phone holds.
  init(_ item: SyncRecord, holding photos: Set<String>) {
    let address = item.string(.photo)
    self.init(art: item.string(.art), photo: photos.contains(address) ? address : nil)
  }
}

// What a person changed of an item's image, leaving out what they didn't, so an edit another phone
// made to it stays.
public struct ImageEdit: Equatable, Sendable {
  public enum Photo: Equatable, Sendable {
    case set(PreparedPhoto)
    case remove
  }

  // The drawing they chose.
  public var art: String?
  public var photo: Photo?

  public init(art: String? = nil, photo: Photo? = nil) {
    self.art = art
    self.photo = photo
  }
}

extension Edit {
  // Writes what the person changed of an item's image, and keeps a new photo on this phone. `last` is
  // the item as it was, or nil for one never seen.
  mutating func write(_ image: ImageEdit, to item: UUID, replacing last: SyncRecord?) throws {
    if let art = image.art {
      write(.item, item, [.art: .string(art)])
      let replaced = last?.fields[.art]
      record(
        .artPick,
        [
          "item": .id(item), "from": replaced.map { JSONValue($0.value) }, "to": .string(art),
          "wasGuess": .bool(replaced?.clock.isGuess == true),
        ]
      )
    }
    switch image.photo {
    case .set(let photo):
      try HeldPhotos.keep(photo.jpeg, address: photo.address, in: db)
      write(.item, item, [.photo: .string(photo.address)])
    case .remove:
      write(.item, item, [.photo: .null])
    case nil:
      break
    }
  }
}
