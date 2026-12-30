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
                    CaptionLine(turn: turn).equatable().opacity(isNow ? 1 : 0.42)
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
        .overlay(alignment: .bottom) {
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
        let length = Double(turn.text.count)
        Text(turn.text)
            .font(.title2.weight(.semibold))
            .foregroundStyle(turn.speaker == .assistant ? Color.ink : Color.yours)
            .textRenderer(DryingInk(written: turn.open ? length : length + DryingInk.wet))
            .animation(.smooth(duration: 0.6), value: length)
            .animation(.smooth(duration: 0.6), value: turn.open)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("\(turn.speaker == .assistant ? "T3" : "Toi") : \(turn.text)")
    }
}

/// The letters come one after the other, each from a blur, like ink that dries. They never move
/// once they can be read.
private struct DryingInk: TextRenderer {
    /// How many letters are still drying.
    static let wet = 10.0
    var written: Double

    var animatableData: Double {
        get { written }
        set { written = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var letter = 0.0
        for line in layout {
            for run in line {
                for glyph in run {
                    let dry = min(1, max(0, (written - letter) / Self.wet))
                    letter += 1
                    guard dry < 1 else {
                        context.draw(glyph)
                        continue
                    }
                    var wet = context
                    wet.opacity = dry
                    wet.addFilter(.blur(radius: 5 * (1 - dry)))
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
    /// The last letters of a text being written come in like ink that dries.
    func fadingIn(_ color: Color) -> AttributedString {
        var text = self
        let length = 14
        var end = text.endIndex
        for step in 0..<length where end > text.startIndex {
            let start = text.index(beforeCharacter: end)
            text[start..<end].swiftUI.foregroundColor = color.opacity(0.15 + 0.85 * Double(step) / Double(length))
            end = start
        }
        return text
    }
}
