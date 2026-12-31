import SwiftUI

/// The subagents at work for a thread. A strand goes from the knot of each one to those it started.
struct SubagentTree: View {
    @Environment(ThreadStore.self) private var store
    @Environment(Space.self) private var space
    @Environment(\.dynamicTypeSize) private var typeSize
    let thread: ThreadItem
    /// Under the row of its thread, where other threads need the place.
    let isInList: Bool
    var onUnfold = {}
    @State private var isWhole = false
    @ScaledMetric(relativeTo: .subheadline) private var halfLine: CGFloat = 10

    var body: some View {
        // A longer tree is folded: it would take the whole screen.
        let limit = isInList ? 3 : 5
        let rows = thread.agentRows, isLong = rows.count > limit, isFolded = isLong && !isWhole
        VStack(alignment: .leading, spacing: 0) {
            ForEach(isFolded ? rows.prefix(limit - 1) : rows[...]) { row in
                Button { space.open(store.open(row.agent, of: thread)) } label: { label(of: row) }
                    .buttonStyle(.row)
                    .transition(.blurReplace)
            }
            if isLong {
                // The strand goes on to the next one, when it is not there.
                let next = isFolded ? rows[limit - 1] : nil
                Button {
                    isWhole.toggle()
                    onUnfold()
                } label: {
                    Text(next == nil ? "Moins" : "\(rows.count - limit + 1) autres agents")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.inkSoft)
                        .contentTransition(.opacity)
                        .padding(.leading, middle(of: next?.lines.count ?? 1) + Self.size / 2 + 10)
                        .padding(.top, 9)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                        .background {
                            if let next {
                                strands(lines: next.lines.dropLast() + [false], end: -Self.size / 2 - 4)
                                    .mask(LinearGradient(colors: [.black, .clear], startPoint: .center, endPoint: .bottom))
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.row)
            }
        }
        .animation(Space.spring, value: isWhole)
    }

    private static let size: CGFloat = 22
    /// A knot is beside the first line of its title.
    private var knotY: CGFloat { 9 + halfLine }

    /// The middle of the knots of a level, from the left. The thread is level 0.
    private func middle(of level: Int) -> CGFloat {
        // The knot of the thread, and what is between it and its words.
        let (knot, spacing): (CGFloat, CGFloat) = isInList ? (32, 16) : (22, 12)
        return level == 0 ? knot / 2 : knot + spacing + Self.size / 2 + CGFloat(level - 1) * 22
    }

    private func strands(lines: [Bool], end: CGFloat, start: CGFloat? = nil) -> some View {
        Strands(lines: lines, middle: middle, y: knotY, end: end, start: start).stroke(Color.strand, lineWidth: 1.9)
    }

    private func silk(of agent: Subagent, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
        Knot.silk(of: agent.id, size: Self.size, toward: CGVector(dx: x, dy: y))
    }

    private func label(of row: SubagentRow) -> some View {
        let agent = row.agent, x = middle(of: row.lines.count)
        return VStack(alignment: .leading, spacing: 2) {
            Text(agent.title)
                .font(.subheadline)
                .foregroundStyle(Color.ink)
                .lineLimit(isInList && !typeSize.isAccessibilitySize ? 1 : 2)
            if agent.state.waitsForUser {
                Text(agent.state.label).font(.footnote).foregroundStyle(Color.yours)
            }
            SubagentFacts(model: agent.model, state: agent.state, startedAt: agent.startedAt)
                .font(.footnote)
                .foregroundStyle(Color.inkSoft)
        }
        .multilineTextAlignment(.leading)
        .padding(.leading, x + Self.size / 2 + 10)
        .padding(.top, 9)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topLeading) {
            strands(lines: row.lines, end: silk(of: agent, -1, 0), start: row.hasChildren ? silk(of: agent, 0, 1) : nil)
            Knot(id: agent.id, state: agent.state)
                .frame(width: Self.size, height: Self.size)
                .position(x: x, y: knotY)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Sous-agent : \(agent.title). \(agent.state.label)")
        .onAppear { store.onScreen.insert(agent.id) }
        .onDisappear { store.onScreen.remove(agent.id) }
    }
}

extension Color {
    /// The silk of a running knot, without its light.
    static let strand = Color.theirs.opacity(0.28)
}

/// The part of the tree that crosses one row.
private struct Strands: Shape {
    let lines: [Bool]
    let middle: (Int) -> CGFloat
    let y: CGFloat
    /// From the middle of the knot to the strand that arrives, and to the one that leaves for its own.
    let end: CGFloat
    let start: CGFloat?

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let level = lines.count, from = middle(level - 1), knot = middle(level)
        path.move(to: CGPoint(x: from, y: 0))
        // It hangs a little lower than the knot.
        path.addCurve(
            to: CGPoint(x: knot - end, y: y),
            control1: CGPoint(x: from, y: y + 5),
            control2: CGPoint(x: knot - end - 6, y: y + 6)
        )
        var straight = lines.indices.filter { lines[$0] }.map { (x: middle($0), top: CGFloat(0)) }
        if let start { straight.append((knot, y + start)) }
        for line in straight {
            path.move(to: CGPoint(x: line.x, y: line.top))
            path.addLine(to: CGPoint(x: line.x, y: rect.maxY))
        }
        return path
    }
}

/// The model of a subagent, and since when it works.
struct SubagentFacts: View {
    @Environment(ThreadStore.self) private var store
    let model: ModelChoice
    let state: ThreadState
    let startedAt: Date?

    var body: some View {
        let name = store.catalog?.model(of: model)?.name ?? model.model
        if let startedAt, state == .running || state.waitsForUser {
            TimelineView(.periodic(from: startedAt, by: 60)) { now in
                line(name, "depuis \(Self.length(from: startedAt, to: now.date))")
            }
        } else {
            line(name, state.label)
        }
    }

    /// The model gives its place when the text is large.
    private func line(_ name: String, _ state: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Text("\(name) · \(state)")
            Text(state)
        }
        .lineLimit(1)
    }

    /// "3 min", "1 h".
    private static func length(from start: Date, to end: Date) -> String {
        Duration.seconds(max(60, end.timeIntervalSince(start))).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1).locale(Locale(identifier: "fr"))
        )
    }
}
