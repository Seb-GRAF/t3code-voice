import PhotosUI
import SwiftUI

/// The ways to add photos to what the user writes. They can also paste one into the text field.
struct AddPhotos: View {
    /// What opens over the app.
    enum Origin { case camera, library }

    /// No more than this fits over the text.
    static let most = 4
    let count: Int
    @Binding var opened: Origin?

    var body: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Prendre une photo", systemImage: "camera") { opened = .camera }
            }
            Button("Choisir des photos", systemImage: "photo.on.rectangle") { opened = .library }
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(Color.ink)
                .frame(width: 40, height: 40)
                .background(Color.ink.opacity(0.05), in: .circle)
                .contentShape(.circle.inset(by: -4))
        }
        .menuOrder(.fixed)
        .disabled(count >= Self.most)
        .opacity(count < Self.most ? 1 : 0.4)
        .accessibilityLabel("Ajouter une photo")
    }
}

struct PastedPicture: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { PastedPicture(data: $0) }
    }
}

extension View {
    /// « Coller » in the menu of the text field. Before iOS 27, a field takes only text.
    @ViewBuilder
    func onPastedPictures(perform action: @escaping ([PastedPicture]) -> Void) -> some View {
        if #available(iOS 27, *) { pasteDestination(action: action) } else { self }
    }
}

/// The camera and the library over the app, for the field that opened them.
struct PhotoOrigins: ViewModifier {
    @Environment(ThreadStore.self) private var store
    @Binding var photos: [Photo]
    @Binding var opened: AddPhotos.Origin?
    @State private var chosen: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: shows(.camera)) {
                CameraView { image in
                    opened = nil
                    if let image { photos.append(store.photo { await image.data() }) }
                }
                .ignoresSafeArea()
            }
            .photosPicker(
                isPresented: shows(.library),
                selection: $chosen,
                maxSelectionCount: max(1, AddPhotos.most - photos.count),
                selectionBehavior: .ordered,
                matching: .images
            )
            .onChange(of: chosen) { _, items in
                photos += items.map { item in store.photo { try? await item.loadTransferable(type: Data.self) } }
                chosen = []
            }
    }

    private func shows(_ origin: AddPhotos.Origin) -> Binding<Bool> {
        Binding { opened == origin } set: { if !$0, opened == origin { opened = nil } }
    }
}

private extension UIImage {
    nonisolated func data() async -> Data? { jpegData(compressionQuality: 0.95) }
}

private struct CameraView: UIViewControllerRepresentable {
    /// Nil when the user took none.
    let onEnd: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ camera: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onEnd: onEnd) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let onEnd: (UIImage?) -> Void

        init(onEnd: @escaping (UIImage?) -> Void) {
            self.onEnd = onEnd
        }

        func imagePickerController(
            _ camera: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            onEnd(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ camera: UIImagePickerController) {
            onEnd(nil)
        }
    }
}

/// The photos of the message that the user writes, over its text.
struct PhotosInField: View {
    @Binding var photos: [Photo]
    let onOpen: (Photo, CGRect) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(photos.enumerated()), id: \.element) { index, photo in
                PhotoTile(photo: photo, onOpen: { onOpen(photo, $0) }) {
                    photo.discard()
                    photos.removeAll { $0 == photo }
                }
                .accessibilityLabel("Photo \(index + 1) sur \(photos.count)")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PhotoTile: View {
    @Environment(\.pictures) private var pictures
    @Environment(Space.self) private var space
    let photo: Photo
    let onOpen: (CGRect) -> Void
    let onRemove: () -> Void
    @State private var image: UIImage?
    @State private var frame = CGRect.zero

    var body: some View {
        let source = PictureSource.photo(photo)
        Button { onOpen(frame) } label: {
            Color.ink.opacity(0.05)
                .overlay {
                    if let image = image ?? pictures?.ready(source, maxPixels: PictureView.pixels) {
                        Image(uiImage: image).resizable().scaledToFill()
                    }
                }
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 64)
        }
        .buttonStyle(.plain)
        .opacity(space.gallery?.current == source ? 0 : 1)
        .overlay { PhotoSilk(photo: photo, cornerRadius: 14) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { new in
            frame = new
            // The keyboard went away under the photo that fills the screen.
            if space.gallery?.current == source { space.gallery?.origin = new }
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.ground)
                    .frame(width: 22, height: 22)
                    .background(Color.ink, in: .circle)
                    .contentShape(.circle.inset(by: -9))
            }
            .buttonStyle(.plain)
            .offset(x: 8, y: -8)
        }
        .task {
            image = await pictures?.picture(source, maxPixels: PictureView.pixels)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(photo.stateLabel)
        .accessibilityAddTraits([.isImage, .isButton])
        .accessibilityAction { onOpen(frame) }
        .accessibilityAction(named: "Enlever", onRemove)
    }
}
