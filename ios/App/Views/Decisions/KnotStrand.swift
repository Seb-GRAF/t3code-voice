import SwiftUI

/// What is left to decide: one knot of silk for each card, on one strand. An answer undoes its knot.
struct KnotStrand: View {
    @Environment(\.hasArrived) private var hasArrived
    let ids: [String]
    /// More than these would not fit next to each other.
    private static let limit = 7

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ids.prefix(Self.limit), id: \.self) { id in
                let isFront = id == ids.first
                Color.clear
                    .frame(width: isFront ? 62 : 34, height: 44)
                    .transition(Tying(id: id, isFront: isFront, delay: Double(ids.firstIndex(of: id)!) * 0.06))
            }
            if ids.count > Self.limit {
                Text("+\(ids.count - Self.limit)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.yours)
                    .padding(.leading, 4)
                    .contentTransition(.numericText())
            } else {
                Capsule()
                    .fill(LinearGradient(colors: [.yours.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(height: KnottedSilk.width)
            }
        }
        // The next knot comes once the one before it is undone.
        .animation(Space.spring.delay(0.24), value: ids)
        .mask(alignment: .leading) { Rectangle().padding(.vertical, -20).scaleEffect(x: hasArrived ? 1 : 0, anchor: .leading) }
        .animation(.easeOut(duration: 0.5), value: hasArrived)
        .accessibilityElement()
        .accessibilityLabel(ids.count == 1 ? "Une décision" : "\(ids.count) décisions")
    }
}

/// Draws the knot, because SwiftUI no longer updates a view that leaves, only its transition.
private struct Tying: Transition {
    let id: String
    let isFront: Bool
    /// When they all come, each knot ties itself after the one before.
    let delay: Double

    func body(content: Content, phase: TransitionPhase) -> some View {
        let leaves = phase == .didDisappear
        content
            .overlay {
                KnottedSilk(id: id, size: isFront ? 36 : 20, delay: delay, tied: phase.isIdentity ? 1 : 0)
                    // While its card goes into it.
                    .animation(.spring(duration: 0.38).delay(leaves ? 0.08 : 0), value: phase.isIdentity)
            }
            .opacity(leaves ? 0 : isFront ? 1 : 0.6)
            .animation(leaves ? .easeIn(duration: 0.16).delay(0.32) : nil, value: leaves)
    }
}

/// A piece of the strand with one knot in the middle.
private struct KnottedSilk: View {
    static let width: CGFloat = 1.9
    @Environment(\.hasArrived) private var hasArrived
    let id: String
    let size: CGFloat
    let delay: Double
    /// 1 for a knot, 0 for the straight silk it is made of.
    let tied: CGFloat

    var body: some View {
        let tied = hasArrived ? tied : 0
        ZStack {
            Ends(id: id, size: size, tied: tied).stroke(Color.yours.opacity(0.35), lineWidth: Self.width)
            Loop(id: id, size: size, tied: tied)
                .stroke(Color.yours.opacity(0.35 + 0.65 * tied), style: StrokeStyle(lineWidth: Self.width, lineCap: .round, lineJoin: .round))
        }
        .animation(.spring(duration: 0.6, bounce: 0.25).delay(0.12 + delay), value: hasArrived)
    }

    /// The loop of the knot, whose silk goes straight from one end to the other when it is undone.
    private struct Loop: Shape {
        let id: String
        var size: CGFloat
        var tied: CGFloat
        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(size, tied) }
            set { (size, tied) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            let loop = KnotLoop(id: id).points(in: CGRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size))
            let left = rect.midX - Knot.silk(of: id, size: size, toward: CGVector(dx: -1, dy: 0))
            let right = rect.midX + Knot.silk(of: id, size: size, toward: CGVector(dx: 1, dy: 0))
            // From the point where the strand arrives, once around, and back to it.
            let first = loop.indices.min { hypot(loop[$0].x - left, loop[$0].y - rect.midY) < hypot(loop[$1].x - left, loop[$1].y - rect.midY) }!
            let turn = loop[first...] + loop[...first]
            var path = Path()
            path.addLines(turn.enumerated().map { step, point in
                let straight = left + (right - left) * CGFloat(step) / CGFloat(turn.count - 1)
                return CGPoint(x: straight + (point.x - straight) * tied, y: rect.midY + (point.y - rect.midY) * tied)
            })
            return path
        }
    }

    /// The strand on both sides of the loop. It hangs a little.
    private struct Ends: Shape {
        let id: String
        var size: CGFloat
        var tied: CGFloat
        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(size, tied) }
            set { (size, tied) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            let left = rect.midX - Knot.silk(of: id, size: size, toward: CGVector(dx: -1, dy: 0))
            let right = rect.midX + Knot.silk(of: id, size: size, toward: CGVector(dx: 1, dy: 0))
            var path = Path()
            for (start, end) in [(rect.minX, left), (right, rect.maxX)] {
                path.move(to: CGPoint(x: start, y: rect.midY))
                path.addQuadCurve(
                    to: CGPoint(x: end, y: rect.midY),
                    control: CGPoint(x: (start + end) / 2, y: rect.midY + 6 * tied)
                )
            }
            return path
        }
    }
}
