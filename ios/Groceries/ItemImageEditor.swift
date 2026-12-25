import AVFoundation
import ClipArt
import GroceriesKit
import PhotosUI
import SwiftUI

// An item's image in its form, with a menu that changes it: another drawing, a photo from the camera
// or library, which goes through the crop screen, or no photo, which shows the drawing again. The
// form opens those screens with `itemImageScreens`.
struct ItemImageSection: View {
  let model: ItemImageModel
  // The item's name as the form has it, which the Clip Art screen suggests drawings for.
  let name: String
  @Environment(ItemImages.self) private var images

  // Large enough to tell one product from another, and small enough to leave the fields below it on
  // the screen.
  private static let side = 112.0

  var body: some View {
    Section {
      HStack(spacing: 16) {
        image
          .overlay {
            if model.opening { ProgressView() }
          }
          .accessibilityElement()
          .accessibilityAddTraits(.isImage)
          .accessibilityLabel("Image")
          .accessibilityValue(description)
        menu
      }
    }
  }

  @ViewBuilder private var image: some View {
    switch model.shown {
    case .new(let photo): PhotoSquare(photo: photo, side: Self.side)
    case .saved(let image): ItemImageView(image: image, side: Self.side)
    }
  }

  private var description: String {
    switch model.shown {
    case .new: "Photo"
    case .saved(let image):
      image.photo == nil ? "Clip art, \(images.catalog.drawing(image.art).name)" : "Photo"
    }
  }

  private var menu: some View {
    Menu {
      if model.hasPhoto {
        Button("Remove Photo", systemImage: "trash", role: .destructive) { model.removePhoto() }
      } else {
        Button("Choose Clip Art", systemImage: "square.grid.3x3") {
          endEditing()
          model.chooseArt(for: name, from: images)
        }
      }
      if UIImagePickerController.isSourceTypeAvailable(.camera) {
        Button("Take Photo", systemImage: "camera", action: takePhoto)
      }
      Button("Choose Photo", systemImage: "photo.on.rectangle", action: choosePhoto)
    } label: {
      Text("Change Image")
        .multilineTextAlignment(.leading)
        .frame(minHeight: 44)
    }
    .disabled(model.opening)
  }

  private func takePhoto() {
    endEditing()
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .denied, .restricted:
      model.failure = "Groceries can't use the camera. Allow it in the Settings app, under Privacy."
    default:
      // The system asks for permission the first time.
      model.source = .camera
    }
  }

  private func choosePhoto() {
    endEditing()
    if let sample = images.samplePicture {
      Task { await model.open { sample } }
    } else {
      model.source = .library
    }
  }
}

extension View {
  // Opens an item form's image screens: Clip Art above the form, and the library, camera, and crop
  // screens over it.
  func itemImageScreens(_ model: ItemImageModel) -> some View {
    modifier(ItemImageScreens(model: model))
  }
}

private struct ItemImageScreens: ViewModifier {
  @Bindable var model: ItemImageModel
  @State private var picked: PhotosPickerItem?

  func body(content: Content) -> some View {
    content
      .navigationDestination(item: $model.chooser) { chooser in
        ArtChooserView(model: chooser)
          .recordsScreen(.clipArt, in: model.screens)
      }
      .photosPicker(isPresented: choosingPhoto, selection: $picked, matching: .images)
      .onChange(of: picked) { _, item in
        guard let item else { return }
        picked = nil
        Task { await model.open { try await item.loadTransferable(type: Data.self) } }
      }
      .fullScreenCover(isPresented: framingPhoto) { photoScreen }
      .failureAlert($model.failure)
  }

  // The camera's screen turns into the crop screen in place, so neither waits for the other to close.
  @ViewBuilder private var photoScreen: some View {
    if let crop = model.crop {
      PhotoCropView(model: crop) { model.cancelPhoto() }
        .recordsScreen(.crop, in: model.screens)
    } else if model.source == .camera {
      CameraView { picture in
        guard let picture else {
          model.cancelPhoto()
          return
        }
        Task { await model.open { picture } }
      }
      .ignoresSafeArea()
      .recordsScreen(.camera, in: model.screens)
    } else {
      // While the last screen closes.
      Color.black
        .ignoresSafeArea()
    }
  }

  private var choosingPhoto: Binding<Bool> {
    Binding(
      get: { model.source == .library },
      set: { shown in if !shown, model.source == .library { model.source = nil } }
    )
  }

  private var framingPhoto: Binding<Bool> {
    Binding(
      get: { model.source == .camera || model.crop != nil },
      set: { shown in if !shown { model.cancelPhoto() } }
    )
  }
}

// The system's camera, which returns the picture taken, or nil when the person cancels.
private struct CameraView: UIViewControllerRepresentable {
  let onFinish: (Data?) -> Void

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

  final class Coordinator: NSObject, UIImagePickerControllerDelegate,
    UINavigationControllerDelegate
  {
    private let onFinish: (Data?) -> Void

    init(onFinish: @escaping (Data?) -> Void) {
      self.onFinish = onFinish
    }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      let picture = info[.originalImage] as? UIImage
      // Empty data when the camera gives no picture, which the form says it couldn't open.
      onFinish(picture?.jpegData(compressionQuality: 0.95) ?? Data())
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      onFinish(nil)
    }
  }
}

// The crop screen: the picture behind a square, which dragging and pinching move and zoom. It opens
// centered, so Done accepts it as it is.
struct PhotoCropView: View {
  @Bindable var model: PhotoCropModel
  let cancel: () -> Void

