import SwiftUI

/// The pictures of a thread on the whole screen. The one the user pressed grows from its place in
/// the conversation, and goes back there when it is pulled away.
struct GalleryView: View {
    @Environment(\.pictures) private var pictures
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(Space.self) private var space
    let layout: SpaceLayout
    /// The picture the user pressed, that flies between the conversation and the screen.
    @State private var flying: UIImage?
    @State private var opened: PictureSource?
    @State private var phase = Phase.opening
    @State private var pull = CGSize.zero
    @State private var shared: UIImage?
    @State private var showsChrome = true

    private enum Phase { case opening, open, closing }

    var body: some View {
        if let gallery = space.gallery {
            ZStack {
                Color.black.opacity(phase == .closing || phase == .opening && flying == nil ? 0 : 1 - min(0.6, abs(pull.height) / 500))
                pages(gallery)
                    .opacity(phase == .open ? 1 : 0)
                    .offset(pull)
                    .scaleEffect(1 - min(0.25, abs(pull.height) / 1400))
                if phase != .open, let flying {
                    let frame = phase == .closing ? gallery.origin : fitted(flying.size)
                    Image(uiImage: flying)
                        .resizable()
                        // Where it comes from can show only its middle.
                        .scaledToFill()
                        .frame(width: frame.width, height: frame.height)
                        .clipShape(.rect(cornerRadius: phase == .closing ? 14 : 0, style: .continuous))
                        .position(x: frame.midX, y: frame.midY)
                        .offset(pull)
                        .scaleEffect(1 - min(0.25, abs(pull.height) / 1400))
                }
                chrome(gallery).opacity(showsChrome && phase == .open && pull == .zero ? 1 : 0)
            }
            .animation(.smooth(duration: 0.2), value: showsChrome)
            .environment(\.colorScheme, .dark)
            .task { await open(gallery) }
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { close() }
        }
    }

    private func pages(_ gallery: Gallery) -> some View {
        TabView(selection: Binding { gallery.current } set: { space.gallery?.current = $0 }) {
            ForEach(gallery.pictures) { picture in
                PicturePage(source: picture.source, margins: margins, onTap: { showsChrome.toggle() }, onPull: { pull = $0 }, onRelease: release)
                    .tag(picture.source)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .task(id: gallery.current) { shared = await pictures?.picture(gallery.current, maxPixels: 6000) }
    }

    private func chrome(_ gallery: Gallery) -> some View {
        let index = gallery.pictures.firstIndex { $0.source == gallery.current } ?? 0
        return VStack {
            HStack {
                BarButton(title: "Fermer", symbol: "xmark", action: close)
                Spacer()
                if gallery.pictures.count > 1 {
                    Text("\(index + 1) sur \(gallery.pictures.count)")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 36)
                        .glassEffect(.regular, in: .capsule)
                }
                Spacer()
                if let shared {
                    ShareLink(item: Image(uiImage: shared), preview: SharePreview(gallery.pictures[index].caption, image: Image(uiImage: shared))) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(Color.ink)
                            .frame(width: SpaceLayout.bar, height: SpaceLayout.bar)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Partager")
                } else {
                    Color.clear.frame(width: SpaceLayout.bar, height: SpaceLayout.bar)
                }
            }
            Spacer()
            if !gallery.pictures[index].caption.isEmpty {
                Text(gallery.pictures[index].caption)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .rect(cornerRadius: 18, style: .continuous))
                    .padding(.trailing, SpaceLayout.bar + 10)
                    .frame(maxWidth: .infinity, minHeight: SpaceLayout.bar, alignment: .leading)
            }
        }
        .padding(.horizontal, SpaceLayout.edge)
        .padding(.top, layout.top)
        .padding(.bottom, layout.barBottom)
    }

    private func open(_ gallery: Gallery) async {
        phase = .closing
        opened = gallery.current
        flying = await pictures?.picture(gallery.current, maxPixels: 1400)
        withAnimation(reduceMotion ? nil : Space.spring) { phase = .opening } completion: { phase = .open }
    }

    private func release(_ velocity: CGFloat) {
        if abs(pull.height) > 110 || abs(velocity) > 900 { close() } else { withAnimation(Space.spring) { pull = .zero } }
    }

    private func close() {
        guard let gallery = space.gallery else { return }
        // Another picture has no place on screen to go back to.
        if gallery.current != opened || flying == nil || reduceMotion {
            withAnimation(.smooth(duration: 0.25)) { space.gallery = nil }
            return
        }
        phase = .opening
        withAnimation(Space.spring) { (phase, pull) = (.closing, .zero) } completion: { space.gallery = nil }
    }

    /// What the buttons and the caption take above and below the picture.
    private var margins: UIEdgeInsets {
        UIEdgeInsets(top: layout.top + SpaceLayout.bar + 12, left: 0, bottom: layout.barBottom + SpaceLayout.bar + 12, right: 0)
    }

    private func fitted(_ size: CGSize) -> CGRect {
        let free = CGRect(origin: .zero, size: layout.size).inset(by: margins)
        let scale = min(free.width / size.width, free.height / size.height)
        let width = size.width * scale, height = size.height * scale
        return CGRect(x: free.midX - width / 2, y: free.midY - height / 2, width: width, height: height)
    }
}
