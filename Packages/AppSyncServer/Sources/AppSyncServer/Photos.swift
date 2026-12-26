import AppSync
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore

// Photos on disk, each at <directory>/<first two hex digits>/<address>.jpg.
struct PhotoStore: Sendable {
  let directory: URL
  let clock: any ServerClock

  func contains(_ address: String) -> Bool {
    FileManager.default.fileExists(atPath: file(address).path)
  }

  // Stores a photo, or for one it holds, only marks it as uploaded now. Its modification time is
  // its last upload, from which the sweep gives the phone a week to push the record that names it.
  func save(_ jpeg: [UInt8], address: String) throws {
    let file = file(address)
    if !FileManager.default.fileExists(atPath: file.path) {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try Data(jpeg).write(to: file, options: .atomic)
    }
    try FileManager.default.setAttributes([.modificationDate: clock.now], ofItemAtPath: file.path)
  }

  func read(_ address: String) throws -> Data? {
    let file = file(address)
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try Data(contentsOf: file)
  }

  // Deletes the photos last uploaded before `cutoff` whose addresses aren't in `keeping`.
  func delete(keeping: Set<String>, uploadedBefore cutoff: Date) throws {
    let manager = FileManager.default
    guard manager.fileExists(atPath: directory.path) else { return }
    for folder in try manager.contentsOfDirectory(atPath: directory.path) {
      let folderPath = directory.appending(path: folder).path
      let type = try manager.attributesOfItem(atPath: folderPath)[.type] as? FileAttributeType
      guard type == .typeDirectory else { continue }
      for name in try manager.contentsOfDirectory(atPath: folderPath) where name.hasSuffix(".jpg") {
        let address = String(name.dropLast(4))
        guard PhotoAddress.isValid(address), !keeping.contains(address) else { continue }
        let path = file(address).path
        let modified = try manager.attributesOfItem(atPath: path)[.modificationDate] as? Date
        if let modified, modified < cutoff {
          try manager.removeItem(atPath: path)
        }
      }
    }
  }

  private func file(_ address: String) -> URL {
    directory.appending(path: String(address.prefix(2))).appending(path: "\(address).jpg")
  }
}

// PUT and GET /v1/photos/<address>.
struct PhotoRoutes: Sendable {
  let store: Store
  let photos: PhotoStore

  func upload(_ request: Request, context: ServerContext) async throws -> Response {
    let address = try Self.address(context)
    let body = try await request.collected(limit: SyncLimits.photoBytes)
    let jpeg = Array(body.readableBytesView)
    guard PhotoAddress.of(jpeg) == address else {
      throw APIError.badRequest("The photo's SHA-256 doesn't match its address.")
    }
    guard let size = JPEG.size(jpeg) else {
      throw APIError.badRequest("The photo isn't a JPEG.")
    }
    guard max(size.width, size.height) <= SyncLimits.photoEdge else { throw APIError.tooLarge }
    try photos.save(jpeg, address: address)
    return Response(status: .noContent)
  }

  func download(_ request: Request, context: ServerContext) async throws -> Response {
    let address = try Self.address(context)
    if store.feeds.haveRule {
      // The same answer for a photo the member's feed doesn't carry as for one the server lacks.
      let feed = try context.feed(of: store.feeds)
      guard try await store.read({ try await $0.carriesPhoto(address, in: feed) }) else {
        throw APIError.notFound
      }
    }
    guard let jpeg = try photos.read(address) else { throw APIError.notFound }
    return Response(
      status: .ok,
      headers: [
        .contentType: "image/jpeg",
        .eTag: "\"\(address)\"",
        .cacheControl: "private, max-age=31536000, immutable",
      ],
      body: .init(byteBuffer: ByteBuffer(bytes: jpeg))
    )
  }

  private static func address(_ context: ServerContext) throws -> String {
    guard let address = context.parameters.get("address"), PhotoAddress.isValid(address) else {
      throw APIError.badRequest("The photo address is malformed.")
    }
    return address
  }
}

enum JPEG {
  // The pixel size in a JPEG's frame header, or nil when the bytes don't hold one before the
  // image data.
  static func size(_ bytes: [UInt8]) -> (width: Int, height: Int)? {
    guard bytes.count > 2, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
    var index = 2
    while index < bytes.count {
      guard bytes[index] == 0xFF else { return nil }
      // Any number of 0xFF fill bytes may precede a marker.
      while index < bytes.count, bytes[index] == 0xFF { index += 1 }
      guard index < bytes.count else { return nil }
      let marker = bytes[index]
      index += 1
      switch marker {
      case 0x01, 0xD0...0xD7:
        // Markers without a segment.
        continue
      case 0xD8, 0xD9, 0xDA:
        // Another start of image, the end of the image, or its data before a frame header.
        return nil
      default:
        break
      }
      guard index + 1 < bytes.count else { return nil }
      let length = Int(bytes[index]) << 8 | Int(bytes[index + 1])
      guard length >= 2, index + length <= bytes.count else { return nil }
      if frameHeaders.contains(marker) {
        guard length >= 7 else { return nil }
        let height = Int(bytes[index + 3]) << 8 | Int(bytes[index + 4])
        let width = Int(bytes[index + 5]) << 8 | Int(bytes[index + 6])
        guard width > 0, height > 0 else { return nil }
        return (width, height)
      }
      index += length
    }
    return nil
  }

  // The start-of-frame markers, which every coding process uses, leaving out DHT, JPG, and DAC.
  private static let frameHeaders: Set<UInt8> = [
    0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF,
  ]
}
