import SwiftUI

/// What is said, word after word, with the threads it is about. The words being said stay on
/// screen, and the older ones go up. Pulled down, it goes back to the start of the call.
struct CaptionsView: View {
    @Environment(Space.self) private var space
    private static let fade: CGFloat = 44
    let captions: Captions
    /// Stays true for the rest of the call: what leaves the screen does not come back under the words.
    @Binding var isFull: Bool
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(captions.turns) { turn in
                    let isNow = turn.id == captions.last?.id || !isAtEnd
                    // Older, T3's words are paler, but still read in the sun. The user's are pale enough.
                    CaptionLine(turn: turn).equatable().opacity(isNow || turn.speaker == .user ? 1 : 0.75)
                    ForEach(turn.threads, id: \.self) { NamedThread(id: $0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, Self.fade)
            .padding(.bottom, 10)
            .animation(.smooth(duration: 0.4), value: isAtEnd)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .defaultScrollAnchor(.top, for: .alignment)
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.containerSize.height } action: { _, isLonger in
            if isLonger { isFull = true }
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
            if isAtEnd { withAnimation(.smooth(duration: 0.45)) { position.scrollTo(edge: .bottom) } }
        }
        .onScrollPhaseChange { _, phase, context in
            // Only a finger leaves the words being said.
            guard phase != .animating else { return }
            isAtEnd = context.geometry.visibleRect.maxY > context.geometry.contentSize.height - 30
            space.readsBack = !isAtEnd
        }
        .onDisappear { space.readsBack = false }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                Color.black
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !isAtEnd {
                Button("Revenir à ce qui se dit", systemImage: "arrow.down") {
                    (isAtEnd, space.readsBack) = (true, false)
                    withAnimation(.smooth(duration: 0.45)) { position.scrollTo(edge: .bottom) }
                }
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.ink)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .padding(.trailing, SpaceLayout.edge)
                .padding(.bottom, 6)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: isAtEnd)
    }
}

private struct CaptionLine: View, Equatable {
    let turn: Captions.Turn

    nonisolated static func == (left: CaptionLine, right: CaptionLine) -> Bool { left.turn == right.turn }

    var body: some View {
        DryingText(letters: turn.text.count, isWritten: !turn.open) { ink, now in
            Text(turn.text).textRenderer(InkRenderer(ink: ink, now: now))
        }
        .font(.title2.weight(.semibold))
        .foregroundStyle(turn.speaker == .assistant ? Color.ink : Color.yours)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("\(turn.speaker == .assistant ? "T3" : "Toi") : \(turn.text)")
    }
}

/// A text whose letters dry as they come. It is drawn again only while some are wet.
struct DryingText<Content: View>: View {
    let letters: Int
    /// All of it was there before it came on screen.
    let isWritten: Bool
    @ViewBuilder let content: (FreshInk, Date) -> Content
    @State private var ink = FreshInk()

    var body: some View {
        TimelineView(.explicit(ink.frames)) { context in content(ink, context.date) }
            .onChange(of: letters, initial: true) { old, new in
                ink.take(new, at: old == new && isWritten ? .distantPast : .now)
            }
    }
}

/// Each letter comes out of a blur. They never move.
private struct InkRenderer: TextRenderer {
    let ink: FreshInk
    let now: Date

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var letter = 0
        for line in layout {
            for run in line {
                for glyph in run {
                    let dryness = ink.dryness(of: letter, at: now)
                    letter += 1
                    guard dryness < 1 else {
                        context.draw(glyph)
                        continue
                    }
                    var wet = context
                    wet.opacity = dryness
                    wet.addFilter(.blur(radius: 5 * (1 - dryness)))
                    wet.draw(glyph)
                }
            }
        }
    }
}

/// A thread the assistant acted on or talked about, to open it.
private struct NamedThread: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    let id: String

    var body: some View {
        if let thread = store.thread(id) {
            Button { space.open(store.open(id)) } label: {
                HStack(spacing: 10) {
                    Knot(id: id, state: thread.state).frame(width: 24, height: 24)
                    Text(thread.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(1)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSoft)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("Ouvrir \(thread.title). \(thread.state.label)")
            .transition(.scale(scale: 0.7, anchor: .leading).combined(with: .opacity))
        }
    }
}

extension AttributedString {
    /// The letters that are still wet are pale.
    func drying(_ ink: FreshInk, at now: Date, _ color: Color) -> AttributedString {
        var text = self
        for (letter, place) in characters.indices.enumerated() {
            let dryness = ink.dryness(of: letter, at: now)
            guard dryness < 1 else { continue }
            text[place..<text.characters.index(after: place)].swiftUI.foregroundColor = color.opacity(dryness)
        }
        return text
    }
}
