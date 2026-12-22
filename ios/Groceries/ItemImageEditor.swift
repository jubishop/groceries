import AVFoundation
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
      .navigationDestination(item: $model.chooser) { ArtChooserView(model: $0) }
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
    } else if model.source == .camera {
      CameraView { picture in
        guard let picture else {
          model.cancelPhoto()
          return
        }
        Task { await model.open { picture } }
      }
      .ignoresSafeArea()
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
  @GestureState private var gesturing = false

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
        }
        .frame(width: proxy.size.width, height: proxy.size.height)
        .clipped()
        .contentShape(.rect)
        .gesture(gesture(side: side))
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
    // A gesture the system cuts off keeps the crop where it left it.
    .onChange(of: gesturing) { _, gesturing in
      if !gesturing { model.settle() }
    }
  }

  private func gesture(side: CGFloat) -> some Gesture {
    SimultaneousGesture(DragGesture(minimumDistance: 1), MagnifyGesture())
      .updating($gesturing) { _, gesturing, _ in gesturing = true }
      .onChanged { value in
        model.follow(
          zoom: Double(value.second?.magnification ?? 1),
          right: (value.first?.translation.width ?? 0) / side,
          down: (value.first?.translation.height ?? 0) / side
        )
      }
  }
}

// The Clip Art screen: the model's picks for the item, then every drawing by category, which a
// search narrows by name, synonym, and category.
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
      if model.categories.isEmpty { ContentUnavailableView.search(text: model.query) }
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
          // Lets UI tests' audits tell a drawing from text, whose contrast they check.
          .accessibilityIdentifier("Drawing")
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
