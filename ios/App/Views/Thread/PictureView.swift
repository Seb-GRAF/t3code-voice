import SwiftUI

extension EnvironmentValues {
    @Entry var pictures: PictureLoader?
}

/// A picture in the conversation, at its real proportions. A press opens it on the whole screen.
struct PictureView: View {
    @Environment(\.pictures) private var pictures
    @Environment(Space.self) private var space
    /// Enough for the width of the conversation.
    static let pixels: CGFloat = 1400
    let picture: Picture
    var maxHeight: CGFloat?
    /// Among others, it fills a tile of this size.
    var tile: CGSize?
    let onOpen: (Picture, CGRect) -> Void
    @State private var image: UIImage?
    @State private var isMissing = false
    @State private var frame = CGRect.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image = image ?? pictures?.ready(picture.source, maxPixels: Self.pixels) {
                Button { onOpen(picture, frame) } label: {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: tile == nil ? .fit : .fill)
                        .frame(width: tile?.width, height: tile?.height)
                        .clipShape(.rect(cornerRadius: 14, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.ink.opacity(0.1)) }
                        // The width, so that a tall one takes no more room than it shows.
                        .frame(maxWidth: maxHeight.map { $0 * image.size.width / image.size.height })
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                // It is on the whole screen now, not here any more.
                .opacity(space.gallery?.current == picture.source ? 0 : 1)
                .accessibilityLabel(picture.caption.isEmpty ? "Image" : "Image : \(picture.caption)")
                .accessibilityHint("Ouvre l'image en plein écran")
                .transition(.opacity)
            } else if isMissing {
                Label("Image introuvable sur le Mac", systemImage: "photo.badge.exclamationmark")
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSoft)
                    .padding(16)
                    .background(Color.surface, in: .rect(cornerRadius: 14, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.surface)
                    .frame(width: tile?.width, height: tile?.height ?? 200)
                    .overlay { ProgressView() }
            }
            if !picture.caption.isEmpty, case .file = picture.source {
                Text(picture.caption).font(.footnote).foregroundStyle(Color.inkSoft)
            }
        }
        // It comes in its place, also when the conversation moves to make room for it.
        .geometryGroup()
        .task(id: picture.source) {
            let loaded = await pictures?.picture(picture.source, maxPixels: Self.pixels)
            withAnimation(.smooth(duration: 0.3)) { (image, isMissing) = (loaded, loaded == nil) }
        }
    }
}