  var body: some View {
    NavigationStack {
      GeometryReader { proxy in
        let side = max(min(proxy.size.width, proxy.size.height) - 32, 1)
        let placement = model.crop.placement
        ZStack {
          Color.black
          Image(decorative: model.image, scale: 1)
            .resizable()
            .frame(width: placement.width * side, height: placement.height * side)
            .offset(x: placement.right * side, y: placement.down * side)
          Rectangle()
            .fill(.black.opacity(0.6))
            .overlay {
              Rectangle()
                .frame(width: side, height: side)
                .blendMode(.destinationOut)
            }
            .compositingGroup()
          Rectangle()
            .strokeBorder(.white, lineWidth: 1)
            .frame(width: side, height: side)
          CropGestures(model: model, side: side)
        }
        .frame(width: proxy.size.width, height: proxy.size.height)
        .clipped()
        // Without this, VoiceOver's element, which UI tests find too, takes in the whole picture, past
        // the screen's edges, and changes size as the picture moves.
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("Photo")
        .accessibilityValue("Zoomed to \(Int((model.crop.zoom * 100).rounded())) percent")
        .accessibilityHint("Pinch to zoom and drag to move it.")
        .accessibilityZoomAction { action in
          model.zoom(by: action.direction == .zoomIn ? 1.25 : 0.8)
        }
      }
      .ignoresSafeArea(edges: .bottom)
      .background(.black)
      .navigationTitle("Crop Photo")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark", role: .cancel, action: cancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", systemImage: "checkmark", role: .confirm) {
            Task { await model.finish() }
          }
          .disabled(model.isFinishing)
        }
      }
      .toolbarBackground(.black, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .failureAlert($model.failure)
    }
  }
}

// Moves and zooms the crop screen's picture as fingers drag and pinch. UIKit's recognizers work
// together, while SwiftUI's drag reports nothing during a pinch, and its pinch goes on measuring one
// finger once the other lifts.
struct CropGestures: UIViewRepresentable {
  let model: PhotoCropModel
  // The side of the crop's square, in points.
  let side: CGFloat

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    let coordinator = context.coordinator
    for recognizer in [coordinator.pan, coordinator.pinch] {
      recognizer.addTarget(coordinator, action: #selector(Coordinator.follow(_:)))
      recognizer.delegate = coordinator
      view.addGestureRecognizer(recognizer)
    }
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    context.coordinator.side = side
  }

  func makeCoordinator() -> Coordinator { Coordinator(model: model, side: side) }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    let pan: UIPanGestureRecognizer
    let pinch: UIPinchGestureRecognizer
    var side: CGFloat
    private let model: PhotoCropModel

    init(
      model: PhotoCropModel,
      side: CGFloat,
      pan: UIPanGestureRecognizer = UIPanGestureRecognizer(),
      pinch: UIPinchGestureRecognizer = UIPinchGestureRecognizer()
    ) {
      self.model = model
      self.side = side
      self.pan = pan
      self.pinch = pinch
    }

    @objc func follow(_ recognizer: UIGestureRecognizer) {
      switch recognizer.state {
      case .began, .changed:
        // Before the pan begins, it counts travel that it takes back as it does, which would make the
        // picture jump.
        let drag = pan.state == .possible ? .zero : pan.translation(in: pan.view)
        model.follow(zoom: pinch.scale, right: drag.x / side, down: drag.y / side)
      default:
        // Whether it ended or the system cut it off, the crop stays where it is, and the other
        // recognizer, if it is still going, goes on from there.
        model.settle()
        pan.setTranslation(.zero, in: pan.view)
        pinch.scale = 1
      }
    }

    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      true
    }
  }
}

// The Clip Art screen: the drawings suggested for the item, then every drawing by category, which
// a search narrows by name, synonym, and category.
struct ArtChooserView: View {
  @Bindable var model: ArtChooserModel
  @ScaledMetric(relativeTo: .caption) private var cellWidth = 96.0

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 24) {
        if model.query.isEmpty, !model.suggestions.isEmpty {
          section("Suggested", model.suggestions)
        }
        ForEach(model.categories) { category in
          section(category.name, category.drawings)
        }
      }
      .padding()
    }
    .overlay {
      if model.categories.isEmpty {
        // As `ContentUnavailableView.search(text:)` has it, except its description, which is too pale.
        ContentUnavailableView(
          "No Results for “\(model.query)”",
          systemImage: "magnifyingglass",
          description: Text("Check the spelling or try a new search.").foregroundStyle(.muted)
        )
      }
    }
    .navigationTitle("Clip Art")
    .navigationBarTitleDisplayMode(.inline)
    .searchable(
      text: $model.query,
      placement: .navigationBarDrawer(displayMode: .always),
      prompt: "Search"
    )
    .autocorrectionDisabled()
    .task { await model.suggest() }
  }

  private func section(_ title: String, _ drawings: [ClipArtCatalog.Drawing]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title)
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: cellWidth), spacing: 8, alignment: .top)],
        spacing: 12
      ) {
        ForEach(drawings) { drawing in
          Button {
            endEditing()
            model.choose(drawing)
          } label: {
            cell(drawing)
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(drawing.key == model.chosen ? .isSelected : [])
        }
      }
    }
  }

  private func cell(_ drawing: ClipArtCatalog.Drawing) -> some View {
    VStack(spacing: 4) {
      ClipArtView(drawing: drawing, side: 64)
      Text(drawing.name)
        .font(.caption)
        .multilineTextAlignment(.center)
    }
    .padding(8)
    .frame(maxWidth: .infinity)
    .overlay {
      // An outline, since a fill behind the drawings leaves some short of the contrast audit.
      if drawing.key == model.chosen {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(.tint, lineWidth: 2)
      }
    }
    .contentShape(.rect)
  }
}
