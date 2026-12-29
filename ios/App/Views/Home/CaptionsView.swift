import SwiftUI

/// What is said, word after word. It starts under the orb; once it is long, the words being said
/// stay on screen and the older ones fade away above.
struct CaptionsView: View {
    private static let fade: CGFloat = 32
    let captions: Captions

    var body: some View {
        EndInView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(captions.turns.suffix(3)) { turn in
                    CaptionLine(turn: turn, isLast: turn.id == captions.last?.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, Self.fade)
        }
        .clipped()
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                Color.black
            }
        }
        .animation(.smooth(duration: 0.25), value: captions.turns.count)
    }
}

/// Fills its place from the top, and shows the end of what is too long for it.
private struct EndInView: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let whole = ProposedViewSize(width: bounds.width, height: nil)
        let height = subviews[0].sizeThatFits(whole).height
        subviews[0].place(at: CGPoint(x: bounds.minX, y: min(bounds.minY, bounds.maxY - height)), proposal: whole)
    }
}

private struct CaptionLine: View {
    let turn: Captions.Turn
    let isLast: Bool

    var body: some View {
        let color = turn.speaker == .assistant ? Color.ink : Color.yours
        Text(turn.open ? AttributedString(turn.text).fadingIn(color) : AttributedString(turn.text))
            .font(isLast ? .title2.weight(.semibold) : .body)
            .contentTransition(.opacity)
            .foregroundStyle(color)
            .opacity(isLast ? 1 : 0.7)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("\(turn.speaker == .assistant ? "T3" : "Toi") : \(turn.text)")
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
