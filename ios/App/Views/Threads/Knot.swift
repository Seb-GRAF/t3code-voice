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
                TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    let start = (time * 0.35).truncatingRemainder(dividingBy: 1)
                    ZStack {
                        loop.stroke(Color.theirs.opacity(0.28), style: Self.line)
                        loop.trim(from: start, to: min(1, start + 0.3)).stroke(Color.theirs, style: Self.line)
                        loop.trim(from: 0, to: max(0, start - 0.7)).stroke(Color.theirs, style: Self.line)
                    }
                }
            } else {
                loop
                    .trim(from: 0, to: state == .failed ? 0.72 : 1)
                    .stroke(color, style: Self.line)
            }
        }
        .accessibilityHidden(true)
    }

    private static let line = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)

    private var color: Color {
        switch state {
        case .waitingForInput, .waitingForApproval: .yours
        case .running: .theirs
        case .failed: .broken
        case .completed, .idle: .inkSoft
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
        let radius = (min(rect.width, rect.height) / 2 - 1) / (1 + depth)
        var path = Path()
        for step in 0...160 {
            let angle = CGFloat(step) / 160 * 2 * .pi
            let x = radius * (sin(slow * angle + lean) + depth * sin(fast * angle - lean))
            let y = radius * (cos(slow * angle + lean) - depth * cos(fast * angle - lean)) * height
            let point = CGPoint(
                x: rect.midX + x * cos(lean) - y * sin(lean),
                y: rect.midY + x * sin(lean) + y * cos(lean)
            )
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}
