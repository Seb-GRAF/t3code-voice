import PhotosUI
import SwiftUI

/// The ways to add photos to what the user writes: the camera, the library, and the clipboard.
struct AddPhotos: View {
    /// No more than this fits in one message.
    static let most = 4
    @Binding var photos: [Photo]
    @Binding var opened: Origin?
    @State private var clipboard: Int?
    /// The picture that the user pasted already.
    @State private var pasted: Int?

    enum Origin { case camera, library }

    @Environment(ThreadStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        HStack(spacing: 6) {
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
            .accessibilityLabel("Ajouter une photo")
            if clipboard != nil, clipboard != pasted {
                // Apple's own button: iOS does not ask each time.
                PasteButton(supportedContentTypes: [.image]) { providers in
                    pasted = clipboard
                    photos += providers.prefix(Self.most - photos.count).map { provider in store.photo { await provider.imageData() } }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .tint(Color.yours)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .disabled(photos.count >= Self.most)
        .opacity(photos.count < Self.most ? 1 : 0.4)
        .onAppear(perform: lookAtClipboard)
        .onChange(of: scenePhase) { if scenePhase == .active { lookAtClipboard() } }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in lookAtClipboard() }
        .animation(.snappy(duration: 0.25), value: clipboard)
        .animation(.snappy(duration: 0.25), value: pasted)
    }

    private func lookAtClipboard() {
        clipboard = UIPasteboard.general.hasImages ? UIPasteboard.general.changeCount : nil
    }
}

private extension NSItemProvider {
    func imageData() async -> Data? {
        await withCheckedContinuation { continuation in
            _ = loadDataRepresentation(for: .image) { data, _ in continuation.resume(returning: data) }
        }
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
            ForEach(photos) { photo in
                let place = photos.firstIndex(of: photo).map { $0 + 1 } ?? 0
                PhotoTile(photo: photo, onOpen: { onOpen(photo, $0) }) {
                    photo.discard()
                    photos.removeAll { $0 == photo }
                }
                .accessibilityLabel("Photo \(place) sur \(photos.count)")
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

/// How far a photo is on its way: a thread of silk goes around it, and leaves once T3 has it.
struct PhotoSilk: View {
    let photo: Photo
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            Outline(cornerRadius: cornerRadius)
                .trim(from: 0, to: photo.hasArrived ? 1 : photo.sent)
                .stroke(Color.yours, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
                .animation(.easeOut(duration: 0.5), value: photo.sent)
                .opacity(photo.hasArrived ? 0 : 1)
                .animation(.easeOut(duration: 0.35).delay(0.45), value: photo.hasArrived)
            if let symbol {
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .frame(width: 30, height: 30)
                    .background(Color.ground.opacity(0.85), in: .circle)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: symbol)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var symbol: String? {
        switch photo.state {
        case .leaving, .arrived: nil
        case .waiting: "wifi.slash"
        case .refused: "exclamationmark"
        }
    }

    /// Starts in the middle of the top, like a clock.
    private struct Outline: Shape {
        let cornerRadius: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            for (corner, end) in [
                (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY)),
                (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY)),
                (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)),
                (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY)),
            ] {
                path.addArc(tangent1End: corner, tangent2End: end, radius: cornerRadius)
                path.addLine(to: end)
            }
            return path
        }
    }
}

extension Photo {
    /// What VoiceOver says of it.
    var stateLabel: String {
        switch state {
        case .leaving: "En route"
        case .waiting: "Attend le réseau"
        case .arrived: "Prête"
        case .refused: "N'a pas pu partir"
        }
    }
}
