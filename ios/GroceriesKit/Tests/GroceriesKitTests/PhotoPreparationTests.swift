import AppSync
import AppSyncPhone
import CoreGraphics
import Foundation
import GroceriesSync
import ImageIO
import Testing

@testable import GroceriesKit

struct SquareCropTests {
  @Test(arguments: [
    (900, 600, CGRect(x: 150, y: 0, width: 600, height: 600)),
    (600, 900, CGRect(x: 0, y: 150, width: 600, height: 600)),
    (500, 500, CGRect(x: 0, y: 0, width: 500, height: 500)),
  ])
  func opensCenteredAsLargeAsThePictureAllows(width: Int, height: Int, square: CGRect) {
    #expect(SquareCrop(width: width, height: height).rect == square)
  }

  // Dragging the picture right shows what is left of the square.
  @Test func draggingThePictureMovesTheSquareTheOtherWay() {
    let crop = SquareCrop(width: 900, height: 600)
    #expect(crop.dragged(right: 0.1, down: 0).rect == CGRect(x: 90, y: 0, width: 600, height: 600))
    #expect(crop.dragged(right: -0.1, down: 0).rect.minX == 210)
  }

  @Test(arguments: [(5.0, 0.0), (-5.0, 0.0), (0.0, 5.0), (0.0, -5.0), (5.0, -5.0)])
  func theSquareStaysInsideThePicture(right: Double, down: Double) {
    for zoom in [1.0, 2.0, 5.0] {
      let crop = SquareCrop(width: 900, height: 601).zoomed(by: zoom)
        .dragged(right: right, down: down)
      #expect(CGRect(x: 0, y: 0, width: 900, height: 601).contains(crop.rect))
    }
  }

  @Test func zoomingKeepsTheCenterWithinLimits() {
    let crop = SquareCrop(width: 900, height: 600)
    #expect(crop.zoomed(by: 2).rect == CGRect(x: 300, y: 150, width: 300, height: 300))
    #expect(crop.zoomed(by: 100).zoom == SquareCrop.zooms.upperBound)
    #expect(crop.zoomed(by: 0.1) == crop)
    // Zooming back out from an edge pulls the square back inside.
    let edge = crop.zoomed(by: 3).dragged(right: 5, down: 5)
    #expect(edge.zoomed(by: 0.01).rect == CGRect(x: 0, y: 0, width: 600, height: 600))
  }

  @Test func placesThePictureAroundTheSquare() {
    let crop = SquareCrop(width: 900, height: 600).dragged(right: 0.25, down: 0)
    #expect(crop.placement.width == 1.5)
    #expect(crop.placement.height == 1)
    #expect(crop.placement.right == 0.25)
    #expect(crop.placement.down == 0)
  }
}

struct PhotoPreparationTests {
  // The picture's thirds are red, green, and blue, so a square from its middle third is green.
  @Test func cropsToTheSquare() async throws {
    let picture = try await picture(900, 300)
    let photo = try await PhotoPreparation.photo(
      from: picture,
      cropped: SquareCrop(width: 900, height: 300)
    )
    let image = try #require(await PhotoPreparation.preview(of: photo.jpeg, side: 600))
    #expect(image.width == 300)
    #expect(image.height == 300)
    #expect(try color(image, atX: 0.1) == "green")
    #expect(try color(image, atX: 0.9) == "green")
    #expect(photo.address == PhotoAddress.of(photo.jpeg))

    let left = SquareCrop(width: 900, height: 300).dragged(right: 1, down: 0)
    let red = try await PhotoPreparation.photo(from: picture, cropped: left)
    let redImage = try #require(await PhotoPreparation.preview(of: red.jpeg, side: 600))
    #expect(try color(redImage, atX: 0.5) == "red")
  }

  @Test func fitsTheServersLimits() async throws {
    let picture = try await picture(2_400, 2_000, noise: true)
    let photo = try await PhotoPreparation.photo(
      from: picture,
      cropped: SquareCrop(width: 2_400, height: 2_000)
    )
    #expect(photo.jpeg.count <= SyncLimits.photoBytes)
    let properties = try properties(of: photo.jpeg)
    let width = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
    #expect(width <= SyncLimits.photoEdge)
    #expect(properties[kCGImagePropertyPixelHeight] as? Int == width)
  }

  @Test func keepsASmallPictureItsOwnSize() async throws {
    let photo = try await preparedPhoto()
    #expect(try properties(of: photo.jpeg)[kCGImagePropertyPixelWidth] as? Int == 60)
  }

  // A photo taken with the phone upright is stored sideways, with its orientation beside it.
  @Test func opensAPictureUpright() async throws {
    let sideways = try await file(picture(900, 300), orientation: .right)
    let image = try await PhotoPreparation.open(sideways)
    #expect(image.width == 300)
    #expect(image.height == 900)
    // Turned a quarter clockwise, its left third is at the top.
    #expect(try color(image, atX: 0.5, y: 0.1) == "red")
    #expect(try color(image, atX: 0.5, y: 0.9) == "blue")
  }

  @Test func dropsWhereThePictureWasTaken() async throws {
    let taken = try await file(picture(300, 300))
    #expect(try properties(of: taken)[kCGImagePropertyGPSDictionary] != nil)
    let image = try await PhotoPreparation.open(taken)
    let photo = try await PhotoPreparation.photo(
      from: image,
      cropped: SquareCrop(width: image.width, height: image.height)
    )
    #expect(try properties(of: photo.jpeg)[kCGImagePropertyGPSDictionary] == nil)
  }

  @Test func refusesWhatIsNotAPicture() async {
    await #expect(throws: PhotoPreparation.Failure.unreadable) {
      try await PhotoPreparation.open(Data("not a picture".utf8))
    }
  }
}
