import SwiftUI

/// The mark of a thread: a loop of silk of its own, drawn from its id. Its colour says whose turn
/// it is, light runs along it while the agent works, and it is cut when the run failed.
struct Knot: View {
    let id: String
    let state: ThreadState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let loop = KnotLoop(id: id)
        Group {
            if state == .running, !reduceMotion {
                loop.stroke(Color.theirs.opacity(0.28), style: Self.line).overlay { RunningLight(loop: loop) }
            } else {
                loop
                    .trim(from: 0, to: state == .failed ? 0.72 : 1)
                    .stroke(color, style: Self.line)
            }
        }
        .accessibilityHidden(true)
    }

    /// From the middle of the knot to its silk in one direction, where a strand ties in.
    static func silk(of id: String, size: CGFloat, toward side: CGVector) -> CGFloat {
        KnotLoop(id: id).points(in: CGRect(x: -size / 2, y: -size / 2, width: size, height: size)).reduce(0) { far, point in
            abs(point.x * side.dy - point.y * side.dx) < 1 ? max(far, point.x * side.dx + point.y * side.dy) : far
        }
    }

    fileprivate static let line = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)

    private var color: Color {
        switch state {
        case .waitingForInput, .waitingForApproval: .yours
        case .running: .theirs
        case .failed: .broken
        case .completed, .idle: .inkSoft
        }
    }
}

/// The light that goes round the loop. Core Animation moves it, because SwiftUI would lay the whole
/// screen out again at each frame.
private struct RunningLight: UIViewRepresentable {
    let loop: KnotLoop

    func makeUIView(context: Context) -> LightView { LightView() }

    func updateUIView(_ view: LightView, context: Context) {
        view.loop = loop
        view.setNeedsLayout()
    }

    final class LightView: UIView {
        override class var layerClass: AnyClass { CAShapeLayer.self }
        var loop: KnotLoop?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let loop else { return }
            let light = layer as! CAShapeLayer
            // Twice the loop, so that the light goes past its start.
            let path = loop.path(in: bounds).cgPath.mutableCopy()!
            path.addPath(path.copy()!)
            light.path = path
            light.fillColor = nil
            light.strokeColor = UIColor(Color.theirs).resolvedColor(with: traitCollection).cgColor
            light.lineWidth = Knot.line.lineWidth
            light.lineCap = .round
            light.lineJoin = .round
            guard light.animation(forKey: "light") == nil else { return }
            let start = CABasicAnimation(keyPath: "strokeStart"), end = CABasicAnimation(keyPath: "strokeEnd")
            (start.fromValue, start.toValue) = (0, 0.5)
            (end.fromValue, end.toValue) = (0.15, 0.65)
            let turn = CAAnimationGroup()
            turn.animations = [start, end]
            turn.duration = 2.9
            turn.repeatCount = .infinity
            turn.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            // It goes on after the app comes back.
            turn.isRemovedOnCompletion = false
            light.add(turn, forKey: "light")
        }
    }
}

/// Two turns around the centre added up: a knot with three to seven loops, round or flattened.
private struct KnotLoop: Shape {
    private static let turns: [(CGFloat, CGFloat)] = [(1, 2), (1, 3), (2, 3), (1, 4), (2, 5)]
    private static let depths: [CGFloat] = [1.1, 1.8, 3.6]
    let slow: CGFloat
    let fast: CGFloat
    let depth: CGFloat
    let lean: CGFloat
    let height: CGFloat

    init(id: String) {
        // The same on each launch, which `hashValue` is not.
        let number = id.unicodeScalars.reduce(UInt32(2_166_136_261)) { ($0 ^ $1.value) &* 16_777_619 }
        (slow, fast) = Self.turns[Int(number >> 4 % 5)]
        depth = Self.depths[Int(number >> 12 % 3)]
        lean = CGFloat(number >> 20 % 12) * .pi / 6
        height = number >> 26 % 2 == 0 ? 1 : 0.72
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines(points(in: rect))
        path.closeSubpath()
        return path
    }

    func points(in rect: CGRect) -> [CGPoint] {
        let radius = (min(rect.width, rect.height) / 2 - 1) / (1 + depth)
        return (0...160).map { step in
            let angle = CGFloat(step) / 160 * 2 * .pi
            let x = radius * (sin(slow * angle + lean) + depth * sin(fast * angle - lean))
            let y = radius * (cos(slow * angle + lean) - depth * cos(fast * angle - lean)) * height
            return CGPoint(
                x: rect.midX + x * cos(lean) - y * sin(lean),
                y: rect.midY + x * sin(lean) + y * cos(lean)
            )
        }
    }
}
