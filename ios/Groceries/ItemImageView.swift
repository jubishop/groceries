import ClipArt
import GroceriesKit
import SwiftUI

extension Bundle {
  // ClipArt.bundle, which the Bundle Clip Art build phase makes: the catalog and its drawings.
  static let clipArt: Bundle = {
    guard let url = main.url(forResource: "ClipArt", withExtension: "bundle"),
      let bundle = Bundle(url: url)
    else { fatalError("The build has no clip art") }
    return bundle
  }()

  func url(_ name: String) -> URL { bundleURL.appending(path: name) }
}

// An item's image in a square `side` points wide: its photo when it has one, and its drawing
// otherwise. It says nothing to VoiceOver, since the item's name beside it already does.
struct ItemImageView: View {
  // Its size in a list's rows, where the drawings are made to read.
  static let rowSide = 40.0

  let image: ItemImage
  let side: CGFloat
  @Environment(ItemImages.self) private var images

  var body: some View {
    if let address = image.photo {
      PhotoView(address: address, side: side, images: images)
        // A changed photo starts over rather than showing the last one while it loads.
        .id(address)
    } else {
      ClipArtView(drawing: images.catalog.drawing(image.art), side: side)
    }
  }
}

struct ClipArtView: View {
  let drawing: ClipArtCatalog.Drawing
  let side: CGFloat

  var body: some View {
    Image(decorative: drawing.key, bundle: .clipArt)
      .resizable()
      .scaledToFit()
      .frame(width: side, height: side)
  }
}

// A photo this phone holds, decoded at the size it shows.
private struct PhotoView: View {
  let address: String
  let side: CGFloat
  let images: ItemImages
  @Environment(\.displayScale) private var displayScale
  @State private var loaded: CGImage?

  var body: some View {
    PhotoSquare(photo: loaded ?? images.preview(of: address, side: pixels), side: side)
      .task(id: pixels) { loaded = await images.loadPreview(of: address, side: pixels) }
  }

  private var pixels: Int { Int((side * displayScale).rounded(.up)) }
}

// A square photo with rounded corners, or a plain square while it loads.
struct PhotoSquare: View {
  let photo: CGImage?
  let side: CGFloat

  var body: some View {
    Group {
      if let photo {
        Image(decorative: photo, scale: 1)
          .resizable()
          .scaledToFit()
      } else {
        Color(uiColor: .secondarySystemFill)
      }
    }
    .frame(width: side, height: side)
    .clipShape(.rect(cornerRadius: side / 8))
  }
}
